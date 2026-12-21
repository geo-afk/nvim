--- Reading a log line.
---
--- Every logger writes a different shape and they all end up in the same
--- terminal. A viewer that understands one of them is a viewer for one
--- program. This reads thirteen: JSON lines, logfmt, both syslogs, the
--- Apache combined format, Go's standard log, Python's, Java's, Rails',
--- systemd's journal, Docker Compose's prefixing, the bracketed style
--- everything else converges on, and plain text with a level word in it.
---
--- Detection happens once, over a sample. A log file is one program's
--- output and does not change format halfway down, so trying thirteen
--- patterns on each of two hundred thousand lines to rediscover that would
--- be most of the work the viewer ever does. The sample skips blank lines
--- and stack-trace continuations, because one exception in an otherwise
--- structured log would otherwise drag the vote to plain text.
---
--- What was actually found on a line is a bitmask rather than a set of
--- nil checks: "did this line have a level" and "did it have a timestamp"
--- are asked together, by the renderer and by the filter, and a mask
--- answers the combination in one `band`.
---
--- Pure: lines in, records out.
local bit = require("bit")
local level = require("ported.log.level")

local M = {}

-- ---------------------------------------------------------------------------
-- What a line turned out to have
-- ---------------------------------------------------------------------------

M.HAS_TIMESTAMP = 0x01
M.HAS_LEVEL = 0x02
M.HAS_SOURCE = 0x04
M.HAS_FIELDS = 0x08

--- An indented or bracket-less line following a real one: the second line
--- of a stack trace, a wrapped message, a SQL statement echoed over four
--- lines. It has no level of its own and belongs to whatever came before.
M.CONTINUATION = 0x10

--- @param flags number|nil  nil has nothing
--- @param wanted number
--- @return boolean
function M.has(flags, wanted)
  return bit.band(flags or 0, wanted) == wanted
end

--- How many lines `detect` reads before deciding.
M.SAMPLE = 200

-- ---------------------------------------------------------------------------
-- Cleaning
-- ---------------------------------------------------------------------------

--- Strip ANSI escape sequences.
---
--- Half the loggers in the world colour their own output. The escapes are
--- invisible in a buffer and very much present in the bytes, and left in
--- they break every pattern below: `\27[31mERROR\27[0m` does not start
--- with a word character.
---
--- `ui.text`'s rules, which the runner's panel reads by too. This used to be
--- a copy of them, and a copy is where they drift: it left the backslash of
--- every hyperlink's terminator in the text, did not know the colon spelling
--- of a colour, and kept the return that ends each line of a Windows log.
--- @param line string
--- @return string
function M.strip(line)
  return require("ported.ui.text").strip_ansi(line)
end

-- ---------------------------------------------------------------------------
-- Building a record
-- ---------------------------------------------------------------------------

local function record_of(line)
  return { line = line, message = line, level = level.UNKNOWN, fields = {}, flags = 0 }
end

--- `word` is how the level was written on the line, which the renderer
--- needs to paint it: the record knows it is a warning, but only the line
--- knows whether that was spelled `WARN`, `warning` or `W`.
local function set_level(record, found, word)
  if found then
    record.level = found
    record.level_word = word
    record.flags = bit.bor(record.flags, M.HAS_LEVEL)
  end
end

local function set_timestamp(record, stamp)
  if stamp and stamp ~= "" then
    record.timestamp = stamp
    record.flags = bit.bor(record.flags, M.HAS_TIMESTAMP)
  end
end

local function set_source(record, source)
  if source and source ~= "" then
    record.source = source
    record.flags = bit.bor(record.flags, M.HAS_SOURCE)
  end
end

local function set_field(record, key, value)
  record.fields[key] = value
  record.flags = bit.bor(record.flags, M.HAS_FIELDS)
end

-- ---------------------------------------------------------------------------
-- The parsers
-- ---------------------------------------------------------------------------

local parsers = {}

