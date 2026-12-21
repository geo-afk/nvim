--- What a log is actually saying.
---
--- Ten thousand lines are not ten thousand facts. They are a few dozen
--- things that happened, most of them many times, with a different id or
--- duration or address each time. Collapsing them into their *templates*
--- is the single most useful thing a log viewer does: forty thousand lines
--- become thirty patterns, and the one that happened once becomes visible
--- for the first time.
---
--- The filter index is bitsets over line numbers. "Errors from the
--- database" is then an intersection — one `band` per thirty-two lines
--- rather than a comparison per line — and the masks the levels already
--- are compose into it directly.
---
--- Pure: records in, plain tables out.
local bit = require("bit")
local bitset = require("ported.utils.bitset")
local format = require("ported.log.format")
local level = require("ported.log.level")

local M = {}

--- How long a template is allowed to get. A pathological line — a base64
--- blob, a whole SQL statement — would otherwise become its own key and
--- its own cluster, which is the opposite of clustering.
M.MAX_TEMPLATE = 160

-- ---------------------------------------------------------------------------
-- Templates
-- ---------------------------------------------------------------------------

--- The substitutions, in order. Order matters: an address has digits in it
--- and a path has slashes, so the specific shapes have to go before the
--- general ones or `10.0.0.1` becomes `<n>.<n>.<n>.<n>`.
local RULES = {
  { "%f[%w][%w%._%%%+%-]+@[%w%.%-]+%.%a%a+", "<email>" },
  { "%f[%w]%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x%f[%W]", "<uuid>" },
  { "%d%d%d%d%-%d%d%-%d%dT[%d:%.]+Z?", "<time>" },
  { "%d%d%d%d%-%d%d%-%d%d[ T][%d:,%.]+", "<time>" },
  { "%d%d:%d%d:%d%d[%.,]?%d*", "<time>" },
  { "%f[%w]%d+%.%d+%.%d+%.%d+%f[%W]", "<ip>" },
  { "%f[%w]0[xX]%x+", "<hex>" },
  { "%f[%w]%x%x%x%x%x%x%x%x+%f[%W]", "<hex>" },
  { "%f[%S][~%.]?/[%w%._%-/%+]+", "<path>" },
  -- No frontier after the digits: `93ms` is a duration and `retry 1 of 5`
  -- is two counts, and requiring a non-word character to follow would
  -- leave the first of those alone. The frontier *before* them is what
  -- keeps `sda1` from becoming `sda<n>`.
  { "%f[%w]%-?%d+%.%d+", "<n>" },
  { "%f[%w]%-?%d+", "<n>" },
  -- Quoted runs last, and only when nothing inside has already been
  -- replaced: `"bob@example.com"` is more useful as `"<email>"` than as
  -- `"<str>"`, so the specific rules get first refusal.
  { '"[^"<>]*"', '"<str>"' },
  { "'[^'<>]*'", "'<str>'" },
}

--- The shape of a message, with everything that varies replaced.
---
--- Two lines that differ only in an id, a duration or an address are one
--- thing that happened twice, and this is what makes them equal.
--- @param message string
--- @return string
function M.template(message)
  local shape = message or ""
  for _, rule in ipairs(RULES) do
    shape = shape:gsub(rule[1], rule[2])
  end
  -- Runs of whitespace differ between two copies of the same event more
  -- often than they mean anything.
  shape = vim.trim((shape:gsub("%s+", " ")))
  -- The ellipsis is three bytes, so the cut has to leave room for it or
  -- the bound is not a bound.
  if #shape > M.MAX_TEMPLATE then shape = shape:sub(1, M.MAX_TEMPLATE - 3) .. "\u{2026}" end
  return shape
end

-- ---------------------------------------------------------------------------
-- Clustering
-- ---------------------------------------------------------------------------

