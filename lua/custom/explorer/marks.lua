-- custom/explorer/marks.lua
-- Marks are drawn as a right-aligned badge so they never cover the git sign
-- in the left 2-column slot. Files and directories can both be marked.

local S = require("custom.explorer.state")
local api = vim.api

local M = {}


function M.toggle(item)
  if not item then
    return
  end
  S.marks[item.path] = S.marks[item.path] and nil or true
  M.apply()
end

function M.clear()
  S.marks = {}
  M.apply()
end

function M.prune()
  local changed = false
  for path in pairs(S.marks) do
    if not vim.uv.fs_stat(path) then
      S.marks[path] = nil
      changed = true
    end
  end
  if changed then
    M.apply()
  end
end

function M.replace(old_path, new_path)
  if not old_path or not new_path or old_path == new_path then
    return
  end
  if S.marks[old_path] then
    S.marks[old_path] = nil
    S.marks[new_path] = true
    M.apply()
  end
end

function M.selection(fallback)
  M.prune()
  local paths = vim.tbl_keys(S.marks)
  if #paths > 0 then
    return paths
  end
  if fallback then
    return { fallback.path }
  end
  return {}
end

function M.apply()
  require("custom.explorer.gutter").paint()
end

function M.count()
  local n = 0
  for _ in pairs(S.marks) do
    n = n + 1
  end
  return n
end

return M
