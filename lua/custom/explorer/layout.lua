-- custom/explorer/layout.lua
--
-- Owns the filter prompt window: a 1-row float pinned to the bottom of the
-- explorer sidebar, open only while a search is being typed.  The tree is a
-- plain split with no overlay, so nothing needs reserving or re-aligning
-- while it scrolls.

local S = require("custom.explorer.state")

local api = vim.api
local M = {}
local creating = false

M.PROMPT_HEIGHT = 1

local function valid_win(win)
  return win and api.nvim_win_is_valid(win)
end

local function valid_buf(buf)
  return buf and api.nvim_buf_is_valid(buf)
end

---Float geometry: last row of the sidebar, full sidebar width.
function M.geometry()
  if not valid_win(S.win) then
    return nil
  end
  local height = api.nvim_win_get_height(S.win)
  return {
    relative = "win",
    win = S.win,
    row = math.max(height - M.PROMPT_HEIGHT, 0),
    col = 0,
    width = math.max(api.nvim_win_get_width(S.win), 1),
    height = M.PROMPT_HEIGHT,
    style = "minimal",
    border = "none",
    focusable = true,
    zindex = 60,
  }
end

---The prompt buffer exists for the explorer's lifetime (keymaps and
---autocmds are attached once); the window only while searching.
function M.ensure_buf()
  if valid_buf(S.search_buf) then
    return S.search_buf
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].buflisted = false
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "explorer_search"
  S.search_buf = buf
  return buf
end

local function apply_options(win)
  local wo = vim.wo[win]
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.statuscolumn = ""
  wo.wrap = false
  wo.spell = false
  wo.list = false
  wo.cursorline = false
  wo.sidescrolloff = 0
  wo.winhighlight = "Normal:ExplorerSearchBgActive,NormalNC:ExplorerSearchBgActive,EndOfBuffer:ExplorerSearchBgActive"
  wo.winfixbuf = true
end

---Open (or re-position) the prompt window.
---@return integer? win, integer buf
function M.open()
  local buf = M.ensure_buf()
  if S.closing or creating then
    return nil, buf
  end
  local geometry = M.geometry()
  if not geometry then
    return nil, buf
  end
  if valid_win(S.search_win) then
    api.nvim_win_set_config(S.search_win, geometry)
  else
    -- nvim_open_win can fire WinEnter synchronously; the layout sync on
    -- WinEnter must not open a second float before the id is stored.
    creating = true
    local ok, win = pcall(api.nvim_open_win, buf, false, geometry)
    creating = false
    if not ok then
      return nil, buf
    end
    S.search_win = win
  end
  apply_options(S.search_win)
  return S.search_win, buf
end

---Keep an open prompt pinned to the sidebar after resizes.
function M.sync()
  if S.closing or not valid_win(S.search_win) then
    return
  end
  local geometry = M.geometry()
  if geometry then
    api.nvim_win_set_config(S.search_win, geometry)
  end
end

---Close the prompt window.  opts.wipe also deletes the prompt buffer.
function M.close(opts)
  opts = opts or {}
  local win = S.search_win
  S.search_win = nil
  if valid_win(win) then
    if not pcall(api.nvim_win_close, win, true) then
      -- Closing the current window can be refused inside a mapping;
      -- retry outside that context.
      vim.schedule(function()
        if valid_win(win) then
          pcall(api.nvim_win_close, win, true)
        end
      end)
    end
  end
  if opts.wipe and valid_buf(S.search_buf) then
    local buf = S.search_buf
    S.search_buf = nil
    pcall(api.nvim_buf_delete, buf, { force = true })
  end
end

function M.is_owned_window(win)
  return win == S.win or win == S.search_win
end

return M
