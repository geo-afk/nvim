--- Spring applications the editor keeps running: what a log line says about
--- one, how its state follows from that, and how the dashboard draws them.
---
--- An application is a server: it runs until it is stopped, and two projects'
--- applications run side by side. The runner keeps one run at a time, which
--- is right for a build or a test and wrong for these, so each application is
--- a job of its own (`java.spring_dashboard`), and this is its state.
---
--- Pure: lines in, values out. An app is a value; every change returns a new
--- one.
local canvas = require("ported.ui.canvas")
local glyphs = require("ported.ui.glyphs")
local text = require("ported.ui.text")

local M = {}

-- ---------------------------------------------------------------------------
-- What a line says
-- ---------------------------------------------------------------------------

--- What one line of an application's output says, or nil when it says
--- nothing this cares about: { http_port, scheme, started, debug_port, failed }.
--- @param line string
--- @return table|nil
function M.facts(line)
  if type(line) ~= "string" then return nil end
  line = text.strip_ansi(line)
  local found = {}

  -- "Tomcat started on port 8181 (http)", Boot 2's "port(s): 8443 (https)",
  -- and Netty's, Jetty's and Undertow's own.
  local port, scheme = line:match("%a+ started on port%(?s?%)?:?%s*(%d+)%s*%((%a+)")
  if not port then port = line:match("%a+ started on port%(?s?%)?:?%s*(%d+)") end
  if port then
    found.http_port = tonumber(port)
    found.scheme = (scheme == "https") and "https" or "http"
  end

  local class = line:match("Started (%S+) in [%d%.]+ seconds")
  if class then found.started = class end

  -- "Starting GreetingApplication using Java 25.0.3 with PID 18791 (...)":
  -- which process it is, for the language server's live data.
  local main, pid = line:match("Starting (%S+) using Java %S+ with PID (%d+)")
  if main then found.main, found.pid = main, tonumber(pid) end

  local debug = line:match("Listening for transport dt_socket at address: [%w%.%*]-:?(%d+)%s*$")
  if debug then found.debug_port = tonumber(debug) end

  if line:find("APPLICATION FAILED TO START", 1, true) or line:find("BUILD FAILURE", 1, true)
    or line:find("BUILD FAILED", 1, true) or line:find("Application run failed", 1, true) then
    found.failed = true
  end

  return next(found) and found or nil
end

-- ---------------------------------------------------------------------------
-- An application
-- ---------------------------------------------------------------------------

--- @class spring.App
--- @field root string
--- @field name string
--- @field tool "maven"|"gradle"
--- @field action "run"|"debug"
--- @field profile string|nil
--- @field command string
--- @field status "starting"|"waiting"|"running"|"stopped"|"failed"
--- @field http_port integer|nil
--- @field scheme string|nil
--- @field debug_port integer|nil
--- @field attached boolean
--- @field failed boolean
--- @field exit_code integer|nil
--- @field jmx_port integer|nil  where its live data is read, when it was started with JMX
--- @field pid integer|nil
--- @field main string|nil  its main class's simple name
--- @field live "connecting"|"connected"|"disconnected"|nil  the language server's connection to it

--- A new application, starting.
--- @param fields {root: string, tool: string, action: string, profile: string|nil, command: string, jmx_port: integer|nil}
--- @return spring.App
function M.new(fields)
  return {
    root = fields.root,
    name = fields.root:match("([^/\\]+)[/\\]*$") or fields.root,
    tool = fields.tool,
    action = fields.action,
    profile = fields.profile,
    command = fields.command,
    jmx_port = fields.jmx_port,
    status = "starting",
    attached = false,
    failed = false,
  }
end

local function copy(app)
  return vim.tbl_extend("force", {}, app)
end

--- The application after a line's facts.
--- @param app spring.App
--- @param facts table|nil
--- @return spring.App
function M.apply(app, facts)
  if not facts then return app end
  local next_app = copy(app)
  if facts.http_port then next_app.http_port, next_app.scheme = facts.http_port, facts.scheme or "http" end
  if facts.debug_port then
    next_app.debug_port = facts.debug_port
    if not next_app.attached then next_app.status = "waiting" end
  end
  if facts.started and next_app.status ~= "failed" then next_app.status = "running" end
  if facts.failed then next_app.failed = true end
  if facts.pid then next_app.pid, next_app.main = facts.pid, facts.main end
  return next_app
end

