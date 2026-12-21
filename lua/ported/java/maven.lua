--- A Maven reactor as the editor needs to know it: where its top is, which
--- directories its modules are, and whether a module depends on another.
---
--- A module that depends on a sibling cannot be built from its own
--- directory: Maven looks for the sibling in the local repository, where
--- only `mvn install` puts it. From the top, with `-pl module -am`, the
--- sibling is built with it.
---
--- So the runner's `run` and `build` for a module of a reactor are asked of
--- the reactor's top too (`M.tasks`), as Spring's and the tests' are.
---
--- The parsers are pure; `reactor`, `module_dirs` and `needs_siblings` read
--- the poms.
local file = require("ported.utils.file")

local M = {}

local function code_of(pom)
  return (pom:gsub("<!%-%-.-%-%->", ""))
end

--- The modules a pom lists: `<module>app</module>`.
--- @param pom string|nil
--- @return string[]
function M.modules(pom)
  local out = {}
  if type(pom) ~= "string" then return out end
  for name in code_of(pom):gmatch("<module>%s*([^<%s]+)%s*</module>") do
    out[#out + 1] = (name:gsub("/+$", ""))
  end
  return out
end

--- A pom's own artifact, which is not its parent's, a dependency's or a
--- plugin's.
--- @param pom string|nil
--- @return string|nil
function M.artifact(pom)
  if type(pom) ~= "string" then return nil end
  local own = code_of(pom)
  for _, block in ipairs({ "parent", "dependencies", "dependencyManagement", "build", "profiles", "reporting" }) do
    own = own:gsub("<" .. block .. ">.-</" .. block .. ">", "")
  end
  return own:match("<artifactId>%s*([^<%s]+)%s*</artifactId>")
end

--- Whether a pom depends on one of `artifacts`.
--- @param pom string|nil
--- @param artifacts table<string, boolean>
--- @return boolean
function M.depends_on(pom, artifacts)
  if type(pom) ~= "string" then return false end
  local own = code_of(pom):gsub("<dependencyManagement>.-</dependencyManagement>", ""):gsub("<build>.-</build>", "")
  for dependency in own:gmatch("<dependency>(.-)</dependency>") do
    local artifact = dependency:match("<artifactId>%s*([^<%s]+)%s*</artifactId>")
    if artifact and artifacts[artifact] then return true end
  end
  return false
end

local function pom_of(dir)
  return file.read(vim.fs.joinpath(dir, "pom.xml"))
end

--- The top of the reactor a module is built in, and the module's path from
--- it (nil when it is its own top): the poms above it that list it.
--- @param root string
--- @param read? fun(path: string): string|nil  a pom's text; the disk's when not given
--- @return string top
--- @return string|nil module
function M.reactor(root, read)
  local function pom(dir)
    if read then return read(vim.fs.joinpath(dir, "pom.xml")) end
    return pom_of(dir)
  end
  local top, found = root, true
  while found do
    found = false
    local dir = top
    for _ = 1, 3 do
      local above = vim.fs.dirname(dir)
      if not above or above == dir then break end
      dir = above
      if vim.tbl_contains(M.modules(pom(dir)), top:sub(#dir + 2)) then
        top, found = dir, true
        break
      end
    end
  end
  return top, top ~= root and root:sub(#top + 2) or nil
end

--- A build's module directories, from `dir` down.
--- @param dir string
--- @return string[]
function M.module_dirs(dir, out, seen)
  out, seen = out or {}, seen or {}
  if seen[dir] then return out end
  seen[dir] = true
  out[#out + 1] = dir
  for _, name in ipairs(M.modules(pom_of(dir))) do
    M.module_dirs(vim.fs.normalize(vim.fs.joinpath(dir, name)), out, seen)
  end
  return out
end

--- Whether the module at `root` depends on another module of its reactor,
--- and so cannot be built from its own directory.
--- @param root string
--- @return boolean
function M.needs_siblings(root)
  local top, module = M.reactor(root)
  if not module then return false end
  local siblings = {}
  for _, dir in ipairs(M.module_dirs(top)) do
    local artifact = M.artifact(pom_of(dir))
    if artifact then siblings[artifact] = true end
  end
  return M.depends_on(pom_of(root), siblings)
end

--- Where Maven writes a module's classpath, from the module.
local CLASSPATH = "target/nvim-classpath.txt"

local function quote(text) return vim.fn.shellescape(text) end

--- A program in a module that depends on a sibling: Maven compiles the
--- module and the modules it depends on, from the top, and writes its
--- classpath (the sibling's `target/classes` on it); `java` runs the class
--- on it, from the module. `exec:java` cannot do this: given to the reactor
--- it runs in every module, and given to the module alone it does not find
--- the sibling.
local function run_steps(context, top, module, maven)
  local jvm = require("ported.runner.jvm")
  local class = jvm.main_class(context.path, context.source)
  if not class or not M.needs_siblings(context.root) then return nil end
  local scope = jvm.source_scope(context.path)
  local goal = scope == "test" and "test-compile" or "compile"
  local classes = scope == "test" and "target/test-classes:target/classes" or "target/classes"
  -- In neither source set Maven compiles everything but it, so it is run
  -- as a single source (`%`, the runner's path) on the module's classpath.
  local what = scope and class or "%"
  return {
    prepare = ("cd %s && %s"):format(quote(top), jvm.command(maven,
      ("-pl %s -am -q %s dependency:build-classpath -Dmdep.outputFile=%s"):format(quote(module), goal, CLASSPATH))),
    run = ('cd %s && java -cp "%s:$(cat %s)" %s'):format(quote(context.root), classes, CLASSPATH, what),
  }
end

--- The runner's command for `action` in a module of a Maven reactor, or nil
--- where the catalog's own Maven command, run from the module, is right.
local function command_for(action)
  return function(_, context)
    local jvm = require("ported.runner.jvm")
    if not context.root or jvm.tool(context.markers) ~= "maven" then return nil end
    local top, module = M.reactor(context.root)
    if not module then return nil end
    local maven = jvm.executable("maven", context.root, {
      exists = function(dir, name) return vim.uv.fs_stat(dir .. "/" .. name) ~= nil end,
      exepath = vim.fn.exepath,
    })
    if not maven then return nil end
    if action == "build" then
      return ("cd %s && %s"):format(quote(top), jvm.command(maven, ("-pl %s -am package"):format(quote(module))))
    end
    return run_steps(context, top, module, maven)
  end
end

--- The runner's tasks for a module of a reactor. Above the catalog's Maven
--- (70), which runs in the module's directory; below Spring's (95) and the
--- JVM tests' (96), which already go to the top.
--- @return table[]
function M.tasks()
  return {
    {
      name = "maven-reactor",
      when = { root = "pom.xml" },
      traits = { "project" },
      priority = 80,
      run = command_for("run"),
      build = command_for("build"),
    },
  }
end

function M.setup()
  require("ported.runner").register(M.tasks())
end

return M
