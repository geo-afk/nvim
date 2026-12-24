-- tests/spring_build_spec.lua
-- The builds Spring's CodeLenses ask for, and what jdtls is told as it starts.

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local windows = vim.fn.has("win32") == 1
local build = require("ported.spring_tools.build")

-- ── Why it failed ───────────────────────────────────────────────────────────
eq(build.reason(table.concat({
  "Exception in thread main org.x.AotProcessingException: Error executing",
  "\tat a.B.c(B.java:1)",
  "Caused by: org.x.UnsatisfiedDependencyException: Error creating bean",
  "Caused by: org.springframework.boot.Outer$DataSourceBeanCreationException: Failed to determine a suitable driver class",
  "[ERROR] Failed to execute goal",
}, "\n")), "Outer$DataSourceBeanCreationException: Failed to determine a suitable driver class", "the innermost cause")
eq(build.reason("[ERROR] COMPILATION ERROR : \n[ERROR] /p/A.java:[13,9] cannot find symbol\n[ERROR] Failed"), "/p/A.java:[13,9] cannot find symbol", "the compiler's first complaint")
eq(build.reason("[ERROR] No plugin found for prefix 'x'\n[ERROR] more"), "No plugin found for prefix 'x'", "Maven's own first error")
eq(build.reason("\n* What went wrong:\nTask 'aotClasses' not found\n\n* Try:"), "Task 'aotClasses' not found", "and Gradle's")
assert(build.hint("bean with name 'jdbcDialect' … Failed to determine a suitable driver class"):find("JdbcPostgresDialect", 1, true), "what to do about a missing dialect")
eq(build.hint("something else"), nil, "and nothing where it is not known")

-- ── Running one ─────────────────────────────────────────────────────────────
local root = vim.fn.tempname():gsub("\\", "/") .. "/my project"
vim.fn.mkdir(root .. "/target/spring-aot/main/resources/a/b", "p")
vim.fn.writefile({ "<project/>" }, root .. "/pom.xml")
vim.fn.writefile({ "{}" }, root .. "/target/spring-aot/main/resources/a/b/Repo.json")
local wrapper = root .. (windows and "/mvnw.cmd" or "/mvnw")
local function wrapper_answers(code)
  vim.fn.writefile(windows and { "@echo off", "echo args %*", "echo env %FROM_SERVER%", "echo [ERROR] it broke", "exit /b " .. code }
    or { "#!/bin/sh", 'echo "args $*"', 'echo "env $FROM_SERVER"', 'echo "[ERROR] it broke"', "exit " .. code }, wrapper)
  if not windows then vim.uv.fs_chmod(wrapper, tonumber("755", 8)) end
end

local said = {}
vim.notify = function(message, level) said[#said + 1] = { message, level } end
local sent, refreshed = {}, 0
vim.lsp.get_client_by_id = function()
  return { notify = function(_, method, params) sent[#sent + 1] = { method, params } end }
end
package.loaded["custom.codelens"] = { refresh = function() refreshed = refreshed + 1 end }

local commands = build.commands()
for _, name in ipairs({ "maven.goal.custom", "gradle.runBuild", "vscode-spring-boot.maven.goal", "vscode-spring-boot.gradle.build" }) do
  eq(type(commands[name]), "function", name .. " is answered")
end

wrapper_answers(0)
local pom = root .. "/pom.xml"
commands["maven.goal.custom"]({ command = "maven.goal.custom", arguments = { windows and pom:gsub("/", "\\") or pom, "compile org.x:plugin:process-aot", { FROM_SERVER = "yes" } } },
  { bufnr = 0, client_id = 1 })
commands["maven.goal.custom"]({ command = "maven.goal.custom", arguments = { pom, "x" } }, { bufnr = 0, client_id = 1 })
eq(said[2][1], "This build is still running", "one at a time")
assert(vim.wait(10000, function() return build.last ~= nil end, 20), "it runs")
local output = build.last.output
assert(output:find("compile", 1, true) and output:find("org.x:plugin:process-aot", 1, true) and output:find("pom.xml", 1, true), "with the goals and the build file: " .. output)
assert(output:find("env yes", 1, true), "and the environment asked for: " .. output)
eq(said[3][1], "Maven: done", "it says so")
eq({ sent[1][1], #sent[1][2].changes, vim.fs.basename(sent[1][2].changes[1].uri) }, { "workspace/didChangeWatchedFiles", 1, "Repo.json" }, "and tells the server what was written")
vim.wait(1500, function() return refreshed > 0 end)
assert(refreshed > 0, "so that the lens can change")

said = {}
commands["maven.goal.custom"]({ command = "maven.goal.custom", arguments = { pom, "x & calc" } }, { bufnr = 0, client_id = 1 })
assert(said[1][1]:find("Not run", 1, true), "only goals are run")

wrapper_answers(1)
build.last, said = nil, {}
commands["maven.goal.custom"]({ command = "maven.goal.custom", arguments = { pom, "process-aot" } }, { bufnr = 0, client_id = 1 })
vim.wait(10000, function() return build.last ~= nil end, 20)
assert(said[2][1]:find("Maven failed: it broke", 1, true) and said[2][2] == vim.log.levels.ERROR, "a failure gives its reason: " .. vim.inspect(said))
eq(#sent, 1, "and announces nothing")
vim.fn.delete(vim.fs.dirname(root), "rf")

-- ── What jdtls knows when it imports ────────────────────────────────────────
do
  local java = require("utils.java")
  local dir = vim.fn.tempname():gsub("\\", "/")
  vim.fn.mkdir(dir .. "/config", "p")
  java.get_jdtls_paths = function() return { launcher_jar = dir .. "/launcher.jar", config_dir = dir .. "/config", bundles = {} } end
  java.find_root = function() return dir end
  java.workspace_dir = function() return dir .. "/workspace" end
  java.select_jdtls_java = function() return "java" end
  local config = assert(require("config.lsp.servers.jdtls").build_config({ bufnr = 0, jdtls = {} }))
  local first = config.init_options.settings
  eq(first and first.java and first.java.maven, { downloadSources = true },
    "the import is told to fetch the libraries' sources, where their documentation is")
  vim.fn.delete(dir, "rf")
end

print("spring_build_spec: ok")
