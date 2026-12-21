--- Maven and Gradle as the runner drives them: which tool a file belongs to,
--- which program runs it, and which class a file's `run` means.
---
--- A Java project is run by its build, and its build by the wrapper checked
--- in beside it: `./mvnw`, `./gradlew`. The wrapper pins the version the
--- project was written for — Spring Boot 4 wants a Gradle the one on PATH
--- may not be — so it comes first, and the tool on PATH is the fallback. The
--- wrapper sits at the top of a multi-module build, so it is looked for from
--- the module upwards.
---
--- Pure, with the filesystem and PATH passed in.
local dispatch = require("ported.runner.dispatch")

local M = {}

local MARKERS = {
  maven = { "pom.xml" },
  gradle = { "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts" },
}

local WRAPPER = { maven = "mvnw", gradle = "gradlew" }
local ON_PATH = { maven = "mvn", gradle = "gradle" }
local NAME = { maven = "Maven", gradle = "Gradle" }

--- The build tool whose file is nearest: "maven", "gradle", or nil.
--- @param markers table<string, integer>|nil  marker name -> depth, as the runner's context has it
--- @return "maven"|"gradle"|nil
function M.tool(markers)
  local best, best_depth
  for _, tool in ipairs({ "maven", "gradle" }) do
    for _, marker in ipairs(MARKERS[tool]) do
      local depth = (markers or {})[marker]
      if depth and (not best_depth or depth < best_depth) then best, best_depth = tool, depth end
    end
  end
  return best
end

--- Whether a file belongs to a Maven or Gradle build at all.
--- @param markers table<string, integer>|nil
--- @return boolean
function M.inside_build(markers)
  return M.tool(markers) ~= nil
end

local function parent(dir)
  local up = dir:match("^(.*)[/\\][^/\\]+$")
  if not up or up == "" then return "/" end
  return up
end

--- How `executable` looks at the machine. A class, not an inline table type:
--- inline, lua_ls reads a field after `fun(): string` as a second return.
--- @class runner.jvm.Probe
--- @field exists fun(dir: string, name: string): boolean
--- @field exepath fun(name: string): string
--- @field os string|nil  the platform's name, for tests; the running one when nil

--- The program that runs `tool` for a project at `root`: its wrapper, from
--- `root` upwards, else the tool on PATH.
--- @param tool "maven"|"gradle"
--- @param root string
--- @param opts runner.jvm.Probe
--- @return string|nil executable
--- @return string|nil why not
function M.executable(tool, root, opts)
  local platform = require("ported.utils.platform")
  local wrapper = platform.wrapper(WRAPPER[tool], opts.os)
  local dir = root
  while dir and dir ~= "" do
    if opts.exists(dir == "/" and "" or dir, wrapper) then
      return (dir == "/" and "" or dir) .. "/" .. wrapper
    end
    if platform.at_root(dir) then break end
    dir = parent(dir)
  end
  local on_path = opts.exepath(ON_PATH[tool])
  if on_path and on_path ~= "" then return on_path end
  return nil, ("No %s wrapper (%s) in this project or above it, and no %s on PATH"):format(
    NAME[tool], WRAPPER[tool], ON_PATH[tool])
end

--- A shell command running `executable` with `arguments`.
--- @param executable string
--- @param arguments string
--- @return string
function M.command(executable, arguments)
  return dispatch.quote(executable) .. " " .. arguments
end

--- Java source without its comments, so a `main` in a comment is not one.
local function code_of(source)
  return (source:gsub("/%*.-%*/", ""):gsub("//[^\n]*", ""))
end

--- The class a Java file runs as, when it has a `main` to run: its package
--- and its file name. Java 25's instance main (`void main()`) counts.
--- @param path string
--- @param source string|nil
--- @return string|nil
function M.main_class(path, source)
  if type(source) ~= "string" or not path:match("%.java$") then return nil end
  local code = code_of(source)
  local has_main = code:find("static%s+void%s+main%s*%(")
    or code:find("\n%s*void%s+main%s*%(") or code:find("^%s*void%s+main%s*%(")
  if not has_main then return nil end
  local class = path:match("([^/]+)%.java$")
  local package = code:match("^%s*package%s+([%w_.]+)%s*;") or code:match("\n%s*package%s+([%w_.]+)%s*;")
  return package and (package .. "." .. class) or class
end

--- Which source set a file is in: "main" (`src/main/java`), "test"
--- (`src/test/java`), or nil — a file in neither is on no classpath the
--- build compiles.
--- @param path string
--- @return "main"|"test"|nil
function M.source_scope(path)
  if path:find("/src/main/java/", 1, true) then return "main" end
  if path:find("/src/test/java/", 1, true) then return "test" end
  return nil
end

--- Whether a Gradle build applies the `application` plugin, without which it
--- has no `run` task. Comments are not read; an `application { }` block
--- alone is the extension without the plugin.
--- @param texts (string|nil)[]
--- @return boolean
function M.has_application(texts)
  for _, text in ipairs(texts or {}) do
    if type(text) == "string" then
      local code = "\n" .. code_of(text) .. "\n"
      if code:find("id%s*%(?%s*['\"]application['\"]")
        or code:find("`application`")
        or code:find("apply%s*%(?%s*plugin%s*[:=]%s*['\"]application['\"]")
        or code:find("[\n{]%s*application%s*[\n}]") then
        return true
      end
    end
  end
  return false
end

return M
