--- Which JDK a project runs on: decided from what mise says and what the
--- build declares, as data.
---
--- The order is the one a person would give. A project that pins Java in its
--- own mise file (mise.toml, .tool-versions, .java-version) gets exactly that,
--- and a pin that is not installed is a problem to report — never a reason to
--- quietly run a different JDK. Without a project pin, the build's declared
--- release (pom.xml, build.gradle, .java-version) picks the closest installed
--- JDK at or above it: Lombok, old Gradle and old Spring Boot all break on a
--- JDK much newer than the one they were written for. Mise's global java is
--- the answer for a project that says nothing.
---
--- Pure: mise's JSON, the build's requirement and the installed JDKs in; a
--- choice, a problem, or an environment out.
local M = {}

--- The major version in a JDK version string, whatever the vendor prefix:
--- "temurin-17.0.21.1+2" → 17, "1.8.0_402" → 8, "zulu-8.72" → 8.
--- @param version string|nil
--- @return integer|nil
function M.major(version)
  if type(version) ~= "string" then return nil end
  local numbers = version:match("(%d[%d%._+]*)")
  if not numbers then return nil end
  local legacy = numbers:match("^1%.(%d+)")
  local major = tonumber(legacy or numbers:match("^(%d+)"))
  return major and major > 0 and major or nil
end

--- `mise ls --current --json java`, first entry.
--- @param text string
--- @return { version: string, requested: string, home: string, installed: boolean, source: string|nil, major: integer|nil }|nil
function M.pin(text)
  local ok, data = pcall(vim.json.decode, text or "")
  local entry = ok and type(data) == "table" and data[1] or nil
  if type(entry) ~= "table" or type(entry.version) ~= "string" or type(entry.install_path) ~= "string" then return nil end
  return {
    version = entry.version,
    requested = type(entry.requested_version) == "string" and entry.requested_version or entry.version,
    home = entry.install_path,
    installed = entry.installed == true,
    source = type(entry.source) == "table" and type(entry.source.path) == "string" and entry.source.path or nil,
    major = M.major(entry.version),
  }
end

local function from_candidate(candidate, why)
  return { home = candidate.home, major = candidate.major, version = candidate.version, why = why }
end

--- @param facts { pin: table|nil, global: string[]|nil, requirement: table|nil, candidates: table[] }
---   `global` the paths of mise's global configuration: a pin from one of
---   them is the machine's default, not the project's choice.
--- @return table|nil choice  { home, major, version|nil, why }
--- @return table|nil problem  { kind = "missing", requested, version|nil, source }
function M.decide(facts)
  local pin, candidates = facts.pin, facts.candidates or {}
  local global = pin and pin.source and vim.tbl_contains(facts.global or {}, pin.source)
  if pin and pin.source and not global then
    local source = vim.fs.basename(pin.source)
    if not pin.installed then
      return nil, { kind = "missing", requested = pin.requested, version = pin.version, source = source }
    end
    return { home = pin.home, major = pin.major, version = pin.version, why = source }
  end

  local requirement = facts.requirement or {}
  local wanted = requirement.minimum
  if wanted then
    local first = requirement.sources and requirement.sources[1]
    local source = first and first.name or "the build"
    local asks = ("%s asks for Java %d"):format(source, wanted)
    if pin and pin.installed and pin.major == wanted then
      return { home = pin.home, major = pin.major, version = pin.version, why = asks }
    end
    local closest
    for _, candidate in ipairs(candidates) do
      if candidate.major >= wanted and (not closest or candidate.major < closest.major) then closest = candidate end
    end
    if not closest then return nil, { kind = "missing", requested = tostring(wanted), source = source } end
    if closest.major == wanted then return from_candidate(closest, asks) end
    return from_candidate(closest, ("%s; %d is the closest installed"):format(asks, closest.major))
  end

  if pin and pin.installed then
    return { home = pin.home, major = pin.major, version = pin.version, why = "mise's global java" }
  end
  return nil, nil
end

--- What a process for this project is started with: the JDK's home, its bin
--- first on PATH with every other known JDK's bin taken off, and — for a JDK
--- mise installed — MISE_JAVA_VERSION, so a shell that runs `mise activate`
--- agrees instead of switching back on its first prompt.
--- @param choice table
--- @param path string
--- @param candidates table[]  the JDKs whose bin directories are not wanted
--- @param resolve (fun(path: string): string)|nil  a directory's real path, so
---   mise's alias (`temurin-17/bin`) is known as the directory it names
--- @param delimiter string|nil  what separates PATH's entries; this machine's
--- @return table<string, string>
function M.environment(choice, path, candidates, resolve, delimiter)
  delimiter = delimiter or require("ported.utils.platform").path_delimiter()
  resolve = resolve or function(entry) return entry end
  local bin = choice.home .. "/bin"
  local other = { [resolve(bin)] = true }
  for _, candidate in ipairs(candidates) do
    if candidate.home then other[resolve(candidate.home .. "/bin")] = true end
  end
  local entries = { bin }
  for entry in (path or ""):gmatch("[^" .. delimiter .. "]+") do
    if not other[resolve(entry)] then entries[#entries + 1] = entry end
  end
  return { JAVA_HOME = choice.home, PATH = table.concat(entries, delimiter), MISE_JAVA_VERSION = choice.version }
end

--- Nil when some JDK can run the language server; otherwise what is there.
--- @param candidates table[]
--- @param minimum integer
function M.server_problem(candidates, minimum)
  local have = {}
  for _, candidate in ipairs(candidates) do
    if candidate.major >= minimum then return nil end
    have[#have + 1] = candidate.major
  end
  return { kind = "server", need = minimum, have = have }
end

return M
