--- Live data from running Spring applications, through the Spring Boot
--- language server.
---
--- An application the editor starts (`java.spring_dashboard`) is started with
--- JMX switched on, and announced when it is up (`User SpringAppUp`). Here
--- the language server is told about it and connected to it, as VS Code's
--- client does (`sts/livedata/localAdd`, `sts/livedata/connect`). From then
--- on the server knows the running application:
---
---   * hovers in the project's Java carry live information — the beans
---     injected, the profiles active, a mapping's URL — on `K` as ever;
---   * it marks the code that has some (`sts/highlight`): the range is lit
---     and what it says is drawn above the line, as VS Code draws its code
---     lenses; `;jl` does what the one on the cursor line offers;
---   * `:SpringApps` gains `m` routes, `b` beans, `l` loggers (a level set
---     on the running application) and `M` memory and garbage collection.
---
--- The shapes are `spring_tools.live_data`'s; this is the boundary.
local bridge = require("ported.spring_tools.bridge")
local live_data = require("ported.spring_tools.live_data")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("spring_live")

--- jmxurl -> { root, client_id, app }
local connected = {}
--- buffer -> marks, for `;jl`
local marks_by_buffer = {}

local L = vim.log.levels

local function notify(message, level)
  require("ported.errors").report("Spring live", message, level or L.INFO)
end

local function dashboard()
  return require("ported.java.spring_dashboard")
end

local function real(path)
  return path and (vim.uv.fs_realpath(path) or path) or nil
end

