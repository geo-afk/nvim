--- Maven versions: which is newer, and which are releases.
---
--- maven-metadata.xml's `<release>` is the last version deployed, not the
--- newest — a project that ships a patch to an older line moves it back — so
--- the newest is worked out here, in Maven's own order: numbers compare as
--- numbers, `1.0` is `1.0.0`, and the qualifiers go alpha < beta < milestone
--- < rc < snapshot < the release < anything else. `Final`, `GA` and
--- `RELEASE` are the release by another name.
---
--- Pure.
local M = {}

local ALIAS = { a = "alpha", b = "beta", m = "milestone", cr = "rc", ga = "", final = "", release = "" }
local RANK = { alpha = 1, beta = 2, milestone = 3, rc = 4, snapshot = 5, [""] = 6, sp = 7 }
local UNKNOWN = 8

--- Words that make a version a pre-release.
local PRE = {
  alpha = true, beta = true, milestone = true, rc = true, snapshot = true,
  preview = true, pre = true, ea = true, dev = true, incubating = true, nightly = true,
}

--- A version's items: numbers, and qualifiers in lower case under their
--- canonical names. `2.0.0-M3` is { 2, 0, 0, "milestone", 3 }.
local function items(v)
  local out = {}
  for part in tostring(v):lower():gmatch("[^%.%-%+_]+") do
    for digits, letters in part:gmatch("(%d*)(%a*)") do
      if digits ~= "" then out[#out + 1] = tonumber(digits) end
      if letters ~= "" then out[#out + 1] = ALIAS[letters] or letters end
    end
  end
  return out
end

--- -1, 0 or 1 for two items, either of which may be missing (nil).
local function compare_item(a, b)
  if a == nil and b == nil then return 0 end
  if type(a) == "number" and type(b) == "number" then return a < b and -1 or a > b and 1 or 0 end
  -- A missing item is a zero beside a number, and the release beside a word.
  if a == nil then return -compare_item(b, nil) end
  if type(a) == "number" then
    if b == nil then return a == 0 and 0 or 1 end
    return 1 -- a number is newer than any qualifier
  end
  if type(b) == "number" then return -1 end
  local ra, rb = RANK[a] or UNKNOWN, RANK[b == nil and "" or b] or UNKNOWN
  if ra ~= rb then return ra < rb and -1 or 1 end
  if ra == UNKNOWN and a ~= b then return a < b and -1 or 1 end
  return 0
end

--- -1 when `a` is older than `b`, 1 when newer, 0 when they are the same.
--- @param a string
--- @param b string
--- @return integer
function M.compare(a, b)
  local ia, ib = items(a), items(b)
  for index = 1, math.max(#ia, #ib) do
    local order = compare_item(ia[index], ib[index])
    if order ~= 0 then return order end
  end
  return 0
end

--- Whether `v` is a release rather than a snapshot, a milestone, a release
--- candidate or any other preview.
--- @param v string
--- @return boolean
function M.stable(v)
  for _, item in ipairs(items(v)) do
    if type(item) == "string" and PRE[item] then return false end
  end
  return true
end

--- The words of a version that are neither a pre-release nor the release:
--- Guava's `jre` and `android`. A project on one flavour stays on it.
local function flavour(v)
  local words = {}
  for _, item in ipairs(items(v)) do
    if type(item) == "string" and item ~= "" and not PRE[item] and not RANK[item] then words[#words + 1] = item end
  end
  return table.concat(words, "-")
end

--- The newest release among `versions`, of `current`'s flavour when given.
--- @param versions string[]
--- @param current string|nil
--- @return string|nil
function M.newest(versions, current)
  local want = current and flavour(current) or nil
  local best
  for _, v in ipairs(versions or {}) do
    if M.stable(v) and (want == nil or flavour(v) == want) and (not best or M.compare(v, best) > 0) then best = v end
  end
  return best
end

--- The release to move `current` to, or nil when it is the newest already.
--- @param versions string[]
--- @param current string
--- @return string|nil
function M.upgrade(versions, current)
  local newest = M.newest(versions, current)
  if newest and M.compare(newest, current) > 0 then return newest end
  return nil
end

--- `versions` as a list to choose from: releases newest first, then the
--- pre-releases newest first.
--- @param versions string[]
--- @return string[]
function M.sorted(versions)
  local out = vim.list_extend({}, versions or {})
  table.sort(out, function(a, b)
    local sa, sb = M.stable(a), M.stable(b)
    if sa ~= sb then return sa end
    return M.compare(a, b) > 0
  end)
  return out
end

return M