--- Key spellings, in the order they are preferred. No two loggers agree,
--- and the cost of an extra entry is one comparison.
local LEVEL_KEYS = { "level", "lvl", "severity", "@level", "levelname", "loglevel" }
local MESSAGE_KEYS = { "msg", "message", "@message", "text", "event", "short_message" }
local TIME_KEYS = { "ts", "time", "timestamp", "@timestamp", "date", "eventTime", "asctime" }
local SOURCE_KEYS = { "logger", "name", "module", "component", "service", "caller", "source", "unit" }

local function take(object, keys)
  for _, key in ipairs(keys) do
    local value = object[key]
    if value ~= nil then
      object[key] = nil
      return value
    end
  end
  return nil
end

parsers.json = function(line)
  local record = record_of(line)
  local ok, object = pcall(vim.json.decode, line)
  if not ok or type(object) ~= "table" then return record end

  local found = take(object, LEVEL_KEYS)
  if type(found) == "number" then
    set_level(record, level.of(tostring(found)), tostring(found))
  elseif type(found) == "string" then
    set_level(record, level.of(found), found)
  end

  local message = take(object, MESSAGE_KEYS)
  if message ~= nil then record.message = tostring(message) end

  local stamp = take(object, TIME_KEYS)
  if stamp ~= nil then set_timestamp(record, tostring(stamp)) end

  local source = take(object, SOURCE_KEYS)
  if source ~= nil then set_source(record, tostring(source)) end

  for key, value in pairs(object) do
    set_field(record, key, type(value) == "table" and vim.json.encode(value) or value)
  end
  return record
end

