--- The build behind a Spring CodeLens.
---
--- "Show AOT-generated Implementation, Query, etc..." and "Refresh AOT
--- Metadata" ask the editor to run a Maven goal or a Gradle task: `process-aot`,
--- which has Spring write the code of the repositories. In VS Code the command
--- is another extension's (Maven for Java's `maven.goal.custom`, Gradle for
--- Java's `gradle.runBuild`, or since 2026 Spring's own names for them), so
--- here it was answered "may require a client extension".
---
--- The build runs in the background with the project's wrapper and the
--- project's JDK, and says in a line how it went. :SpringBuildLog has the rest.
local M = {}

local L = vim.log.levels
local TITLE = { title = "Spring Boot" }

M.last = nil ---@type { command: string, output: string, code: integer }|nil
local running = {} ---@type table<string, boolean> by build file

local TOOLS = {
  maven = { name = "Maven", args = function(file, goals) return vim.list_extend({ "-B", "-f", file }, goals) end },
  gradle = { name = "Gradle", args = function(file, goals) return vim.list_extend({ "--console=plain", "-p", vim.fs.dirname(file) }, goals) end },
}

--- Why a build failed, in a line: the innermost cause of a Java stack trace,
--- a compiler's first complaint, or the tool's own first error.
--- @param output string
--- @return string
function M.reason(output)
  local cause, compile, first
  for line in output:gmatch("[^\r\n]+") do
    cause = line:match("^%s*Caused by: (.+)$") or cause
    compile = compile or line:match("^%[ERROR%] (.-%.java:%[%d+,%d+%] .+)$") or line:match("^(.-%.java:%d+: error: .+)$")
    first = first or line:match("^%[ERROR%] (.+)$") or line:match("^%* What went wrong:") and "" or first
    if first == "" and not line:match("^%*") then first = line end
  end
  local reason = cause and cause:gsub("^[%w%.$]+%.([%w$]+): ", "%1: ") or compile or first or "no reason given"
  return (vim.trim(reason))
end

--- What to do about it, where that is known and not said by the build.
--- @param output string
--- @return string|nil
function M.hint(output)
  if output:find("'jdbcDialect'", 1, true) and output:find("suitable driver class", 1, true) then
    return "Spring Data JDBC asks the database for its SQL dialect, and there is none during this step. "
      .. "Name it in a bean, for PostgreSQL: @Bean JdbcDialect jdbcDialect() { return JdbcPostgresDialect.INSTANCE; }"
  end
  if output:find("invalid target release", 1, true) or output:find("release version %d+ not supported") then
    return "The JDK that ran the build is older than the project asks for: see :JavaToolchain"
  end
  return nil
end

--- The command line, and the directory to run it in.
---
--- On Windows the wrapper is a batch file, which cmd.exe runs, and cmd.exe
--- takes a quoted path with a space in it for two words. So it is started
--- from its own directory, by name, and the build file given from there.
local function command_line(executable, tool, file, goals)
  local args = vim.split(vim.trim(goals), "%s+")
  if vim.fn.has("win32") == 0 then
    return vim.list_extend({ executable }, TOOLS[tool].args(file, args)), vim.fs.dirname(file)
  end
  executable = vim.fs.normalize(executable)
  local dir, name = vim.fs.dirname(executable), vim.fs.basename(executable)
  local wrapped = name:match("^mvnw") or name:match("^gradlew")
  if not wrapped then dir, name = vim.fs.dirname(file), name:gsub("%.%w+$", "") end
  local relative = vim.fs.relpath(dir, file) or file
  return vim.list_extend({ "cmd.exe", "/d", "/c", wrapped and ".\\" .. name or name }, TOOLS[tool].args(relative, args)), dir
end

