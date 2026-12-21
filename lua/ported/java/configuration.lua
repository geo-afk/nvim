--- jdtls's configuration area: which installation it belongs to, and what to
--- do when the platform will not start on it.
---
--- Problem
--- ───────
--- jdtls exited with code 13 on every start, and nothing said why.
---
--- 13 is not arbitrary. Equinox's launcher catches any `Throwable` from
--- `basicRun`, logs "Exception launching the Eclipse Platform:" and returns
--- 13 — read out of `Main.run` in the launcher jar this installation ships.
--- So the code means exactly one thing: the OSGi platform threw on the way
--- up. It never means a bad JVM argument; the JVM rejects one of those
--- itself, with exit 1, before Equinox exists.
---
--- Reproducing it with a stale `config.ini` showed why it is silent:
---
---     $ jdtls -configuration <area> -data <workspace>
---     exit: 13
---     stderr: WARNING: Using incubator modules: jdk.incubator.vector
---     stdout: An error has occurred. See the log file <area>/1792524713026.log.
---
--- The one sentence that points anywhere goes to *stdout*, which is the LSP
--- channel — so it is read as a protocol frame and never seen. `:LspLog`
--- gets the incubator warning and nothing else, because Neovim logs a
--- server's stderr at ERROR whatever it says. The explanation is in
--- `<area>/<millis>.log`, and nothing points at it.
---
--- What the area is
--- ────────────────
--- `-configuration` is a per-project OSGi bundle cache, built against one
--- jdtls installation and cached in `~/.cache/nvim/jdtls/<project>/config`.
--- Mason replacing jdtls leaves that cache behind, now describing bundles
--- that are gone — which is this failure appearing on a machine that worked
--- the day before, with no change to the project.
---
--- So the area is named after the installation it is a cache of: a new
--- jdtls gets a new area and cannot inherit a stale one. The workspace next
--- to it is *not* named that way and is never touched — it holds the index,
--- it costs minutes to rebuild, and it is not what fails.
---
--- Pure: paths and text in, paths and text out. The filesystem is the
--- caller's, injected as `jars` and read for it everywhere else.
local M = {}

--- What Equinox returns when the platform throws on the way up.
M.EXIT_PLATFORM_FAILED = 13

--- The version of the jdtls installation that `launcher` starts, or nil.
---
--- `plugins/org.eclipse.equinox.launcher_<version>.jar` is the jar the
--- launcher runs, and its version is the installation's. The directory also
--- holds one launcher per platform — `…launcher.gtk.linux.x86_64_…` — so
--- the pattern ends the name at `launcher`, where the version begins.
---
--- Looked for beside the executable and one and two directories above it:
--- mason keeps `jdtls` and `plugins/` in the same package directory, and a
--- distribution package puts the launcher in `<install>/bin`.
---
---@param launcher string|nil Path to the jdtls executable, symlinks resolved.
---@param jars fun(dir: string): string[] Launcher jars in `<dir>/plugins`.
---@return string|nil
function M.stamp(launcher, jars)
  if type(launcher) ~= "string" or launcher == "" then return nil end

  local dir = vim.fs.dirname(launcher)
  for _ = 1, 3 do
    if not dir or dir == "" then return nil end
    for _, jar in ipairs(jars(dir) or {}) do
      local version = vim.fs.basename(jar):match("^org%.eclipse%.equinox%.launcher_(.+)%.jar$")
      -- A version is going to be a directory name, and a jar can be called
      -- anything at all.
      if version then return (version:gsub("[^%w%.%-+]", "_")) end
    end
    local parent = vim.fs.dirname(dir)
    if parent == dir then return nil end
    dir = parent
  end
  return nil
end

--- `default` named after the installation it is a cache of.
---
--- An installation that cannot be identified keeps the path jdtls has always
--- used: a guessed name is worse than the old one, and an unstamped area
--- still works — it is only an upgrade it cannot survive.
---
---@param default string The path the extra would have used.
---@param stamp string|nil
---@return string
function M.directory(default, stamp)
  if not stamp or stamp == "" then return default end
  if default:sub(-#stamp - 1) == "-" .. stamp then return default end
  return default .. "-" .. stamp
end

--- Whether an exit code is the platform failing to start.
---
---@param code integer|nil
---@return boolean
function M.recoverable(code)
  return code == M.EXIT_PLATFORM_FAILED
end

--- The configuration area a command names, or nil.
---
---@param cmd string[]|nil
---@return string|nil
function M.area(cmd)
  local argv = cmd or {}
  for i, argument in ipairs(argv) do
    if argument == "-configuration" then
      local area = argv[i + 1]
      return type(area) == "string" and area ~= "" and area or nil
    end
  end
  return nil
end

--- The newest of a set of log files.
---
--- Every start writes its own `<millis>.log` into the area, so the directory
--- accumulates them and only the last one is about the failure just seen.
---
---@param logs { path: string, modified: number }[]
---@return string|nil
function M.newest(logs)
  local newest
  for _, log in ipairs(logs or {}) do
    if not newest or log.modified > newest.modified then newest = log end
  end
  return newest and newest.path or nil
end

--- One line saying what the platform threw, out of an Equinox log.
---
--- The format is `!ENTRY` blocks, each with a `!MESSAGE` and sometimes a
--- `!STACK` whose first line is the exception. The banner above them —
--- `!SESSION`, the build id, the JVM version — is the same for a log that
--- failed and a log that did not, so the cause is the last entry rather
--- than the first thing in the file.
---
--- The exception line is preferred over the message because the message is
--- usually "Application error", and the sentence worth putting in front of
--- somebody is the one after it: "Unable to acquire application service.
--- Ensure that the org.eclipse.core.runtime bundle is resolved and started".
---
---@param text string|nil Contents of an Equinox `<millis>.log`.
---@return string|nil
function M.cause(text)
  if type(text) ~= "string" or text == "" then return nil end

  local message, exception
  local in_stack = false
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local said = line:match("^!MESSAGE%s+(.+)$")
    if said then
      message, exception, in_stack = said, nil, false
    elseif line:match("^!STACK") then
      in_stack = true
    elseif in_stack and not exception and line ~= "" and not line:match("^%s") then
      exception = line
      in_stack = false
    elseif line:match("^!") then
      in_stack = false
    end
  end

  local cause = exception or message
  if not cause then return nil end
  cause = cause:gsub("%s+$", "")
  if #cause > 300 then cause = cause:sub(1, 297) .. "..." end
  return cause ~= "" and cause or nil
end

--- Whether `path` is a configuration area this configuration may delete.
---
--- The recovery removes the area, which is a cache and rebuilds itself. The
--- guard is narrow on purpose, because the two directories either side of it
--- are not: `<project>/workspace` is the index, and `<project>` is both.
--- Three things have to hold — the path is inside the editor's cache, it has
--- not climbed back out with `..`, and its last component is the
--- configuration area's.
---
---@param path string|nil
---@param root string|nil The editor's cache directory.
---@return boolean
function M.clearable(path, root)
  if type(path) ~= "string" or path == "" then return false end
  if type(root) ~= "string" or root == "" then return false end
  local norm_path = vim.fs.normalize(path)
  local norm_root = vim.fs.normalize(root)
  if norm_path:find("%.%.") then return false end
  if norm_path:sub(1, #norm_root + 1) ~= norm_root .. "/" then return false end
  local name = vim.fs.basename(norm_path)
  return name == "config" or name:match("^config%-") ~= nil
end

return M
