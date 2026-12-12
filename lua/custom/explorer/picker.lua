-- custom/explorer/picker.lua
--
-- Shared picker used by the move-to-folder and project switchers.
--
--   ╭ Move to: lua/custom ─────────────────────╮   prompt window (focused,
--   │  expl▏                          2 items │   insert mode)
--   ├──────────────────────────────────────────┤
--   │ 󰄬 Move here                              │   list window (selection is
--   │ 󰉋 explorer                  lua/custom/… │   its cursor line)
--   ╰──────────── ⏎ open · <C-y> move · Esc ───╯
--
-- Opens beside the explorer sidebar when there is room, otherwise centred.
-- Items: { text, icon?, icon_hl?, hl?, hint?, hint_hl?, ... }.  Filtering
-- uses matchfuzzypos on `text` unless opts.filter is given.
--
--   local p = picker.open({
--     title = " Projects ", footer = " ⏎ open · Esc close ",
--     items = { ... } | nil,            -- or call p:set_items() later
--     placeholder = "filter…", empty_text = "Nothing here",
--     filter = function(items, query) -> items, positions_by_item? end,
--     on_select = function(item, p) end,
--     keys = { ["<C-y>"] = function(item, p) end },
--     on_query_change = function(query, p) end,
--   })

local S = require("custom.explorer.state")

local api = vim.api
local M = {}

local NS = api.nvim_create_namespace("explorer_picker")
local SEARCH_ICON = " "

local function valid_win(w)
  return w and api.nvim_win_is_valid(w)
end

local function scratch(filetype)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = filetype
  -- Keep completion plugins out of the prompt.
  vim.b[buf].completion = false
  vim.b[buf].blink_cmp_enabled = false
  vim.b[buf].cmp_enabled = false
  return buf
end

---Default matcher: fuzzy on item.text, best first.
local function default_filter(items, query)
  if query == "" then
    return items, {}
  end
  local keyed = {}
  for i, item in ipairs(items) do
    keyed[i] = { text = item.text, idx = i }
  end
  local res = vim.fn.matchfuzzypos(keyed, query, { key = "text" })
  local out, positions = {}, {}
  for i, m in ipairs(res[1]) do
    local item = items[m.idx]
    out[#out + 1] = item
    positions[item] = res[2][i]
  end
  return out, positions
end

-- ── Geometry ──────────────────────────────────────────────────────────────

local function geometry(width, list_height)
  local cols, lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local total_h = 3 + list_height + 1 -- prompt (with borders) + list + bottom border
  local row = math.max(0, math.floor((lines - total_h) / 2))
  local col = math.max(0, math.floor((cols - width - 2) / 2))

  -- Beside the sidebar when it fits.
  if valid_win(S.win) then
    local pos = api.nvim_win_get_position(S.win)
    local sw = api.nvim_win_get_width(S.win)
    local right_side = require("custom.explorer.config").get().side == "right"
    local beside = right_side and (pos[2] - width - 3) or (pos[2] + sw + 1)
    if beside >= 0 and beside + width + 2 <= cols then
      col = beside
      row = math.max(0, math.min(pos[1], lines - total_h))
    end
  end
  return row, col
end

-- ── Picker object ─────────────────────────────────────────────────────────

local Picker = {}
Picker.__index = Picker

function M.open(opts)
  opts = opts or {}
  local self = setmetatable({
    opts = opts,
    items = opts.items or {},
    shown = {},
    positions = {},
    cursor = 1,
    query = "",
    prev_win = api.nvim_get_current_win(),
    closed = false,
  }, Picker)
  require("custom.explorer.highlights").ensure()

  local cols, lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local width = math.max(40, math.min(opts.width or 72, cols - 6))
  local list_h = math.max(5, math.min(opts.height or 16, lines - 8))
  local row, col = geometry(width, list_h)

  self.prompt_buf = scratch("explorer_picker_prompt")
  self.list_buf = scratch("explorer_picker_list")

  self.prompt_win = api.nvim_open_win(self.prompt_buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = 1,
    style = "minimal",
    border = { "╭", "─", "╮", "│", "┤", "─", "├", "│" },
    title = opts.title or " Pick ",
    title_pos = "left",
    zindex = 250,
  })
  self.list_win = api.nvim_open_win(self.list_buf, false, {
    relative = "editor",
    row = row + 3,
    col = col,
    width = width,
    height = list_h,
    style = "minimal",
    border = { "", "", "", "│", "╯", "─", "╰", "│" },
    footer = opts.footer,
    footer_pos = "right",
    focusable = false,
    zindex = 249,
  })

  local hl = "Normal:ExplorerPopupNormal,FloatBorder:ExplorerPopupBorder,FloatTitle:ExplorerPopupTitle,"
    .. "FloatFooter:ExplorerPopupFooter"
  vim.wo[self.prompt_win].winhighlight = hl
  vim.wo[self.list_win].winhighlight = hl .. ",CursorLine:ExplorerSearchCursor"
  vim.wo[self.list_win].cursorline = true
  for _, w in ipairs({ self.prompt_win, self.list_win }) do
    vim.wo[w].wrap = false
    vim.wo[w].winfixbuf = true
  end

  self:_attach()
  self:refresh()
  vim.cmd("startinsert")
  return self