--- @param tool "maven"|"gradle"
--- @param file string  the build file
--- @param goals string  as on a command line
--- @param extra table<string, string>|nil  environment the server asks for
--- @param done fun(ok: boolean)|nil
function M.run(tool, file, goals, extra, done)
  file = vim.fs.normalize(file)
  if goals:find("[&|<>^%%\"'`;$]") then
    return vim.notify("Not run, more than goals: " .. goals, L.ERROR, TITLE)
  end
  if running[file] then
    return vim.notify("This build is still running", L.INFO, TITLE)
  end
  local root = vim.fs.dirname(file)
  local executable, why = require("ported.runner.jvm").executable(tool, root, {
    exists = function(dir, name) return vim.uv.fs_stat(dir .. "/" .. name) ~= nil end,
    exepath = vim.fn.exepath,
  })
  if not executable then return vim.notify(why, L.ERROR, TITLE) end

  local ok, env = pcall(function() return require("ported.java.toolchain").env(root) end)
  env = vim.tbl_extend("force", ok and env or {}, type(extra) == "table" and extra or {})
  local cmd, cwd = command_line(executable, tool, file, goals)
  running[file] = true
  vim.notify(("%s: %s…"):format(TOOLS[tool].name, goals:match("[^:%s]+$") or goals), L.INFO, TITLE)
  local started, failed = pcall(vim.system, cmd, { cwd = cwd, env = env, text = true }, vim.schedule_wrap(function(result)
    running[file] = nil
    local output = (result.stdout or "") .. (result.stderr or "")
    M.last = { command = table.concat(cmd, " "), output = output, code = result.code }
    if result.code == 0 then
      vim.notify(TOOLS[tool].name .. ": done", L.INFO, TITLE)
    else
      local lines = { ("%s failed: %s"):format(TOOLS[tool].name, M.reason(output)) }
      lines[#lines + 1] = M.hint(output)
      lines[#lines + 1] = ":SpringBuildLog shows all of it"
      vim.notify(table.concat(lines, "\n"), L.ERROR, TITLE)
    end
    if done then done(result.code == 0) end
  end))
  if not started then
    running[file] = nil
    vim.notify(tostring(failed), L.ERROR, TITLE)
  end
end

--- Where the generated descriptions of repositories are, below a build file.
local GENERATED = { maven = "target/spring-aot/main/resources", gradle = "build/generated/aotResources" }

--- Tell the server of the files a build wrote. It remembers that there were
--- none until told otherwise, and a file watcher may be late or not there.
--- @param client vim.lsp.Client|nil
--- @param tool "maven"|"gradle"
--- @param root string
--- @return integer  how many
function M.announce(client, tool, root)
  local dir = vim.fs.joinpath(root, GENERATED[tool])
  local changes = {}
  for name, kind in vim.fs.dir(dir, { depth = 30 }) do
    if kind == "file" and vim.endswith(name, ".json") then
      changes[#changes + 1] = { uri = vim.uri_from_fname(vim.fs.joinpath(dir, name)), type = vim.lsp.protocol.FileChangeType.Created }
    end
  end
  if client and #changes > 0 then client:notify("workspace/didChangeWatchedFiles", { changes = changes }) end
  return #changes
end

--- Look at the lenses again: the server takes a moment to read what was built.
local function refresh(buffer)
  for _, wait in ipairs({ 500, 2500, 6000 }) do
    vim.defer_fn(function()
      if vim.api.nvim_buf_is_valid(buffer) then require("custom.codelens").refresh(buffer) end
    end, wait)
  end
end

--- @param tool "maven"|"gradle"
local function command(tool)
  return function(cmd, ctx)
    local file, goals, env = unpack(cmd.arguments or {})
    if type(file) ~= "string" or type(goals) ~= "string" then
      return vim.notify(("%s: not a build this editor can run"):format(cmd.title or cmd.command), L.WARN, TITLE)
    end
    if vim.startswith(file, "file:") then file = vim.uri_to_fname(file) end
    local buffer = ctx and ctx.bufnr or vim.api.nvim_get_current_buf()
    M.run(tool, file, goals, env, function(ok)
      if not ok then return end
      M.announce(ctx and ctx.client_id and vim.lsp.get_client_by_id(ctx.client_id), tool, vim.fs.dirname(vim.fs.normalize(file)))
      refresh(buffer)
    end)
  end
end

--- For the Spring client's `commands`.
--- @return table<string, function>
function M.commands()
  return {
    ["maven.goal.custom"] = command("maven"),
    ["gradle.runBuild"] = command("gradle"),
    ["vscode-spring-boot.maven.goal"] = command("maven"),
    ["vscode-spring-boot.gradle.build"] = command("gradle"),
  }
end

--- The last build's output, in a buffer.
function M.log()
  if not M.last then return vim.notify("No build has been run from a CodeLens yet", L.INFO, TITLE) end
  vim.cmd("botright new")
  local buffer = vim.api.nvim_get_current_buf()
  vim.bo[buffer].buftype, vim.bo[buffer].bufhidden, vim.bo[buffer].swapfile = "nofile", "wipe", false
  local lines = { "$ " .. M.last.command, "exit " .. M.last.code, "" }
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.list_extend(lines, vim.split(M.last.output, "\r?\n")))
  vim.bo[buffer].modifiable = false
  vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = buffer, nowait = true, desc = "Close" })
end

return M
