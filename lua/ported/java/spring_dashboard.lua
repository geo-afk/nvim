--- The Spring applications the editor is running, side by side.
---
--- Each application is a job of its own, so two projects' apps, or an app
--- being debugged beside another, run at once. Starting one whose project
--- already has one restarts it. Every line it writes goes through
--- `java.spring_apps`: the port it answers on, when it is up, when it is
--- waiting for a debugger (and the debugger is attached then), and whether it
--- failed — in which case its stack frames go on the quickfix list, read the
--- way the runner reads a run's output.
---
--- Its log is read the way the runner's panel reads one, by the same code:
--- a record's time, level and logger in columns, a stack trace with the
--- library's frames faint and the project's own to follow with <CR>. It was
--- a terminal for a while — a job of its own was needed, and a terminal was
--- the nearest one — and a terminal shows what was written, wrapped where
--- the window ends: a hundred and eighty columns of timestamp, PID and
--- thread name a record, in a third of the screen. So the job is read
--- through a pipe, as the runner reads its own, and drawn.
---
--- `:SpringApps` (`;ja`) is the list: <CR> its log, `o` the browser, `s`
--- stop, `r` restart, `d` restart under the debugger.
local apps = require("ported.java.spring_apps")
local parse = require("ported.runner.parse")
local report = require("ported.runner.report")

local M = {}

--- How much of an application's output is kept: to show, and for the
--- quickfix list.
M.KEEP = 5000

--- How far past `KEEP` the log may grow before the oldest lines are dropped,
--- so that dropping them is one pass now and then and not one per line.
M.SLACK = 500

--- Milliseconds between a line arriving and the log being drawn again: long
--- enough that a start-up's burst of two hundred records is a few paints.
M.REDRAW_INTERVAL = 80

M.FILETYPE = "springlog"

local list = {}
--- root -> { buffer, job, pending, output, parsed, jumps, timer, stopping, after, options }
local jobs = {}
--- Keys other features add to the panel: key -> { description, run(app) }.
local extensions = {}
local log_window = nil
local panel = nil

local L = vim.log.levels
local notify = require("ported.errors").notifier("Spring Boot")

-- ---------------------------------------------------------------------------
-- The list
-- ---------------------------------------------------------------------------

--- The applications, as values.
--- @return spring.App[]
function M.apps()
  return list
end

local retitle

local function redraw()
  retitle()
  if not panel or not vim.api.nvim_win_is_valid(panel.window) then
    panel = nil
    return
  end
  local width = vim.api.nvim_win_get_width(panel.window)
  local built = apps.rows(list, width)
  panel.targets = built.targets
  require("ported.ui.window").update(panel, built.rows)
end

local function update(root, change)
  local app = apps.find(list, root)
  if not app then return end
  list = apps.put(list, change(app))
  redraw()
end

-- ---------------------------------------------------------------------------
-- The log
-- ---------------------------------------------------------------------------

--- The width the log is drawn to: its window's when it is on screen.
local function log_width(state)
  if log_window and vim.api.nvim_win_is_valid(log_window) and vim.api.nvim_win_get_buf(log_window) == state.buffer then
    -- The cells text can be in: a column of numbers or signs beside it is
    -- width the window has and a row does not.
    return vim.api.nvim_win_get_width(log_window) - vim.fn.getwininfo(log_window)[1].textoff
  end
  return nil
end

--- What a log answers to, in the order its window says them.
local KEYS = {
  { "<CR>", "source" },
  { "]e", "problem" },
  { "f", "filter" },
  { "s", "stop" },
  { "r", "restart" },
  { "o", "browser" },
  { "c", "clear" },
  { "q", "close" },
}

--- What `f` goes round: everything, then what went wrong, then only what
--- failed. Each keeps the lines under a record with it (`parse.with_context`).
local FILTERS = {
  { mask = nil },
  { mask = parse.LEVEL.ERROR + parse.LEVEL.WARN, name = "warnings and errors" },
  { mask = parse.LEVEL.ERROR, name = "errors" },
}

--- How many errors a log holds, and how many warnings. A record and the
--- exception it logged are one error, though both lines are red: what is
--- under an error's record is that error.
local function counted(state)
  local errors, warnings, under_error = 0, 0, false
  for _, line in ipairs(state.parsed.lines) do
    if line.log then
      under_error = line.level == parse.LEVEL.ERROR
      if under_error then errors = errors + 1 end
      if line.level == parse.LEVEL.WARN then warnings = warnings + 1 end
    elseif not under_error then
      if line.level == parse.LEVEL.ERROR then errors = errors + 1 end
      if line.level == parse.LEVEL.WARN then warnings = warnings + 1 end
    end
  end
  return errors, warnings
