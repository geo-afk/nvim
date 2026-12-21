--- The parts of a log message a reader scans for.
---
--- `log.format` finds the frame of a line — its timestamp, level and source.
--- What the line *says* is in the message, and the facts there are always
--- the same few kinds whatever wrote them: how long something took, which
--- request or object, where (a path, a URL, an address), what came back (a
--- status, a value). Painted the line's colour they have to be read for;
--- painted as what they are, the eye lands on them.
---
--- Format-blind on purpose (the tailspin approach): a duration is a duration
--- in JSON, in logfmt and in a Java stack trace, and a reader should not
--- need a parser for a logger nobody has taught this about.
---
--- The rule held throughout (test/log_tokens_spec.lua): a span is painted
--- only when the text *is* the thing. The `3` of `worker-3` is part of a
--- name, `256` in `sha256` is part of a word, `5m` in `5mb` is not five
--- minutes. A highlighter that colours every digit teaches its reader to
--- ignore colour.
---
--- One linear pass: from each place a token can start, the matchers that
--- can start with that byte are tried, each anchored there, and the scan
--- resumes after whatever matched — or after the word, when nothing did.
--- No pattern is ever searched for unanchored, so a 64 KiB line costs what
--- 64 KiB of reading costs (the O(n²) trap in the parser notes).
---
--- Spans are bytes, zero-based, end-exclusive — what an extmark wants — and
--- never fall inside a UTF-8 character.
---
--- Pure: a line in, spans out.
local M = {}

-- ---------------------------------------------------------------------------
-- Bytes
-- ---------------------------------------------------------------------------