end

function Picker:_attach()
  local buf = self.prompt_buf
  local group = api.nvim_create_augroup("ExplorerPicker_" .. buf, { clear = true })
  self.group = group

  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    group = group,
    buffer = buf,
    callback = function()
      local q = api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
      if q ~= self.query then
        self.query = q
        self.cursor = 1
        if self.opts.on_query_change then
          self.opts.on_query_change(q, self)
        end
        self:refresh()
      end
    end,
  })
  -- Clicking or jumping elsewhere closes the picker.
  api.nvim_create_autocmd("WinLeave", {
    group = group,
    buffer = buf,
    callback = function()
      vim.schedule(function()
        if not self.closed and api.nvim_get_current_win() ~= self.prompt_win then
          self:close({ restore = false })
        end
      end)
    end,
  })

  local function map(lhs, fn)
    vim.keymap.set({ "i", "n" }, lhs, fn, { buffer = buf, silent = true, nowait = true })
  end
  local function move(delta)
    return function()
      self:move(delta)
    end
  end
  map("<Down>", move(1))
  map("<C-n>", move(1))
  map("<C-j>", move(1))
  map("<Up>", move(-1))
  map("<C-p>", move(-1))
  map("<C-k>", move(-1))
  map("<C-d>", move(5))
  map("<C-u>", move(-5))
  map("<Esc>", function()
    self:close()
  end)
  map("<C-c>", function()
    self:close()
  end)
  map("<CR>", function()
    local item = self:selected()
    if item and self.opts.on_select then
      self.opts.on_select(item, self)
    end
  end)
  vim.keymap.set("n", "q", function()
    self:close()
  end, { buffer = buf, silent = true })
  -- Per-picker keys last, so they can override the defaults above.
  for lhs, fn in pairs(self.opts.keys or {}) do
    map(lhs, function()
      fn(self:selected(), self)
    end)
  end
end

-- ── Public methods ────────────────────────────────────────────────────────

function Picker:selected()
  return self.shown[self.cursor]
end

function Picker:set_items(items)
  self.items = items or {}
  self.cursor = 1
  self:refresh()
end

function Picker:set_title(title)
  if valid_win(self.prompt_win) then
    api.nvim_win_set_config(self.prompt_win, { title = title, title_pos = "left" })
  end
end