end

--- Say over the log window whose log it holds, and how that app is.
function retitle()
  if not (log_window and vim.api.nvim_win_is_valid(log_window)) then return end
  local shown = vim.api.nvim_win_get_buf(log_window)
  for root, state in pairs(jobs) do
    if state.buffer == shown then
      local errors, warnings = counted(state)
      require("ported.ui.window").options(log_window, {
        winbar = apps.bar(apps.find(list, root), KEYS, vim.api.nvim_win_get_width(log_window),
          { errors = errors, warnings = warnings, showing = FILTERS[state.filter or 1].name }),
      })
      return
    end
  end
end

--- Put an application's log in the log window, and make the window a
--- log's. Every time, not once when the window opens: an option set on a
--- window is kept for the buffer it showed then, so the first log had no line
--- numbers and the next one — a restart is a new buffer — had them back,
--- with the sign column, the whitespace marks under every padded row and a
--- ruler at column eighty.
local function into_log_window(state)
  ---@cast log_window integer
  vim.api.nvim_win_set_buf(log_window, state.buffer)
  require("ported.ui.window").options(log_window, {
    number = false, relativenumber = false, signcolumn = "no", statuscolumn = "", foldcolumn = "0",
    list = false, colorcolumn = "", spell = false,
    -- Drawn to the window's width already; a row is a row.
    wrap = false, cursorline = true, winfixheight = true,
  })
  retitle()
end

--- Draw an application's log, when there is a window to see it in. One that
--- is not on screen is drawn when it is shown: the width is the window's.
local function draw(state)
  if not vim.api.nvim_buf_is_valid(state.buffer) then return end
  local width = log_width(state)
  if not width then return end

  local window = require("ported.ui.window")
  local following = window.at_end(log_window)
  local filter = FILTERS[state.filter or 1]
  local rows, jumps, problems = report.build({ parsed = state.parsed, cwd = state.options.root }, width, {
    bare = true,
    lines = filter.mask and parse.with_context(state.parsed, filter.mask) or nil,
    showing = filter.name,
  })
  state.jumps, state.problems = jumps, problems
  require("ported.ui.ansi").ensure(rows)
  window.paint(state.buffer, require("ported.ui.canvas").render(rows))
  -- The bar counts what the log holds, which has just changed.
  retitle()
  -- Follow the newest line, but only for a reader who was at the end: one
  -- who scrolled up to read a stack trace is not dragged off it.
  if following then window.to_end(log_window) end
end

local function schedule_draw(state)
  if state.timer then return end
  state.timer = vim.defer_fn(function()
    state.timer = nil
    require("ported.core.safe").call("Spring log redraw failed", draw, state)
  end, M.REDRAW_INTERVAL)
end

--- The lines an application just wrote, added to what is drawn.
local function append(state, lines)
  parse.extend(state.parsed, lines)
  local kept = state.parsed.lines
  if #kept > M.KEEP + M.SLACK then
    local latest = {}
    for index = #kept - M.KEEP + 1, #kept do latest[#latest + 1] = kept[index] end
    state.parsed.lines = latest
  end
  schedule_draw(state)
end

--- The window a file opened from the log goes in: one holding a file, the
--- one the cursor came from when that is one. Never the log's own — it is an
--- ordinary window, and "the current window" put the source where the log
--- had been.
local function source_window()
  local function holds_a_file(window)
    return window ~= log_window
      and vim.api.nvim_win_is_valid(window)
      and vim.api.nvim_win_get_config(window).relative == ""
      and not vim.wo[window].winfixbuf
      and vim.bo[vim.api.nvim_win_get_buf(window)].buftype == ""
  end
  local previous = vim.fn.win_getid(vim.fn.winnr("#"))
  if holds_a_file(previous) then return previous end
  for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if holds_a_file(window) then return window end
  end
  -- Nothing but panels on screen: a window of its own, above the log.
  return require("ported.window_manager").open("file", vim.api.nvim_create_buf(true, false), { direction = "up" })
end

--- <CR> in a log: the source the line under the cursor points at, opened
--- in the editor's window with the log left where it is.
local function follow(root)
  local state = jobs[root]
  if not state then return end
  local location = (state.jumps or {})[vim.api.nvim_win_get_cursor(0)[1] - 1]
  if not location then return notify("No file reference on this line", L.INFO) end
  require("ported.runner").open_location(location, { cwd = root, command = state.options.command }, function()
    vim.api.nvim_set_current_win(source_window())
  end)