--- The application with the language server's connection to it.
--- @param app spring.App
--- @param state "connecting"|"connected"|"disconnected"|nil
--- @return spring.App
function M.live(app, state)
  local next_app = copy(app)
  next_app.live = state
  return next_app
end

--- The application once a debugger is attached: no longer waiting.
--- @param app spring.App
--- @return spring.App
function M.attached(app)
  local next_app = copy(app)
  next_app.attached = true
  if next_app.status == "waiting" then next_app.status = "starting" end
  return next_app
end

--- The application after its process ended. Stopped when we stopped it or it
--- exited cleanly; failed when it exited otherwise, or its log said it
--- failed whatever the exit code (Maven reports some failures with 0).
--- @param app spring.App
--- @param code integer
--- @param stopped_by_us boolean
--- @return spring.App
function M.finish(app, code, stopped_by_us, reason)
  local next_app = copy(app)
  next_app.exit_code = code
  next_app.reason = reason
  if stopped_by_us then
    next_app.status = "stopped"
    next_app.stopped_by_us = true
  elseif app.failed or code ~= 0 then
    next_app.status = "failed"
  else
    next_app.status = "stopped"
  end
  return next_app
end

--- Where the application answers, once it has said.
--- @param app spring.App
--- @return string|nil
function M.url(app)
  if not app.http_port then return nil end
  return ("%s://localhost:%d"):format(app.scheme or "http", app.http_port)
end

-- ---------------------------------------------------------------------------
-- The list
-- ---------------------------------------------------------------------------

