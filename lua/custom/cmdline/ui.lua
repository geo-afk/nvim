-- nvim-cmdline/ui.lua
-- Complete UI revamp:
--   * All-rounded borders (╭─╮│╯─╰│) everywhere
--   * Icon badge left strip — distinct bg, bold icon, │ separator
--   * Mode-specific accent: blue for :cmd, green for /search
--   * No winblend on the 1-line input (keeps text crisp)
--   * Completion popup: winblend=12, ▸ selector, dim kind labels
--   * Counter rendered as  [3/20]  right-aligned in search accent
--   * Hint virt_lines below input (keys cheat-sheet)
--   * Execute runs in prev_win context (fixes %s/// wrong buffer)

local M = {}

local _pkg = (...):match("^(.+)%.[^.]+$") or error("[nvim-cmdline] ui.lua must be loaded as a submodule")

local animation = require(_pkg .. ".animation")
local completion = require(_pkg .. ".completion")
local search = require(_pkg .. ".search")
local history = require(_pkg .. ".history")
local colors = require(_pkg .. ".colors")
local modes = require(_pkg .. ".modes")
local debounce = require(_pkg .. ".debounce")
local preview = require(_pkg .. ".preview")
local output = require(_pkg .. ".output")

local project = require(_pkg .. ".project")
local context = require(_pkg .. ".context")
local cmdline_config = require(_pkg .. ".config")
local text = require(_pkg .. ".core.text")
local log = require(_pkg .. ".log")

-- ---------------------------------------------------------------------------
-- Namespaces
-- ---------------------------------------------------------------------------
local NS_PROMPT = vim.api.nvim_create_namespace("nvim_cmdline_prompt")
local NS_COUNTER = vim.api.nvim_create_namespace("nvim_cmdline_counter")
local NS_HINT = vim.api.nvim_create_namespace("nvim_cmdline_hint")
local NS_BADGE = vim.api.nvim_create_namespace("nvim_cmdline_badge")

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------
local state = {
  win = nil,
  buf = nil,
  mode = nil,
  augroup = nil,
  saved_input = "",
  in_write = false,
  last_write_text = nil,
  target_row = 0,
  current_subtype = nil,
  range_win = nil,
  range_buf = nil,
  cancel_complete = nil,
  prev_win = nil,
  saved_search_reg = "",
  saved_hlsearch = true,
}

-- ---------------------------------------------------------------------------
-- Config
--
-- Defaults live in config.lua; this is the flattened runtime view of them.
-- setup() overwrites it with the user's resolved config.  Do not add literals
-- here -- they belong in config.lua, or the two drift (see F14 in
-- docs/cmdline-eval.md).
-- ---------------------------------------------------------------------------
M.config = cmdline_config.to_ui_config(cmdline_config.defaults)

-- ---------------------------------------------------------------------------
-- Mode metadata
-- ---------------------------------------------------------------------------

---@class ModeInfo
---@field icon        string  nerd-font glyph (2 display cells)
---@field icon_ascii  string  ASCII fallback label (fits inside 7-cell prompt)
---@field title_nf    string  title text (nerd font version)
---@field title       string  title text (plain / fallback)
---@field badge_hl    string
---@field sep_hl      string
---@field border_hl   string
---@field title_hl    string
---@field hint        string

local MODE_INFO = {
  cmd = {
    icon = "  ",
    icon_ascii = " :  ",
    title_nf = "  Command",
    title = " Command",
    badge_hl = "NvimCmdlineBadge",
    sep_hl = "NvimCmdlineSep",
    border_hl = "NvimCmdlineBorder",
    title_hl = "NvimCmdlineFloatTitle",
    badge = "CMD",
    hint = {
      { "Tab", "complete" },
      { "Up/Down", "history" },
      { "Enter", "run" },
      { "Esc", "close" },
    },
  },
  search_fwd = {
    icon = "  ",
    icon_ascii = " /  ",
    title_nf = "  Search ↓",
    title = " Search ↓",
    badge_hl = "NvimCmdlineBadgeSearch",
    sep_hl = "NvimCmdlineSep",
    border_hl = "NvimCmdlineSearchBorder",
    title_hl = "NvimCmdlineSearchTitle",
    badge = "FIND",
    hint = {
      { "Up/Down", "history" },
      { "Enter", "next" },
      { "Esc", "close" },
    },
  },
  search_bwd = {
    icon = "  ",
    icon_ascii = " ?  ",
    title_nf = "  Search ↑",
    title = " Search ↑",
    badge_hl = "NvimCmdlineBadgeSearch",
    sep_hl = "NvimCmdlineSep",
    border_hl = "NvimCmdlineSearchBorder",
    title_hl = "NvimCmdlineSearchTitle",
    badge = "BACK",
    hint = {
      { "Up/Down", "history" },
      { "Enter", "prev" },
      { "Esc", "close" },
    },
  },
}

---Return true when nerd-font icons should be used.
---Priority: M.config.nerd_font (explicit) → vim.g.have_nerd_font → false.
local function use_nerd_font()
  if M.config.nerd_font ~= nil then
    return M.config.nerd_font == true
  end
  return vim.g.have_nerd_font == true or vim.g.have_nerd_font == 1
end

local get_title

-- ---------------------------------------------------------------------------
-- Layout
-- ---------------------------------------------------------------------------

---True when the open/close slide should run.
---Respects vim.g.nvim_cmdline_no_animation so motion can be turned off without
---editing the config, for reduced-motion preferences (F20).
local function animate()
  if vim.g.nvim_cmdline_no_animation == true or vim.g.nvim_cmdline_no_animation == 1 then
    return false
  end
  return M.config.animation and M.config.animation.enabled == true
end

local function get_width()
  local columns = vim.o.columns
  local ratio = M.config.width_ratio
  
  -- Adaptive ratio: narrower windows get a larger ratio
  if columns < 80 then
    ratio = math.min(0.95, ratio * 1.4)
  elseif columns < 120 then
    ratio = math.min(0.85, ratio * 1.2)
  end
  
  local w = math.floor(columns * ratio)
  return math.max(M.config.min_width, math.min(M.config.max_width, w))
end

local function get_col(w)
  return math.floor((vim.o.columns - w) / 2)
end

---True when a hint row will be drawn for `mode`.
---Must agree with render_hint(), because the window height is sized from it:
---virt_lines are NOT rendered in a window whose height is 1, which is why the
---hint silently never appeared (F4 in docs/cmdline-eval.md).
---@param mode string
---@param width integer?  window width; defaults to the computed width
---@return boolean
local function wants_hint(mode, width)
  if M.config.show_hint == false then
    return false
  end
  local info = MODE_INFO[mode]
  if not info or type(info.hint) ~= "table" or #info.hint == 0 then
    return false
  end
  return (width or get_width()) >= 40
end

---Total text rows the input window needs: the input line, plus one for the
---hint's virt_line when there is one.
---@param mode string
---@param width integer?
---@return integer
local function get_height(mode, width)
  return wants_hint(mode, width) and 2 or 1
end

---Row the window's first border line sits on, so the whole float (border +
---`height` text rows + border) ends just above the cmdline.
---@param height integer?
---@return integer
local function get_target_row(height)
  height = type(height) == "number" and height or 1
  return math.max(0, vim.o.lines - vim.o.cmdheight - 2 - height)