--- Group the records by what happened, commonest first.
---
--- A continuation line is folded into the event above it rather than
--- becoming a pattern of its own: a stack trace is four hundred lines of
--- one thing, and letting each frame cluster separately would fill the
--- top forty with `at Service.call(<path>:<n>)`.
---
--- @param records table[]
--- @return {template:string, count:number, levels:number, worst:number,
---          first:number, last:number, lines:table, example:string}[]
function M.cluster(records)
  local total = #records
  local found, order = {}, {}
  local current = nil

  for _, record in ipairs(records) do
    if format.has(record.flags, format.CONTINUATION) and current then
      -- Part of the event above: counted once, but its line belongs to the
      -- cluster so a jump lands on the whole trace.
      bitset.set(current.lines, record.number)
      current.last = record.number
    elseif record.message ~= "" then
      local shape = M.template(record.message)
      local cluster = found[shape]
      if not cluster then
        cluster = {
          template = shape,
          count = 0,
          levels = 0,
          first = record.number,
          last = record.number,
          lines = bitset.new(total),
          example = record.message,
        }
        found[shape] = cluster
        order[#order + 1] = cluster
      end
      cluster.count = cluster.count + 1
      cluster.levels = bit.bor(cluster.levels, record.level)
      cluster.last = record.number
      bitset.set(cluster.lines, record.number)
      current = cluster
    end
  end

  -- `UNKNOWN` sorts after every severity so that it lands at the end of a
  -- list, which means it cannot be used as the starting point of a
  -- worst-so-far comparison: nothing would ever beat it.
  for _, cluster in ipairs(order) do
    local worst = 0
    for _, name in ipairs(level.ORDER) do
      local one = level[name:upper()]
      if one ~= level.UNKNOWN
        and level.matches(cluster.levels, one)
        and level.severity(one) > level.severity(worst)
      then
        worst = one
      end
    end
    cluster.worst = worst ~= 0 and worst or level.UNKNOWN
  end

  table.sort(order, function(left, right)
    if left.count ~= right.count then return left.count > right.count end
    return left.first < right.first
  end)
  return order
end

-- ---------------------------------------------------------------------------
-- The index
-- ---------------------------------------------------------------------------

--- Build the filter index: one bitset of line numbers per level.
---
--- Built once for a file and then asked repeatedly, because a filter is
--- typed one character at a time and each keystroke is another question
--- about the same lines.
---
--- @param records table[]
--- @return table  { total, by_level, records }
function M.index(records)
  local total = #records
  local by_level = {}
  for _, name in ipairs(level.ORDER) do
    by_level[level[name:upper()]] = bitset.new(total)
  end

  -- A continuation inherits the level of the event it belongs to, so a
  -- filter that keeps an error keeps the stack trace under it. A filter
  -- that shows the error and hides what it was is worse than no filter.
  local inherited = level.UNKNOWN
  for _, record in ipairs(records) do
    local one = record.level
    if format.has(record.flags, format.CONTINUATION) then
      one = inherited
    else
      inherited = record.level
    end
    local set = by_level[one] or by_level[level.UNKNOWN]
    bitset.set(set, record.number)
  end

  return { total = total, by_level = by_level, records = records }
end

--- The lines matching a level mask, optionally narrowed by text.
---
--- The mask half is a union of the per-level bitsets: one `bor` per
--- thirty-two lines per level, whatever the file size. Only the text half
--- touches the lines themselves, and only the ones the mask already kept.
---
--- @param index table
--- @param mask number
--- @param text string|nil
--- @return table  a bitset over line numbers
function M.select(index, mask, text)
  local chosen = bitset.new(index.total)
  for _, name in ipairs(level.ORDER) do
    local one = level[name:upper()]
    if level.matches(mask, one) then
      bitset.union(chosen, index.by_level[one])
    end
  end

  if not text or text == "" then return chosen end

  local wanted = text:lower()
  local narrowed = bitset.new(index.total)
  for number in bitset.each(chosen) do
    local record = index.records[number]
    if record and record.line:lower():find(wanted, 1, true) then
      bitset.set(narrowed, number)
    end
  end
  return narrowed
end

-- ---------------------------------------------------------------------------
-- The matrix
-- ---------------------------------------------------------------------------

--- Which component produces which severity.
---
--- The questions asked of it are always a row or a column: "what does the
--- database do" is a row, "who is producing the errors" is a column.
---
--- @param records table[]
--- @return table  { sources, counts, totals }
function M.matrix(records)
  local counts, totals, seen = {}, {}, {}
  for _, record in ipairs(records) do
    local source = record.source
    if source then
      if not counts[source] then
        counts[source] = {}
        seen[#seen + 1] = source
      end
      counts[source][record.level] = (counts[source][record.level] or 0) + 1
      totals[source] = (totals[source] or 0) + 1
    end
  end
  table.sort(seen)
  return { sources = seen, counts = counts, totals = totals }
end

--- The sources that produced anything in `mask` — a column of the matrix.
--- @param matrix table
--- @param mask number
--- @return string[]  sorted
function M.sources_at(matrix, mask)
  local found = {}
  for _, source in ipairs(matrix.sources) do
    for one, count in pairs(matrix.counts[source]) do
      if count > 0 and level.matches(mask, one) then
        found[#found + 1] = source
        break
      end
    end
  end
  table.sort(found)
  return found
end

-- ---------------------------------------------------------------------------
-- Shape
-- ---------------------------------------------------------------------------

--- Counts per equal-sized bucket of lines.
---
--- Buckets of lines rather than of time, deliberately: half the formats
--- here carry no parseable timestamp at all, and a log is read in the
--- order it was written. Two hundred errors spread evenly and two hundred
--- in one burst look different either way, which is the question.
---
--- @param records table[]
--- @param buckets number
--- @return {total:number, errors:number, warnings:number, from:number, to:number}[]
function M.histogram(records, buckets)
  local total = #records
  if total == 0 or (buckets or 0) < 1 then return {} end

  local size = math.ceil(total / buckets)
  local out = {}
  for index = 1, buckets do
    out[index] = {
      total = 0, errors = 0, warnings = 0,
      from = (index - 1) * size + 1,
      to = math.min(index * size, total),
    }
  end

  local bad = level.at_least(level.ERROR)
  for _, record in ipairs(records) do
    local which = math.min(buckets, math.floor((record.number - 1) / size) + 1)
    local bucket = out[which]
    bucket.total = bucket.total + 1
    if level.matches(bad, record.level) then
      bucket.errors = bucket.errors + 1
    elseif level.matches(record.level, level.WARN) then
      bucket.warnings = bucket.warnings + 1
    end
  end
  return out
end

--- Everything at a glance.
--- @param records table[]
--- @return table
function M.summary(records)
  local by_level = {}
  local worst = 0
  for _, record in ipairs(records) do
    by_level[record.level] = (by_level[record.level] or 0) + 1
    if record.level ~= level.UNKNOWN and level.severity(record.level) > level.severity(worst) then
      worst = record.level
    end
  end
  if worst == 0 then worst = level.UNKNOWN end

  local matrix = M.matrix(records)
  return {
    lines = #records,
    by_level = by_level,
    patterns = #M.cluster(records),
    sources = #matrix.sources,
    worst = worst,
  }
end

return M
