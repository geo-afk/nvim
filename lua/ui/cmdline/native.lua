-- nvim-cmdline/native.lua
-- Phase 4 of docs/cmdline-eval.md: style Neovim's OWN cmdline instead of
-- replacing it.
--
-- Background.  The float engine (ui.lua) remaps ":" "/" "?" to a scratch
-- buffer and re-implements the command line.  That is why this config has no
-- c_CTRL-R, no c_CTRL-F cmdline-window, no cmdline-block continuation for
-- :function / :if / :for, no c_CTRL-V literal insert, no :s///c confirm, no
-- native 'incsearch' or 'inccommand', and why ":!cmd" is captured instead of
-- shown (F8 in the audit).  None of that can be fixed inside that design,
-- because Neovim never enters cmdline mode at all.
--
-- Neovim 0.12 already renders the cmdline through vim._core.ui2.cmdline, into
-- ui.wins.cmd, and this config already enables ui2 for messages
-- (lua/ui/messages.lua).  So the cmdline is drawn by code that handles every one
-- of those cases -- we only have to make it look like the float did.
--
-- This module therefore wraps ui2's cmdline handlers the same way
-- lua/ui/messages.lua wraps vim._core.ui2.messages: call the original, then
-- restyle.  Neovim keeps running the cmdline; we only decorate it.
--
-- Opt in with:  require("ui.cmdline").setup({ engine = "native" })
-- The default is still "float", so nothing changes unless you ask for it.

local M = {}

local _pkg = (...):match("^(.+)%.[^.]+$") or error("[nvim-cmdline] native.lua must be a submodule")
local colors = require(_pkg .. ".colors")
local modes = require(_pkg .. ".modes")
local log = require(_pkg .. ".log")

local NS = vim.api.nvim_create_namespace("nvim_cmdline_native")

local state = {
  enabled = false,
  originals = nil, ---@type table|nil
  ui = nil, ---@type table|nil
  cmd = nil, ---@type table|nil
}

-- ---------------------------------------------------------------------------
-- Mode detection from the event payload
-- ---------------------------------------------------------------------------