--- The Spring language server whose project holds `root`.
local function client_for(root)
  local candidates = {}
  for _, client in ipairs(vim.lsp.get_clients({ name = require("ported.spring_tools").NAME })) do
    candidates[#candidates + 1] = { client = client, root_dir = real(client.root_dir) }
  end
  local picked = bridge.pick_jdtls(real(root), candidates)
  return picked and picked.client
end

local function execute(client, command, arguments, done)
  client:request("workspace/executeCommand", { command = command, arguments = arguments }, function(err, result)
    done(err, result)
  end)
end

local function message_of(err)
  return type(err) == "table" and (err.message or vim.inspect(err)) or tostring(err)
end

-- ---------------------------------------------------------------------------
-- Connecting
-- ---------------------------------------------------------------------------

--- An application is up: tell the language server, and connect.
--- @param app table  a `java.spring_apps` app
function M.up(app)
  local process = live_data.process(app)
  if not process then return end
  local client = client_for(app.root)
  if not client then
    return notify(("%s is up, but no Spring Boot language server holds its project; "
      .. "open one of its files for live data"):format(app.name), L.WARN)
  end
  dashboard().set_live(app.root, "connecting")
  execute(client, "sts/livedata/localAdd", { process }, function(err)
    if err then
      dashboard().set_live(app.root, "disconnected")
      return notify(("Could not register %s: %s"):format(app.name, message_of(err)), L.WARN)
    end
    execute(client, "sts/livedata/connect", { { processKey = process.jmxurl } }, function(connect_err)
      if connect_err then
        dashboard().set_live(app.root, "disconnected")
        return notify(("Could not read %s's live data: %s"):format(app.name, message_of(connect_err)), L.WARN)
      end
      connected[process.jmxurl] = { root = app.root, client_id = client.id, app = app }
      dashboard().set_live(app.root, "connected")
    end)
  end)
end

--- An application has gone: tell the language server.
--- @param app table
function M.down(app)
  local process = live_data.process(app)
  if not process or not connected[process.jmxurl] then return end
  local entry = connected[process.jmxurl]
  connected[process.jmxurl] = nil
  local client = vim.lsp.get_client_by_id(entry.client_id)
  if client then execute(client, "sts/livedata/localRemove", { process.jmxurl }, function() end) end
  dashboard().set_live(app.root, nil)
end

--- The connection for a project's application: its client and process key.
local function connection(app)
  local process = app and live_data.process(app)
  local entry = process and connected[process.jmxurl]
  local client = entry and vim.lsp.get_client_by_id(entry.client_id)
  if not client or not process then
    notify(("%s's live data is not being read%s"):format(app and app.name or "The application",
      app and app.status ~= "running" and " (it is not running)" or ""), L.WARN)
    return nil
  end
  return client, process.jmxurl
end

-- ---------------------------------------------------------------------------
-- What the server says
-- ---------------------------------------------------------------------------

--- `sts/highlight`: mark what has live information, and say it above the line.
function M.highlight(_, params)
  local uri = params and params.doc and params.doc.uri
  if not uri then return vim.NIL end
  local buffer = vim.uri.to_buf(uri)
  if not vim.api.nvim_buf_is_loaded(buffer) then return vim.NIL end
  vim.api.nvim_buf_clear_namespace(buffer, M.NAMESPACE, 0, -1)
  local marks = live_data.highlights(params)
  marks_by_buffer[buffer] = marks

  local titles, last = {}, vim.api.nvim_buf_line_count(buffer) - 1
  for _, mark in ipairs(marks) do
    if mark.line <= last then
      pcall(vim.api.nvim_buf_set_extmark, buffer, M.NAMESPACE, mark.line, mark.col, {
        end_row = math.min(mark.end_line, last),
        end_col = mark.end_col,
        hl_group = "SpringLiveRange",
        strict = false,
      })
      if mark.title then
        titles[mark.line] = titles[mark.line] or {}
        if not vim.tbl_contains(titles[mark.line], mark.title) then table.insert(titles[mark.line], mark.title) end
      end
    end
  end
  for line, list in pairs(titles) do
    local indent = (vim.api.nvim_buf_get_lines(buffer, line, line + 1, false)[1] or ""):match("^%s*")
    pcall(vim.api.nvim_buf_set_extmark, buffer, M.NAMESPACE, line, 0, {
      virt_lines = { { { indent .. table.concat(list, "  " .. require("ported.ui.glyphs").get("mark.dot") .. "  "), "SpringLiveLens" } } },
      virt_lines_above = true,
    })
  end
  return vim.NIL
end

--- `sts/liveprocess/loglevel/updated`: a level set on a running application.
function M.log_level_updated(_, params)
  if type(params) == "table" and params.packageName then
    notify(("%s: %s → %s"):format(params.packageName, tostring(params.effectiveLevel), tostring(params.configuredLevel)))
  end
  return vim.NIL
end

--- Do what the live mark on the cursor's line offers — show its hover, open
--- its URL — choosing when there are several.
function M.run_lens()
  local buffer = vim.api.nvim_get_current_buf()
  local line = vim.api.nvim_win_get_cursor(0)[1] - 1
  local offered = {}
  for _, mark in ipairs(marks_by_buffer[buffer] or {}) do
    if mark.command and mark.line == line then offered[#offered + 1] = mark end
  end
  local function run(mark)
    local handler = vim.lsp.commands[mark.command.command]
    if handler then return handler(mark.command, { bufnr = buffer }) end
    notify("Nothing here runs " .. mark.command.command, L.WARN)
  end
  if #offered == 0 then return notify("No live information on this line", L.INFO) end
  if #offered == 1 then return run(offered[1]) end
  vim.ui.select(offered, { prompt = "Live", format_item = function(mark) return mark.title end }, function(mark)
    if mark then run(mark) end
  end)
end

-- ---------------------------------------------------------------------------
-- The dashboard's views
-- ---------------------------------------------------------------------------

--- The source file of a class in a project, and the line `method` is on.
local function source_of(root, class, method)
  local relative = class:gsub("%$.*$", ""):gsub("%.", "/")
  for _, candidate in ipairs({
    "src/main/java/" .. relative .. ".java", "src/main/kotlin/" .. relative .. ".kt",
    "src/main/groovy/" .. relative .. ".groovy",
  }) do
    local path = vim.fs.joinpath(root, candidate)
    if vim.uv.fs_stat(path) then
      local line = 1
      if method then
        for index, text in ipairs(vim.fn.readfile(path)) do
          if text:find("%f[%w_]" .. vim.pesc(method) .. "%s*%(") then line = index; break end
        end
      end
      return path, line
    end
  end
end

local function go(path, line)
  require("ported.ui.window").focus_editor()
  vim.cmd({ cmd = "edit", args = { path }, magic = { file = false } })
  pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
end

local function picker(items, title, opts)
  require("ported.ui.picker").open(items, vim.tbl_extend("force", {
    title = require("ported.ui.title")(title),
    filter = true,
  }, opts))
end

function M.routes(app)
  local client, key = connection(app)
  if not client then return end
  local dashboard_app = require("ported.java.spring_apps")
  execute(client, "sts/livedata/get", { { processKey = key, endpoint = "mappings" } }, function(err, result)
    if err then return notify("Routes: " .. message_of(err), L.WARN) end
    local routes = live_data.mappings(result, dashboard_app.url(app))
    local items = {}
    for _, route in ipairs(routes) do
      items[#items + 1] = {
        label = ((route.methods ~= "" and route.methods or "ANY") .. " " .. route.path),
        detail = route.class and ((route.class:match("[^.]+$") or route.class) .. "#" .. tostring(route.method)) or route.handler,
        group = route.own and "UiText" or "UiFaint",
        route = route,
      }
    end
    local function to_code(item)
      local route = item.route
      local path, line
      if route.class then path, line = source_of(app.root, route.class, route.method) end
      if path then go(path, line) else notify(item.label .. " is not in this project's sources", L.INFO) end
    end
    picker(items, "routes · " .. app.name, {
      prompt = "route",
      select_hint = "open",
      on_select = function(item)
        if item.route.url then vim.ui.open(item.route.url) else to_code(item) end
      end,
      actions = { ["<C-g>"] = { to_code, "code" } },
    })
  end)
end

function M.beans(app)
  local client, key = connection(app)
  if not client then return end
  execute(client, "sts/livedata/get", { { processKey = key, endpoint = "beans" } }, function(err, result)
    if err then return notify("Beans: " .. message_of(err), L.WARN) end
    client:request("workspace/symbol", { query = "@+" }, function(_, symbols)
      local locations = {}
      for _, symbol in ipairs(symbols or {}) do
        local name = type(symbol.name) == "string" and symbol.name:match("^@%+ '([^']+)'")
        if name then locations[name] = symbol.location end
      end
      local items = {}
      for _, bean in ipairs(live_data.beans(result, live_data.own_beans(symbols))) do
        items[#items + 1] = {
          label = bean.name,
          detail = bean.own and "this project" or "framework",
          group = bean.own and "UiText" or "UiFaint",
          bean = bean,
        }
      end
      picker(items, "beans · " .. app.name .. " · " .. #items, {
        prompt = "bean",
        select_hint = "go",
        on_select = function(item)
          local location = locations[item.bean.name]
          if not location then return notify(item.bean.name .. " is the framework's", L.INFO) end
          go(vim.uri.to_fname(location.uri), location.range.start.line + 1)
        end,
      })
    end)
  end)
end

function M.loggers(app)
  local client, key = connection(app)
  if not client then return end
  execute(client, "sts/livedata/getLoggers", { { processKey = key }, { endpoint = "loggers" } }, function(err, result)
    if err then return notify("Loggers: " .. message_of(err), L.WARN) end
    local loggers = live_data.loggers(result)
    local items = {}
    for _, logger in ipairs(loggers.list) do
      items[#items + 1] = {
        label = logger.name,
        detail = logger.configured and (logger.effective .. " (set)") or logger.effective,
        logger = logger,
      }
    end
    picker(items, "loggers · " .. app.name, {
      prompt = "logger",
      select_hint = "set level",
      on_select = function(item)
        vim.schedule(function()
          vim.ui.select(loggers.levels, { prompt = item.logger.name }, function(level)
            if not level then return end
            execute(client, "sts/livedata/configure/logLevel", {
              { processKey = key },
              { packageName = item.logger.name, effectiveLevel = item.logger.effective },
              { configuredLevel = level },
            }, function(configure_err)
              if configure_err then notify("Log level: " .. message_of(configure_err), L.WARN) end
            end)
          end)
        end)
      end,
    })
  end)
end

function M.memory(app)
  local client, key = connection(app)
  if not client then return end
  local results = {}
  local function fetch(metric, done)
    execute(client, "sts/livedata/get/metrics", { { processKey = key, metricName = metric } }, function(err, result)
      results[metric] = not err and result or {}
      done()
    end)
  end
  local function show()
    local memory = live_data.memory(results.heapMemory, results.nonHeapMemory)
    local gc = live_data.gc(results.gcPauses)
    local function row(label, area)
      return ("%-9s %10s used  %10s committed  %10s max"):format(label,
        live_data.bytes(area.used), live_data.bytes(area.committed), live_data.bytes(area.max))
    end
    local canvas = require("ported.ui.canvas")
    require("ported.ui.window").panel(canvas.pad({
      canvas.row(row("heap", memory.heap), "UiText"),
      canvas.row(row("non-heap", memory.nonheap), "UiText"),
      canvas.row(("%-9s %10d pauses  %10s total  %14s longest"):format("gc", gc.count,
        live_data.seconds(gc.total), live_data.seconds(gc.max)), "UiMuted"),
    }, 1, 1), { name = "SpringMemory", title = require("ported.ui.title")("memory", app.name) })
  end
  -- The server reads metrics when asked to refresh them, not before.
  execute(client, "sts/livedata/refresh/metrics", { { processKey = key, endpoint = "metrics", metricName = "memory" } }, function()
    execute(client, "sts/livedata/refresh/metrics", { { processKey = key, endpoint = "metrics", metricName = "gcPauses" } }, function()
      fetch("heapMemory", function()
        fetch("nonHeapMemory", function()
          fetch("gcPauses", show)
        end)
      end)
    end)
  end)
end

-- ---------------------------------------------------------------------------

function M.setup()
  vim.api.nvim_set_hl(0, "SpringLiveRange", { default = true, link = "DiagnosticUnderlineOk" })
  vim.api.nvim_set_hl(0, "SpringLiveLens", { default = true, link = "LspCodeLens" })

  local group = vim.api.nvim_create_augroup("spring_live", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "SpringAppUp",
    callback = function(args) M.up(args.data) end,
    desc = "Read a Spring application's live data through the language server",
  })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "SpringAppDown",
    callback = function(args) M.down(args.data) end,
    desc = "Forget a Spring application that has stopped",
  })

  -- The commands the server's marks carry.
  vim.lsp.commands["sts.showHoverAtPosition"] = function(command)
    local position = command.arguments and command.arguments[1]
    if position then pcall(vim.api.nvim_win_set_cursor, 0, { position.line + 1, position.character }) end
    vim.lsp.buf.hover()
  end
  local function open_url(command)
    local url = command.arguments and command.arguments[1]
    if type(url) == "string" then vim.ui.open(url) end
  end
  vim.lsp.commands["vscode-spring-boot.open.url"] = open_url
  vim.lsp.commands["sts.open.url"] = open_url

  local board = dashboard()
  board.extend("m", "routes", M.routes)
  board.extend("b", "beans", M.beans)
  board.extend("l", "loggers", M.loggers)
  board.extend("M", "memory", M.memory)

  require("ported.core.command").register({
    { name = "SpringLiveLens", callback = M.run_lens, opts = { nargs = 0, desc = "Do what the live mark on this line offers" } },
  })
  require("ported.core.keys").set("n", "<leader>jl", M.run_lens, { desc = "Spring live mark on this line" })
end

--- Forget what is connected (for specs).
function M.reset()
  connected, marks_by_buffer = {}, {}
end

return M
