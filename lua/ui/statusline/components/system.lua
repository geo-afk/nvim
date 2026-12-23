-- =============================================================================
-- statusline/components/system.lua  (cached CWD edition)
-- =============================================================================
--
-- PERFORMANCE FIX
-- ────────────────
-- getcwd() + fnamemodify() were called on every eval(). They're now cached in
-- _cwd_cache and rebuilt only when DirChanged fires (via M.invalidate_cwd()).
--
-- Everything else (OS icon, paste/spell/wrap/macro) is cheap and stays live.
-- =============================================================================

local M = {}
local hl = require("ui.statusline.highlights").hl
local utils = require("ui.statusline.utils")

-- ---------------------------------------------------------------------------
-- OS detection — computed exactly once at module load
-- ---------------------------------------------------------------------------
local os_icon = (function()
  local uname = vim.uv.os_uname()
  local sysname = (uname.sysname or ""):lower()
  if sysname:find("darwin") then
    return "󰀵 "
  elseif sysname:find("windows") or sysname:find("mingw") then
    return "󰍲 "
  else
    return "󰌽 "
  end
end)()

-- ---------------------------------------------------------------------------
-- CWD cache  (keyed by raw cwd string)
-- ---------------------------------------------------------------------------
local _cwd_cache = {} -- [cwd_raw] = { sm = str, lg = str }

function M.invalidate_cwd()
  _cwd_cache = {}
end

local function short_cwd(max_len)
  local raw = vim.fn.getcwd()
  local tier = max_len <= 20 and "sm" or "lg"

  if _cwd_cache[raw] and _cwd_cache[raw][tier] then
    return _cwd_cache[raw][tier]
  end

  local home = vim.fs.normalize(vim.env.HOME or vim.env.USERPROFILE or "")
  local cwd = require("ui.format").short_path(vim.fs.normalize(raw), home, max_len)

  _cwd_cache[raw] = _cwd_cache[raw] or {}
  _cwd_cache[raw][tier] = cwd
  return cwd
end

-- ---------------------------------------------------------------------------
-- Render
-- ---------------------------------------------------------------------------
function M.variants(ctx)
  local winid = ctx.winid
  local win_width = ctx.width or 100
  local bufnr = vim.api.nvim_win_get_buf(winid)
  local parts = {}
  local reg = vim.fn.reg_recording()
  if reg ~= "" then
    parts[#parts + 1] = hl("StatusLineMacro") .. " @" .. reg .. " " .. hl("StatusLine")
  end
  if vim.o.paste then
    parts[#parts + 1] = hl("StatusLinePaste") .. " PASTE " .. hl("StatusLine")
  end
  if vim.wo[winid].spell then
    local lang = vim.bo[bufnr].spelllang or "en"
    parts[#parts + 1] = hl("StatusLineSpell") .. " SPELL:" .. lang .. " " .. hl("StatusLine")
  end
  local live = utils.join(parts, " ")
  local os = hl("StatusLineOS") .. os_icon .. hl("StatusLine")
  local cwd = hl("StatusLineCWD") .. short_cwd(math.min(30, math.floor(win_width * 0.2))) .. hl("StatusLine")
  return {
    { name = "full", text = utils.join({ live, os, cwd }, " ") },
    { name = "compact", text = utils.join({ live, os }, " ") },
    { name = "minimal", text = live },
  }
end

return M
