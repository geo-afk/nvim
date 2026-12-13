-- custom/explorer/layout.lua
--
-- Owns the filter prompt window: a 1-row float pinned to the bottom of the
-- explorer sidebar, open only while a search is being typed.  The tree is a
-- plain split with no overlay, so nothing needs reserving or re-aligning
-- while it scrolls.
--
-- The field is framed (config `search_border`), which reads as an input
-- rather than a tinted strip.  row/col address a float's CONTENT area and
-- the border is drawn outside it, so a boxed prompt is inset by one column
-- and sits three sidebar rows tall:
--
--     ╭─ 󰍉 Search ─────────────────╮   <- row h-3  (top border)
--     │ wor▏                 12/340│   <- row h-2  (content)
--     ╰──────────── ⏎ keep · esc ──╯   <- row h-1  (bottom border, footer)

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

-- Hint candidates, widest first: paint() picks the widest one that fits.
local HINTS = {
  " ⏎ keep · ^n/^p move · esc clear ",
  " ⏎ keep · ^n/^p move · esc ",
  " ⏎ keep · ^n/^p · esc ",
  " ⏎ · ^n/^p · esc ",
  " ⏎ · esc ",
}

---Resolved border style, downgraded when the sidebar is too small to frame.
---`rows` is the total frame rows (for footprint); `bottom` is just the rows
---below the content, which is what positioning needs — row/col address a
---float's content, so the top border is drawn above `row` for free.
---@return { style: string, chars: string[]|"none", rows: integer, bottom: integer, cols: integer }
local function border_spec(width, height)
  local style = require("custom.explorer.config").get().search_border or "rounded"
  if style == "rounded" or style == "sharp" then
    -- A box needs 2 columns for the sides and 3 rows of sidebar to sit in.
    if width >= 8 and height >= M.PROMPT_HEIGHT + 2 then
      return { style = style, chars = BORDERS[style], rows = 2, bottom = 1, cols = 2 }
    end
    style = "top"
  end
  if style == "top" and height >= M.PROMPT_HEIGHT + 1 then
    return { style = "top", chars = BORDERS.top, rows = 1, bottom = 0, cols = 0 }
  end
  return { style = "none", chars = "none", rows = 0, bottom = 0, cols = 0 }
end

---Total sidebar rows the prompt covers while open (frame included).
function M.footprint()
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return M.PROMPT_HEIGHT
  end
  local spec = border_spec(api.nvim_win_get_width(S.win), api.nvim_win_get_height(S.win))
  return M.PROMPT_HEIGHT + spec.rows
end

---Longest key hint that fits the field's inner width, or nil.  Memoised by
---width: geometry() runs on every keystroke and the widths never change.
local hint_cache = {}
local function hint_for(inner_width)
  if not require("custom.explorer.config").get().search_hint then
    return nil
  end
  local cached = hint_cache[inner_width]
  if cached ~= nil then
    return cached or nil -- `false` is the memoised "nothing fits"
  end
  for _, hint in ipairs(HINTS) do
    if vim.fn.strdisplaywidth(hint) <= inner_width - 2 then
      hint_cache[inner_width] = hint
      return hint
    end
  end
  hint_cache[inner_width] = false
  return nil
end

local function valid_win(win)
  return win and api.nvim_win_is_valid(win)
end

local function valid_buf(buf)
  return buf and api.nvim_buf_is_valid(buf)
end

---Float geometry, pinned to the bottom of the sidebar and framed per
---`search_border`.  `state` ("active" | "filter" | "empty") only selects the
---title highlight; the border colour is applied via winhighlight in style().
---@param state? string
function M.geometry(state)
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
    -- row/col address the content and the frame is drawn around it, so inset
    -- by one column for the side borders and reserve only the rows BELOW the
    -- content: the top border lands on the row above `row` on its own.
    row = math.max(height - M.PROMPT_HEIGHT - spec.bottom, 0),
    col = spec.cols > 0 and 1 or 0,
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

  -- `title`/`footer` are only legal on a bordered float, and a footer needs
  -- a bottom border, which the "top" rule does not have.
  local cfg = require("custom.explorer.config").get()
  local title = cfg.search_title
  if title and title ~= "" and vim.fn.strdisplaywidth(title) <= inner_width then
    geometry.title = title
    geometry.title_pos = "left"
  end
  if spec.bottom > 0 then
    local hint = hint_for(inner_width)
    if hint then
      geometry.footer = hint
      geometry.footer_pos = "right"
    end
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
    "FloatFooter:ExplorerSearchHint",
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
---@return integer? win, integer buf
function M.open(state)
  local buf = M.ensure_buf()
  if S.closing or creating then
    return nil, buf
  end
  local geometry = M.geometry(state)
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
  apply_options(S.search_win, state)
  return S.search_win, buf
end

---Keep an open prompt pinned to the sidebar after resizes, and refresh the
---frame (title/footer/colour) for the current state.
function M.sync(state)
  if S.closing or not valid_win(S.search_win) then
    return
  end
  local geometry = M.geometry(state)
  if geometry then
    -- set_config replaces the whole config, so geometry() always returns the
    -- border/title/footer too rather than just the position.
    pcall(api.nvim_win_set_config, S.search_win, geometry)
    M.style(state)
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
