-- custom/explorer/sticky.lua
--
-- Pinned folders, as VS Code's sticky scroll has them: scrolled into a long
-- folder, the folders the first rows are in stay at the top.
--
--     󰝰 src                 <- pinned
--     │ 󰝰 app               <- pinned
--     │ │  item41.ts       <- the tree
--
-- A float over the first rows of the sidebar, there only while something is
-- pinned.  Scrolling redraws it only when other folders are to be shown.
-- Clicking one goes to it.

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")

local api = vim.api
local M = {}

local NS = api.nvim_create_namespace("explorer_sticky")
local P = { win = nil, buf = nil, rows = {}, key = nil }

---The most rows that may be pinned in `win`: never over a third of it.
---@param win integer
---@return integer
function M.limit(win)
  local most = tonumber(cfg.get().sticky_folders) or 0
  return math.max(0, math.min(most, math.floor(api.nvim_win_get_height(win) / 3)))
end

---Rows to pin above a view that starts at row `top`.  A pinned row covers a
---row of the tree, so each is asked for by the row it covers.
---@param items table[] with `_up`, the index of the row each hangs from
---@param top integer
---@param most integer
---@return integer[] indices into items, outermost first
function M.rows_for(items, top, most)
  local rows = {}
  while #rows < most do
    local index = top + #rows
    local item = items[index]
    if not item or item.depth <= #rows then
      break
    end
    while item and item.depth > #rows do
      index = item._up
      item = items[index]
    end
    if not item then
      break
    end
    rows[#rows + 1] = index
  end
  return rows
end

function M.close()
  local win = P.win
  P.win, P.rows, P.key = nil, {}, nil
  if win and api.nvim_win_is_valid(win) then
    pcall(api.nvim_win_close, win, true)
  end
end

---The pointer was put on a pinned row: go to that folder.
local function clicked()
  local mouse = vim.fn.getmousepos()
  local index = mouse.winid == P.win and P.rows[mouse.line] or nil
  vim.schedule(function()
    if not (S.win and api.nvim_win_is_valid(S.win)) then
      return
    end
    api.nvim_set_current_win(S.win)
    if index and S.items[index] then
      pcall(api.nvim_win_set_cursor, S.win, { index, 0 })
    end
  end)
end

local function buffer()
  if P.buf and api.nvim_buf_is_valid(P.buf) then
    return P.buf
  end
  P.buf = api.nvim_create_buf(false, true)
  vim.bo[P.buf].bufhidden = "hide"
  api.nvim_create_autocmd("WinEnter", { buffer = P.buf, callback = clicked })
  return P.buf
end

---@param force? boolean the rows themselves changed, not only the view
function M.update(force)
  local win = S.win
  if not (win and api.nvim_win_is_valid(win)) or S.search_active or S.edit_mode or S.closing then
    if P.win then
      M.close()
    end
    return
  end
  local top = vim.fn.line("w0", win)
  local rows = top > 1 and M.rows_for(S.items, top, M.limit(win)) or {}
  if #rows == 0 then
    if P.win then
      M.close()
    end
    return
  end
  local key = table.concat(rows, ",")
  local shown = P.win and api.nvim_win_is_valid(P.win)
  if shown and not force and key == P.key then
    return
  end
  P.rows, P.key = rows, key

  local buf = buffer()
  local lines = {}
  for i, index in ipairs(rows) do
    lines[i] = api.nvim_buf_get_lines(S.buf, index - 1, index, false)[1] or ""
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for i, index in ipairs(rows) do
    for n, seg in ipairs(S.items[index]._hl or {}) do
      pcall(api.nvim_buf_set_extmark, buf, NS, i - 1, seg[1], { end_col = seg[2], hl_group = seg[3], priority = 10 + n })
    end
  end

  local config = {
    relative = "win",
    win = win,
    row = 0,
    col = 0,
    width = api.nvim_win_get_width(win),
    height = #rows,
    style = "minimal",
    border = "none",
    focusable = false,
    mouse = true,
    zindex = 40,
  }
  if shown then
    api.nvim_win_set_config(P.win, config)
  else
    config.noautocmd = true
    local ok, opened = pcall(api.nvim_open_win, buf, false, config)
    if not ok then
      P.win = nil
      return
    end
    P.win = opened
    vim.wo[P.win].winhighlight = "Normal:ExplorerSticky,NormalNC:ExplorerSticky,EndOfBuffer:ExplorerSticky"
    vim.wo[P.win].wrap = false
  end
end

return M
