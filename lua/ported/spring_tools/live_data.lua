--- A running Spring application's live data, as the Spring Boot language
--- server gives it, read into what the editor shows.
---
--- The server reads an application over JMX (its actuator's endpoints) once
--- it has been told about it (`sts/livedata/localAdd`) and connected
--- (`sts/livedata/connect`). What it hands back is the actuator's JSON, some
--- of it still in the wrappers of the JSON library it went through
--- (`{ map = … }`, `{ myArrayList = … }`). The shapes here were read from a
--- running Spring Boot 4.1.2 application (test/spring_live_fixture.lua).
---
--- Pure.
local M = {}

--- The value without its `map`/`myArrayList` wrappers, all the way down.
function M.unwrap(value)
  if type(value) ~= "table" then return value end
  if value.map ~= nil and vim.tbl_count(value) == 1 then return M.unwrap(value.map) end
  if value.myArrayList ~= nil and vim.tbl_count(value) == 1 then return M.unwrap(value.myArrayList) end
  local out = {}
  for key, item in pairs(value) do out[key] = M.unwrap(item) end
  return out
end

local function framework(class)
  return type(class) ~= "string" or class:match("^org%.springframework%.") ~= nil
end

--- The application's routes: { path, paths, methods, handler, class, method,
--- own, url }, its own first, then the framework's, each by path. A route
--- has a `url` when it is a page to open: a GET with no variable or pattern.
--- @param result table  `sts/livedata/get` with endpoint "mappings"
--- @param base string|nil  e.g. http://localhost:8080
--- @return table[]
function M.mappings(result, base)
  local routes = {}
  for _, raw in ipairs(type(result) == "table" and result or {}) do
    local item = M.unwrap(raw)
    item = item.data or item
    local details = item.details or {}
    local handler_method = details.handlerMethod or {}
    local conditions = details.requestMappingConditions or {}
    local paths = conditions.patterns or {}
    if #paths == 0 then paths = { item.predicate or "?" } end
    local methods = conditions.methods or {}
    local class = handler_method.className
    local route = {
      path = paths[1],
      paths = paths,
      methods = table.concat(methods, ","),
      handler = item.handler,
      class = class,
      method = handler_method.name,
      own = class ~= nil and not framework(class),
    }
    local gets = #methods == 0 and class ~= nil or vim.tbl_contains(methods, "GET")
    if base and gets and not route.path:find("[{*]") then
      route.url = base:gsub("/+$", "") .. route.path
    end
    routes[#routes + 1] = route
  end
  table.sort(routes, function(a, b)
    if a.own ~= b.own then return a.own end
    return a.path < b.path
  end)
  return routes
end

--- The names of the beans the project itself defines, from the language
--- server's symbols for it (`@+ 'clock' (@Bean) Clock`).
--- @param symbols {name: string}[]
--- @return table<string, true>
function M.own_beans(symbols)
  local own = {}
  for _, symbol in ipairs(type(symbols) == "table" and symbols or {}) do
    local name = type(symbol.name) == "string" and symbol.name:match("^@%+ '([^']+)'")
    if name then own[name] = true end
  end
  return own
end

--- The application's beans: { name, own }, the project's own first (`own`,
--- from `M.own_beans`), then the framework's, each by name. A name alone
--- cannot say whose a bean is.
--- @param result table  `sts/livedata/get` with endpoint "beans"
--- @param own table<string, true>|nil
--- @return table[]
function M.beans(result, own)
  own = own or {}
  local beans = {}
  for _, name in ipairs(type(result) == "table" and result or {}) do
    if type(name) == "string" then beans[#beans + 1] = { name = name, own = own[name] == true } end
  end
  table.sort(beans, function(a, b)
    if a.own ~= b.own then return a.own end
    return a.name < b.name
  end)
  return beans
end

--- The application's loggers and the levels they may be set to:
--- { levels, list = { { name, effective, configured } } }, ROOT first, then
--- by name. Names beginning with `_` are the server's own, not loggers.
--- @param result table  `sts/livedata/getLoggers`
--- @return {levels: string[], list: table[]}
function M.loggers(result)
  local body = type(result) == "table" and result.loggers or {}
  local list = {}
  for name, levels in pairs(body.loggers or {}) do
    if not name:match("^_") then
      list[#list + 1] = { name = name, effective = levels.effectiveLevel, configured = levels.configuredLevel }
    end
  end
  table.sort(list, function(a, b)
    if (a.name == "ROOT") ~= (b.name == "ROOT") then return a.name == "ROOT" end
    return a.name < b.name
  end)
  return { levels = body.levels or {}, list = list }
end

local function value_of(entry, statistic)
  for _, measurement in ipairs(entry.measurements or {}) do
    if measurement.statistic == statistic then return measurement.value end
  end
end

--- An area's used, committed and max bytes: the totals, which are the
--- entries naming the memory spaces they add up (`availableTags`); the rest
--- are one space each. A max of -1 is none.
local function area(entries)
  local out = {}
  for _, entry in ipairs(type(entries) == "table" and entries or {}) do
    if type(entry.availableTags) == "table" and #entry.availableTags > 0 then
      local value = value_of(entry, "VALUE")
      local key = ({ ["jvm.memory.used"] = "used", ["jvm.memory.committed"] = "committed", ["jvm.memory.max"] = "max" })[entry.name]
      if key and value and value >= 0 and out[key] == nil then out[key] = value end
    end
  end
  return out
end

--- Heap and non-heap memory: { heap = { used, committed, max }, nonheap = … }.
function M.memory(heap, nonheap)
  return { heap = area(heap), nonheap = area(nonheap) }
end

--- Garbage collection pauses: { count, total, max } in seconds.
function M.gc(result)
  local out = { count = 0, total = 0, max = 0 }
  for _, entry in ipairs(type(result) == "table" and result or {}) do
    out.count = out.count + (value_of(entry, "COUNT") or 0)
    out.total = out.total + (value_of(entry, "TOTAL_TIME") or 0)
    out.max = math.max(out.max, value_of(entry, "MAX") or 0)
  end
  return out
end

--- A size as people read one.
function M.bytes(value)
  if type(value) ~= "number" then return "—" end
  local units = { "B", "KB", "MB", "GB", "TB" }
  local index = 1
  while value >= 1024 and index < #units do
    value = value / 1024
    index = index + 1
  end
  if index == 1 then return ("%d B"):format(value) end
  return ("%.1f %s"):format(value, units[index])
end

--- A duration in seconds as people read one.
function M.seconds(value)
  if type(value) ~= "number" then return "—" end
  if value < 1 then return ("%d ms"):format(math.floor(value * 1000 + 0.5)) end
  return ("%.2f s"):format(value)
end

--- The server's `sts/highlight` as marks: { line, col, end_line, end_col,
--- title, command }, 0-based. A lens with no command is a range to light and
--- nothing to say.
--- @param params table  { doc, codeLenses }
--- @return table[]
function M.highlights(params)
  local marks = {}
  for _, lens in ipairs(type(params) == "table" and params.codeLenses or {}) do
    local range = lens.range
    if range and range.start and range["end"] then
      marks[#marks + 1] = {
        line = range.start.line,
        col = range.start.character,
        end_line = range["end"].line,
        end_col = range["end"].character,
        title = lens.command and lens.command.title or nil,
        command = lens.command,
      }
    end
  end
  return marks
end

--- What `sts/livedata/localAdd` is told about an application, as VS Code's
--- client tells it; nil when it was not started with JMX.
--- @param app table  { name, pid, main, jmx_port }
--- @return table|nil
function M.process(app)
  if not app.jmx_port then return nil end
  return {
    host = "127.0.0.1",
    urlScheme = "http",
    jmxurl = ("service:jmx:rmi:///jndi/rmi://127.0.0.1:%d/jmxrmi"):format(app.jmx_port),
    manualConnect = true,
    processId = app.pid and tostring(app.pid) or nil,
    processName = app.main,
    projectName = app.name,
  }
end

return M