end

--- A buffer for an application's log.
local function log_buffer(root, name)
  local buffer = vim.api.nvim_create_buf(false, true)
  vim.bo[buffer].buftype = "nofile"
  vim.bo[buffer].swapfile = false
  vim.bo[buffer].undolevels = -1
  vim.bo[buffer].modifiable = false
  vim.bo[buffer].filetype = M.FILETYPE
  pcall(vim.api.nvim_buf_set_name, buffer, name)
  local function key(lhs, action, desc)
    vim.keymap.set("n", lhs, action, { buffer = buffer, nowait = true, silent = true, desc = desc })
  end
  key("<CR>", function() follow(root) end, "Open what this line points at")
  key("q", function() pcall(vim.api.nvim_win_close, 0, false) end, "Close the log")
  key("s", function()
    if not M.stop(root) then notify("It is not running", L.INFO) end
  end, "Stop this application")
  key("r", function()
    -- The workflow's restart, as the list's `r` is: the command is worked
    -- out again, and a debug run is given a port that is free now.
    local app = apps.find(list, root)
    if app then require("ported.java.spring_workflow").restart(root, app.action) end
  end, "Start this application again")
  key("f", function()
    local state = jobs[root]
    if not state then return end
    state.filter = (state.filter or 1) % #FILTERS + 1
    draw(state)
    require("ported.ui.window").to_end(log_window)
  end, "Show everything, then warnings and errors, then errors")
  key("c", function()
    -- What is drawn, not what is kept for the quickfix list: a log cleared
    -- to watch one request still lists the failure that came before it.
    local state = jobs[root]
    if not state then return end
    state.parsed = parse.parse("")
    draw(state)
  end, "Clear the log")
  for lhs, step in pairs({ ["]e"] = 1, ["[e"] = -1 }) do
    key(lhs, function()
      local state = jobs[root]
      local row = state and report.problem_from(state.problems, vim.api.nvim_win_get_cursor(0)[1] - 1, step)
      if not row then return notify("No warnings or errors in this log", L.INFO) end
      pcall(vim.api.nvim_win_set_cursor, 0, { row + 1, 0 })
    end, step > 0 and "The next warning or error" or "The warning or error before")
  end
  key("o", function()
    local app = apps.find(list, root)
    local url = app and apps.url(app)
    if url then vim.ui.open(url) else notify("It has not said which port it answers on yet", L.WARN) end
  end, "Open this application in the browser")
  return buffer
end

--- Show an application's log in the log window: the bottom third, opened
--- once and reused for whichever application is asked for. The cursor stays
--- where it was unless `focus`.
--- @param root string
--- @param focus boolean|nil
function M.show(root, focus)
  local state = jobs[root]
  if not state or not vim.api.nvim_buf_is_valid(state.buffer) then return end
  local from = vim.api.nvim_get_current_win()
  if not (log_window and vim.api.nvim_win_is_valid(log_window)) then
    require("ported.ui.window").focus_editor()
    log_window = require("ported.window_manager").open("log", state.buffer)
  end
  into_log_window(state)
  draw(state)
  require("ported.ui.window").to_end(log_window)
  if focus then
    vim.api.nvim_set_current_win(log_window)
  elseif vim.api.nvim_win_is_valid(from) then
    vim.api.nvim_set_current_win(from)
  end
end

--- A log is drawn to its window's width, so a window that changes width
--- has a log to draw again.
vim.api.nvim_create_autocmd("WinResized", {
  group = vim.api.nvim_create_augroup("SpringLog", { clear = true }),
  desc = "Draw the Spring log to its window's new width",
  callback = function()
    if not (log_window and vim.api.nvim_win_is_valid(log_window)) then return end
    local shown = vim.api.nvim_win_get_buf(log_window)
    for _, state in pairs(jobs) do
      if state.buffer == shown then schedule_draw(state) end
    end
    retitle()
  end,
})

-- ---------------------------------------------------------------------------
-- Starting and stopping
-- ---------------------------------------------------------------------------

--- Tell whoever listens that an application is up, or has gone: the
--- language server's live data (`spring_tools.live`) does, without this
--- module knowing it is there.
local function announce(pattern, app)
  vim.api.nvim_exec_autocmds("User", { pattern = pattern, modeline = false, data = vim.deepcopy(app) })
end

--- Set the language server's connection to an application, for the panel.
--- @param root string
--- @param state "connecting"|"connected"|"disconnected"|nil
function M.set_live(root, state)
  update(root, function(app) return apps.live(app, state) end)
end

