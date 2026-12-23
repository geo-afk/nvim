--- A list panel whose cursor is its selection: rows that are items, and the
--- headings and gaps between them that the cursor steps over. Pure.
---
--- `items` maps a row number to the item drawn on it; a row with no entry is
--- a heading, a rule or a blank. The git panel and the Docker panel both
--- draw their lists this way.
local M = {}

--- The first row that is an item, for the cursor to start on.
--- @param items table<integer, table>
--- @return integer|nil
function M.first(items)
  local first
  for row in pairs(items) do
    if not first or row < first then first = row end
  end
  return first
end

--- The row `count` items from `row`, in `direction` (1 or -1), stepping over
--- headings and blank rows; as far as there are items, and no further. The
--- cursor in this list is the selection, so it never rests on a row that
--- selects nothing.
--- @param items table<integer, table>
--- @param row integer
--- @param count integer  signed: the direction and how many
--- @return integer
function M.step(items, row, count)
  local rows = {}
  for index in pairs(items) do rows[#rows + 1] = index end
  table.sort(rows)
  if #rows == 0 then return row end
  local target = row
  local remaining = math.abs(count)
  if count > 0 then
    for _, index in ipairs(rows) do
      if index > row and remaining > 0 then
        target, remaining = index, remaining - 1
      end
    end
  else
    for position = #rows, 1, -1 do
      local index = rows[position]
      if index < row and remaining > 0 then
        target, remaining = index, remaining - 1
      end
    end
  end
  return target
end

--- Whether any of the values holds `filter`, ignoring case; everything does
--- when there is no filter. A panel's `/` narrows its list with this.
--- @param filter string|nil
--- @return boolean
function M.matches(filter, ...)
  if not filter or filter == "" then return true end
  local needle = filter:lower()
  for index = 1, select("#", ...) do
    local value = select(index, ...)
    if value and tostring(value):lower():find(needle, 1, true) then return true end
  end
  return false
end

--- Whether every word of `query` is in one of the values, in any order and
--- whatever the case; everything does when there is no query. The `/` of a
--- list read as prose — messages, keys, diagnostics, errors — narrows with
--- this: a fuzzy match over a sentence spells nearly any short query out of
--- letters scattered through it.
--- @param query string|nil
--- @return boolean
function M.matches_words(query, ...)
  local words = vim.split(vim.trim(tostring(query or "")):lower(), "%s+", { trimempty = true })
  if #words == 0 then return true end
  local values = {}
  for index = 1, select("#", ...) do
    local value = select(index, ...)
    if value ~= nil then values[#values + 1] = tostring(value):lower() end
  end
  for _, word in ipairs(words) do
    local found = false
    for _, value in ipairs(values) do
      if value:find(word, 1, true) then
        found = true
        break
      end
    end
    if not found then return false end
  end
  return true
end

return M
