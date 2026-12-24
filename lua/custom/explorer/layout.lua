-- custom/explorer/layout.lua
--
-- Owns the search box: a 1-row float at the top of the explorer sidebar, open
-- only while a search is being typed.
--
-- A float's row and col place its frame, its width and height the content:
-- the box starts in the sidebar's corner and is three rows tall:
--
--     ╭────────────────── 5 of 12 ─╮   <- the frame carries the count
--     │ 󰍉 wor▏                     │   <- content
--     ╰────────────────────────────╯
--
-- The tree makes room for it with blank virtual lines above its first row
-- (make_room), so the box never covers a result.

local S = require("custom.explorer.state")

local api = vim.api
local M = {}
local creating = false

-- Content rows. The frame adds its own rows on top of this (see footprint()).
M.PROMPT_HEIGHT = 1

local BORDERS = {
  rounded = { "╭", "─", "╮", "│", "╯", "─", "╰", "│" },
  sharp = { "┌", "─", "┐", "│", "┘", "─", "└", "│" },
  top = { "", "─", "", "", "", "", "", "" },
}

---Resolved border style, downgraded when the sidebar is too small to frame.
---`rows` and `cols` are what the frame adds to the content.
---@return { style: string, chars: string[]|"none", rows: integer, cols: integer }
local function border_spec(width, height)
  local style = require("custom.explorer.config").get().search_border or "rounded"
  if style == "rounded" or style == "sharp" then
    -- A box needs 2 columns for the sides and 3 rows of sidebar to sit in.
    if width >= 8 and height >= M.PROMPT_HEIGHT + 2 then
      return { style = style, chars = BORDERS[style], rows = 2, cols = 2 }
    end
    style = "top"
  end
  if style == "top" and height >= M.PROMPT_HEIGHT + 1 then
    return { style = "top", chars = BORDERS.top, rows = 1, cols = 0 }
  end
  return { style = "none", chars = "none", rows = 0, cols = 0 }
end

---Total sidebar rows the prompt covers while open (frame included).
function M.footprint()
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return M.PROMPT_HEIGHT
  end
  local spec = border_spec(api.nvim_win_get_width(S.win), api.nvim_win_get_height(S.win))
  return M.PROMPT_HEIGHT + spec.rows
end

---Whether the box has a frame to write the count on.
function M.framed()
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return false
  end
  return border_spec(api.nvim_win_get_width(S.win), api.nvim_win_get_height(S.win)).style ~= "none"
end

local function valid_win(win)
  return win and api.nvim_win_is_valid(win)
end

local function valid_buf(buf)
  return buf and api.nvim_buf_is_valid(buf)
end

---Where the box goes: the top of the sidebar, framed per `search_border`.
---`count` is written on the frame's right.
---@param count? string
function M.geometry(count)
  if not valid_win(S.win) then
    return nil
  end
  local height = api.nvim_win_get_height(S.win)
  local width = math.max(api.nvim_win_get_width(S.win), 1)
  local spec = border_spec(width, height)

  local inner_width = math.max(width - spec.cols, 1)
  local geometry = {
    relative = "win",
    win = S.win,
    row = 0,
    col = 0,
    width = inner_width,
    height = M.PROMPT_HEIGHT,
    style = "minimal",
    border = spec.chars,
    focusable = true,
    zindex = 60,
  }

  if spec.style == "none" then
    return geometry
  end

  if count and count ~= "" and vim.fn.strdisplaywidth(count) < inner_width then
    geometry.title = { { count, "FloatTitle" }, { "─", "FloatBorder" } }
    geometry.title_pos = "right"
  end
  return geometry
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

-- Frame colour per state, so the field itself reports whether the current
-- query matches anything: accent while typing, dimmed accent once it has a
-- filter, danger when nothing matches.
local BORDER_HL = {
  active = "ExplorerSearchBorderActive",
  filter = "ExplorerSearchBorderFilter",
  empty = "ExplorerSearchBorderEmpty",
}

local function winhighlight_for(state)
  local bg = "ExplorerSearchBgActive"
  return table.concat({
    "Normal:" .. bg,
    "NormalNC:" .. bg,
    "EndOfBuffer:" .. bg,
    "FloatBorder:" .. (BORDER_HL[state] or BORDER_HL.active),
    "FloatTitle:" .. (state == "empty" and "ExplorerSearchTitleEmpty" or "ExplorerSearchTitle"),
  }, ",")
end

local function apply_options(win, state)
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
  wo.winhighlight = winhighlight_for(state)
  wo.winfixbuf = true
end

---Re-colour an open prompt for `state` without rebuilding it.
function M.style(state)
  if not valid_win(S.search_win) then
    return
  end
  pcall(function()
    vim.wo[S.search_win].winhighlight = winhighlight_for(state)
  end)
end

---Open (or re-position) the prompt window.
---@param state string
---@param count? string
---@return integer? win, integer buf
function M.open(state, count)
  local buf = M.ensure_buf()
  if S.closing or creating then
    return nil, buf
  end
  local geometry = M.geometry(count)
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
    first_shown = 1
  end
  apply_options(S.search_win, state)
  return S.search_win, buf
end

---Keep an open prompt pinned to the sidebar after resizes, and refresh the
---frame (count and colour) for the current state.
function M.sync(state, count)
  if S.closing or not valid_win(S.search_win) then
    return
  end
  local geometry = M.geometry(count)
  if geometry then
    -- set_config replaces the whole config, so geometry() always returns the
    -- border and title too rather than just the position.
    pcall(api.nvim_win_set_config, S.search_win, geometry)
    M.style(state)
  end
end

local ROOM_NS = api.nvim_create_namespace("explorer_search_room")

-- The first row of the tree shown below the box.  Kept here: writing the rows
-- anew loses the window's own account of it.
local first_shown = 1

---@return integer lnum
function M.first_visible()
  return first_shown
end

---Show the tree from row `first` on, directly below the box.  Near the top the
---rows the box needs are blank virtual lines; further down it covers rows
---that have been scrolled past.
---@param first? integer default: the row that was there
function M.make_room(first)
  if not (valid_win(S.win) and valid_buf(S.buf) and valid_win(S.search_win)) then
    return
  end
  local rows = M.footprint()
  first_shown = math.max(1, math.min(first or first_shown, api.nvim_buf_line_count(S.buf)))
  first = first_shown
  local blank = {}
  for i = 1, rows do
    blank[i] = { { "" } }
  end
  api.nvim_buf_set_extmark(S.buf, ROOM_NS, 0, 0, { id = 1, virt_lines = blank, virt_lines_above = true })
  -- The cursor is not what decides the view while searching. Put back with the
  -- other window options when the search ends.
  vim.wo[S.win].scrolloff = 0
  api.nvim_win_call(S.win, function()
    local view = vim.fn.winsaveview()
    view.topline = math.max(1, first - rows)
    view.topfill = math.max(0, rows - (first - 1))
    -- A cursor outside the view would scroll it back.
    view.lnum = math.min(math.max(first, S._search_cursor or 1), api.nvim_buf_line_count(S.buf))
    view.col = 0
    vim.fn.winrestview(view)
  end)
end

local function give_back_room()
  if valid_buf(S.buf) then
    pcall(api.nvim_buf_clear_namespace, S.buf, ROOM_NS, 0, -1)
  end
end

---Close the prompt window.  opts.wipe also deletes the prompt buffer.
function M.close(opts)
  opts = opts or {}
  give_back_room()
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
