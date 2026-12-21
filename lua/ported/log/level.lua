--- Severity as bits.
---
--- A log viewer's central verb is "show me everything at warning and
--- above", and its central noun is a set of levels. Over strings that is a
--- table lookup per line and a comparison chain per filter; over bits,
--- "warning and above" is a mask built once and one `band` per line for
--- the rest of the file. On a two-hundred-thousand-line log that is the
--- difference between a filter that feels instant and one that does not.
---
--- The other half of the job is that nobody agrees what a level is called.
--- `WARN`, `warning`, `W`, `<4>`, `30` and `Warn` are all the same thing,
--- and a viewer that knows one spelling colours half the file grey.
---
--- Pure: words in, numbers out.
local bit = require("bit")

local M = {}

-- ---------------------------------------------------------------------------
-- The levels
-- ---------------------------------------------------------------------------

M.TRACE = 0x01
M.DEBUG = 0x02
M.INFO = 0x04
M.NOTICE = 0x08
M.WARN = 0x10
M.ERROR = 0x20
M.FATAL = 0x40

--- A line whose level could not be read. Not an absence: it is the second
--- line of a stack trace, or a format nobody has taught this about, and
--- dropping it while filtering is how a viewer loses the exception under
--- the error it belongs to.
M.UNKNOWN = 0x80

--- Least severe first. The order is the encoding: `at_least` relies on the
--- bits ascending with severity.
M.ORDER = { "trace", "debug", "info", "notice", "warn", "error", "fatal", "unknown" }

M.ALL = 0xFF

--- Every level that is a severity. `UNKNOWN` is not one: it says the line
--- could not be read, which is a different fact from how bad it is.
M.SEVERITIES = 0x7F

local NAMES = {
  [M.TRACE] = "TRACE", [M.DEBUG] = "DEBUG", [M.INFO] = "INFO", [M.NOTICE] = "NOTICE",
  [M.WARN] = "WARN", [M.ERROR] = "ERROR", [M.FATAL] = "FATAL", [M.UNKNOWN] = "UNKNOWN",
}

--- How severe a level is, as an ordinal. `UNKNOWN` sorts last because it
--- is not a severity at all and has to go somewhere.
local RANK = {}
for index, name in ipairs(M.ORDER) do RANK[M[name:upper()]] = index end

--- @param mask number  one level
--- @return number
function M.severity(mask)
  return RANK[mask] or 0
end

--- @param mask number  one level
--- @return string
function M.name(mask)
  return NAMES[mask] or "UNKNOWN"
end

-- ---------------------------------------------------------------------------
-- Reading a level out of a word
-- ---------------------------------------------------------------------------

--- Every spelling seen in the wild, lowercased. Worth being generous: the
--- cost of an extra entry is one table slot, and the cost of a missing one
--- is a whole logger's output reading as unclassified.
local WORDS = {
  trace = M.TRACE, trc = M.TRACE, verbose = M.TRACE, vrb = M.TRACE, v = M.TRACE,
  debug = M.DEBUG, dbg = M.DEBUG, d = M.DEBUG, fine = M.DEBUG, finer = M.DEBUG,
  info = M.INFO, inf = M.INFO, i = M.INFO, information = M.INFO, log = M.INFO,
  notice = M.NOTICE, note = M.NOTICE, n = M.NOTICE,
  warn = M.WARN, warning = M.WARN, wrn = M.WARN, w = M.WARN,
  error = M.ERROR, err = M.ERROR, e = M.ERROR, severe = M.ERROR,
  critical = M.ERROR, crit = M.ERROR, alert = M.ERROR, exception = M.ERROR,
  fatal = M.FATAL, panic = M.FATAL, emerg = M.FATAL, emergency = M.FATAL, f = M.FATAL,
}

--- Numeric levels, as Python, Java and Serilog write them. They count the
--- opposite way to syslog: larger is worse.
local NUMBERS = {
  [0] = M.TRACE, [5] = M.TRACE,
  [10] = M.DEBUG, [20] = M.INFO, [25] = M.NOTICE,
  [30] = M.WARN, [40] = M.ERROR, [50] = M.FATAL, [60] = M.FATAL,
}

--- The level a word names, or nil.
--- @param word string|nil
--- @return number|nil
function M.of(word)
  if not word or word == "" then return nil end
  local plain = word:lower():gsub("^%[", ""):gsub("%]$", ""):gsub(":$", "")
  local found = WORDS[plain]
  if found then return found end

  local number = tonumber(plain)
  if number then return NUMBERS[number] end
  return nil
end

--- The level a syslog severity names: 0 is an emergency and 7 is debug,
--- which is the opposite direction to everything else in this file.
--- @param severity number
--- @return number|nil
function M.of_syslog(severity)
  local map = {
    [0] = M.FATAL, [1] = M.ERROR, [2] = M.ERROR, [3] = M.ERROR,
    [4] = M.WARN, [5] = M.NOTICE, [6] = M.INFO, [7] = M.DEBUG,
  }
  return map[severity]
end

--- The level a syslog priority names.
---
--- A priority is the facility times eight plus the severity, so the
--- severity is the low three bits and the facility is everything above
--- them. One `band` rather than a division and a modulo.
--- @param priority number
--- @return number|nil
function M.of_priority(priority)
  return M.of_syslog(bit.band(priority, 0x7))
end

-- ---------------------------------------------------------------------------
-- Masks
-- ---------------------------------------------------------------------------

--- True when `mask` contains `one`.
--- @param mask number
--- @param one number
--- @return boolean
function M.matches(mask, one)
  return bit.band(mask or 0, one or 0) ~= 0
end

--- The mask of `one` and every level more severe.
---
--- The bits ascend with severity, so "this and everything above" is every
--- bit from here up: the complement of the bits below, which is one
--- subtraction and one `band`.
--- @param one number
--- @return number
function M.at_least(one)
  local wanted = 0
  for _, name in ipairs(M.ORDER) do
    local other = M[name:upper()]
    if other ~= M.UNKNOWN and M.severity(other) >= M.severity(one) then
      wanted = bit.bor(wanted, other)
    end
  end
  return wanted
end

--- A mask from a list of names. Anything that is not a level contributes
--- nothing, so a typo narrows the filter rather than widening it.
--- @param names string[]
--- @return number
function M.mask(names)
  local wanted = 0
  for _, name in ipairs(names or {}) do
    local one = M.of(name)
    if one then wanted = bit.bor(wanted, one) end
  end
  return wanted
end

--- The levels in a mask, in severity order.
--- @param mask number
--- @return string
function M.names(mask)
  local found = {}
  for _, name in ipairs(M.ORDER) do
    local one = M[name:upper()]
    if M.matches(mask, one) then found[#found + 1] = M.name(one) end
  end
  return table.concat(found, ",")
end

return M
