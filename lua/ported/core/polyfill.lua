--- The names Neovim 0.13 gave, on a Neovim before it.
---
--- 0.13 moved `vim.uri.to_fname` and its five siblings into `vim.uri`
--- (`vim.uri.to_fname`, …) and deprecated the old names; each old call now
--- goes through the deprecation check first (3 µs against 1). The config
--- uses the new names, and a far editor (lua/remote/) may still be 0.12, so
--- there `vim.uri` is made from the old functions. Installed first thing in
--- init.lua; does nothing where `vim.uri` exists.
local M = {}

local URI = {
  to_fname = "uri_to_fname", from_fname = "uri_from_fname", from_buf = "uri_from_bufnr",
  to_buf = "uri_to_bufnr", decode = "uri_decode", encode = "uri_encode",
}

--- Give `v` (the `vim` table) a `vim.uri` when it has none.
--- @param v table
--- @return boolean installed
function M.install(v)
  if v.uri ~= nil then return false end
  local uri = {}
  for new, old in pairs(URI) do uri[new] = v[old] end
  v.uri = uri
  return true
end

--- Resize window `win` to `width` and/or `height` (nil: as it is):
--- `nvim_win_resize` from 0.13, which deprecated the two setters it replaces.
--- @param win integer
--- @param width integer|nil
--- @param height integer|nil
function M.resize(win, width, height)
  local api = vim.api
  if api.nvim_win_resize then return api.nvim_win_resize(win, width or -1, height or -1, {}) end
  ---@diagnostic disable-next-line: deprecated
  if width then api.nvim_win_set_width(win, width) end
  ---@diagnostic disable-next-line: deprecated
  if height then api.nvim_win_set_height(win, height) end
end

return M
