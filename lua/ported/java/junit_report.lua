--- JUnit XML reports, as Maven's Surefire and Gradle write them, read into
--- results.
---
--- Both tools write the same schema — a `testsuite` of `testcase`s, each
--- with a `failure`, `error` or `skipped` when it did not pass — and differ
--- in the details, each read from a real report (test/junit_report_fixture.lua):
--- Gradle names a method `ticks()` where Surefire says `ticks`, puts the
--- exception type before the message, and escapes the stack trace where
--- Surefire wraps it in CDATA. A parameterised method is one testcase per
--- run (`each(int)[2]`).
---
--- Pure: text in, tables out. Not a general XML parser: these reports are
--- machine-written to one schema, and that is all this reads.
local M = {}

local ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }

local function decode(text)
  return (text:gsub("&(#?x?)(%w+);", function(kind, body)
    if kind == "" then return ENTITIES[body] end
    local code = tonumber(body, kind == "#x" and 16 or 10)
    return code and vim.fn.nr2char(code) or nil
  end))
end

local function attributes(tag)
  local out = {}
  for key, value in tag:gmatch("([%w_:%-]+)%s*=%s*\"([^\"]*)\"") do out[key] = decode(value) end
  return out
end

local function content(body)
  local cdata = body:match("^%s*<!%[CDATA%[(.-)%]%]>%s*$")
  return cdata or decode(body)
end

--- The method a testcase name is: `ticks()`, `each(int)[2]` and `ticks` are
--- all the method they ran.
local function method_of(name)
  return (name:match("^(.-)%(") or name:gsub("%[%d+%]$", ""))
end

--- What a test said when it did not pass: `failure`, `error` or `skipped`.
local function outcome(body)
  for _, kind in ipairs({ "failure", "error", "skipped" }) do
    local open, rest = body:match("<" .. kind .. "(%f[%s/>][^>]-)/>()")
    if open then return kind, attributes(open), "" end
    local tag, inner = body:match("<" .. kind .. "(%f[%s>][^>]*)>(.-)</" .. kind .. ">")
    if tag then return kind, attributes(tag), content(inner) end
    if rest then break end
  end
  return nil
end

--- What a test printed, as Surefire keeps it with the test: its
--- `system-out`, then its `system-err`.
local function printed(body)
  local out = {}
  for _, stream in ipairs({ "system%-out", "system%-err" }) do
    local inner = body:match("<" .. stream .. ">(.-)</" .. stream .. ">")
    local text = inner and content(inner) or ""
    if text ~= "" then out[#out + 1] = text end
  end
  return #out > 0 and table.concat(out, "\n") or nil
end

--- An exception's own name: `java.lang.IllegalStateException` is
--- `IllegalStateException`.
local function short(exception)
  return exception and exception:match("([%w_$]+)$") or nil
end

--- Every testcase in a report: { name, display, class, status, message,
--- trace, output, time }, `status` one of "passed", "failed", "skipped".
--- A failure that said nothing is named by its exception.
--- @param xml string|nil
--- @return table[]
function M.parse(xml)
  local results = {}
  if type(xml) ~= "string" then return results end
  local position = 1
  while true do
    local start, after, tag = xml:find("<testcase(%f[%s>/][^>]*)>", position)
    if not start then break end
    local body = ""
    if tag:sub(-1) == "/" then
      tag = tag:sub(1, -2)
      position = after + 1
    else
      local close_start, close_end = xml:find("</testcase>", after + 1, true)
      body = xml:sub(after + 1, (close_start or #xml + 1) - 1)
      position = (close_end or #xml) + 1
    end
    local attrs = attributes(tag)
    local kind, details, trace = outcome(body)
    local message = details and details.message or nil
    -- Gradle's message starts with the exception's type; Surefire's does not.
    local exception = details and details.type
    if message and exception and message:sub(1, #exception + 2) == exception .. ": " then
      message = message:sub(#exception + 3)
    end
    local failed = kind == "failure" or kind == "error"
    if failed and (not message or message == "") then message = short(exception) end
    results[#results + 1] = {
      name = method_of(attrs.name or "?"),
      display = attrs.name,
      class = attrs.classname,
      time = tonumber(attrs.time),
      status = failed and "failed" or (kind == "skipped" and "skipped" or "passed"),
      message = message,
      trace = trace,
      output = printed(body),
    }
  end
  return results
end

local STATUS = { SUCCESS = "passed", FAILURE = "failed", SKIPPED = "skipped" }

--- The results Gradle's listener wrote (`test_target.gradle_listener`), a
--- line of JSON for each test: the same results as `parse` gives, and `dir`,
--- the project each ran in. The method is the build's own name for it —
--- `each(String)[3]`, whatever the test is displayed as.
--- @param text string|nil
--- @return table[]
function M.parse_lines(text)
  local results = {}
  if type(text) ~= "string" then return results end
  for line in text:gmatch("[^\n]+") do
    local ok, record = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    if ok and type(record) == "table" and type(record.name) == "string" and STATUS[record.status] then
      local trace = type(record.trace) == "string" and record.trace or nil
      local message = type(record.message) == "string" and record.message ~= "" and record.message or nil
      if STATUS[record.status] == "failed" and not message then
        message = short(trace and trace:match("^([%w_.$]+)"))
      end
      results[#results + 1] = {
        name = method_of(record.name),
        display = record.display,
        class = record.class,
        time = tonumber(record.time),
        status = STATUS[record.status],
        message = message,
        trace = trace,
        output = type(record.output) == "string" and record.output ~= "" and record.output or nil,
        dir = record.dir,
      }
    end
  end
  return results
end

--- Results by class and method: a method run many times (parameterised) is
--- failed if any run failed, and carries the first failure's message.
--- @param results table[]
--- @return table<string, table<string, {status: string, message: string|nil, trace: string|nil, runs: integer, result: table}>>
function M.by_method(results)
  local out = {}
  local rank = { failed = 3, passed = 2, skipped = 1 }
  for _, result in ipairs(results) do
    local class = result.class or "?"
    out[class] = out[class] or {}
    local entry = out[class][result.name]
    if not entry then
      entry = { status = result.status, runs = 0, result = result, message = result.message, trace = result.trace }
      out[class][result.name] = entry
    elseif rank[result.status] > rank[entry.status] then
      entry.status, entry.result, entry.message, entry.trace = result.status, result, result.message, result.trace
    end
    entry.runs = entry.runs + 1
  end
  return out
end

--- Where a failure is in the test's own file: the first frame of its trace
--- in a class of that file — the test's, one nested in it, or the one it is
--- nested in, whose helper a nested test may have failed in — as a file name
--- and a line.
--- @param result table
--- @return string|nil file
--- @return integer|nil line
function M.location(result)
  if not result.trace or not result.class then return nil end
  local outer = result.class:gsub("%$.*$", "")
  -- Gradle's frames name their class loader first: `at app//a.BTests.x(`.
  for frame_class, file, line in result.trace:gmatch("at ([%w_.$/]+)%.[^.(]+%(([^:()]+):(%d+)%)") do
    if frame_class:gsub("^.*/", ""):gsub("%$.*$", "") == outer then return file, tonumber(line) end
  end
  return nil
end

local test_results = require("ported.utils.test_results")

--- How many passed, failed and were skipped.
M.counts = test_results.counts

--- `3 passed, 1 failed in 1.2 s`.
M.summary = test_results.summary

return M