local function is_word(byte)
  return byte ~= nil and (
    (byte >= 48 and byte <= 57) or (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or byte == 95)
end

local function is_digit(byte)
  return byte ~= nil and byte >= 48 and byte <= 57
end

local function is_hex_letter(byte)
  return byte ~= nil and ((byte >= 65 and byte <= 70) or (byte >= 97 and byte <= 102))
end

local QUOTE, APOSTROPHE, SLASH, TILDE, DOT, MINUS, ESC, COLON =
  34, 39, 47, 126, 46, 45, 27, 58

-- ---------------------------------------------------------------------------
-- Vocabularies
-- ---------------------------------------------------------------------------

local CONSTANTS = { ["true"] = true, ["false"] = true, null = true, ["nil"] = true, None = true,
  undefined = true, NULL = true, TRUE = true, FALSE = true, True = true, False = true }

local METHODS = { GET = true, POST = true, PUT = true, DELETE = true, PATCH = true, HEAD = true,
  OPTIONS = true, CONNECT = true, TRACE = true }

--- Keys whose value is an HTTP status.
local STATUS_KEYS = { status = true, status_code = true, statuscode = true, code = true,
  http_status = true, ["http.status_code"] = true, response_code = true }

--- Longest first: `ms` before `m`, `min` before `m`.
local UNITS = { "ms", "\u{00b5}s", "us", "ns", "min", "s", "m", "h" }

--- Sizes, as loggers write them. Case matters: `mb` is not a unit anyone
--- means, and `5mb` stays a word like any other.
local SIZE_UNITS = { "KiB", "MiB", "GiB", "TiB", "kB", "KB", "MB", "GB", "TB", "B", " bytes" }

local STATUS_KIND = { "status_ok", "status_ok", "status_redirect", "status_client", "status_server" }

local function status_kind(text)
  local code = tonumber(text)
  if not code or code < 100 or code > 599 then return nil end
  return STATUS_KIND[math.floor(code / 100)]
end

-- ---------------------------------------------------------------------------
-- Matchers: each tries at `at` (1-based) and returns the inclusive end
-- ---------------------------------------------------------------------------

--- An unsigned decimal at `at`: `12`, `0.75` — never a trailing dot.
local function decimal_end(line, at)
  local _, stop = line:find("^%d+%.%d+", at)
  if stop then return stop end
  _, stop = line:find("^%d+", at)
  return stop
end

local function uuid_end(line, at)
  local _, stop = line:find("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x", at)
  if stop and not is_word(line:byte(stop + 1)) then return stop end
end

--- `0x7ff…`, or a run of eight or more hex digits holding both a digit and a
--- letter: a hash, a request id, a commit. All digits is a number; all
--- letters is a word that happens to be hex (`deadbeef`, `facade`).
local function hex_end(line, at)
  local _, stop = line:find("^0[xX]%x+", at)
  if stop and not is_word(line:byte(stop + 1)) then return stop end
  _, stop = line:find("^%x+", at)
  if not stop or stop - at + 1 < 8 or is_word(line:byte(stop + 1)) then return nil end
  local text = line:sub(at, stop)
  if text:find("%d") and text:find("%a") then return stop end
end

local function ip_end(line, at)
  local _, stop, a, b, c, d = line:find("^(%d+)%.(%d+)%.(%d+)%.(%d+)", at)
  if not stop then return nil end
  for _, part in ipairs({ a, b, c, d }) do
    if #part > 3 or tonumber(part) > 255 then return nil end
  end
  local _, port = line:find("^:%d+", stop + 1)
  stop = port or stop
  if is_word(line:byte(stop + 1)) or line:byte(stop + 1) == DOT then return nil end
  return stop
end

--- A number with one of `units` straight after it: `272ms`, `1.5s`,
--- `830µs`; `412MB`, `2GiB`, `512 bytes`. The unit must end the word, so
--- `5mb` is neither.
local function quantity_end(line, at, units)
  local stop = decimal_end(line, at)
  if not stop then return nil end
  for _, unit in ipairs(units) do
    if line:sub(stop + 1, stop + #unit) == unit and not is_word(line:byte(stop + #unit + 1)) then
      return stop + #unit
    end
  end
end

local function url_end(line, at)
  local _, stop = line:find("^%a[%w+%.%-]+://[^%s\"'<>]+", at)
  return stop
end

--- An absolute path (`/var/log/app.log`, `/health` — a `/` glued to a word,
--- as in `3/4` or `and/or`, is not one), a path from home or from here, or a
--- file and its line (`Pool.java:101`).
local function path_end(line, at)
  local byte = line:byte(at)
  local stop
  if byte == SLASH then
    _, stop = line:find("^/[%w%._%-@+][%w%._%-@+/]*", at)
  elseif byte == TILDE then
    _, stop = line:find("^~/[%w%._%-@+/]+", at)
  elseif byte == DOT then
    _, stop = line:find("^%.%.?/[%w%._%-@+/]+", at)
  else
    _, stop = line:find("^[%w_%-]+%.%a%w*:%d+", at)
  end
  if stop and not is_word(line:byte(stop + 1)) then return stop end
end

--- A quoted string, closed on this line. An apostrophe must open at a word
--- boundary and close before one, or `don't stop` would be a string.
local function string_end(line, at)
  local quote = line:byte(at)
  local stop = line:find(string.char(quote), at + 1, true)
  if not stop then return nil end
  if quote == APOSTROPHE and is_word(line:byte(stop + 1)) then return nil end
  return stop
end

-- ---------------------------------------------------------------------------
-- The scan
-- ---------------------------------------------------------------------------

--- @param line string
--- @return {from:number, to:number, kind:string}[]
function M.spans(line)
  local spans = {}
  local length = #line
  local position = 1

  -- What the last token said about the next: the value of `status=` is a
  -- status, and so is the bare number after a request line.
  local status_at = nil -- the byte where a status value would start
  local http = false -- a method or request has been seen; the next 3-digit number is its status

  local function add(from, to, kind)
    spans[#spans + 1] = { from = from - 1, to = to, kind = kind }
    position = to + 1
  end

  local function skip_word(at)
    local stop = line:find("[^%w_]", at)
    position = stop or length + 1
  end

  while position <= length do
    local at = line:find("[%w\"'/~%.%-\27]", position)
    if not at then break end
    position = at
    local byte = line:byte(at)
    local before = line:byte(at - 1)
    local boundary = not is_word(before)
    local matched = false

    if byte == ESC then
      -- A colour a program wrote into its own output: not text, not a token.
      local _, stop = line:find("^\27%[[%d;:?]*[%a@]", at)
      position = (stop or at) + 1
      matched = true
    elseif byte == QUOTE or byte == APOSTROPHE then
      local stop = boundary and string_end(line, at)
      if stop then
        local after = line:byte(stop + 1)
        if byte == QUOTE and after == COLON then
          local key = line:sub(at + 1, stop - 1):lower()
          add(at, stop, "key")
          if STATUS_KEYS[key] then status_at = stop + 2 end
        else
          if line:find("^\"%u+ ", at) and METHODS[line:match("^\"(%u+) ", at)] then http = true end
          add(at, stop, "string")
        end
        matched = true
      end
    elseif byte == SLASH or byte == TILDE or byte == DOT then
      local stop = boundary and path_end(line, at)
      if stop then
        add(at, stop, "path")
        matched = true
      end
    elseif is_digit(byte) or (byte == MINUS and is_digit(line:byte(at + 1))) then
      -- A digit glued to a name (`worker-3`, `v1.2`, `sha256`) belongs to it.
      local glued = not boundary or before == MINUS or before == DOT
      if not glued then
        local start = byte == MINUS and at + 1 or at
        local stop
        if byte ~= MINUS then
          stop = uuid_end(line, at)
          if stop then
            add(at, stop, "id")
            matched = true
          end
          if not matched then
            stop = ip_end(line, at)
            if stop then
              add(at, stop, "ip")
              matched = true
            end
          end
          if not matched then
            stop = hex_end(line, at)
            if stop then
              add(at, stop, "id")
              matched = true
            end
          end
        end
        if not matched then
          stop = quantity_end(line, start, UNITS)
          if stop then
            add(at, stop, "duration")
            matched = true
          end
        end
        if not matched then
          stop = quantity_end(line, start, SIZE_UNITS)
          if stop then
            add(at, stop, "size")
            matched = true
          end
        end
        if not matched then
          stop = decimal_end(line, start)
          if stop and not is_word(line:byte(stop + 1)) then
            local text = line:sub(at, stop)
            local status = (status_at == at or http) and #text == 3 and status_kind(text)
            if status then http = false end
            add(at, stop, status or "number")
            matched = true
          end
        end
      end
    elseif boundary and (is_hex_letter(byte) or is_word(byte)) then
      local stop = is_hex_letter(byte) and (uuid_end(line, at) or hex_end(line, at))
      if stop then
        add(at, stop, "id")
        matched = true
      end
      if not matched then
        stop = url_end(line, at)
        if stop then
          add(at, stop, "url")
          matched = true
        end
      end
      if not matched then
        local _, key_end = line:find("^[%a_][%w_%.%-]*=", at)
        if key_end then
          local key = line:sub(at, key_end - 1)
          add(at, key_end - 1, "key")
          position = key_end + 1
          if STATUS_KEYS[key:lower()] then status_at = key_end + 1 end
          matched = true
        end
      end
      if not matched then
        stop = path_end(line, at)
        if stop then
          add(at, stop, "path")
          matched = true
        end
      end
      if not matched then
        local word_stop = (line:find("[^%w_]", at) or length + 1) - 1
        local word = line:sub(at, word_stop)
        if CONSTANTS[word] then
          add(at, word_stop, "constant")
          matched = true
        elseif METHODS[word] and line:byte(word_stop + 1) == 32 then
          add(at, word_stop, "method")
          http = true
          matched = true
        end
      end
    end

    if not matched then
      if is_word(byte) then skip_word(at) else position = at + 1 end
    end
  end
  return spans
end

--- The token under byte `column` (zero-based) of `line`, if any.
--- @param line string
--- @param column number
--- @return {from:number, to:number, kind:string}|nil
function M.at(line, column)
  for _, span in ipairs(M.spans(line)) do
    if span.from > column then return nil end
    if column < span.to then return span end
  end
  return nil
end

return M
