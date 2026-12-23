-- custom/explorer/clipboard.lua
--
-- Cut / copy / paste for files.  `x` or `C` picks up the marked items (or
-- the one under the cursor); `V` puts them into a folder.  Until then their
-- rows wear a badge in the gutter.  A cut moves once and is then forgotten;
-- a copy can be pasted again.
--
-- It is the explorer's own clipboard: the text registers are left alone.

local S = require("custom.explorer.state")

local M = {}

M.GLYPH = { cut = "󰆐", copy = "󰆏" }

---@param mode "cut"|"copy"
---@param paths string[]
function M.set(mode, paths)
  local lookup = {}
  for _, path in ipairs(paths) do
    lookup[path] = true
  end
  S.clipboard = #paths > 0 and { mode = mode, paths = paths, lookup = lookup } or nil
  require("custom.explorer.gutter").paint()
end

function M.clear()
  M.set("copy", {})
end

---What is held, without items that have since gone.
---@return {mode: "cut"|"copy", paths: string[]}|nil
function M.get()
  local held = S.clipboard
  if not held then
    return nil
  end
  local alive = vim.tbl_filter(function(path)
    return vim.uv.fs_stat(path) ~= nil
  end, held.paths)
  if #alive == 0 then
    S.clipboard = nil
    return nil
  end
  return { mode = held.mode, paths = alive }
end

---@param path string
---@return "cut"|"copy"|nil
function M.mode_of(path)
  local held = S.clipboard
  return held and held.lookup[path] and held.mode or nil
end

---A free name for `name` in `dir`: "a.lua", then "a copy.lua", "a copy 2.lua".
---@param dir string
---@param name string
---@param is_dir boolean
---@param taken? table<string, boolean> paths already promised to other items
---@return string path
function M.free_path(dir, name, is_dir, taken)
  local tree = require("custom.explorer.tree")
  local stem, ext = name, ""
  if not is_dir then
    -- ".gitignore" is all stem; "a.test.lua" keeps ".lua".
    local s, e = name:match("^(.+)(%.[^.]+)$")
    if s then
      stem, ext = s, e
    end
  end
  local n = 0
  while true do
    local suffix = n == 0 and "" or n == 1 and " copy" or (" copy " .. n)
    local path = tree.join(dir, stem .. suffix .. ext)
    if not vim.uv.fs_lstat(path) and not (taken and taken[path]) then
      return path
    end
    n = n + 1
  end
end

return M