end

-- Was a byte-counting truncate that cut multi-byte labels early (F19).
local function truncate_label(str, max_cells)
  return text.truncate(str, max_cells)
end

local function get_prev_buf()
  if state.prev_win and vim.api.nvim_win_is_valid(state.prev_win) then
    local ok, buf = pcall(vim.api.nvim_win_get_buf, state.prev_win)
    if ok and type(buf) == "number" and vim.api.nvim_buf_is_valid(buf) then
      return buf
    end
  end
  return nil
end

local function get_prev_buf_meta()
  local buf = get_prev_buf()
  if not buf then
    return nil
  end

  local name = vim.api.nvim_buf_get_name(buf)
  local basename = name ~= "" and vim.fn.fnamemodify(name, ":t") or "[No Name]"
  local ft = vim.bo[buf].filetype ~= "" and vim.bo[buf].filetype or "text"
  local modified = vim.bo[buf].modified
  local readonly = vim.bo[buf].readonly
  local line_count = vim.api.nvim_buf_line_count(buf)

  return {
    name = basename,
    ft = ft,
    modified = modified,
    readonly = readonly,
    line_count = line_count,
  }
end

local function get_variant_key(mode, subtype)
  if mode == "search_fwd" or mode == "search_bwd" then
    return "Search"
  end

  local title = subtype and subtype.title or ""
  if title:find("Lua", 1, true) or title:find("Expression", 1, true) then
    return "Lua"
  end
  if title:find("Shell", 1, true) or title:find("Terminal", 1, true) then
    return "Shell"
  end
  if title:find("Help", 1, true) then
    return "Help"
  end
  if title:find("Options", 1, true) then
    return "Opts"
  end
  if title:find("Substitute", 1, true) then
    return "Subst"
  end
  if title:find("Filter", 1, true) then
    return "Filter"
  end
  if title:find("File", 1, true) then
    return "File"
  end
  return "Cmd"
end

local function get_badge_hls(mode, subtype)
  local key = get_variant_key(mode, subtype)
  return "NvimCmdlineBadgeCol" .. key, "NvimCmdlineBadgeLabel" .. key
end

local function get_title_hls(mode, subtype)
  local key = get_variant_key(mode, subtype)
  return "NvimCmdlineTitleIcon" .. key, "NvimCmdlineTitleText" .. key
end

local function get_hint_key_hl(mode, subtype)
  local key = get_variant_key(mode, subtype)
  return "NvimCmdlineHintKey" .. key
end

