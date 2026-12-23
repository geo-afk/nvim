-- =============================================================================
-- statusline/components/file.lua  (cached edition)
-- =============================================================================
--
-- What the active file is called, how big it is and what it is made of.  The
-- builder caches the result until an event marks the section dirty.
-- =============================================================================

local M = {}
local hl = require("ui.statusline.highlights").hl
local utils = require("ui.statusline.utils")
local format = require("ui.format")
local text = require("ui.text")

-- ---------------------------------------------------------------------------
-- Filetype icon map (Nerd Fonts v3)
-- ---------------------------------------------------------------------------
local ft_icons = {
  lua = "󰢱 ",
  python = "󰌠 ",
  javascript = "󰌞 ",
  typescript = "󰛦 ",
  rust = "󱘗 ",
  go = "󰟓 ",
  c = " ",
  cpp = " ",
  java = "󰬷 ",
  html = "󰌝 ",
  css = "󰌜 ",
  scss = "󰌜 ",
  json = "󰘦 ",
  yaml = "󰘦 ",
  toml = "󰘦 ",
  markdown = "󰍔 ",
  vim = " ",
  sh = "󱆃 ",
  bash = "󱆃 ",
  zsh = "󱆃 ",
  fish = "󱆃 ",
  dockerfile = "󰡨 ",
  makefile = " ",
  sql = "󰆼 ",
  tex = "󰙩 ",
  help = "󰞋 ",
  nix = " ",
  svelte = " ",
  vue = "󰡄 ",
  tsx = "󰛦 ",
  jsx = "󰌞 ",
  graphql = "󰡄 ",
  php = "󰌟 ",
  ruby = " ",
  elixir = " ",
  haskell = "󰲒 ",
  scala = " ",
  kotlin = "󱈙 ",
  swift = "󰛥 ",
  r = "󰟔 ",
  cs = "󰌛 ",
  zig = " ",
  dart = " ",
  git = "󰊢 ",
  gitconfig = "󰊢 ",
}
local DEFAULT_ICON = "󰈚 "

-- ---------------------------------------------------------------------------
-- Path formatting
-- ---------------------------------------------------------------------------
-- Default display: parent/.../filename   (always for paths with 3+ segments)
-- Only shows the full path when the path is 1-2 segments already short.
--
-- Tiers (applied in order):
--   3+ segments → parent/.../filename   e.g. lua/.../file.lua     ← DEFAULT
--   2  segments → parent/filename       e.g. plugins/telescope.lua
--   1  segment  → filename              e.g. init.lua
--   Overflow fallbacks (if even the default is too long for the window):
--     → .../filename
--     → filename (hard-truncated)
-- ---------------------------------------------------------------------------
local SEP = "/"

local function smart_path(name, max_w)
  if name == "" then
    return "[No Name]"
  end

  -- Relative to cwd, home collapsed to ~
  local rel = vim.fn.fnamemodify(name, ":~:.")

  -- On Windows fnamemodify returns backslashes; normalize to "/" so the split
  -- below works correctly on every platform.
  rel = rel:gsub("\\", "/")

  local parts = vim.split(rel, SEP, { plain = true })
  local n = #parts
  local fname = parts[n]

  -- 1 segment: bare filename, no directory at all
  if n == 1 then
    if text.width(fname) <= max_w then
      return fname
    end
    return text.truncate(fname, max_w)
  end

  -- 2 segments: short enough to show in full — parent/filename
  if n == 2 then
    if text.width(rel) <= max_w then
      return rel
    end
    -- still too long: drop to filename only
    if text.width(fname) <= max_w then
      return fname
    end
    return text.truncate(fname, max_w)
  end

  -- 3+ segments: DEFAULT = parent/.../filename
  local parent = parts[1]
  local tier2 = parent .. SEP .. "…" .. SEP .. fname

  if text.width(tier2) <= max_w then
    return tier2
  end

  -- parent itself is very long: fall back to .../filename
  local tier3 = "…" .. SEP .. fname
  if text.width(tier3) <= max_w then
    return tier3
  end

  -- Filename alone
  if text.width(fname) <= max_w then
    return fname
  end
  return text.truncate(fname, max_w)
end

local function data(bufnr)
  local ft = vim.bo[bufnr].filetype or ""
  local name = vim.api.nvim_buf_get_name(bufnr)
  local size = name ~= "" and vim.fn.getfsize(name) or 0
  return {
    ft = ft,
    name = name,
    icon = ft_icons[ft:lower()] or DEFAULT_ICON,
    modified = vim.bo[bufnr].modified,
    readonly = vim.bo[bufnr].readonly or not vim.bo[bufnr].modifiable,
    size = math.max(0, size),
    lines = vim.api.nvim_buf_line_count(bufnr),
    enc = (vim.bo[bufnr].fileencoding ~= "" and vim.bo[bufnr].fileencoding) or vim.o.encoding or "utf-8",
    ff = vim.bo[bufnr].fileformat,
  }
end

local function flags(d)
  return (d.modified and (hl("StatusLineModified") .. "●" .. hl("StatusLine")) or "")
    .. (d.readonly and (hl("StatusLineReadonly") .. "󰌾" .. hl("StatusLine")) or "")
end

local function fileformat_label(ff)
  return ff == "unix" and "LF" or ff == "dos" and "CRLF" or "CR"
end

function M.variants(ctx)
  local win_width = ctx.width or 100
  local bufnr = ctx.bufnr
  local d = data(bufnr)
  local icon = hl("StatusLineFileIcon") .. d.icon .. hl("StatusLine")
  local state = flags(d)
  local full_path = hl("StatusLineFilePath")
    .. smart_path(d.name, math.max(18, math.floor(win_width * 0.32)))
    .. hl("StatusLine")
  local mid_path = hl("StatusLineFilePath")
    .. smart_path(d.name, math.max(14, math.floor(win_width * 0.23)))
    .. hl("StatusLine")
  local short_path = hl("StatusLineFilePath") .. smart_path(d.name, 18) .. hl("StatusLine")
  local name_only = hl("StatusLineFilePath") .. smart_path(vim.fn.fnamemodify(d.name, ":t"), 14) .. hl("StatusLine")
  local ft = d.ft ~= "" and (hl("StatusLineChipMuted") .. " " .. d.ft .. " " .. hl("StatusLine")) or ""
  local size = hl("StatusLineFileSize") .. (format.bytes(d.size):gsub(" ", "")) .. hl("StatusLine")
  local lines = hl("StatusLineLineCount") .. "󰦕 " .. d.lines .. "L" .. hl("StatusLine")
  local enc = hl("StatusLineEncoding") .. d.enc:upper() .. hl("StatusLine")
  local ff = hl("StatusLineEncoding") .. fileformat_label(d.ff) .. hl("StatusLine")

  return {
    { name = "full", text = utils.join({ icon, full_path, state, size, lines, ft, enc, ff }, " ") },
    { name = "medium", text = utils.join({ icon, mid_path, state, lines, ft }, " ") },
    { name = "compact", text = utils.join({ icon, short_path, state }, " ") },
    { name = "minimal", text = utils.join({ icon, name_only, state }, " ") },
  }
end

return M