--- Add a key to the panel, acting on the application under the cursor.
--- @param key string
--- @param description string
--- @param run fun(app: spring.App)
function M.extend(key, description, run)
  extensions[key] = { description, run }
end

local function on_line(root, state, line)
  state.output[#state.output + 1] = line
  if #state.output > M.KEEP then table.remove(state.output, 1) end

  local facts = apps.facts(line)
  if not facts then return end
  local before = apps.find(list, root)
  update(root, function(app) return apps.apply(app, facts) end)
  local after = apps.find(list, root)
  if not before or not after then return end

  if facts.debug_port and not before.debug_port and state.options.on_listening then
    if state.options.on_listening(facts.debug_port, after) then
      update(root, apps.attached)
    end
  end
  if before.status ~= "running" and after.status == "running" then
    notify(("%s is up%s"):format(after.name, apps.url(after) and (" at " .. apps.url(after)) or ""))
    announce("SpringAppUp", after)
  end
end

local function on_exit(root, state, code)
  state.job = nil
  -- Why, when it says: Spring's own account of a start that failed is worth
  -- more than an exit code, which for a failed start is often zero.
  update(root, function(app) return apps.finish(app, code, state.stopping, parse.failure(state.parsed)) end)
  local app = apps.find(list, root)
  -- The log's last line: a terminal said "[Process exited 1]" and a drawn
  -- log has to say it for itself.
  if app then append(state, { "── " .. apps.describe(app) }) end
  if app then announce("SpringAppDown", app) end
  if app and app.status == "failed" then
    local found = require("ported.runner").quickfix_from(table.concat(state.output, "\n"), root, "spring " .. app.name)
    notify(("%s %s%s"):format(app.name, apps.describe(app),
      found > 0 and (" — " .. found .. " places on the quickfix list") or ""), L.ERROR)
  elseif app then
    notify(("%s %s"):format(app.name, apps.describe(app)))
  end
  local after = state.after
  state.after = nil
  if after then vim.schedule(after) end
end

--- @class spring.StartOptions
--- @field root string
--- @field tool "maven"|"gradle"
--- @field action "run"|"debug"
--- @field profile string|nil
--- @field command string
--- @field jmx_port? integer  where its live data is read
--- @field live_off? string  why its live data is not read, said once a project
--- @field on_listening? fun(port: integer, app: spring.App): boolean|nil  attach; true when it did
--- @field show? boolean  show its log (default true)

--- Projects already told their live data is off.
local told = {}

--- Start a project's application, or restart it when it is running.
--- @param options spring.StartOptions
function M.start(options)
  local root = options.root
  if options.live_off and not told[root] then
    told[root] = true
    notify(options.live_off .. " — add it for live hovers, routes, beans, loggers and memory", L.INFO)
  end
  local existing = jobs[root]
  if existing and existing.job then
    existing.after = function() M.start(options) end
    return M.stop(root)
  end
  local old_buffer = existing and existing.buffer

  local buffer = log_buffer(root, ("spring://%s/%s"):format(apps.new(options).name, options.action))
  local state = {
    buffer = buffer, pending = "", output = {}, parsed = parse.parse(""), jumps = {},
    stopping = false, options = options,
  }
  jobs[root] = state
  list = apps.put(list, apps.new(options))

  --- The whole lines in what just arrived, each told to the app's state and
  --- all of them drawn; a line still being written waits for its end.
  local function reader(_, data)
    if not data then return end
    local lines = {}
    state.pending = state.pending .. (data[1] or "")
    for index = 2, #data do
      lines[#lines + 1] = (state.pending:gsub("\r$", ""))
      state.pending = data[index]
    end
    if #lines == 0 then return end
    append(state, lines)
    for _, line in ipairs(lines) do on_line(root, state, line) end
  end

  -- A pipe and no terminal, as the runner starts a job and for its reasons:
  -- the output is data to be read. So are its additions to the environment
  -- (see `runner.env`) and stderr sent where stdout goes, which keeps a
  -- stack trace between the lines printed round it.
  local environment = require("ported.runner.env").job(vim.fn.environ())
  local ok, job = pcall(vim.fn.jobstart, require("ported.runner.dispatch").merged(options.command, vim.o.shell), {
    cwd = root,
    env = next(environment) and environment or nil,
    pty = false,
    stdin = "null",
    on_stdout = reader,
    on_stderr = reader,
    on_exit = function(_, code)
      vim.schedule(function()
        if state.pending ~= "" then
          local last = state.pending:gsub("\r$", "")
          state.pending = ""
          append(state, { last })
          on_line(root, state, last)
        end
        on_exit(root, state, code)
      end)
    end,
  })
  if not ok or type(job) ~= "number" or job <= 0 then
    list = apps.put(list, apps.finish(apps.new(options), -1, false))
    redraw()
    pcall(vim.api.nvim_buf_delete, buffer, { force = true })
    jobs[root] = existing
    return notify(("Could not start %s: %s"):format(options.command, tostring(job)), L.ERROR)
  end
  state.job = job

  if old_buffer and vim.api.nvim_buf_is_valid(old_buffer) then
    -- Shown in the log window, the new one takes its place first.
    if log_window and vim.api.nvim_win_is_valid(log_window) and vim.api.nvim_win_get_buf(log_window) == old_buffer then
      into_log_window(state)
    end
    pcall(vim.api.nvim_buf_delete, old_buffer, { force = true })
  end
  if options.show ~= false then M.show(root) end
  redraw()
end

--- Show a project's log, or put it away when it is what the log window
--- holds. With no project, or one with no application, the one there is —
--- the latest started — since from a file of no project "the log" can only
--- mean that.
--- @param root string|nil
--- @return boolean  whether there was a log to show or hide
function M.toggle(root)
  if not (root and jobs[root]) then
    root = nil
    for index = #list, 1, -1 do
      if jobs[list[index].root] then root = list[index].root; break end
    end
  end
  local state = root and jobs[root]
  if not (root and state) then return false end
  if log_window and vim.api.nvim_win_is_valid(log_window) and vim.api.nvim_win_get_buf(log_window) == state.buffer then
    pcall(vim.api.nvim_win_close, log_window, false)
    return true
  end
  M.show(root, true)
  return true
end

--- Stop a project's application.
--- @param root string
function M.stop(root)
  local state = jobs[root]
  if not state or not state.job then return false end
  state.stopping = true
  vim.fn.jobstop(state.job)
  return true
end

--- Stop every application (on the way out of the editor).
function M.stop_all()
  for root in pairs(jobs) do M.stop(root) end
end

--- Forget an application that is not running, and its log.
function M.forget(root)
  local state = jobs[root]
  if state and state.job then return false end
  if state and vim.api.nvim_buf_is_valid(state.buffer) then pcall(vim.api.nvim_buf_delete, state.buffer, { force = true }) end
  jobs[root] = nil
  list = apps.remove(list, root)
  redraw()
  return true
end

-- ---------------------------------------------------------------------------
-- The panel
-- ---------------------------------------------------------------------------

local function under_cursor()
  if not panel or not vim.api.nvim_win_is_valid(panel.window) then return nil end
  local line = vim.api.nvim_win_get_cursor(panel.window)[1]
  return panel.targets and panel.targets[line]
end

--- Open the list of applications.
--- @param actions {restart: fun(root: string, action: "run"|"debug")}  how to start a project again, which the workflow knows
function M.open(actions)
  if panel and vim.api.nvim_win_is_valid(panel.window) then
    return require("ported.ui.window").focus(panel.window)
  end
  local window = require("ported.ui.window")
  local width = math.max(56, math.min(96, vim.o.columns - 10))
  local built = apps.rows(list, width)
  local function with_app(callback)
    return function()
      local root = under_cursor()
      if root then callback(root, apps.find(list, root)) end
    end
  end
  local keys = {
    ["<CR>"] = { with_app(function(root)
      if panel then window.close(panel.window) end
      M.show(root, true)
    end), "log" },
    o = { with_app(function(_, app)
      local url = app and apps.url(app)
      if url then vim.ui.open(url) else notify(app.name .. " has not said which port it answers on yet", L.WARN) end
    end), "browser" },
    s = { with_app(function(root) M.stop(root) end), "stop" },
    r = { with_app(function(root, app) actions.restart(root, app.action) end), "restart" },
    d = { with_app(function(root) actions.restart(root, "debug") end), "debug" },
    x = { with_app(function(root)
      if not M.forget(root) then notify("Stop it first (s)", L.WARN) end
    end), "forget" },
  }
  for key, extension in pairs(extensions) do
    keys[key] = { with_app(function(_, app) extension[2](app) end), extension[1] }
  end
  panel = window.panel(built.rows, {
    name = "SpringApps",
    title = require("ported.ui.title")("spring apps", #list > 0 and (#list .. (#list == 1 and " app" or " apps")) or nil),
    filetype = "springapps",
    cursorline = true,
    min_width = width,
    keys = keys,
    on_close = function() panel = nil end,
  })
  panel.targets = built.targets
end

return M
