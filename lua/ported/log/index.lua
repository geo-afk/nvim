--- A log read as it grows.
---
--- `log.format.parse` reads a whole log at once and keeps a table per line:
--- right for a panel, wrong for a log that is still being written or is a
--- million lines long. Every new line would mean reading every old one
--- again, and a million tables is most of a gigabyte. This is the same
--- reading done one append at a time, kept as one number per row.
---
--- It is held to one law (test/log_index_spec.lua): appending a log in any
--- number of pieces reads every row exactly as `format.parse` reads the
--- whole. Two things make that harder than a loop:
---
---   * The format is voted on over the first `format.SAMPLE` lines that
---     vote. Until that many have arrived the vote can change, and when it
---     does the rows already read are read again in the new format.
---   * In a plain log a line with no level is the tail of the record above
---     — but only when most lines carry a level, which is a fact about the
---     whole log. So each such row remembers that it *could* be a tail, and
---     whether it *is* one is answered from two running counts when asked.
---     The answer can flip as the log grows, without touching a row.
---
--- `append` says which rows are new and whether rows before them were read
--- again, so a painter repaints the new rows, or all of them.
---
--- Pure: lines in, numbers out. The text stays in the buffer.
local bit = require("bit")
local format = require("ported.log.format")
local level = require("ported.log.level")

local M = {}

-- One number per row: the level in the low byte, the format's flags in the
-- next, and two bits of this module's own above them.
local FLAGS_SHIFT = 8
local FLAGS_MASK = 0xFF
local BLANK = 0x10000 -- only whitespace: neither a record nor a tail
local TAIL = 0x20000 -- a plain line with no level, after a record: maybe a tail

--- Levels that make a row a problem: what `]e` and `]w` move between.
local PROBLEMS = bit.bor(level.WARN, level.ERROR, level.FATAL)

--- @param opts table|nil  { format = name } to skip the vote
--- @return table
function M.new(opts)
  local state = { fixed = opts and opts.format or nil }
  M.reset(state)
  return state
end

--- Forget every row: the file was truncated or replaced.
--- @param state table
function M.reset(state)
  state.n = 0
  state.rows = {}
  state.problems = {}
  state.counts = {}
  state.format = state.fixed
  state.final = state.fixed ~= nil
  state.sample = state.fixed == nil and {} or nil
  state.votes = 0
  -- Plain-log tails: the two counts that decide it, whether a record has
  -- been seen yet, and how many rows are waiting on the answer.
  state.candidates = 0
  state.levelled = 0
  state.seen_record = false
  state.tails = 0
end

--- Does a line take part in the format vote? `format.detect`'s rule.
local function votes(line)
  local cleaned = format.strip(line)
  return cleaned ~= "" and not cleaned:match("^%s")
end

local function tails_join(state)
  return state.candidates > 0 and state.levelled * 2 > state.candidates
end

