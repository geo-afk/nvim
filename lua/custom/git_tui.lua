-- custom/git_tui.lua
-- A full-screen Git program (lazygit, diffbandit) in a floating terminal, at
-- the repository of the file being edited.  Requires ui.terminal.

local M = {}

---The repository of the current file; nil (Neovim's folder) without one.
---@return string|nil
function M.root()
  local file = vim.api.nvim_buf_get_name(0)
  return vim.bo.buftype == "" and file ~= "" and vim.fs.root(file, ".git") or nil
end

---@param cmd string|string[]
---@param opts { title: string, cwd: string|nil, pass_esc: boolean|nil }
---  pass_esc: <Esc> goes to the program instead of leaving terminal mode
function M.open(cmd, opts)
  local _, buf = require("ui.terminal").create_terminal(cmd, {
    width_ratio = 0.85,
    height_ratio = 0.85,
    title = opts.title,
    close_on_success = true,
    cwd = opts.cwd or M.root(),
    on_exit = function()
      -- Files change under open buffers here: a checkout, a discard.
      vim.cmd("silent! checktime")
    end,
  })
  if opts.pass_esc then
    vim.keymap.set("t", "<Esc>", "<Esc>", { buffer = buf, nowait = true, desc = "Send <Esc>" })
  end
end

return M
