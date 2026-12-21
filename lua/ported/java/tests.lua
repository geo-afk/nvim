--- JVM tests run by the project's build, with their results in the code.
---
--- Replaces neotest-java, which runs JUnit itself with a launcher it has to
--- download first (on this machine it never had, and `;rt` in a test file
--- said "No tests found"), and which runs outside the build — where a Spring
--- test's context, resources and profiles come from. Here Maven's Surefire or
--- Gradle's `test` task runs them, in the runner's panel, and when it is done
--- the JUnit reports it wrote are read (`java.junit_report`):
---
---   * each test method gets a mark beside it — passed, failed, skipped;
---   * a failure is a diagnostic where it failed, with the assertion's
---     message, and its place goes on the quickfix list;
---   * the counts are said.
---
--- `;Tr` the test under the cursor — in a `@Nested` class, that class's —
--- `;Tt` this file's, `;TT` all of them, `;Tl` the last run again, `;Td` the
--- test under the cursor with the debugger attached, `;To` what it said: its
--- trace and what it printed. Neotest's keys, in Java, Kotlin and Groovy
--- buffers of a Maven or Gradle project. `;rt` is this file's tests in a test
--- file and all of them elsewhere.
---
--- Maven's results are read from Surefire's XML. Gradle's XML names a test
--- as it is displayed, which does not say which method ran, so Gradle is
--- given a listener that writes down what the build itself knows
--- (`test_target.gradle_listener`).
local file = require("ported.utils.file")
local buffers = require("ported.utils.buffers")
local junit = require("ported.java.junit_report")
local jvm = require("ported.runner.jvm")
local maven = require("ported.java.maven")
local target = require("ported.java.test_target")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("java_tests")

local BUILD_FILES = { "pom.xml", "build.gradle", "build.gradle.kts" }
local FILETYPES = { java = true, kotlin = true, groovy = true }

local L = vim.log.levels
local notify = require("ported.errors").notifier("Tests")

--- Where Gradle's listener scripts and their results are kept;
--- `stdpath("cache")/java-tests` unless set.
M.CACHE = nil

--- The last run, for `;Tl`.
local last = nil

--- The module a file is in: { root, tool }, or nil outside a build.
function M.module(path)
  local root = path and path ~= "" and vim.fs.root(path, BUILD_FILES) or nil
  if not root then return nil end
  return { root = root, tool = vim.uv.fs_stat(vim.fs.joinpath(root, "pom.xml")) and "maven" or "gradle" }
end

--- The top of the Maven reactor a module is built in, and the module's path
--- from it (`java.maven`).
M.reactor = maven.reactor

--- The test file a class's results belong to, within a module: in
--- `src/test`, else in whichever source set has it (`src/integrationTest`).
local function file_of(root, class)
  local relative = class:gsub("%$.*$", ""):gsub("%.", "/")
  for _, set in ipairs({ "test", "*" }) do
    for _, language in ipairs({ { "java", "java" }, { "kotlin", "kt" }, { "groovy", "groovy" }, { "java", "kt" } }) do
      local pattern = vim.fs.joinpath(root, "src", set, language[1], relative .. "." .. language[2])
      local path = set == "test" and (vim.uv.fs_stat(pattern) and pattern) or vim.fn.glob(pattern, false, true)[1]
      if path then return vim.uv.fs_realpath(path) or path end
    end
  end
  return nil
end


--- A class without its package: `GreeterTests$WhenShouting`.
local function binary(class)
  return class:match("([^.]+)$") or class
end

--- Every test's last result, by file, class and method: a run of one test
--- updates that test and leaves the others' last results where they were,
--- and a nested class's `greets` is not its outer class's.
--- path -> "Class$Nested#method" -> { class, method, status, message, at, runs, trace, output, display }
local known = {}

--- The line a result is shown on: its method's, or its class's when the
--- class itself failed (a `@BeforeAll`) or the method is not in the file.
local function line_for(outline, result)
  return target.line_of(outline, result.method, result.class) or target.class_line(outline, result.class)
