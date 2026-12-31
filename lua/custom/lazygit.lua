-- custom/lazygit.lua

local M = {}

function M.setup()
  vim.keymap.set("n", "<leader>gg", function()
    require("custom.git_tui").open("lazygit", { title = "LazyGit" })
  end, { desc = "LazyGit" })
end

return M
