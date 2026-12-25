-- tabline/mouse.lua
-- Mouse click handlers for the tabline.
--
-- HOW TABLINE CLICKS WORK
-- ───────────────────────
-- Neovim's tabline format string supports:
--
--   %{N}@{FuncName}@{label}%X
--
-- When the user clicks on `label`:
--   FuncName(N, clicks, button, modifier)
--     N        - the minwid integer embedded in the format
--     clicks   - number of clicks (1, 2 …)
--     button   - 'l' left  'm' middle  'r' right
--     modifier - modifier keys ('C' ctrl, 'S' shift, 'A' alt, ' ' none)
--
-- Because the function name is evaluated as a Vimscript expression we
-- register the handlers as plain globals (_G.*), which lets us use
-- @v:lua.TablineHandleClick@ in the format string.  This is the same
-- technique used by mini.tabline, cokeline.nvim and others.

local M = {}

-- ─── handlers ─────────────────────────────────────────────────────────────

--- Left / middle click on the buffer label area.
---@param bufnr    integer
---@param clicks   integer
---@param button   string
---@param modifier string
function M.handle_click(bufnr, clicks, button, modifier)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  if button == "m" then
    -- Middle click → close
    require("ui.tabline").close_buffer(bufnr)
  elseif button == "l" then
    -- Left click → switch
    -- Use the smart switcher from the main module to ensure sidebar windows
    -- are not hijacked by file buffers.
    require("ui.tabline").switch_to_buffer(bufnr)
  end
  -- Right click: intentionally ignored (let the terminal handle it)
end

--- Left / middle click on the × close button.
---@param bufnr    integer
---@param clicks   integer
---@param button   string
---@param modifier string
function M.handle_close(bufnr, clicks, button, modifier)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  if button == "l" or button == "m" then
    require("ui.tabline").close_buffer(bufnr)
  end
end

--- Click on "how many more": on to the nearest of them. Its own handler, so
--- that a middle click does not close a file that is not on the screen.
---@param bufnr integer
function M.handle_more(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    require("ui.tabline").switch_to_buffer(bufnr)
  end
end

--- Click on the count of stashed windows: the list of them.
function M.handle_stash()
  vim.schedule(function()
    require("custom.workspace_manager").pick()
  end)
end

-- ─── global registration ──────────────────────────────────────────────────
-- Register as Vim-accessible globals so the tabline format string can use:
--   %{bufnr}@v:lua.TablineHandleClick@  and
--   %{bufnr}@v:lua.TablineHandleClose@

_G.TablineHandleClick = M.handle_click
_G.TablineHandleClose = M.handle_close
_G.TablineHandleMore = M.handle_more
_G.TablineHandleStash = M.handle_stash

return M