local function add(state, line)
  local record = format.parse_line(line, state.format)
  local n = state.n + 1
  state.n = n

  local flags, one = record.flags, record.level
  local extra = 0
  local blank = line:match("^%s*$") ~= nil
  if blank then extra = BLANK end

  if state.format == "plain" then
    -- `format.parse`'s fold_spill, one row at a time.
    if line ~= "" and not format.has(flags, format.CONTINUATION) then
      state.candidates = state.candidates + 1
      if format.has(flags, format.HAS_LEVEL) then state.levelled = state.levelled + 1 end
    end
    if blank then
      -- Neither a record nor a tail, and it does not end the one above.
    elseif format.has(flags, format.HAS_LEVEL) then
      state.seen_record = true
    elseif state.seen_record and not format.has(flags, format.CONTINUATION) then
      extra = bit.bor(extra, TAIL)
      state.tails = state.tails + 1
    end
  end

  state.rows[n] = bit.bor(one, bit.lshift(flags, FLAGS_SHIFT), extra)
  state.counts[one] = (state.counts[one] or 0) + 1
  if bit.band(one, PROBLEMS) ~= 0 then state.problems[#state.problems + 1] = n end
end

local function clear_rows(state)
  local sample, fixed, final, votes_seen = state.sample, state.fixed, state.final, state.votes
  local name = state.format
  M.reset(state)
  state.sample, state.final, state.votes, state.format, state.fixed = sample, final, votes_seen, name, fixed
end

--- Read more lines.
---
--- @param state table
--- @param lines string[]
--- @return number first   the first new row
--- @return number last    the last new row (less than `first` when none)
--- @return boolean reread rows before `first` were read again
function M.append(state, lines)
  local first = state.n + 1
  local reread = false
  local was_joining, had_tails = tails_join(state), state.tails > 0
  local next_line = 1

  if not state.final then
    -- Feed the vote until it is decided; the lines after that are read in
    -- whatever it decided.
    local sample = state.sample
    local from = #sample + 1
    while next_line <= #lines and state.votes < format.SAMPLE do
      local line = lines[next_line]
      sample[#sample + 1] = line
      if votes(line) then state.votes = state.votes + 1 end
      next_line = next_line + 1
    end
    if state.votes >= format.SAMPLE then state.final = true end

    -- Over exactly the lines a whole parse would vote over: every one so
    -- far until the sample is full, and `detect` stops at the same vote.
    local name = format.detect(sample)
    if name ~= state.format then
      reread = state.n > 0
      state.format = name
      clear_rows(state)
      for row = 1, #sample do add(state, sample[row]) end
    else
      for row = from, #sample do add(state, sample[row]) end
    end
    if state.final then state.sample = nil end
  end

  for row = next_line, #lines do add(state, lines[row]) end

  if not reread and had_tails and was_joining ~= tails_join(state) then reread = true end
  return first, state.n, reread
end

-- ---------------------------------------------------------------------------
-- Reading rows back
-- ---------------------------------------------------------------------------

--- @param state table
--- @return number
function M.count(state)
  return state.n
end

--- @param state table
--- @param row number  1-based
--- @return number|nil
function M.level(state, row)
  local packed = state.rows[row]
  return packed and bit.band(packed, 0xFF) or nil
end

--- The row's flags as `format.parse` would give them, tails included.
--- @param state table
--- @param row number
--- @return number|nil
function M.flags(state, row)
  local packed = state.rows[row]
  if not packed then return nil end
  local flags = bit.band(bit.rshift(packed, FLAGS_SHIFT), FLAGS_MASK)
  if bit.band(packed, TAIL) ~= 0 and tails_join(state) then
    flags = bit.bor(flags, format.CONTINUATION)
  end
  return flags
end

--- Does this row start a record: not blank, not the tail of the one above?
--- @param state table
--- @param row number
--- @return boolean
function M.starts_record(state, row)
  local packed = state.rows[row]
  if not packed or bit.band(packed, BLANK) ~= 0 then return false end
  return not format.has(M.flags(state, row), format.CONTINUATION)
end

--- How many rows at each level.
--- @param state table
--- @return table<number, number>
function M.counts(state)
  return state.counts
end

--- The position in `problems` of the first problem row after `row`.
local function first_after(problems, row)
  local low, high = 1, #problems + 1
  while low < high do
    local middle = math.floor((low + high) / 2)
    if problems[middle] <= row then low = middle + 1 else high = middle end
  end
  return low
end

--- The problem rows from `first` to `last` (1-based, both included),
--- ascending. What a window of fifty rows asks of a log with a hundred
--- thousand errors in it: found by halving, not by walking.
--- @param state table
--- @param first number
--- @param last number
--- @return number[]
function M.problems_between(state, first, last)
  local problems, found = state.problems, {}
  local position = first_after(problems, first - 1)
  while problems[position] and problems[position] <= last do
    found[#found + 1] = problems[position]
    position = position + 1
  end
  return found
end

--- The next row, `step` 1 or -1 away from `row`, whose level is in `mask`
--- and is a warning or worse.
--- @param state table
--- @param row number
--- @param step number
--- @param mask number
--- @return number|nil
function M.next_problem(state, row, step, mask)
  local problems = state.problems
  local low = first_after(problems, row)
  local position = step > 0 and low or low - 1
  if step < 0 and problems[position] == row then position = position - 1 end
  while problems[position] do
    local candidate = problems[position]
    if level.matches(mask, bit.band(state.rows[candidate], 0xFF)) then return candidate end
    position = position + step
  end
  return nil
end

--- The next row that starts a record, `step` 1 or -1 away from `row`.
--- @param state table
--- @param row number
--- @param step number
--- @return number|nil
function M.next_record(state, row, step)
  local candidate = row + step
  while candidate >= 1 and candidate <= state.n do
    if M.starts_record(state, candidate) then return candidate end
    candidate = candidate + step
  end
  return nil
end

return M
