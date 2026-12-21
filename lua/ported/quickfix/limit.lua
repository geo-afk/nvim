--- How many files a quickfix list is given.
---
--- The editor makes a buffer of each file in a list and looks for it among
--- all the others: 46 ms for 500 files, 157 ms for 1,000, 9.8 s for 8,000.
--- Entries in one file cost nothing of the kind. Pure.
local M = {}

M.FILES = 500

local function file_of(item) return item.path or item.filename end

--- How many files `items` are in (`path` or `filename`).
--- @param items table[]
--- @return integer
function M.files_in(items)
  local seen, count = {}, 0
  for _, item in ipairs(items) do
    local file = file_of(item)
    if file and not seen[file] then seen[file], count = true, count + 1 end
  end
  return count
end

--- The items in the first `M.FILES` files, and how many that leaves out. One
--- that is in a buffer already is always kept.
--- @param items table[]
--- @return table[] kept
--- @return integer left_out
function M.first(items)
  local kept, seen, files = {}, {}, 0
  for _, item in ipairs(items) do
    local file = file_of(item)
    if file and not item.buffer and not seen[file] and files < M.FILES then
      seen[file], files = true, files + 1
    end
    if item.buffer or not file or seen[file] then kept[#kept + 1] = item end
  end
  return kept, #items - #kept
end

--- What to say when some were left out.
--- @param left_out integer
--- @return string
function M.said(left_out)
  return ("the list holds the first %d files; %d %s in others left out"):format(M.FILES, left_out,
    left_out == 1 and "match" or "matches")
end

return M