--- `key=value`, with quoted values that may contain spaces and equals
--- signs. Walked rather than gmatch'd, because a quoted value is not a
--- pattern: `msg="a=b and c=d"` is one field, and any pattern that gets
--- that right gets something else wrong.
local function logfmt_pairs(line)
  local found, order = {}, {}
  local at = 1
  while at <= #line do
    local start, stop, key = line:find("([%w_%.%-@]+)=", at)
    if not start then break end

    local value
    if line:sub(stop + 1, stop + 1) == '"' then
      local finish = stop + 2
      while finish <= #line do
        local char = line:sub(finish, finish)
        if char == "\\" then
          finish = finish + 2
        elseif char == '"' then
          break
        else
          finish = finish + 1
        end
      end
      value = line:sub(stop + 2, finish - 1):gsub('\\"', '"')
      at = finish + 1
    else
      local finish = line:find("%s", stop + 1) or (#line + 1)
      value = line:sub(stop + 1, finish - 1)
      at = finish
    end
    found[key] = value
    order[#order + 1] = { key = key, from = start, to = at - 1 }
  end
  return found, order
end

parsers.logfmt = function(line)
  local record = record_of(line)
  local found, order = logfmt_pairs(line)
  if not next(found) then return record end

  local word = take(found, LEVEL_KEYS)
  set_level(record, level.of(word), word)
  local message = take(found, MESSAGE_KEYS)
  set_timestamp(record, take(found, TIME_KEYS))
  set_source(record, take(found, SOURCE_KEYS))

  if message then
    record.message = message
  else
    -- No message key: whatever is not a pair is the message.
    local kept = line
    for index = #order, 1, -1 do
      local span = order[index]
      kept = kept:sub(1, span.from - 1) .. kept:sub(span.to + 1)
    end
    kept = vim.trim(kept)
    if kept ~= "" then record.message = kept end
  end

  for key, value in pairs(found) do set_field(record, key, value) end
  return record
end

--- `Mar  1 10:00:00 host program[123]: message`
local function traditional(line, record)
  local stamp, host, rest = line:match("^(%a%a%a%s+%d+%s+%d%d:%d%d:%d%d)%s+(%S+)%s+(.*)$")
  if not stamp then return false end
  set_timestamp(record, stamp)
  set_field(record, "host", host)

  local program, pid, message = rest:match("^([%w_%.%-/]+)%[(%d+)%]:%s*(.*)$")
  if not program then
    program, message = rest:match("^([%w_%.%-/]+):%s*(.*)$")
  end
  if program then
    set_source(record, program)
    if pid then set_field(record, "pid", pid) end
    record.message = message
  else
    record.message = rest
  end
  local word = record.message:match("^(%a+)")
  set_level(record, level.of(word), word)
  return true
end

parsers.syslog = function(line)
  local record = record_of(line)
  traditional(line, record)
  return record
end

--- systemd writes `Mar 01 10:00:00` where traditional syslog writes
--- `Mar  1`. Same shape otherwise, and the same parser reads both.
parsers.journal = function(line)
  local record = record_of(line)
  traditional(line, record)
  return record
end

parsers.rfc5424 = function(line)
  local record = record_of(line)
  -- PRI VERSION TIMESTAMP HOSTNAME APP-NAME PROCID MSGID STRUCTURED-DATA MSG,
  -- in that order, with `-` standing in for any field that is absent.
  local priority, stamp, host, app, pid, msgid, rest =
    line:match("^<(%d+)>%d%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(.*)$")
  if not priority then return record end

  set_level(record, level.of_priority(tonumber(priority) or 0))
  set_timestamp(record, stamp)
  set_field(record, "host", host)
  set_source(record, app ~= "-" and app or nil)
  if pid ~= "-" then set_field(record, "pid", pid) end
  if msgid ~= "-" then set_field(record, "msgid", msgid) end
  -- Then the structured data, which is `-` when there is none and a run of
  -- bracketed elements when there is.
  local body = rest
  if body:sub(1, 1) == "-" then
    body = body:gsub("^%-%s*", "")
  else
    while body:match("^%b[]") do body = body:gsub("^%b[]%s*", "") end
  end
  record.message = body
  return record
end

--- A web server writes no level, so the status code is the level. A viewer
--- that cannot see that leaves every 500 the colour of a 200.
local function status_level(status)
  local code = tonumber(status) or 0
  if code >= 500 then return level.ERROR end
  if code >= 400 then return level.WARN end
  return level.INFO
end

parsers.clf = function(line)
  local record = record_of(line)
  local client, stamp, request, status, size =
    line:match('^(%S+)%s+%S+%s+%S+%s+%[([^%]]+)%]%s+"([^"]*)"%s+(%d+)%s+(%S+)')
  if not client then return record end

  set_timestamp(record, stamp)
  set_field(record, "client", client)
  set_field(record, "status", status)
  set_field(record, "size", size)
  set_level(record, status_level(status))

  local method, path, protocol = request:match("^(%S+)%s+(%S+)%s*(.*)$")
  if method then
    set_field(record, "method", method)
    set_field(record, "path", path)
    if protocol ~= "" then set_field(record, "protocol", protocol) end
    record.message = ("%s %s → %s"):format(method, path, status)
  else
    record.message = request
  end
  return record
end

parsers.go = function(line)
  local record = record_of(line)
  local stamp, rest = line:match("^(%d%d%d%d/%d%d/%d%d%s+%d%d:%d%d:%d%d[%.%d]*)%s+(.*)$")
  if not stamp then return record end
  set_timestamp(record, stamp)
  record.message = rest
  local word = rest:match("^(%a+)")
  set_level(record, level.of(word), word)
  return record
end

parsers.python = function(line)
  local record = record_of(line)
  local stamp, name, word, message =
    line:match("^(%d%d%d%d%-%d%d%-%d%d%s+%d%d:%d%d:%d%d[,%.]?%d*)%s+%-%s+(%S+)%s+%-%s+(%a+)%s+%-%s+(.*)$")
  if not stamp then return record end
  set_timestamp(record, stamp)
  set_source(record, name)
  set_level(record, level.of(word), word)
  record.message = message
  return record
end

parsers.java = function(line)
  local record = record_of(line)
  local stamp, thread, word, rest =
    line:match("^(%d%d%d%d%-%d%d%-%d%d%s+%d%d:%d%d:%d%d[,%.]?%d*)%s+%[([^%]]*)%]%s+(%a+)%s+(.*)$")
  if not stamp then return record end
  set_timestamp(record, stamp)
  set_field(record, "thread", thread)
  set_level(record, level.of(word), word)

  local logger, message = rest:match("^(%S+)%s+%-%s+(.*)$")
  if logger then
    set_source(record, logger)
    record.message = message
  else
    record.message = rest
  end
  return record
end

parsers.rails = function(line)
  local record = record_of(line)
  local letter, stamp, pid, word, message =
    line:match("^(%a),%s+%[([^%s%]]+)%s+#(%d+)%]%s*(%a+)%s*%-%-%s*:?%s*(.*)$")
  if not letter then return record end
  set_timestamp(record, stamp)
  set_field(record, "pid", pid)
  set_level(record, level.of(word) or level.of(letter), word ~= "" and word or letter)
  record.message = message
  return record
end

parsers.docker = function(line)
  local record = record_of(line)
  local service, rest = line:match("^([%w_%.%-]+)%s*|%s?(.*)$")
  if not service then return record end
  set_source(record, service)

  -- What follows the prefix is another log line in its own right, so the
  -- inner shape is detected and parsed rather than taken as plain text.
  local inner = M.parse_line(rest, M.detect({ rest }))
  record.message = inner.message
  record.level = inner.level
  record.timestamp = inner.timestamp
  record.flags = bit.bor(record.flags, inner.flags)
  for key, value in pairs(inner.fields) do record.fields[key] = value end
  return record
end

parsers.bracket = function(line)
  local record = record_of(line)
  local groups, rest = {}, line
  while true do
    local inside, tail = rest:match("^%s*%[([^%]]*)%]%s*(.*)$")
    if not inside then break end
    groups[#groups + 1] = inside
    rest = tail
  end
  if #groups == 0 then return record end

  record.message = rest
  for index, inside in ipairs(groups) do
    local found = level.of(inside)
    if found and not M.has(record.flags, M.HAS_LEVEL) then
      set_level(record, found, inside)
    elseif index == 1 and inside:find("%d") then
      set_timestamp(record, inside)
    elseif not M.has(record.flags, M.HAS_SOURCE) then
      set_source(record, inside)
    end
  end
  return record
end

parsers.plain = function(line)
  local record = record_of(line)
  if line:match("^%s+%S") or line:match("^%s*[Cc]aused by") or line:match("^%s*%.%.%.") then
    record.flags = bit.bor(record.flags, M.CONTINUATION)
    return record
  end
  -- A level word anywhere in the line, which is what an unstructured
  -- logger leaves to go on.
  for word in line:gmatch("%a+") do
    local found = level.of(word)
    if found then
      set_level(record, found, word)
      break
    end
  end
  return record
end

-- ---------------------------------------------------------------------------
-- Where the parts of a line are
-- ---------------------------------------------------------------------------

--- The spans a renderer paints: which columns hold the timestamp, the
--- level, the source.
---
--- Found by searching the line for the values the parser already pulled
--- out of it, rather than by the parsers each reporting columns as they
--- go. Thirteen parsers reporting columns is thirteen places to get an
--- off-by-one, and the values came *from* the line, so they are in it.
---
--- Returned sorted and non-overlapping, zero-based and end-exclusive, the
--- way an extmark wants them. Everything not covered is the message.
---
--- @param record table
--- @return {from:number, to:number, kind:string}[]
function M.spans(record)
  local line = record.line or ""
  local found = {}
  local claimed = {}

  --- Claim the first occurrence of `value` that does not overlap a span
  --- already taken: a source called `db` would otherwise match the `db`
  --- inside the timestamp's own text.
  local function claim(value, kind)
    if not value or value == "" then return end
    local from = 1
    while true do
      local start, stop = line:find(value, from, true)
      if not start then return end
      local clear = true
      for _, span in ipairs(claimed) do
        if start <= span.to and span.from <= stop then clear = false end
      end
      if clear then
        local span = { from = start - 1, to = stop, kind = kind }
        found[#found + 1] = span
        claimed[#claimed + 1] = { from = start, to = stop }
        return
      end
      from = start + 1
    end
  end

  claim(record.timestamp, "timestamp")
  claim(record.level_word, "level")
  claim(record.source, "source")

  table.sort(found, function(left, right) return left.from < right.from end)
  return found
end

-- ---------------------------------------------------------------------------
-- Detection
-- ---------------------------------------------------------------------------

--- Tried in this order. Earlier is more specific: every logfmt line is
--- also plain text, and every journal line is also traditional syslog.
M.FORMATS = {
  "json", "rfc5424", "clf", "rails", "python", "java",
  "journal", "syslog", "go", "docker", "bracket", "logfmt",
}

--- Does this line look like `name`? Cheap and specific: the point is to
--- vote, not to parse.
local SHAPES = {
  json = function(line) return line:match("^%s*{") ~= nil and line:match("}%s*$") ~= nil end,
  rfc5424 = function(line) return line:match("^<%d+>%d%s") ~= nil end,
  clf = function(line) return line:match('^%S+%s+%S+%s+%S+%s+%[[^%]]+%]%s+"') ~= nil end,
  rails = function(line) return line:match("^%a,%s+%[[^%]]+%]") ~= nil end,
  python = function(line)
    return line:match("^%d%d%d%d%-%d%d%-%d%d%s+[%d:,%.]+%s+%-%s+%S+%s+%-%s+%a+%s+%-%s") ~= nil
  end,
  java = function(line)
    return line:match("^%d%d%d%d%-%d%d%-%d%d%s+[%d:,%.]+%s+%[[^%]]*%]%s+%a+%s") ~= nil
  end,
  journal = function(line) return line:match("^%a%a%a%s%d%d%s%d%d:%d%d:%d%d%s") ~= nil end,
  syslog = function(line) return line:match("^%a%a%a%s+%d+%s+%d%d:%d%d:%d%d%s") ~= nil end,
  go = function(line) return line:match("^%d%d%d%d/%d%d/%d%d%s+%d%d:%d%d:%d%d") ~= nil end,
  docker = function(line) return line:match("^[%w_%.%-]+%s*|%s") ~= nil end,
  bracket = function(line) return line:match("^%s*%[[^%]]*%]") ~= nil end,
  logfmt = function(line) return line:match("^[%w_%.%-@]+=") ~= nil end,
}

--- A line worth voting: not blank, not a stack-trace continuation.
local function votes(line)
  return line ~= "" and not line:match("^%s") and not line:match("^%s*$")
end

--- Which format these lines are.
---
--- @param lines string[]
--- @param opts table|nil  { sample }
--- @return string name, number examined
function M.detect(lines, opts)
  local limit = (opts or {}).sample or M.SAMPLE
  local tally = {}
  local examined, counted = 0, 0

  for _, raw in ipairs(lines) do
    if counted >= limit then break end
    examined = examined + 1
    local line = M.strip(raw)
    if votes(line) then
      counted = counted + 1
      for _, name in ipairs(M.FORMATS) do
        if SHAPES[name](line) then
          tally[name] = (tally[name] or 0) + 1
          break
        end
      end
    end
  end

  local best, best_count = "plain", 0
  for _, name in ipairs(M.FORMATS) do
    local count = tally[name] or 0
    if count > best_count then best, best_count = name, count end
  end
  -- A single stray match is not a format. Half the sample is.
  if counted > 0 and best_count * 2 < counted then best = "plain" end
  return best, examined
end

--- Lines that must vote before text with no log name is called a log.
M.LOG_MINIMUM = 3

--- Whether text with no log name or filetype is a log anyway: a log shape,
--- at least `LOG_MINIMUM` lines of it, and half of those stamped with a time
--- or a level. The shape alone is not enough: `.env` settings are logfmt's,
--- INI sections are bracketed, and JSON data is JSON lines.
--- @param lines string[]
--- @return boolean
function M.looks_like_log(lines)
  local name = M.detect(lines)
  if name == "plain" then return false end
  local voted, stamped = 0, 0
  for _, raw in ipairs(lines) do
    if voted >= M.SAMPLE then break end
    local line = M.strip(raw)
    if votes(line) then
      voted = voted + 1
      local flags = M.parse_line(line, name).flags
      if M.has(flags, M.HAS_TIMESTAMP) or M.has(flags, M.HAS_LEVEL) then stamped = stamped + 1 end
    end
  end
  return voted >= M.LOG_MINIMUM and stamped * 2 >= voted
end

-- ---------------------------------------------------------------------------
-- Parsing
-- ---------------------------------------------------------------------------

--- Read one line as `name`.
--- @param line string
--- @param name string|nil
--- @return table
function M.parse_line(line, name)
  local cleaned = M.strip(line or "")
  local parser = parsers[name or "plain"] or parsers.plain
  local record = parser(cleaned)

  -- A structured log is not uniformly structured. A JSON log has a crash
  -- dump in it, a logfmt log has a line the supervisor wrote, and the
  -- chosen parser gets nothing out of either. Falling back to plain text
  -- at least reads the level word out of it, which is the difference
  -- between that line being filtered with its neighbours and vanishing.
  if record.flags == 0 and name ~= "plain" and cleaned ~= "" then
    record = parsers.plain(cleaned)

    -- And if plain text finds nothing either, it is spill from the line
    -- above. In a log where every real line matches one shape, a line
    -- that matches nothing is the rest of the previous one — which is
    -- most of a stack trace, and `Traceback (most recent call last):` is
    -- not indented, so indentation alone would miss the line that says
    -- what the trace is.
    if record.flags == 0 then
      record.flags = bit.bor(record.flags, M.CONTINUATION)
    end
  end

  -- Whatever the format, an indented line that produced nothing is the
  -- continuation of the one above it.
  if record.level == level.UNKNOWN and cleaned:match("^%s+%S") then
    record.flags = bit.bor(record.flags, M.CONTINUATION)
  end
  record.line = line
  return record
end

--- In a plain log where most lines carry a level, a line that carries none
--- is the rest of the record above it — `java.net.SocketTimeoutException:
--- Read timed out`, `Traceback (most recent call last):`, `ValueError: bad`,
--- all flush left, which indentation alone never caught. A log where most
--- lines have no level (a build log, a transcript) is left line by line,
--- and a blank line or a line with nothing above it is never spill.
--- Marks `records` in place; they are this parse's own.
--- @param records table[]
local function fold_spill(records)
  local levelled, candidates = 0, 0
  for _, record in ipairs(records) do
    if record.line ~= "" and not M.has(record.flags, M.CONTINUATION) then
      candidates = candidates + 1
      if M.has(record.flags, M.HAS_LEVEL) then levelled = levelled + 1 end
    end
  end
  if candidates == 0 or levelled * 2 <= candidates then return end

  local seen_record = false
  for _, record in ipairs(records) do
    if record.line:match("^%s*$") then
      -- Blank: neither a record nor spill, and it does not end the one above.
    elseif M.has(record.flags, M.HAS_LEVEL) then
      seen_record = true
    elseif seen_record and not M.has(record.flags, M.CONTINUATION) then
      record.flags = bit.bor(record.flags, M.CONTINUATION)
    end
  end
end

--- Read every line.
--- @param lines string[]
--- @param opts table|nil  { format, sample }
--- @return table  { format, records }
function M.parse(lines, opts)
  opts = opts or {}
  local name = opts.format or M.detect(lines, opts)
  local records = {}
  for number, line in ipairs(lines) do
    local record = M.parse_line(line, name)
    record.number = number
    records[number] = record
  end
  if name == "plain" then fold_spill(records) end
  return { format = name, records = records }
end

return M