local function get_title_chunks(mode, info, subtype)
  local icon_hl, text_hl = get_title_hls(mode, subtype)
  local title = vim.trim(get_title(info, subtype))
  local chunks = {
    { " " .. (info.badge or "CMD") .. " ", icon_hl },
    { " " .. title .. " ", text_hl },
  }

  if mode == "cmd" then
    chunks[#chunks + 1] = { " Live ", "NvimCmdlineBufInfoChip" }
  else
    chunks[#chunks + 1] = { " Matches ", "NvimCmdlineCounterChip" }
  end

  return chunks
end

local function get_footer_chunks(mode, subtype)
  local meta = get_prev_buf_meta()
  if not meta then
    return nil
  end

  local file_hl = mode == "cmd" and "NvimCmdlineBufInfoFile" or "NvimCmdlineBufInfoFileSearch"
  local chunks = {
    { " lines ", "NvimCmdlineFooterLabel" },
    { (" %d "):format(meta.line_count), "NvimCmdlineBufInfoMeta" },
    { "  ", "NvimCmdlineBufInfoSep" },
    { " lang ", "NvimCmdlineFooterLabel" },
    { " " .. meta.ft .. " ", "NvimCmdlineBufInfoFt" },
    { "  ", "NvimCmdlineBufInfoSep" },
    { " file ", "NvimCmdlineFooterLabel" },
    { " " .. truncate_label(meta.name, 28) .. " ", file_hl },
  }

  if meta.modified then
    chunks[#chunks + 1] = { "  ", "NvimCmdlineBufInfoSep" }
    chunks[#chunks + 1] = { " modified ", "NvimCmdlineBufInfoMod" }
  end
  if meta.readonly then
    chunks[#chunks + 1] = { "  ", "NvimCmdlineBufInfoSep" }
    chunks[#chunks + 1] = { " read-only ", "NvimCmdlineBufInfoRO" }
  end

  return chunks
end

-- ---------------------------------------------------------------------------
-- Buffer I/O
-- Buffer stays permanently modifiable to avoid E21 errors.
-- ---------------------------------------------------------------------------

local function read_input(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return ""
  end
  return (vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or "")
end

---@param col integer?  0-based byte column for the cursor; defaults to end of text
local function write_input(buf, win, text, col)
  if state.in_write then
    return
  end
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if type(text) ~= "string" then
    text = ""
  end
  state.in_write = true
  state.last_write_text = text
  pcall(vim.api.nvim_buf_set_lines, buf, 0, 1, false, { text })
  if vim.api.nvim_win_is_valid(win) then
    local target = type(col) == "number" and math.max(0, math.min(col, #text)) or #text
    pcall(vim.api.nvim_win_set_cursor, win, { 1, target })
  end
  state.in_write = false
end

---Current cursor column in the input window, as a 0-based byte offset.
---@param win integer
---@param text string
---@return integer
local function cursor_col(win, text)
  if not vim.api.nvim_win_is_valid(win) then
    return #text
  end
  local ok, pos = pcall(vim.api.nvim_win_get_cursor, win)
  if not ok or type(pos) ~= "table" then
    return #text
  end
  return math.max(0, math.min(pos[2] or #text, #text))
end

-- ---------------------------------------------------------------------------
-- Decorations
-- ---------------------------------------------------------------------------

---Render the icon badge as a virt_text inline on the prompt area.
---Automatically uses nerd-font glyphs or ASCII depending on config.
local function render_badge(buf, info, subtype)
  vim.api.nvim_buf_clear_namespace(buf, NS_BADGE, 0, -1)

  local col_hl, _ = get_badge_hls(state.mode, subtype)
  local nf = use_nerd_font()
  local icon = (subtype and type(subtype.icon) == "string" and subtype.icon ~= "") and subtype.icon or info.icon
  local ascii_icon = (info.icon_ascii or " :  "):gsub("%s+", "")
  local badge_text = nf and (" " .. icon) or (truncate_label(ascii_icon, 4))
  local arrow_icon = "  "
  
  log.try("render_badge", function()
    return require("custom.ui.render").set_extmark(buf, NS_BADGE, 0, 0, {
      virt_text = {
        { badge_text, info.badge_hl },
        { arrow_icon, "NvimCmdlinePromptIcon" },
      },
      virt_text_pos = "inline",
      right_gravity = false,
      priority = 60,
    })
  end)
end

---Return the correct window title for the current state.
get_title = function(info, subtype)
  local nf = use_nerd_font()
  if subtype and type(subtype.title) == "string" and subtype.title ~= "" then
    return subtype.title
  end
  return nf and info.title_nf or info.title
end

---Re-apply every decoration that a line replacement disturbs.
---
---Each handler used to re-render its own subset after write_input(), and every
---one of them forgot render_hint().  Routing them all through here is what stops
---that drifting again; forward-declared because render_* are defined below.
local redecorate

---Clear the prompt-background namespace.
---
---This used to paint a background span of width PROMPT_LEN, but PROMPT_LEN has
---been 0 since the badge became inline virt_text, so the extmark covered zero
---columns and drew nothing (F22).  The clear is kept because other code still
---expects the namespace to be reset as the input changes.
local function render_prompt_hl(buf)
  vim.api.nvim_buf_clear_namespace(buf, NS_PROMPT, 0, -1)
end

---Right-aligned search counter as eol virt_text.
local function render_counter(buf, count)
  vim.api.nvim_buf_clear_namespace(buf, NS_COUNTER, 0, -1)
  local label, hl = search.counter_label(count)
  log.try("render_counter", function()
    return require("custom.ui.render").set_extmark(buf, NS_COUNTER, 0, 0, {
      virt_text = { { label, hl } },
      virt_text_pos = "eol",
      priority = 100,
    })
  end)
end

---Hint row, drawn as a virt_line under the input.
---
---Only called when wants_hint() is true, because the window must already be
---2 rows tall for a virt_line to be rendered at all.
local function render_hint(buf, info, subtype)
  vim.api.nvim_buf_clear_namespace(buf, NS_HINT, 0, -1)

  local win_w = state.win and vim.api.nvim_win_get_width(state.win) or get_width()
  if not wants_hint(state.mode, win_w) then
    return
  end

  local hint = info.hint
  local key_hl = get_hint_key_hl(state.mode, subtype)
  local chunks = { { "  ", "NvimCmdlineHintPad" } }
  for i, pair in ipairs(hint) do
    chunks[#chunks + 1] = { pair[1], key_hl }
    chunks[#chunks + 1] = { " " .. pair[2], "NvimCmdlineHintDesc" }
    if i < #hint then
      chunks[#chunks + 1] = { "  •  ", "NvimCmdlineHintSep" }
    end
  end
  chunks[#chunks + 1] = { "  ", "NvimCmdlineHintPad" }

  log.try("render_hint", function()
    return require("custom.ui.render").set_extmark(buf, NS_HINT, 0, 0, {
      virt_lines = { chunks },
      virt_lines_above = false,
      -- write_input() replaces line 0 wholesale.  With default gravity the mark
      -- is pushed to row 1, which is past the only line, so the virt_line stops
      -- being drawn -- the hint vanished on <Up>, <Down>, <Tab> and on every
      -- keystroke.  Left gravity keeps it on row 0.
      right_gravity = false,
      priority = 5,
    })
  end)
end

---@param buf     integer
---@param info    table
---@param subtype table|nil
redecorate = function(buf, info, subtype)
  render_prompt_hl(buf)
  render_badge(buf, info, subtype)
  render_hint(buf, info, subtype)
end

---Update the window border title (called when subtype changes).
local function render_title(win, info, subtype)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  log.try("render_title", function()
    return vim.api.nvim_win_set_config(win, {
      title = get_title_chunks(state.mode, info, subtype),
      title_pos = "left",
      footer = get_footer_chunks(state.mode, subtype),
      footer_pos = "right",
    })
  end)
end

-- ---------------------------------------------------------------------------
-- Syntax
-- ---------------------------------------------------------------------------

local function apply_syntax(buf, subtype)
  if not M.config.syntax.enable then
    return
  end
  local lang = (subtype and type(subtype.lang) == "string") and subtype.lang or "vim"
  modes.apply_syntax(buf, lang)
end

-- ---------------------------------------------------------------------------
-- Range preview float
-- ---------------------------------------------------------------------------

local function close_range_preview()
  if state.range_win and vim.api.nvim_win_is_valid(state.range_win) then
    pcall(vim.api.nvim_win_close, state.range_win, true)
  end
  state.range_win = nil
end

---Drop the reused preview buffer. Only on cmdline close, not per keystroke.
local function discard_range_buf()
  close_range_preview()
  if state.range_buf and vim.api.nvim_buf_is_valid(state.range_buf) then
    pcall(vim.api.nvim_buf_delete, state.range_buf, { force = true })
  end
  state.range_buf = nil
end

local function parse_range_simple(range_str)
  if type(range_str) ~= "string" or range_str == "" then
    return nil
  end
  local lo_s = range_str:match("^([^,]+)")
  local hi_s = range_str:match(",(.+)$") or lo_s
  local function el(s)
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    local n = tonumber(s)
    if n then
      return n
    end
    local ok, v = pcall(vim.fn.line, s)
    return (ok and type(v) == "number" and v > 0) and v or nil
  end
  local lo, hi = el(lo_s), el(hi_s)
  if not lo or not hi then
    return nil
  end
  return math.min(lo, hi), math.max(lo, hi)
end

local function show_range_preview(input, parent_win)
  close_range_preview()
  if not M.config.range_preview.enable then
    return
  end
  if type(input) ~= "string" then
    return
  end

  local range_str = input:match("^([%%%.%$%d,'<>%+%-]+)%s*$") or input:match("^([%%%.%$%d,'<>%+%-]+)%s+")
  if not range_str then
    return
  end

  local lo, hi
  if state.prev_win and vim.api.nvim_win_is_valid(state.prev_win) then
    pcall(vim.api.nvim_win_call, state.prev_win, function()
      lo, hi = parse_range_simple(range_str)
    end)
  else
    lo, hi = parse_range_simple(range_str)
  end
  if not lo then
    return
  end

  local src_buf = state.prev_win
      and vim.api.nvim_win_is_valid(state.prev_win)
      and vim.api.nvim_win_get_buf(state.prev_win)
    or nil
  if not src_buf or not vim.api.nvim_buf_is_valid(src_buf) then
    return
  end

  local ctx = M.config.range_preview.context
  local max_ln = M.config.range_preview.max_lines
  local total = vim.api.nvim_buf_line_count(src_buf)
  local first = math.max(1, lo - ctx)
  local last = math.min(total, hi + ctx)
  local lines = vim.api.nvim_buf_get_lines(src_buf, first - 1, last, false)
  if #lines == 0 then
    return
  end
  if #lines > max_ln then
    lines = vim.list_slice(lines, 1, max_ln)
    lines[#lines + 1] = ("  … (%d more lines)"):format(last - first + 1 - max_ln)
  end

  local ok_c, pc = pcall(vim.api.nvim_win_get_config, parent_win)
  if not ok_c then
    return
  end

  local width = type(pc.width) == "number" and pc.width or 60
  local height = math.min(#lines, max_ln + 1)
  local row = math.max(0, (type(pc.row) == "number" and pc.row or 0) - height - 2)

  -- Reuse one buffer/window instead of creating and destroying a float on every
  -- keystroke (F13).  bufhidden is "hide", not "wipe", so the buffer outlives a
  -- close and can be refilled.
  local pbuf = state.range_buf
  if not (pbuf and vim.api.nvim_buf_is_valid(pbuf)) then
    pbuf = require("custom.ui.buffer").create_raw(false, true)
    vim.api.nvim_set_option_value("buftype", "nofile", { buf = pbuf })
    vim.api.nvim_set_option_value("bufhidden", "hide", { buf = pbuf })
    vim.api.nvim_set_option_value("swapfile", false, { buf = pbuf })
    state.range_buf = pbuf
  end
  vim.api.nvim_set_option_value("modifiable", true, { buf = pbuf })
  vim.api.nvim_buf_set_lines(pbuf, 0, -1, false, lines)
  vim.api.nvim_set_option_value("modifiable", false, { buf = pbuf })

  local pwin = require("custom.ui.window").open_raw(pbuf, false, {
    relative = "editor",
    row = row,
    col = type(pc.col) == "number" and pc.col or 0,
    width = width,
    height = height,
    style = "minimal",
    border = M.config.border_cmd or M.config.border,
    title = (" Lines %d – %d "):format(lo, hi),
    title_pos = "left",
    zindex = cmdline_config.zindex.range_preview,
    focusable = false,
  })
  vim.api.nvim_set_option_value(
    "winhighlight",
    "Normal:NvimCmdlineOutput,FloatBorder:NvimCmdlineOutputBorder," .. "FloatTitle:NvimCmdlineFloatTitle",
    { win = pwin }
  )
  pcall(vim.api.nvim_set_option_value, "winblend", 10, { win = pwin })

  local ns = vim.api.nvim_create_namespace("nvim_cmdline_range_hl")
  for i = 1, #lines do
    local abs = first + i - 1
    if abs >= lo and abs <= hi then
      pcall(require("custom.ui.render").set_extmark, pbuf, ns, i - 1, 0, {
        line_hl_group = "NvimCmdlineMenuSel",
        priority = 10,
      })
    end
  end
  state.range_win = pwin
end

-- ---------------------------------------------------------------------------
-- Output float
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Blink.cmp suppression
-- ---------------------------------------------------------------------------

-- Cache the blink.cmp module so pcall(require) isn't called on every open/close.
local _blink_cache = nil
local _blink_checked = false

-- State blink was in before we suppressed it, so closing the cmdline restores
-- that rather than unconditionally switching it on.  Previously this stored a
-- literal `true` and re-enabled blink on close even if the user had turned it
-- off themselves (F15 in docs/cmdline-eval.md).
local blink_prev_enabled = nil ---@type boolean|nil

---@return table|false
local function get_blink()
  if not _blink_checked then
    local ok, mod = pcall(require, "blink.cmp")
    _blink_cache = (ok and type(mod) == "table") and mod or false
    _blink_checked = true
  end
  return _blink_cache
end

---Read blink's current enabled state, or nil when it cannot be determined.
---@param blink table
---@return boolean|nil
local function blink_is_enabled(blink)
  if type(blink.is_enabled) == "function" then
    local ok, v = pcall(blink.is_enabled)
    if ok and type(v) == "boolean" then
      return v
    end
  end
  -- Fall back to the global the set_enabled-less path writes.
  if type(vim.g.blink_cmp_enabled) == "boolean" then
    return vim.g.blink_cmp_enabled
  end
  return nil
end

---@param blink table
---@param value boolean
local function blink_apply(blink, value)
  if type(blink.set_enabled) == "function" then
    pcall(blink.set_enabled, value)
  else
    vim.g.blink_cmp_enabled = value or nil
  end
end

---@param enable boolean  true to restore, false to suppress
local function blink_set_enabled(enable)
  local blink = get_blink()
  if not blink then
    return
  end

  if enable then
    -- Only act if we were the one who suppressed it.
    if blink_prev_enabled ~= nil then
      blink_apply(blink, blink_prev_enabled)
      blink_prev_enabled = nil
    end
    return
  end

  -- Remember what to go back to.  Default to true only when blink gives us no
  -- way to ask, which matches its own default.
  if blink_prev_enabled == nil then
    local current = blink_is_enabled(blink)
    blink_prev_enabled = current == nil and true or current
  end
  blink_apply(blink, false)
end

-- ---------------------------------------------------------------------------
-- Close
-- ---------------------------------------------------------------------------

---@param skip_nohl boolean?
---@param skip_nohl boolean?  do not clear search highlighting
---@param immediate boolean?  close synchronously, skipping the slide-out
function M.close(skip_nohl, immediate)
  blink_set_enabled(true)
  if state.cancel_complete then
    state.cancel_complete()
    state.cancel_complete = nil
  end
  completion.close()
  completion.reset_cache()
  discard_range_buf()
  if M.config.live_preview and M.config.live_preview.enable then
    preview.clear(state.prev_win)
  end
  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
    state.augroup = nil
  end

  local win = state.win
  local buf = state.buf
  local mode = state.mode
  local prev_win = state.prev_win
  state.win = nil
  state.buf = nil
  state.mode = nil
  state.current_subtype = nil
  state.last_write_text = nil
  state.target_row = 0
  state.prev_win = nil

  if not (win and vim.api.nvim_win_is_valid(win)) then
    return
  end

  local function finalize()
    if not skip_nohl and (mode == "search_fwd" or mode == "search_bwd") then
      if prev_win and vim.api.nvim_win_is_valid(prev_win) then
        pcall(vim.api.nvim_win_call, prev_win, function()
          vim.cmd("nohlsearch")
        end)
      else
        vim.cmd("nohlsearch")
      end
    end
  end

  -- Only leave insert mode if we are still IN the prompt.  This used to fire
  -- unconditionally from the slide-out callback ~52 ms after close(), by which
  -- time execute() had already switched to prev_win and run the command -- so a
  -- command that enters insert mode (:startinsert, :normal! A, a snippet) had
  -- it cancelled out from under it.  (F7 in docs/cmdline-eval.md.)
  local function leave_insert()
    if buf and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_get_current_buf() ~= buf then
      return
    end
    if vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
      vim.cmd("stopinsert")
    end
  end

  -- execute() closes with immediate = true: the command must not start while
  -- the prompt is still open and focused, which is what the animated path did.
  if animate() and not immediate then
    animation.slide_out(win, {
      steps = M.config.animation.steps,
      duration_ms = math.floor(M.config.animation.duration_ms * 0.7),
    }, function()
      if vim.api.nvim_win_is_valid(win) then
        pcall(vim.api.nvim_win_close, win, true)
      end
      vim.schedule(function()
        leave_insert()
        vim.schedule(finalize)
      end)
    end)
  else
    leave_insert()
    pcall(vim.api.nvim_win_close, win, true)
    vim.schedule(finalize)
  end
end

-- ---------------------------------------------------------------------------
-- Execute  (runs in prev_win context so %s/// hits the right buffer)
-- ---------------------------------------------------------------------------

local function execute(buf, mode)
  local input = read_input(buf)
  local prev_win = state.prev_win
  -- Synchronous close: the prompt must be gone and unfocused before the command
  -- runs, otherwise it executes against a window that is still sliding out.
  M.close(true, true)
  if input == "" then
    return
  end

  local function restore_and_run(fn)
    vim.schedule(function()
      if
        type(prev_win) == "number"
        and vim.api.nvim_win_is_valid(prev_win)
        and vim.api.nvim_get_current_win() ~= prev_win
      then
        pcall(vim.api.nvim_set_current_win, prev_win)
      end
      fn()
    end)
  end

  if mode == "cmd" then
    history.add(":", input)
    restore_and_run(function()
      -- NOTE: nvim_exec2() with output=true silently captures nothing when the
      -- cmdline-mode context has set redir_off=true (Neovim issue #35321).
      -- vim.fn.execute() explicitly resets redir_off before running the command,
      -- so it reliably captures output from :echo, :messages, :lua print(), etc.
      vim.g.custom_cmdline_busy = true
      local ok, result = pcall(vim.fn.execute, input)
      vim.g.custom_cmdline_busy = false

      local out, is_error
      if ok then
        out = type(result) == "string" and result or ""
        out = out:gsub("\nPress ENTER.*$", ""):gsub("^%s+", ""):gsub("%s+$", "")
        is_error = false
      else
        out = tostring(result):gsub("^Vim%([^)]*%):", ""):gsub("^Vim:", ""):gsub("^%s+", "")
        is_error = true
      end
      if out ~= "" then
        output.show({
          lines = vim.split(out, "\n", { plain = true }),
          is_error = is_error,
          command = input,
          border = M.config.border_cmd or M.config.border,
          max_width = get_width(),
          target_row = get_target_row(get_height(mode)),
          config = M.config.output,
        })
      end
    end)
  elseif mode == "search_fwd" or mode == "search_bwd" then
    local dir = mode == "search_fwd" and "/" or "?"
    history.add(dir, input)
    restore_and_run(function()
      search.commit(input, dir)
    end)
  end
end

-- ---------------------------------------------------------------------------
-- Completion sources
--
-- cmd mode completes an ex-command token: candidates come from getcompletion()
-- and only the token is replaced, so ":lua vim.ap" + "api" -> ":lua vim.api".
--
-- search mode completes a whole pattern from buffer words, so the accepted
-- word replaces the entire input and the match counter must be recomputed.
-- ---------------------------------------------------------------------------

---@param mode string
---@return { fetch:fun(input:string, explicit:boolean):string[], apply:fun(input:string, sel:string):string, query:fun(input:string):string, prefix:fun(input:string):string, on_accept:fun(text:string)? }
local function completion_source(mode)
  if mode == "search_fwd" or mode == "search_bwd" then
    local dir = mode == "search_fwd" and "/" or "?"
    return {
      fetch = function(input)
        return completion.get_buffer_words(input)
      end,
      apply = function(_, sel)
        return sel
      end,
      query = function(input)
        return input
      end,
      prefix = function()
        return ""
      end,
      on_accept = function(text)
        if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
          render_counter(state.buf, search.update(text, dir, state.prev_win))
        end
      end,
    }
  end

  return {
    fetch = function(input, explicit)
      return completion.get_completions(input, { explicit = explicit })
    end,
    apply = context.apply_selection,
    query = function(input)
      return context.get_context(input).fragment
    end,
    prefix = function(input)
      local ctx = context.get_context(input)
      return ctx.head .. ctx.qualifier
    end,
  }
end

-- ---------------------------------------------------------------------------
-- Keymap helpers
-- ---------------------------------------------------------------------------

local function km(buf, lhs, fn)
  local bo = { buffer = buf, noremap = true, silent = true, nowait = true }
  if type(lhs) == "string" then
    if lhs ~= false then
      vim.keymap.set({ "i", "n" }, lhs, fn, bo)
    end
  elseif type(lhs) == "table" then
    for _, l in ipairs(lhs) do
      if type(l) == "string" then
        vim.keymap.set({ "i", "n" }, l, fn, bo)
      end
    end
  end
end

local function km_i(buf, lhs, fn)
  local bo = { buffer = buf, noremap = true, silent = true, nowait = true }
  if type(lhs) == "string" then
    if lhs ~= false then
      vim.keymap.set("i", lhs, fn, bo)
    end
  elseif type(lhs) == "table" then
    for _, l in ipairs(lhs) do
      if type(l) == "string" then
        vim.keymap.set("i", l, fn, bo)
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Keymaps
-- ---------------------------------------------------------------------------

local function setup_keymaps(buf, win, mode, info)
  local kc = M.config.keymaps

  km(buf, kc.confirm, function()
    execute(buf, mode)
  end)

  local function dismiss()
    if mode == "search_fwd" or mode == "search_bwd" then
      search.cancel(state.saved_search_reg, state.saved_hlsearch)
    end
    M.close(false)
  end
  km(buf, kc.dismiss, dismiss)

  -- ── Completion ────────────────────────────────────────────────────────────
  -- Previously this whole block was gated on `mode == "cmd"`, while
  -- setup_autocmds() opened a buffer-word popup in search mode too.  The
  -- result was a popup that <Tab> could not navigate and <CR> could not
  -- accept (F5 in docs/cmdline-eval.md).  The source and the insertion rule
  -- differ per mode, so they are parameterised rather than skipped.
  local source = completion_source(mode)

  local function refresh_decorations()
    redecorate(buf, info, state.current_subtype)
  end

  ---Write `sel` into the input and update everything that depends on it.
  local function accept(input, sel)
    write_input(buf, win, source.apply(input, sel))
    refresh_decorations()
    if source.on_accept then
      source.on_accept(read_input(buf))
    end
  end

  local function do_complete(forward)
    if state.cancel_complete then
      state.cancel_complete()
    end
    completion.lock()
    local input = read_input(buf)

    if completion.is_open() then
      local sel = forward and completion.select_next() or completion.select_prev()
      if sel then
        accept(input, sel)
      end
      return
    end

    completion.unlock()
    local items = source.fetch(input, true)

    if #items == 1 then
      accept(input, items[1])
      completion.unlock()
    elseif #items > 1 then
      completion.open(win, items, source.query(input), source.prefix(input), state.target_row, mode)
      completion.lock()
      local sel = forward and completion.select_next() or completion.select_prev()
      if sel then
        accept(input, sel)
      end
    else
      completion.unlock()
    end
  end

  km_i(buf, kc.complete, function()
    do_complete(true)
  end)
  km_i(buf, kc.complete_prev, function()
    do_complete(false)
  end)

  km_i(buf, kc.complete_show, function()
    if state.cancel_complete then
      state.cancel_complete()
    end
    completion.unlock()
    local input = read_input(buf)
    local items = source.fetch(input, true)
    if #items > 0 then
      completion.open(win, items, source.query(input), source.prefix(input), state.target_row, mode)
    else
      completion.close()
    end
  end)

  -- History
  local hist_type = mode == "cmd" and ":" or (mode == "search_fwd" and "/" or "?")

  local function update_counter_for(text)
    if mode == "search_fwd" or mode == "search_bwd" then
      local dir = mode == "search_fwd" and "/" or "?"
      local count = search.update(text, dir, state.prev_win)
      render_counter(buf, count)
    end
  end

  km_i(buf, kc.hist_older, function()
    completion.close()
    close_range_preview()
    local e = history.older(hist_type)
    if e then
      write_input(buf, win, e)
      redecorate(buf, info, state.current_subtype)
      update_counter_for(e)
    end
  end)

  km_i(buf, kc.hist_newer, function()
    completion.close()
    close_range_preview()
    local text = history.newer(hist_type) or state.saved_input
    write_input(buf, win, text)
    redecorate(buf, info, state.current_subtype)
    update_counter_for(text)
  end)

  km_i(buf, kc.word_del, function()
    local line = read_input(buf)
    local text, col = context.delete_word_before(line, cursor_col(win, line))
    write_input(buf, win, text, col)
    state.saved_input = text
    redecorate(buf, info, state.current_subtype)
  end)

  km_i(buf, kc.line_del, function()
    local line = read_input(buf)
    local text, col = context.delete_before(line, cursor_col(win, line))
    write_input(buf, win, text, col)
    state.saved_input = text
    completion.close()
    close_range_preview()
    if (mode == "search_fwd" or mode == "search_bwd") and text == "" then
      search.cancel(state.saved_search_reg, state.saved_hlsearch)
      render_counter(buf, { current = 0, total = 0, incomplete = false })
    end
    redecorate(buf, info, state.current_subtype)
  end)

  km_i(buf, kc.go_home, function()
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_set_cursor, win, { 1, 0 })
    end
  end)

  km_i(buf, kc.go_end, function()
    if vim.api.nvim_win_is_valid(win) then
      local line = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
      pcall(vim.api.nvim_win_set_cursor, win, { 1, #line })
    end
  end)

  km_i(buf, "<Left>", function()
    if not vim.api.nvim_win_is_valid(win) then
      return
    end
    local pos = vim.api.nvim_win_get_cursor(win)
    if pos[2] <= 0 then
      return
    end
    pcall(vim.api.nvim_win_set_cursor, win, { 1, pos[2] - 1 })
  end)

  km_i(buf, { "<BS>", "<C-h>" }, function()
    if not vim.api.nvim_win_is_valid(win) then
      return
    end
    local pos = vim.api.nvim_win_get_cursor(win)
    if pos[2] <= 0 then
      return
    end
    vim.api.nvim_feedkeys(vim.keycode("<BS>"), "n", false)
  end)
end

-- ---------------------------------------------------------------------------
-- Autocmds
-- ---------------------------------------------------------------------------

local function setup_autocmds(buf, win, mode, info)
  local ag = vim.api.nvim_create_augroup("NvimCmdlineBuffer_" .. tostring(buf), { clear = true })
  state.augroup = ag

  -- Same source the keymaps use, so the auto-opened popup and the <Tab>-opened
  -- popup are always the same list (F5).
  local source = completion_source(mode)

  local function do_update(input)
    if not state.win or not vim.api.nvim_buf_is_valid(buf) then
      return
    end

    -- Live buffer preview
    if M.config.live_preview and M.config.live_preview.enable and mode == "cmd" then
      preview.update(input, state.prev_win)
    end

    -- Search modes drive hlsearch and the match counter on every keystroke.
    if mode == "search_fwd" or mode == "search_bwd" then
      local dir = mode == "search_fwd" and "/" or "?"
      render_counter(buf, search.update(input, dir, state.prev_win))
    end

    -- Completion goes through the same source as <Tab>, so the popup the user
    -- sees while typing is always one they can actually operate (F5).
    if input == "" or #input < M.config.completion.min_length then
      completion.close()
      return
    end
    if not M.config.completion.auto_open then
      return
    end

    local items = source.fetch(input, false)
    if #items > 0 then
      completion.open(win, items, source.query(input), source.prefix(input), state.target_row, mode)
    else
      completion.close()
    end
  end

  local debounced, cancel = debounce.new(do_update, M.config.completion.debounce_ms)
  state.cancel_complete = cancel

  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    buffer = buf,
    group = ag,
    callback = function()
      if state.in_write then
        return
      end

      local line = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
      local input = line

      -- Tab-cycle guard: if buffer changed to what Tab wrote, skip completion
      if state.last_write_text ~= nil then
        local was_tab = (input == state.last_write_text)
        state.last_write_text = nil
        if was_tab then
          redecorate(buf, info, state.current_subtype)
          return
        end
      end

      state.saved_input = input
      completion.unlock()

      -- Subtype detection and title update
      if mode == "cmd" then
        local subtype = modes.detect_cmd(input)
        if subtype ~= state.current_subtype then
          state.current_subtype = subtype
          redecorate(buf, info, subtype)
          render_title(win, info, subtype)
          apply_syntax(buf, subtype)
        end
        show_range_preview(input, win)
      end

      debounced(input)
    end,
  })

  -- Keep in insert mode
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = ag,
    pattern = "*:n",
    callback = function()
      if vim.api.nvim_get_current_buf() ~= buf then
        return
      end
      if state.win and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_get_current_win() == state.win then
        vim.schedule(function()
          if state.win and vim.api.nvim_win_is_valid(state.win) then
            vim.cmd("startinsert!")
          end
        end)
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinLeave", {
    group = ag,
    callback = function()
      vim.schedule(function()
        local cw = vim.api.nvim_get_current_win()
        if cw ~= state.win and cw ~= completion.get_win() then
          completion.close()
        end
      end)
    end,
  })
end

-- ---------------------------------------------------------------------------
-- Open
-- ---------------------------------------------------------------------------

---Open the cmdline float.
---@param mode  string   "cmd" | "search_fwd" | "search_bwd"
---@param opts  table?   { default=string, prev_win=integer }
---@return integer
function M.open(mode, opts)
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    M.close()
  end

  opts = opts or {}
  mode = mode or "cmd"

  local info = MODE_INFO[mode]
  if not info then
    vim.notify("[nvim-cmdline] unknown mode: " .. tostring(mode), vim.log.levels.ERROR)
    return -1
  end

  -- Highlights are defined once in setup() and re-applied on ColorScheme (see
  -- init.lua).  They were previously redefined on every ":" press — 148
  -- nvim_set_hl calls, three times over, because update_accent() below calls
  -- setup_highlights() again.  update_accent() now no-ops when the accent is
  -- unchanged, so the only remaining cost is a cwd-cached project lookup.
  completion.reset_cache()

  -- Capture original window
  state.prev_win = (type(opts.prev_win) == "number" and vim.api.nvim_win_is_valid(opts.prev_win)) and opts.prev_win
    or vim.api.nvim_get_current_win()

  -- Project context detection
  local ctx = project.detect()
  colors.update_accent(ctx.color)

  -- Save search state
  state.saved_search_reg = vim.fn.getreg("/")
  state.saved_hlsearch = vim.opt.hlsearch:get()

  local width = get_width()
  local col = get_col(width)
  -- The window needs a second text row when a hint will be drawn: virt_lines
  -- are not rendered at height 1 (F4).  target_row shifts up to match, so the
  -- float still ends just above the cmdline.
  local height = get_height(mode, width)
  local target_row = get_target_row(height)
  local default = type(opts.default) == "string" and opts.default or ""

  state.target_row = target_row

  -- Subtype
  local subtype = mode == "cmd" and modes.detect_cmd(default) or modes.detect_search(mode)
  state.current_subtype = subtype

  -- Resolve border: prefer per-mode config strings, fall back to border table.
  local border = (mode == "cmd" and M.config.border_cmd)
    or ((mode == "search_fwd" or mode == "search_bwd") and M.config.border_search)
    or M.config.border

  -- ── Buffer ────────────────────────────────────────────────────────────────
  local buf = require("custom.ui.buffer").create_raw(false, true)
  vim.api.nvim_set_option_value("buftype", "nofile", { buf = buf })
  vim.api.nvim_set_option_value("bufhidden", "wipe", { buf = buf })
  vim.api.nvim_set_option_value("filetype", "nvim-cmdline", { buf = buf })
  vim.api.nvim_set_option_value("undolevels", -1, { buf = buf })
  pcall(vim.api.nvim_buf_set_var, buf, "completion", false)
  pcall(vim.api.nvim_set_option_value, "completefunc", "", { buf = buf })
  pcall(vim.api.nvim_set_option_value, "omnifunc", "", { buf = buf })
  blink_set_enabled(false)

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { default })

  -- ── Window ────────────────────────────────────────────────────────────────
  local start_row = animate() and (target_row + M.config.animation.steps + 1) or target_row

  local title_text = get_title_chunks(mode, info, subtype)

  local win = require("custom.ui.window").open_raw(buf, true, {
    relative = "editor",
    row = start_row,
    col = col,
    width = width,
    height = height,
    style = "minimal",
    border = border,
    title = title_text,
    title_pos = "left",
    footer = get_footer_chunks(mode, subtype),
    footer_pos = "right",
    zindex = cmdline_config.zindex.input,
  })

  vim.api.nvim_set_option_value(
    "winhighlight",
    ("Normal:NvimCmdlineNormal,FloatBorder:%s,FloatTitle:%s"):format(info.border_hl, info.title_hl),
    { win = win }
  )
  vim.api.nvim_set_option_value("wrap", false, { win = win })
  vim.api.nvim_set_option_value("cursorline", false, { win = win })
  vim.api.nvim_set_option_value("scrolloff", 0, { win = win })
  -- Soft winblend for Modern look
  pcall(vim.api.nvim_set_option_value, "winblend", 10, { win = win })

  -- ── State ─────────────────────────────────────────────────────────────────
  state.win = win
  state.buf = buf
  state.mode = mode
  state.saved_input = default
  state.in_write = false
  state.cancel_complete = nil

  -- ── Decorations ───────────────────────────────────────────────────────────
  redecorate(buf, info, subtype)

  if mode == "search_fwd" or mode == "search_bwd" then
    render_counter(buf, { current = 0, total = 0, incomplete = false })
    if default ~= "" then
      local dir = mode == "search_fwd" and "/" or "?"
      local count = search.update(default, dir, state.prev_win)
      render_counter(buf, count)
    end
  end

  apply_syntax(buf, subtype)

  -- ── Cursor + insert mode ──────────────────────────────────────────────────
  pcall(vim.api.nvim_win_set_cursor, win, { 1, #default })
  vim.cmd("startinsert!")

  -- ── Keymaps / autocmds ────────────────────────────────────────────────────
  local hist_char = mode == "cmd" and ":" or (mode == "search_fwd" and "/" or "?")
  history.reset(hist_char)
  setup_keymaps(buf, win, mode, info)
  setup_autocmds(buf, win, mode, info)

  -- ── Animation ─────────────────────────────────────────────────────────────
  if animate() then
    animation.slide_in(win, target_row, {
      steps = M.config.animation.steps,
      duration_ms = M.config.animation.duration_ms,
    })
  end

  return win
end

return M