---Join the cmdline_show content chunks into the typed text.
---@param content table  array of [attr_id, text] (or [attr_id, text, hl_id])
---@return string
local function content_text(content)
  if type(content) ~= "table" then
    return ""
  end
  local parts = {}
  for _, chunk in ipairs(content) do
    parts[#parts + 1] = type(chunk) == "table" and tostring(chunk[2] or "") or ""
  end
  return table.concat(parts)
end

---Map the cmdline's first character to one of our modes.
---firstc is getcmdtype(): ":" for ex, "/" and "?" for search, "=" for
---c_CTRL-R_=, "@" for input(), ">" for debug mode.
---@param firstc string
---@return string
local function mode_of(firstc)
  if firstc == "/" then
    return "search_fwd"
  elseif firstc == "?" then
    return "search_bwd"
  end
  return "cmd"
end

-- ---------------------------------------------------------------------------
-- Decoration
-- ---------------------------------------------------------------------------

---@param mode string
---@return string border_hl, string title_hl
local function mode_highlights(mode)
  if mode == "search_fwd" or mode == "search_bwd" then
    return "NvimCmdlineSearchBorder", "NvimCmdlineSearchTitle"
  end
  return "NvimCmdlineBorder", "NvimCmdlineFloatTitle"
end

---Title chunks for the border, mirroring the float engine's look.
---@param mode string
---@param subtype table|nil
---@return table
local function title_chunks(mode, subtype)
  local badge = mode == "cmd" and "CMD" or (mode == "search_fwd" and "FIND" or "BACK")
  local label = subtype and vim.trim(tostring(subtype.title or "")) or ""
  if label == "" then
    label = mode == "cmd" and "Command" or "Search"
  end
  local icon_hl, text_hl = "NvimCmdlineTitleIconCmd", "NvimCmdlineTitleTextCmd"
  if mode ~= "cmd" then
    icon_hl, text_hl = "NvimCmdlineTitleIconSearch", "NvimCmdlineTitleTextSearch"
  end
  return {
    { " " .. badge .. " ", icon_hl },
    { " " .. label .. " ", text_hl },
  }
end

---Apply our chrome to ui2's cmdline window.
---@param text   string  the typed text (without firstc)
---@param firstc string
local function decorate(text, firstc)
  local ui = state.ui
  if not ui then
    return
  end
  local win, buf = ui.wins and ui.wins.cmd, ui.bufs and ui.bufs.cmd
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end

  local mode = mode_of(firstc)
  local subtype = mode == "cmd" and modes.detect_cmd(text) or modes.detect_search(mode)
  local border_hl, title_hl = mode_highlights(mode)

  log.try("native.winhighlight", function()
    return vim.api.nvim_set_option_value(
      "winhighlight",
      ("Normal:NvimCmdlineNormal,NormalFloat:NvimCmdlineNormal,FloatBorder:%s,FloatTitle:%s"):format(
        border_hl,
        title_hl
      ),
      { scope = "local", win = win }
    )
  end)

  -- Re-assert border and title on every show.  lua/ui/messages.lua's style_win()
  -- also restyles ui2's windows (it gives them notification chrome), and
  -- cmdline_show fires on each keystroke, so applying it here keeps the
  -- cmdline looking like a cmdline rather than a notification.
  log.try("native.win_config", function()
    return vim.api.nvim_win_set_config(win, {
      title = title_chunks(mode, subtype),
      title_pos = "left",
    })
  end)

  -- Mode badge, as inline virt_text before the leading ":" / "/" / "?".
  vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  local row = state.cmd and state.cmd.srow or 0
  if row >= 0 and row < vim.api.nvim_buf_line_count(buf) then
    local icon = (subtype and type(subtype.icon) == "string" and subtype.icon ~= "") and subtype.icon or " "
    log.try("native.badge", function()
      return vim.api.nvim_buf_set_extmark(buf, NS, row, 0, {
        virt_text = { { " " .. icon, mode == "cmd" and "NvimCmdlineBadge" or "NvimCmdlineBadgeSearch" } },
        virt_text_pos = "inline",
        right_gravity = false,
        priority = 60,
        undo_restore = false,
        invalidate = true,
      })
    end)
  end
end

---Remove our decorations.
local function undecorate()
  local ui = state.ui
  local buf = ui and ui.bufs and ui.bufs.cmd
  if buf and vim.api.nvim_buf_is_valid(buf) then
    vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  end
end

-- ---------------------------------------------------------------------------
-- Enable / disable
-- ---------------------------------------------------------------------------

---@return boolean ok, string? err
function M.available()
  local ok_ui, ui = pcall(require, "vim._core.ui2")
  if not ok_ui or type(ui) ~= "table" then
    return false, "vim._core.ui2 is unavailable (needs Neovim 0.12+)"
  end
  local ok_cmd, cmd = pcall(require, "vim._core.ui2.cmdline")
  if not ok_cmd or type(cmd) ~= "table" or type(cmd.cmdline_show) ~= "function" then
    return false, "vim._core.ui2.cmdline is unavailable"
  end
  return true
end

---Wrap ui2's cmdline handlers so the native cmdline wears our chrome.
---
---Deliberately does NOT call vim.ui_attach: attaching a second consumer of
---ext_cmdline / ext_popupmenu alongside ui2 makes the two compete for the same
---events.  Wrapping ui2's own handlers keeps exactly one renderer.
---@return boolean ok
function M.enable()
  if state.enabled then
    return true
  end

  local ok, err = M.available()
  if not ok then
    vim.notify("[nvim-cmdline] native engine unavailable: " .. tostring(err), vim.log.levels.WARN)
    return false
  end

  state.ui = require("vim._core.ui2")
  state.cmd = require("vim._core.ui2.cmdline")
  local cmd = state.cmd

  state.originals = {
    cmdline_show = cmd.cmdline_show,
    cmdline_hide = cmd.cmdline_hide,
  }

  cmd.cmdline_show = function(content, pos, firstc, prompt, indent, level, hl_id)
    local res = state.originals.cmdline_show(content, pos, firstc, prompt, indent, level, hl_id)
    -- An input() prompt supplies its own prompt text and highlight; leave those
    -- alone rather than stamping a CMD badge over them.
    if not prompt or prompt == "" then
      decorate(content_text(content), firstc or ":")
    end
    return res
  end

  cmd.cmdline_hide = function(level, abort)
    undecorate()
    return state.originals.cmdline_hide(level, abort)
  end

  state.enabled = true
  return true
end

---Restore ui2's own handlers.
function M.disable()
  if not state.enabled then
    return
  end
  undecorate()
  local cmd, originals = state.cmd, state.originals
  if cmd and originals then
    cmd.cmdline_show = originals.cmdline_show
    cmd.cmdline_hide = originals.cmdline_hide
  end
  state.enabled = false
  state.originals = nil
end

---@return boolean
function M.is_enabled()
  return state.enabled
end

-- ---------------------------------------------------------------------------
-- Test seam
--
-- ui2.enable() returns early when no UI is attached, so ui.wins.cmd /
-- ui.bufs.cmd never exist in a headless test run and the handlers never fire.
-- These let the spec exercise the part this module actually owns -- the
-- decoration -- against a window it creates itself.
-- ---------------------------------------------------------------------------

M._internal = {
  content_text = content_text,
  mode_of = mode_of,
  title_chunks = title_chunks,
  mode_highlights = mode_highlights,
  decorate = decorate,
  undecorate = undecorate,
  ns = NS,
}

---Point the module at a stand-in for vim._core.ui2 (tests only).
---@param ui table|nil   { wins = { cmd = win }, bufs = { cmd = buf } }
---@param cmd table|nil  { srow = integer }
function M._set_ui(ui, cmd)
  state.ui = ui
  state.cmd = cmd or { srow = 0 }
end

return M
