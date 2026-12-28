--- Pick the JDK used to launch jdtls.
---
--- The jdtls Python launcher validates Java >= 21, but the Eclipse bundles
--- can require a newer execution environment. When that happens the launcher
--- starts successfully and Equinox later reports that the jdtls application
--- is missing from the registry. Prefer the newest JDK available so the
--- runtime is at least as new as the installed bundle set.
local M = {}
local discovered
local bit = require("bit")

-- Compatibility dimensions are deliberately bit flags as well as matrix
-- columns: callers can inspect one compact mask, while tests can reason about
-- the three independent constraints without touching the filesystem.
M.MATCH = {
  minimum = bit.lshift(1, 0),
  preferred = bit.lshift(1, 1),
  maximum = bit.lshift(1, 2),
}

-- A binary's version never changes, and asking it is a JVM start (~10 ms
-- each, synchronous, while jdtls is being configured). The answer is kept in
-- `kv` under the binary's identity — real path, size, mtime — so an upgrade
-- in place is a different binary and is asked again. Read with `kv.peek`,
-- which never waits: the file store answers from disk, and a store that
-- cannot answer now (Redis) is simply a miss.
local NAMESPACE = "jdk"
local VERSION_TTL_SECONDS = 30 * 24 * 60 * 60

local store
local function shared()
  store = store or require("ported.kv")
  return store
end

--- Use `kv_store` instead of the editor's `kv` (for specs).
function M.use_store(kv_store) store = kv_store end

local function identity(executable)
  local stat = vim.uv.fs_stat(executable)
  if not stat then return nil end
  return table.concat({ executable, stat.size, stat.mtime.sec, stat.mtime.nsec or 0 }, "\n")
end

--- The major version `executable` reports, or nil when it does not say one.
--- Kept per binary (see above); public for lua/utils/kmp_sdks.lua, which
--- checks the JDK it exports.
--- @param executable string
--- @return integer|nil
function M.version(executable)
  if type(executable) ~= "string" or executable == "" then return nil end
  -- A JDK says it in its `release` file, which costs no JVM start.
  local release = io.open(vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(executable)), "release"), "r")
  if release then
    local said = (release:read("*a") or ""):match('JAVA_VERSION="([%d.]+)')
    release:close()
    local major = said and tonumber(said:match("^1%.(%d+)") or said:match("^(%d+)"))
    if major then return major end
  end
  local key = identity(executable)
  local known = key and shared().peek(NAMESPACE, key)
  if type(known) == "table" and type(known.major) == "number" then return known.major end
  local ok, output = pcall(vim.fn.system, { executable, "-version" })
  if not ok or vim.v.shell_error ~= 0 then return nil end
  local major = tonumber(tostring(output or ""):match('version "(%d+)'))
  if major and key then shared().set(NAMESPACE, key, { major = major }, VERSION_TTL_SECONDS) end
  return major
end
local version = M.version

