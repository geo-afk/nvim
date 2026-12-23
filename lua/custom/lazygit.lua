-- custom/lazygit.lua
-- Requires ui.terminal.

local ok, term = pcall(require, "ui.terminal")
if not ok then
  vim.notify("lazygit: ui.terminal not found – check lua/ui/terminal.lua", vim.log.levels.WARN)
  return
end

local M = {}

function M.setup()
  vim.keymap.set("n", "<leader>gg", function()
    term.create_terminal("lazygit", {
      width_ratio = 0.85,
      height_ratio = 0.85,
      title = "LazyGit",
    })
  end, { desc = "LazyGit" })
end

return M