--- `list` with `app` in it: replacing the entry for its project, else added.
function M.put(list, app)
  local out, replaced = {}, false
  for _, existing in ipairs(list or {}) do
    if existing.root == app.root then
      out[#out + 1] = app
      replaced = true
    else
      out[#out + 1] = existing
    end
  end
  if not replaced then out[#out + 1] = app end
  return out
end

function M.find(list, root)
  for _, app in ipairs(list or {}) do
    if app.root == root then return app end
  end
  return nil
end

function M.remove(list, root)
  local out = {}
  for _, app in ipairs(list or {}) do
    if app.root ~= root then out[#out + 1] = app end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- The dashboard
-- ---------------------------------------------------------------------------

local STATUS = {
  starting = { "mark.bullet", "UiWarning" },
  waiting = { "mark.pin", "UiWarning" },
  running = { "mark.bullet", "UiSuccess" },
  stopped = { "mark.bullet", "UiFaint" },
  failed = { "mark.cross", "UiError" },
}

--- What an application is doing, in words.
function M.describe(app)
  if app.status == "waiting" then return ("waiting for a debugger on %d"):format(app.debug_port) end
  if app.status == "failed" then
    -- In its own words where it gave them. Otherwise the code, unless the
    -- code is zero: Gradle ends a failed `bootRun` under devtools with
    -- BUILD SUCCESSFUL, and "failed (exit 0)" is two answers.
    if app.reason then return "failed: " .. app.reason end
    if app.exit_code and app.exit_code ~= 0 then return ("failed (exit %d)"):format(app.exit_code) end
    return "failed"
  end
  if app.status == "running" then
    return M.url(app) or "running"
  end
  if app.status == "starting" then return app.attached and "starting, debugger attached" or "starting" end
  -- A stop that was asked for is said in the word. Its code is SIGTERM's,
  -- which is this editor's doing and reads as something having gone wrong.
  if app.stopped_by_us then return "stopped" end
  return app.exit_code and ("stopped (exit %d)"):format(app.exit_code) or "stopped"
end

--- The line over an application's log: which app, how it is, and the keys.
---
--- A log window is a window like the ones beside it, and without this it
--- said nothing of whose log it held or what could be done from it — the
--- status line under it is the file's. In 'winbar' notation, the keys said
--- the way a panel's footer says them.
---
--- Fitted to `width`: the app is always said, and as many keys as there is
--- room for after it, first ones first. A bar too long for its window is cut
--- by the editor from the left, which is the name.
--- @param app spring.App|nil
--- @param hints string[][]|nil  { key, what it does } pairs, in order
--- @param width number|nil  the window's; unlimited when nil
--- @param log { errors: number|nil, warnings: number|nil, showing: string|nil }|nil  what the log holds, and which of it is shown
--- @return string
function M.bar(app, hints, width, log)
  local used = 0
  -- A `%` in a name is the notation's own character.
  local function piece(group, value)
    value = tostring(value)
    used = used + text.width(value)
    return ("%%#%s#%s"):format(group, (value:gsub("%%", "%%%%")))
  end

  local parts = {}
  if app then
    local mark = STATUS[app.status] or STATUS.stopped
    local dot = " " .. glyphs.get("mark.dot") .. " "
    parts[#parts + 1] = piece(mark[2], " " .. glyphs.get(mark[1]) .. " ")
    parts[#parts + 1] = piece("UiHeader", text.printable(app.name))
    parts[#parts + 1] = piece(app.status == "failed" and "UiError" or (app.status == "running" and "UiAccent" or "UiMuted"),
      "  " .. M.describe(app))
    if app.profile then parts[#parts + 1] = piece("UiSeparator", dot) .. piece("UiMuted", app.profile) end
    if app.action == "debug" then
      parts[#parts + 1] = piece("UiSeparator", dot) .. piece("UiMuted", app.attached and "debugging" or "debug")
    end
    if app.live == "connected" then parts[#parts + 1] = piece("UiSeparator", dot) .. piece("UiSuccess", "live") end

    -- What has gone wrong so far, which in a log is somewhere above: the
    -- count is the reason to press `]e`. And what is shown, when it is not
    -- everything — a log that looks quiet because it is filtered must say so.
    log = log or {}
    if (log.errors or 0) > 0 then
      parts[#parts + 1] = piece("UiSeparator", dot)
        .. piece("UiError", ("%d %s"):format(log.errors, log.errors == 1 and "error" or "errors"))
    end
    if (log.warnings or 0) > 0 then
      parts[#parts + 1] = piece("UiSeparator", dot)
        .. piece("UiWarning", ("%d %s"):format(log.warnings, log.warnings == 1 and "warning" or "warnings"))
    end
    if log.showing then parts[#parts + 1] = piece("UiSeparator", dot) .. piece("UiKey", "only " .. log.showing) end
  end

  parts[#parts + 1] = "%#UiMuted#%="
  local room = width and (math.floor(width) - used - 2) or math.huge
  local shown = 0
  for _, hint in ipairs(hints or {}) do
    local cost = text.width(hint[1]) + 1 + text.width(hint[2]) + (shown > 0 and 3 or 0)
    if cost > room then break end
    room = room - cost
    if shown > 0 then parts[#parts + 1] = "%#UiSeparator# · " end
    parts[#parts + 1] = ("%%#UiKey#%s%%#UiMuted# %s"):format(hint[1], hint[2])
    shown = shown + 1
  end
  parts[#parts + 1] = "%#UiMuted# "
  return table.concat(parts)
end

local INSET = 1

--- The dashboard's rows, and which project each line is about.
--- @param list spring.App[]
--- @param width integer
--- @return {rows: table[], targets: table<integer, string>}
function M.rows(list, width)
  width = math.max(30, math.floor(tonumber(width) or 60))
  local inner = width - INSET * 2
  local rows, targets = {}, {}
  if #(list or {}) == 0 then
    rows[1] = canvas.pad({ canvas.fit({ { "No applications. :SpringRun or :SpringDebug in a Spring project starts one.",
      "UiFaint" } }, inner) }, INSET, INSET)[1]
    return { rows = rows, targets = targets }
  end

  local name_width = 0
  for _, app in ipairs(list) do name_width = math.max(name_width, text.width(app.name)) end
  name_width = math.min(name_width, 28)

  for _, app in ipairs(list) do
    local mark = STATUS[app.status] or STATUS.stopped
    local left = {
      { glyphs.get(mark[1]), mark[2] },
      { " " },
      { text.align(text.truncate(text.printable(app.name), name_width), name_width, text.LEFT), "UiText" },
      { "  " },
      { M.describe(app), app.status == "failed" and "UiError" or (app.status == "running" and "UiAccent" or "UiMuted") },
    }
    local right = {}
    local function sep()
      if #right > 0 then right[#right + 1] = { " " .. glyphs.get("mark.dot") .. " ", "UiFaint" } end
    end
    if app.live == "connected" then right[#right + 1] = { "live", "UiSuccess" } end
    if app.profile then sep(); right[#right + 1] = { app.profile, "UiMuted" } end
    if app.action == "debug" then
      sep()
      right[#right + 1] = { app.attached and "debugging" or "debug", "UiMuted" }
    end
    rows[#rows + 1] = canvas.pad({ canvas.spread(left, right, inner) }, INSET, INSET)[1]
    targets[#rows] = app.root
  end
  return { rows = rows, targets = targets }
end

return M