--- `known` is the major version when the caller has already read it, from
--- the JDK's `release` file; asking the binary starts a JVM.
local function add(candidates, executable, known)
  if type(executable) ~= "string" or executable == "" then return end
  if vim.fn.executable(executable) ~= 1 then return end
  -- `bin/java` runs on Windows, but the file is `bin/java.exe`.
  if vim.fn.has("win32") == 1 and not executable:lower():match("%.exe$") then executable = executable .. ".exe" end
  -- One spelling per file: Windows answers with either slash.
  executable = vim.fs.normalize(vim.uv.fs_realpath(executable) or executable)
  -- A JDK's launcher is called java. `java` on PATH is often mise's shim,
  -- whose real file is mise itself: `mise -version` is an error (13 ms of
  -- every editor configuring jdtls) and never a JDK.
  local name = vim.fs.basename(executable)
  if name ~= "java" and name ~= "java.exe" then return end
  -- Nor is Oracle's `javapath` launcher: a JDK keeps its java in bin/.
  if vim.fs.basename(vim.fs.dirname(executable)) ~= "bin" then return end
  for _, candidate in ipairs(candidates) do
    if candidate.path == executable then return end
  end
  local major = known or version(executable)
  if major then
    local home = vim.fs.dirname(vim.fs.dirname(executable))
    candidates[#candidates + 1] = { path = executable, home = home, major = major, version = M.mise_version(home) }
  end
end

--- Where mise keeps the JDKs it installed: `$MISE_DATA_DIR`, else XDG's.
--- @return string
function M.mise_installs()
  return require("ported.utils.mise_paths").data_dir(vim.env, vim.uv.os_homedir() or "") .. "/installs/java"
end

--- mise's name for the JDK at `home` ("temurin-17.0.21.1+2"), or nil for one
--- mise did not install. It is what `MISE_JAVA_VERSION` takes.
--- @param home string
--- @return string|nil
function M.mise_version(home)
  -- Normalized: Windows answers with backslashes, which match nothing below.
  local installs = vim.fs.normalize(vim.uv.fs_realpath(M.mise_installs()) or M.mise_installs())
  local real = vim.fs.normalize(vim.uv.fs_realpath(home) or home)
  if real:sub(1, #installs + 1) ~= installs .. "/" then return nil end
  return real:sub(#installs + 2):match("^[^/]+")
end

--- What `mise which java` said, asked ahead of time by M.prepare: the path,
--- or false when it had none.
local mise_java

local function discover()
  local candidates = {}

  if vim.env.JAVA_HOME and vim.env.JAVA_HOME ~= "" then
    add(candidates, vim.fs.joinpath(vim.env.JAVA_HOME, "bin", "java"))
  end

  if vim.fn.executable("mise") == 1 then
    if mise_java == nil then
      local mise = vim.fn.system({ "mise", "which", "java" }):gsub("%s+$", "")
      mise_java = vim.v.shell_error == 0 and mise
    end
    if mise_java then add(candidates, mise_java) end
  end

  -- Every JDK mise installed, not only the one this directory pins. A project
  -- pinned to 17 put 17 in JAVA_HOME, on PATH and in `mise which`, so the 25
  -- beside it was never found and jdtls was launched on 17: "jdtls requires at
  -- least Java 21", as an exit code. Aliases (`temurin-17` → the real
  -- directory) are links and are skipped; the real directories are enough.
  local installs = M.mise_installs()
  if vim.uv.fs_stat(installs) then
    for name, kind in vim.fs.dir(installs) do
      if kind == "directory" then add(candidates, vim.fs.joinpath(installs, name, "bin", "java")) end
    end
  end

  -- The standard install folders of each system, Windows' included.
  for _, jdk in ipairs(require("utils.java").detect_jdks()) do
    add(candidates, jdk.java_bin, jdk.major)
  end

  add(candidates, vim.fn.exepath("java"))

  table.sort(candidates, function(a, b)
    if a.major == b.major then return a.path < b.path end
    return a.major > b.major
  end)
  return candidates
end

--- Whether the JDKs can be listed without waiting for mise.
---@return boolean
function M.ready()
  return discovered ~= nil or mise_java ~= nil or vim.fn.executable("mise") ~= 1
end

--- Call `done` once the JDKs can be listed without waiting for mise: at once
--- when they are known, else after it answered in the background.
---@param done fun()
function M.prepare(done)
  if M.ready() then return done() end
  local ok = pcall(vim.system, { "mise", "which", "java" }, { text = true, timeout = 5000 }, function(result)
    vim.schedule(function()
      local path = vim.trim(result.stdout or "")
      mise_java = result.code == 0 and path ~= "" and path
      done()
    end)
  end)
  if not ok then
    mise_java = false
    done()
  end
end

--- Return the newest Java executable available on this machine.
---@param minimum integer|nil Minimum major version to consider.
---@return string|nil executable
---@return integer|nil major
function M.best(minimum)
  minimum = minimum or 21
  discovered = discovered or discover()
  for _, candidate in ipairs(discovered) do
    if candidate.major >= minimum then return candidate.path, candidate.major end
  end
  return nil, nil
end

--- Build a compatibility matrix for a project requirement.
--- Each row is {candidate, vector, mask, score}; vector is the three
--- dimensions (minimum, preferred, maximum), and score is their weighted
--- dot product. This stays pure for deterministic tests and cheap selection.
---@param candidates table[]
---@param requirement table|nil
---@return table[]
function M.compatibility_matrix(candidates, requirement)
  requirement = requirement or {}
  local minimum = tonumber(requirement.minimum) or 0
  local preferred = tonumber(requirement.preferred)
  local maximum = tonumber(requirement.maximum)
  local rows = {}
  for _, candidate in ipairs(candidates or {}) do
    local min_ok = candidate.major >= minimum
    local preferred_ok = preferred == nil or candidate.major == preferred
    local max_ok = maximum == nil or candidate.major <= maximum
    local vector = { min_ok and 1 or 0, preferred_ok and 1 or 0, max_ok and 1 or 0 }
    local mask = 0
    if min_ok then mask = bit.bor(mask, M.MATCH.minimum) end
    if preferred_ok then mask = bit.bor(mask, M.MATCH.preferred) end
    if max_ok then mask = bit.bor(mask, M.MATCH.maximum) end
    rows[#rows + 1] = {
      candidate = candidate,
      vector = vector,
      mask = mask,
      score = vector[1] + vector[2] * 2 + vector[3] * 4,
    }
  end
  return rows
end

--- Select one candidate without inspecting the machine. The project selector
--- prefers an exact declared version, then the lowest version satisfying the
--- minimum; the server selector can request newest instead.
---@param candidates table[]
---@param requirement table|nil
---@param newest boolean|nil
---@return table|nil candidate
---@return table[] matrix
function M.choose(candidates, requirement, newest)
  local matrix = M.compatibility_matrix(candidates, requirement)
  table.sort(matrix, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    if a.candidate.major ~= b.candidate.major then
      -- Not `newest and x > y or x < y`: when `x > y` is false that falls
      -- through to `x < y`, so both orders of two majors sorted first and
      -- LuaJIT's sort raised "invalid order function".
      if newest then return a.candidate.major > b.candidate.major end
      return a.candidate.major < b.candidate.major
    end
    return a.candidate.path < b.candidate.path
  end)
  local best = matrix[1]
  if not best then return nil, matrix end
  local minimum = tonumber((requirement or {}).minimum) or 0
  if best.candidate.major < minimum then return nil, matrix end
  return best.candidate, matrix
end

--- Select the server JDK and a project compiler JDK from the cached inventory.
---@param requirement table|nil
---@param server_minimum integer|nil
---@return table
function M.select(requirement, server_minimum)
  discovered = discovered or discover()
  local server = M.choose(discovered, { minimum = server_minimum or 21 }, true)
  local project = nil
  local matrix = {}
  if requirement and requirement.minimum then
    project, matrix = M.choose(discovered, requirement, false)
  end
  return { server = server, project = project, matrix = matrix, candidates = discovered }
end

--- Turn discovered JDKs into jdtls's runtime configuration.
---@param selection table
---@return table|nil
function M.project_settings(selection)
  if not selection or not selection.project then return nil end
  local runtimes = {}
  local candidates = vim.deepcopy(selection.candidates or {})
  table.sort(candidates, function(a, b) return a.major < b.major end)
  for _, candidate in ipairs(candidates) do
    if candidate.home then
      runtimes[#runtimes + 1] = {
        name = candidate.major == 8 and "JavaSE-1.8" or "JavaSE-" .. candidate.major,
        path = candidate.home,
        default = candidate.path == selection.project.path,
      }
    end
  end
  return { java = { configuration = { runtimes = runtimes } } }
end

--- Clear the process-local discovery cache (useful after changing JAVA_HOME).
--- The versions in `kv` stay: each belongs to one binary, and a changed
--- binary is already a different key.
function M.reset()
  discovered, mise_java = nil, nil
  require("utils.java").detect_jdks(true)
end

--- Add jdtls's launcher option when a newer JDK is available.
---@param cmd string[]
---@param executable string|nil
---@return string[]
function M.apply(cmd, executable)
  local out, present = {}, {}
  for _, argument in ipairs(cmd or {}) do
    out[#out + 1] = argument
    present[argument] = true
  end
  local configured = false
  for argument in pairs(present) do
    if argument:match("^%-%-java%-executable=") then configured = true break end
  end
  if executable and not configured then
    out[#out + 1] = "--java-executable=" .. executable
  end
  return out
end

return M