---Replace the query text (e.g. clear it after entering a folder).
function Picker:set_query(text)
  self.query = text or ""
  if api.nvim_buf_is_valid(self.prompt_buf) then
    api.nvim_buf_set_lines(self.prompt_buf, 0, -1, false, { self.query })
    if valid_win(self.prompt_win) then
      pcall(api.nvim_win_set_cursor, self.prompt_win, { 1, #self.query })
    end
  end
  self.cursor = 1
  self:refresh()
end

function Picker:move(delta)
  if #self.shown == 0 then
    return
  end
  self.cursor = math.max(1, math.min(#self.shown, self.cursor + delta))
  self:_sync_cursor()
  self:_paint_prompt()
end

function Picker:close(close_opts)
  if self.closed then
    return
  end
  self.closed = true
  close_opts = close_opts or {}
  pcall(api.nvim_del_augroup_by_id, self.group)
  if api.nvim_get_mode().mode:sub(1, 1) == "i" then
    vim.cmd("stopinsert")
  end
  for _, w in ipairs({ self.list_win, self.prompt_win }) do
    if valid_win(w) then
      pcall(api.nvim_win_close, w, true)
    end
  end
  if close_opts.restore ~= false and valid_win(self.prev_win) then
    pcall(api.nvim_set_current_win, self.prev_win)
  end
  if self.opts.on_close then
    self.opts.on_close(self)
  end
end

-- ── Painting ──────────────────────────────────────────────────────────────

function Picker:_paint_prompt()
  local buf = self.prompt_buf
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  local set = require("custom.ui.render").set_extmark
  pcall(set, buf, NS, 0, 0, {
    virt_text = { { SEARCH_ICON, "ExplorerSearchIconActive" } },
    virt_text_pos = "inline",
    right_gravity = false,
  })
  if self.query == "" and self.opts.placeholder then
    pcall(set, buf, NS, 0, 0, {
      virt_text = { { self.opts.placeholder, "ExplorerSearchPlaceholder" } },
      virt_text_pos = "eol",
    })
  end
  local n = #self.shown
  pcall(set, buf, NS, 0, 0, {
    virt_text = { { (" %d/%d "):format(n > 0 and self.cursor or 0, n), "ExplorerSearchCount" } },
    virt_text_pos = "right_align",
  })
end

function Picker:_sync_cursor()
  if valid_win(self.list_win) and #self.shown > 0 then
    pcall(api.nvim_win_set_cursor, self.list_win, { self.cursor, 0 })
  end
end

function Picker:refresh()
  if self.closed or not api.nvim_buf_is_valid(self.list_buf) then
    return
  end
  local filter = self.opts.filter or default_filter
  self.shown, self.positions = filter(self.items, self.query)
  self.positions = self.positions or {}
  self.cursor = math.max(1, math.min(self.cursor, math.max(#self.shown, 1)))

  local lines, marks = {}, {}
  for i, item in ipairs(self.shown) do
    local icon = item.icon and (item.icon .. " ") or ""
    local text_col = 1 + #icon
    lines[i] = " " .. icon .. item.text
    if item.icon then
      marks[#marks + 1] = { i - 1, 1, text_col, item.icon_hl or "ExplorerIconDefault" }
    end
    marks[#marks + 1] = { i - 1, text_col, text_col + #item.text, item.hl or "ExplorerFile" }
    for _, ci in ipairs(self.positions[item] or {}) do
      local ok, byte = pcall(vim.str_byteindex, item.text, "utf-32", ci, false)
      if ok and byte then
        local ok_end, extra = pcall(vim.str_utf_end, item.text, byte + 1)
        extra = ok_end and extra or 0
        marks[#marks + 1] = { i - 1, text_col + byte, text_col + byte + 1 + extra, "ExplorerSearchMatch" }
      end
    end
    if item.hint then
      marks[#marks + 1] = { i - 1, nil, nil, nil, { { item.hint .. " ", item.hint_hl or "Comment" } } }
    end
  end
  if #lines == 0 then
    lines[1] = "  " .. (self.opts.empty_text or "No matches")
    marks[#marks + 1] = { 0, 0, #lines[1], "ExplorerEmpty" }
  end

  vim.bo[self.list_buf].modifiable = true
  api.nvim_buf_set_lines(self.list_buf, 0, -1, false, lines)
  vim.bo[self.list_buf].modifiable = false
  api.nvim_buf_clear_namespace(self.list_buf, NS, 0, -1)
  local set = require("custom.ui.render").set_extmark
  for _, m in ipairs(marks) do
    if m[5] then
      pcall(set, self.list_buf, NS, m[1], 0, { virt_text = m[5], virt_text_pos = "right_align", hl_mode = "combine" })
    else
      pcall(set, self.list_buf, NS, m[1], m[2], { end_col = m[3], hl_group = m[4] })
    end
  end
  if valid_win(self.list_win) then
    vim.wo[self.list_win].cursorline = #self.shown > 0
  end
  self:_sync_cursor()
  self:_paint_prompt()
end

M.Picker = Picker
return M