end

local function lines_of(path)
  return buffers.lines(path) or {}
end

--- Draw a file's known results: a mark beside each test method, and a
--- diagnostic where each failure failed.
local function draw(path)
  local buffer = buffers.loaded(path)
  if not buffer then return end
  local sign = require("ported.utils.test_results").sign
  local outline = target.outline(vim.api.nvim_buf_get_lines(buffer, 0, -1, false))
  vim.api.nvim_buf_clear_namespace(buffer, M.NAMESPACE, 0, -1)
  local diagnostics = {}
  for _, result in pairs(known[path] or {}) do
    local line = line_for(outline, result)
    if line then
      pcall(vim.api.nvim_buf_set_extmark, buffer, M.NAMESPACE, line - 1, 0, sign(result.status))
    end
    if result.status == "failed" then
      local message = result.message or "failed"
      diagnostics[#diagnostics + 1] = {
        lnum = (result.at or line or 1) - 1, col = 0, severity = vim.diagnostic.severity.ERROR, source = "junit",
        message = result.runs > 1 and ("%s (in one of %d runs)"):format(message, result.runs) or message,
      }
    end
  end
  vim.diagnostic.set(M.NAMESPACE, buffer, diagnostics)
end

--- Put a run's results in the code: marks, diagnostics, quickfix, counts.
--- @param results table[]  as `junit_report.parse` gives them; `dir` is the module each ran in, `root` when it has none
--- @param root string
--- @param seconds number
function M.show(results, root, seconds)
  local quickfix, touched = {}, {}
  local by_dir = {}
  for _, result in ipairs(results) do
    local dir = result.dir or root
    by_dir[dir] = by_dir[dir] or {}
    table.insert(by_dir[dir], result)
  end
  for dir, ran in pairs(by_dir) do
    for class, methods in pairs(junit.by_method(ran)) do
      local path = file_of(dir, class)
      if path then
        known[path] = known[path] or {}
        touched[path] = true
        local outline = target.outline(lines_of(path))
        -- A class that failed as a whole (a `@BeforeAll`) has run again:
        -- what was said of the class itself is this run's to say again.
        for key, entry in pairs(known[path]) do
          if entry.class == binary(class) and not target.line_of(outline, entry.method, entry.class) then
            known[path][key] = nil
          end
        end
        for method, result in pairs(methods) do
          local _, at = junit.location(result.result)
          local entry = {
            class = binary(class), method = method, status = result.status, message = result.message, at = at,
            runs = result.runs, trace = result.trace, output = result.result.output, display = result.result.display,
          }
          known[path][entry.class .. "#" .. method] = entry
          if result.status == "failed" then
            quickfix[#quickfix + 1] = {
              filename = path,
              lnum = at or line_for(outline, entry) or 1,
              text = ("%s: %s"):format(method ~= "" and method or entry.class, result.message or "failed"),
              type = "E",
            }
          end
        end
      end
    end
  end
  for path in pairs(touched) do draw(path) end
  table.sort(quickfix, function(a, b)
    if a.filename ~= b.filename then return a.filename < b.filename end
    return a.lnum < b.lnum
  end)
  -- In the runner's own list, which the build's run has just filled with
  -- its output's reading: these say the same failures better.
  if #quickfix > 0 then require("ported.runner").set_quickfix(quickfix, "tests") end

  local counts = junit.counts(results)
  notify(junit.summary(counts, seconds) .. (#quickfix > 0 and " — the failures are on the quickfix list" or ""),
    counts.failed > 0 and L.ERROR or L.INFO)
end

--- The XML reports a run wrote in a module: those changed since it started.
local function fresh_reports(dir, tool, since)
  local results = {}
  for _, path in ipairs(vim.fn.glob(vim.fs.joinpath(dir, target.reports(tool), "TEST-*.xml"), false, true)) do
    local stat = vim.uv.fs_stat(path)
    if stat and stat.mtime.sec >= since then
      for _, result in ipairs(junit.parse(file.read(path))) do
        result.dir = dir
        results[#results + 1] = result
      end
    end
  end
  return results
end

--- What a run found. Maven's is in Surefire's reports, in every module of
--- the reactor it ran in. Gradle's is what its listener wrote, and its XML
--- only where that wrote nothing.
local function results_of(run, since)
  if run.tool == "gradle" then
    local results = junit.parse_lines(file.read(run.results))
    if #results > 0 then return results end
    return fresh_reports(run.root, run.tool, since)
  end
  local results = {}
  for _, dir in ipairs(maven.module_dirs(run.cwd)) do vim.list_extend(results, fresh_reports(dir, run.tool, since)) end
  return results
end

--- The command for a run. Gradle's names the init script holding its
--- listener, which `M.run` writes before it starts.
local function command_for(run, debug_port)
  return jvm.command(run.executable, target.command(run.tool, run, {
    module = run.module,
    debug_port = run.tool == "maven" and debug_port or nil,
    init_script = run.tool == "gradle" and (debug_port and run.debug_script or run.script) or nil,
  }))
end

--- The run a cursor asks for: `{ root, cwd, tool, class, method, command }`.
--- A Maven module of a reactor is run from the reactor's top (`cwd`,
--- `module`); Gradle's listener and its results are files in the cache, one
--- pair to a project, so the script is the same from run to run and Gradle's
--- configuration cache keeps.
--- @param path string
--- @param scope "nearest"|"file"|"all"
--- @param lines string[]
--- @param cursor integer
--- @return table|nil run
--- @return string|nil why not
function M.plan(path, scope, lines, cursor)
  local module = M.module(path)
  if not module then return nil, "Not in a Maven or Gradle project" end
  local run = { root = module.root, cwd = module.root, tool = module.tool }
  if scope ~= "all" then
    if not target.is_test(path) then return nil, vim.fs.basename(path) .. " is not a test file; ;TT runs them all" end
    run.class = target.class(path, lines)
    if scope == "nearest" then
      local at = target.at(lines, cursor)
      run.method = at.method
      if at.class then
        local package = target.package(lines)
        run.class = package and (package .. "." .. at.class) or at.class
        -- A class nested in the file's, with the cursor in none of its tests.
        run.nested = not at.method and at.class:find("$", 1, true) and at.class:match("([^$]+)$") or nil
      end
    end
  end
  local executable, why = jvm.executable(module.tool, module.root, {
    exists = function(dir, name) return vim.uv.fs_stat(dir .. "/" .. name) ~= nil end,
    exepath = vim.fn.exepath,
  })
  if not executable then return nil, why end
  run.executable = executable
  if module.tool == "maven" then
    run.cwd, run.module = M.reactor(module.root)
  else
    local name = vim.fs.joinpath(M.CACHE or vim.fs.joinpath(vim.fn.stdpath("cache"), "java-tests"),
      vim.fn.sha256(module.root):sub(1, 16))
    run.script, run.debug_script, run.results = name .. ".gradle", name .. "-debug.gradle", name .. ".jsonl"
  end
  run.command = command_for(run)
  return run
end

local function strip(line)
  return (line:gsub("\27%[[%d;]*m", ""))
end

--- Run tests: the one under the cursor, this file's, all, or the last again.
--- `opts.debug` makes the test JVM wait for a debugger on a free port and
--- attaches one when it says it is listening.
--- @param scope "nearest"|"file"|"all"|"last"
--- @param opts {debug: boolean|nil}|nil
function M.run(scope, opts)
  opts = opts or {}
  local run, why
  if scope == "last" then
    run = last
    if not run then return notify("No tests have been run yet", L.WARN) end
  else
    local path = vim.api.nvim_buf_get_name(0)
    run, why = M.plan(path, scope --[[@as "nearest"|"file"|"all"]], vim.api.nvim_buf_get_lines(0, 0, -1, false),
      vim.api.nvim_win_get_cursor(0)[1])
    if not run then return notify(why, L.WARN) end
    if scope == "nearest" and not run.method then
      notify(("The cursor is in no test; running %s"):format(run.nested and (run.nested .. "'s") or "the file's"), L.INFO)
    end
  end
  last = run
  vim.cmd("silent! wall")

  local origin = vim.api.nvim_get_current_buf()
  local debug_port
  if opts.debug then
    debug_port = require("ported.java.spring_workflow").free_port()
    if not debug_port then return notify("No free port for the debugger", L.ERROR) end
  end
  if run.tool == "gradle" then
    vim.fn.mkdir(vim.fs.dirname(run.script), "p")
    local script = debug_port and run.debug_script or run.script
    local text = target.gradle_listener(run.results, { debug_port = debug_port })
    -- Written only when it differs: an init script that changed is a
    -- configuration cache that no longer applies.
    if file.read(script) ~= text and vim.fn.writefile(vim.split(text, "\n"), script, "b") ~= 0 then
      return notify("Could not write " .. script, L.ERROR)
    end
    vim.fn.delete(run.results)
  end

  local since = os.time() - 1
  local started = vim.uv.hrtime()
  local attached = false
  require("ported.runner").run(command_for(run, debug_port), {
    cwd = run.cwd,
    -- Under the debugger the cursor stays in the code: that is the window
    -- the debugger shows where it stopped in.
    focus = not debug_port,
    on_line = debug_port and function(line)
      if attached or require("ported.java.spring_project").listening(strip(line)) ~= debug_port then return end
      attached = true
      require("ported.java.spring_workflow").attach(debug_port, origin, run.root, "The tests")
    end or nil,
    -- Again means from the top: the init script checked, the old results
    -- deleted and a new port asked for, not this command line a second time.
    replay = function() M.run("last", opts) end,
    on_exit = function(_, status)
      local results = results_of(run, since)
      if #results == 0 then
        -- Stopped before it wrote any: that is what stopping it was for.
        if status == "stopped" then return end
        return notify("No test reports were written — see the run's output for why", L.WARN)
      end
      M.show(results, run.root, (vim.uv.hrtime() - started) / 1e9)
    end,
  })
end

--- What the test under the cursor said when it last ran: how it did, its
--- trace, and what it printed.
--- @return string[]|nil lines
--- @return string|nil why not
function M.said(path, lines, cursor)
  local at = target.at(lines, cursor)
  if not at.method then return nil, "The cursor is in no test" end
  local result = (known[path] or {})[at.class .. "#" .. at.method]
  if not result then return nil, at.method .. " has not been run" end
  -- What it is displayed as, where that is not its name: a `@DisplayName`,
  -- or which of a parameterised test's runs failed.
  local display = result.display
  if display and (display:sub(1, #at.method) == at.method and result.runs == 1) then display = nil end
  local out = { ("%s %s%s%s"):format(at.method, result.status,
    result.runs > 1 and (" in one of %d runs"):format(result.runs) or "",
    display and result.status ~= "passed" and (": " .. display) or (display and result.runs == 1 and (" (%s)"):format(display) or "")) }
  local parts = {}
  parts[#parts + 1] = result.trace or result.message
  parts[#parts + 1] = result.output
  for _, part in ipairs(parts) do
    out[#out + 1] = ""
    local text = part:gsub("%s+$", ""):gsub("\t", "    ")
    vim.list_extend(out, vim.split(text, "\n"))
  end
  return out
end

--- `;Tp`: choose one of this file's tests, go to it, and run it by the build.
---
--- The one thing LazyVim's jdtls test keys did (`;tT`, `jdtls.dap.pick_test`)
--- that the `;T` keys did not; those keys took `;tt` from the handover note in every
--- Java file, and are off (`lua/plugins/java.lua`).
function M.pick()
  local outline = target.outline(vim.api.nvim_buf_get_lines(0, 0, -1, false))
  local found = vim.tbl_filter(function(method) return method.test end, outline.methods)
  if #found == 0 then return notify("No tests in this file", L.WARN) end
  local top = outline.classes[1] and outline.classes[1].binary
  local window = vim.api.nvim_get_current_win()
  vim.ui.select(found, {
    prompt = "Run a test",
    -- A nested class's test says whose it is: two classes may each have one
    -- of the name.
    format_item = function(method)
      return method.class ~= top and (method.class:match("[^$]+$") .. "." .. method.name) or method.name
    end,
  }, function(method)
    if not method or not vim.api.nvim_win_is_valid(window) then return end
    vim.api.nvim_set_current_win(window)
    vim.api.nvim_win_set_cursor(window, { method.line, 0 })
    M.run("nearest")
  end)
end

--- `;To`: show it, in a window `q` or a move away closes.
--- @return integer|nil buffer  the float's; nothing when there is nothing to show
--- @return integer|nil window
function M.output()
  local path = vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0)) or vim.api.nvim_buf_get_name(0)
  local lines, why = M.said(path, vim.api.nvim_buf_get_lines(0, 0, -1, false), vim.api.nvim_win_get_cursor(0)[1])
  if not lines then
    notify(why, L.WARN)
    return nil
  end
  local size = require("ported.ui.hover").size(vim.o.columns, vim.o.lines)
  return vim.lsp.util.open_floating_preview(lines, "", vim.tbl_extend("force", size, { focus_id = "java_tests_output" }))
end

--- The runner's task: `;rt` is this file's tests in a test file and all of
--- them elsewhere, in a Java, Kotlin or Groovy file of a Maven or Gradle
--- project. Above Spring's (95), whose `test` is the whole suite.
function M.tasks()
  return {
    {
      name = "junit",
      when = { filetype = { "java", "kotlin", "groovy" }, root = BUILD_FILES },
      priority = 96,
      test = function(path)
        local scope = target.is_test(path) and "file" or "all"
        local buffer = buffers.loaded(path)
        local lines = buffer and vim.api.nvim_buf_get_lines(buffer, 0, -1, false) or {}
        local run = M.plan(path, scope, lines, 1)
        if not run then return nil end
        return {
          editor = function() M.run(scope) end,
          label = run.command,
        }
      end,
    },
  }
end

local function bind(buffer)
  if not FILETYPES[vim.bo[buffer].filetype] or not M.module(vim.api.nvim_buf_get_name(buffer)) then return end
  -- A test file opened after its tests ran shows how they did.
  local path = vim.uv.fs_realpath(vim.api.nvim_buf_get_name(buffer))
  if path and known[path] then draw(path) end
  local function map(lhs, scope, desc)
    vim.keymap.set("n", lhs, function() M.run(scope) end, { buffer = buffer, desc = desc })
  end
  map("<leader>Tr", "nearest", "Run the test under the cursor (build)")
  map("<leader>Tt", "file", "Run this file's tests (build)")
  map("<leader>TT", "all", "Run all the tests (build)")
  map("<leader>Tl", "last", "Run the last tests again (build)")
  vim.keymap.set("n", "<leader>Td", function() M.run("nearest", { debug = true }) end,
    { buffer = buffer, desc = "Debug the test under the cursor (build)" })
  vim.keymap.set("n", "<leader>To", M.output, { buffer = buffer, desc = "What the test under the cursor said" })
  vim.keymap.set("n", "<leader>Tp", M.pick, { buffer = buffer, desc = "Choose a test in this file and run it (build)" })
end

function M.setup()
  require("ported.runner").register(M.tasks())
  vim.api.nvim_create_autocmd("FileType", {
    group = vim.api.nvim_create_augroup("java_tests", { clear = true }),
    pattern = { "java", "kotlin", "groovy" },
    callback = function(args) bind(args.buf) end,
    desc = "Run JVM tests through the build",
  })
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buffer) then bind(buffer) end
  end
  -- `:CodeTest {nearest|file|all|last|output…}` reaches these (code_runner.test_scope_route).
end

return M
