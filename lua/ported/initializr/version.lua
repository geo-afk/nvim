--- Spring's versions and version ranges, the way start.spring.io reads them.
---
--- The server says which Boot versions a dependency works with as a range,
--- `[4.0.0,4.1.0-M1)`, and the order those ranges are read in is not semver's.
--- Spring orders a version's qualifier M < RC < BUILD-SNAPSHOT < SNAPSHOT <
--- RELEASE, and a version with no qualifier is a release, so a snapshot of
--- 4.2.0 comes after 4.2.0-RC2 and before 4.2.0. That is what makes
--- `[x,4.3.0-M1)` mean "every 4.2 build, and nothing of 4.3". An unknown
--- qualifier sorts below every known one, and unknown ones by name.
---
--- This is io.spring.initializr.generator.version.Version's order, written
--- out plainly. It is cold code — a few hundred comparisons when the Boot
--- version changes — and it stays the obvious version.
local M = {}

--- Qualifiers in order, oldest first. A version without one is a release.
M.QUALIFIERS = { "M", "RC", "BUILD-SNAPSHOT", "SNAPSHOT", "RELEASE" }

local RANK = {}
for index, id in ipairs(M.QUALIFIERS) do RANK[id] = index end
local RELEASE = RANK.RELEASE

--- @class initializr.Version
--- @field major integer
--- @field minor integer
--- @field patch integer
--- @field qualifier {id: string, number: integer|nil}|nil

--- Read `4.1.2`, `4.2.0-RC2`, `4.1.3-SNAPSHOT` or `2.7.18.RELEASE`.
--- @param text any
--- @return initializr.Version|nil
function M.parse(text)
  if type(text) ~= "string" then return nil end
  local major, minor, patch, rest = text:match("^(%d+)%.(%d+)%.(%d+)(.*)$")
  if not major then return nil end
  local parsed = { major = tonumber(major), minor = tonumber(minor), patch = tonumber(patch) }
  if rest == "" then return parsed end

  local id, number = rest:match("^[.-](%a[%a_-]*)(%d*)$")
  -- `4.1.2-` and `4.1.2-RC-` are not versions; a qualifier ends in a letter
  -- or its number.
  if not id or id:sub(-1) == "-" then return nil end
  parsed.qualifier = { id = id, number = tonumber(number) }
  return parsed
end

local function rank(qualifier)
  if not qualifier then return RELEASE end
  return RANK[qualifier.id] or 0
end

local function compare_numbers(a, b)
  if a < b then return -1 end
  if a > b then return 1 end
  return 0
end

--- Negative when `a` is older than `b`, positive when newer, zero when they
--- name the same version (`4.1.2` and `4.1.2.RELEASE` do).
--- @param a initializr.Version
--- @param b initializr.Version
--- @return integer
function M.compare(a, b)
  for _, part in ipairs({ "major", "minor", "patch" }) do
    local order = compare_numbers(a[part], b[part])
    if order ~= 0 then return order end
  end

  local rank_a, rank_b = rank(a.qualifier), rank(b.qualifier)
  if rank_a ~= rank_b then return compare_numbers(rank_a, rank_b) end
  if rank_a == RELEASE then return 0 end

  -- Two unknown qualifiers: by name first.
  if rank_a == 0 and a.qualifier.id ~= b.qualifier.id then
    return a.qualifier.id < b.qualifier.id and -1 or 1
  end
  return compare_numbers(a.qualifier.number or 0, b.qualifier.number or 0)
end

--- @class initializr.Range
--- @field low initializr.Version
--- @field low_inclusive boolean
--- @field high initializr.Version|nil
--- @field high_inclusive boolean
--- @field text string  the range as it was written
--- @field low_text string|nil  the lower bound as written, for a bracketed range
--- @field high_text string|nil  the upper bound as written

--- Read a range: `4.0.0` (that version and every later one), or
--- `[low,high)` with `[`/`(` and `]`/`)` saying which ends are included.
--- @param text any
--- @return initializr.Range|nil
function M.range(text)
  if type(text) ~= "string" then return nil end
  local low = M.parse(text)
  if low then return { low = low, low_inclusive = true, high = nil, high_inclusive = false, text = text } end

  local open, from, to, close = text:match("^([%[%(])%s*([^,%s]+)%s*,%s*([^,%s]+)%s*([%]%)])$")
  if not open then return nil end
  local low_version, high_version = M.parse(from), M.parse(to)
  if not low_version or not high_version then return nil end
  return {
    low = low_version,
    low_inclusive = open == "[",
    high = high_version,
    high_inclusive = close == "]",
    text = text,
    low_text = from,
    high_text = to,
  }
end

--- A range as a person reads it: `>=4.0.0 and <4.1.0-M1`.
--- @param range initializr.Range
--- @return string
function M.describe(range)
  if not range.high then return ">=" .. range.text end
  return ("%s%s and %s%s"):format(
    range.low_inclusive and ">=" or ">", range.low_text,
    range.high_inclusive and "<=" or "<", range.high_text)
end

--- Whether `version` is inside `range`.
--- @param range initializr.Range
--- @param version initializr.Version
--- @return boolean
function M.contains(range, version)
  local low = M.compare(version, range.low)
  if low < 0 or (low == 0 and not range.low_inclusive) then return false end
  if not range.high then return true end
  local high = M.compare(version, range.high)
  return high < 0 or (high == 0 and range.high_inclusive)
end

return M
