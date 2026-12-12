vim.opt.shadafile = "NONE"
vim.opt.swapfile = false

dofile(vim.fn.stdpath("config") .. "/init.lua")

vim.cmd("enew")
vim.api.nvim_exec_autocmds("InsertEnter", {})
vim.wait(200)

-- Pairing maps are buffer-local (attached where pairing applies).
local found = {}
for _, map in ipairs(vim.api.nvim_buf_get_keymap(0, "i")) do
  if map.lhs == '"' or map.lhs == "'" then
    found[map.lhs] = map.callback
  end
end

assert(type(found['"']) == "function", "double quote insert mapping was not registered")
assert(type(found["'"]) == "function", "single quote insert mapping was not registered")

vim.api.nvim_set_current_line("")
vim.api.nvim_win_set_cursor(0, { 1, 0 })
-- Moves use <C-g>U so an inserted pair stays one undo step and `.` repeats it.
assert(found['"']() == '""<C-g>U<Left>', "double quote mapping did not autoclose")
assert(found["'"]() == "''<C-g>U<Left>", "single quote mapping did not autoclose")

vim.api.nvim_set_current_line([["]])
vim.api.nvim_win_set_cursor(0, { 1, 0 })
assert(found['"']() == "<C-g>U<Right>", "double quote mapping did not skip over closer")

vim.api.nvim_set_current_line("'")
vim.api.nvim_win_set_cursor(0, { 1, 0 })
assert(found["'"]() == "<C-g>U<Right>", "single quote mapping did not skip over closer")

print("autoclose quote mappings ok")
vim.cmd("qall!")
