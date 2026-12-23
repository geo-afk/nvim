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
    local file = vim.api.nvim_buf_get_name(0)
    local root = vim.bo.buftype == "" and file ~= "" and vim.fs.root(file, ".git") or nil
    term.create_terminal("lazygit", {
      width_ratio = 0.85,
      height_ratio = 0.85,
      title = "LazyGit",
      close_on_success = true,
      -- The repository of the file being edited, not of wherever Neovim is.
      cwd = root,
      on_exit = function()
        -- Files change under open buffers here: a checkout, a discard.
        vim.cmd("silent! checktime")
      end,
    })
  end, { desc = "LazyGit" })
end

return M
