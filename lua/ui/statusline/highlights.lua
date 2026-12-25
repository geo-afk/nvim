-- =============================================================================
-- statusline/highlights.lua  (dynamic colorscheme edition)
-- =============================================================================
--
-- STRATEGY
-- ────────
-- 1. Read colors FROM the active colorscheme via nvim_get_hl(0,{link=false}).
--    `link=false` forces Neovim to follow any `link=` chain and return the
--    actual resolved fg/bg integer, not just the link target name.
-- 2. Try a priority list of groups per role (e.g. for "error" we try
--    DiagnosticError → ErrorMsg → Error).  First non-nil color wins.
-- 3. Fall back to ui.theme.vocab, the palette every other surface uses, when
--    the colorscheme defines no color for that role.
-- 4. setup() is idempotent — call it on ColorScheme event to retheme live.
--
-- Result: the statusline naturally adapts to any installed colorscheme
-- (tokyonight, catppuccin, gruvbox, nord, dracula, kanagawa, rose-pine …)
-- while still looking correct with no colorscheme at all.
-- =============================================================================

local M = {}

local accents = require("ui.theme.accents")
local color = require("ui.theme.color")
local first_color = color.first

local function project_accent(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local extension = vim.api.nvim_buf_get_name(bufnr):match("%.([%w_%-]+)$")
  return accents[vim.bo[bufnr].filetype] or (extension and accents[extension:lower()])
end

-- ---------------------------------------------------------------------------
-- Build a dynamic palette from the active colorscheme.
-- ---------------------------------------------------------------------------
local function build_palette(opts, bufnr)
  local t = require("ui.theme.vocab").tokens({}) -- what a role is when the scheme leaves it out
  -- ── Base ──────────────────────────────────────────────────────────────────
  -- "Normal" defines the editor canvas.  For the statusline background we
  -- prefer whatever the colorscheme sets for StatusLine; if it's unset we
  -- use Normal bg slightly darkened (we can't darken in pure Lua here so
  -- we just use Normal bg as a reasonable default).
  local normal_bg = first_color("Normal", "bg") or t.bg
  local normal_fg = first_color("Normal", "fg") or t.fg
  local sl_bg = first_color("StatusLine", "bg") or normal_bg
  local sl_nc_bg = first_color("StatusLineNC", "bg") or t.bg
  local comment = first_color("Comment", "fg") or t.fg_dim
  local nontext = first_color("NonText", "fg") or t.fg_faint

  -- ── Mode colours ──────────────────────────────────────────────────────────
  -- We map each mode to a semantically appropriate syntax group:
  --   Normal  → Function  (blue accent — most colorschemes)
  --   Insert  → String    (green — broadly conventional)
  --   Visual  → Keyword   (purple/magenta — broadly conventional)
  --   Replace → Error / DiagnosticError (red)
  --   Command → WarningMsg / DiagnosticWarn (yellow)
  --   Terminal→ Special / Character (teal/cyan)
  --   Select  → Constant / Number (orange)
  local c_normal = first_color({ "@function", "Function", "@lsp.type.function" }, "fg") or t.accent
  local c_insert = first_color({ "String", "@string", "@string.special" }, "fg") or t.string
  local c_visual = first_color({ "Keyword", "@keyword", "Statement" }, "fg") or t.keyword
  local c_replace = first_color({ "DiagnosticError", "ErrorMsg", "Error" }, "fg") or t.error_fg
  local c_command = first_color({ "DiagnosticWarn", "WarningMsg", "Todo" }, "fg") or t.warning_fg
  local c_terminal = first_color({ "Special", "@character.special", "SpecialChar" }, "fg") or t.string_special
  local c_select = first_color({ "Constant", "@constant", "Number" }, "fg") or t.constant

  -- ── Diagnostics ───────────────────────────────────────────────────────────
  local d_err = first_color({ "DiagnosticError", "DiagnosticSignError", "ErrorMsg" }, "fg") or t.error_fg
  local d_warn = first_color({ "DiagnosticWarn", "DiagnosticSignWarn", "WarningMsg" }, "fg") or t.warning_fg
  local d_hint = first_color({ "DiagnosticHint", "DiagnosticSignHint" }, "fg") or t.info_fg
  local d_info = first_color({ "DiagnosticInfo", "DiagnosticSignInfo" }, "fg") or t.info_fg

  -- ── Git diff ──────────────────────────────────────────────────────────────
  -- Priority: GitSigns (fg) > diff syntax (fg) > DiffAdd (bg, since many
  -- colorschemes only set a background tint on DiffAdd, not a fg).
  local g_add = first_color({ "GitSignsAdd", "diffAdded", "Added" }, "fg")
    or first_color("DiffAdd", "bg")
    or t.success_fg
  local g_mod = first_color({ "GitSignsChange", "diffChanged", "Changed" }, "fg")
    or first_color("DiffChange", "bg")
    or t.warning_fg
  local g_del = first_color({ "GitSignsDelete", "diffRemoved", "Removed" }, "fg")
    or first_color("DiffDelete", "bg")
    or t.error_fg
  local g_branch = first_color({ "@keyword", "Keyword", "PreProc", "Special" }, "fg") or t.keyword

  -- ── Accent / separator ────────────────────────────────────────────────────
  local accent = first_color({ "@function", "Function", "Identifier" }, "fg") or t.accent
  local separator = comment or t.fg_faint

  -- ── Cursor / position ─────────────────────────────────────────────────────
  local cursor_bg = first_color("CursorLine", "bg") or t.cursorline
  local pmenu_bg = first_color("Pmenu", "bg") or t.float

  -- ── Specials ──────────────────────────────────────────────────────────────
  local macro_bg = first_color({ "Constant", "@constant", "Number" }, "fg") or t.constant
  local paste_bg = first_color({ "Special", "@string.special" }, "fg") or t.string_special
  local spell_bg = first_color({ "SpellBad", "SpellLocal" }, "fg") or t.keyword

  local palette = {
    bg = sl_bg,
    bg_dim = sl_nc_bg,
    bg_alt = cursor_bg,
    bg_chip = pmenu_bg,
    fg = normal_fg,
    fg_dim = comment,
    fg_muted = nontext,
    fg_on_accent = t.on_accent, -- always dark (text on bright pill)

    normal = c_normal,
    insert = c_insert,
    visual = c_visual,
    replace = c_replace,
    command = c_command,
    terminal = c_terminal,
    select = c_select,

    diag_error = d_err,
    diag_warn = d_warn,
    diag_hint = d_hint,
    diag_info = d_info,

    git_add = g_add,
    git_mod = g_mod,
    git_del = g_del,
    git_branch = g_branch,

    lsp_active = first_color({ "DiagnosticOk", "DiagnosticHint" }, "fg") or t.success_fg,
    lsp_loading = d_warn,

    accent = accent,
    separator = separator,
    fill = nontext or t.fg_faint,

    modified = d_err,
    readonly = d_warn,
    filesize = t.type,
    encoding = t.info_fg,
    line_count = first_color({ "@keyword", "Keyword" }, "fg") or t.keyword,
    bufnr = comment,
    progress = c_normal,
    track = color.mix(normal_fg, normal_bg, 0.18),
    ruler_fill = c_normal,
    ruler_empty = nontext,

    macro = macro_bg,
    paste = paste_bg,
    spell_c = spell_bg,
    wrap_c = accent,
    os_icon = normal_fg,
    cwd_c = comment,
  }

  opts = opts or {}
  if opts.transparent then
    palette.bg = "NONE"
    palette.bg_dim = "NONE"
  end

  local accent = opts.theme and opts.theme.project_aware and project_accent(bufnr)
  if accent then
    palette.accent = accent
    palette.git_branch = accent
    palette.progress = accent
    palette.ruler_fill = accent
    palette.normal = color.mix(accent, palette.normal, 0.55)
    if palette.bg ~= "NONE" then
      palette.bg = color.mix(accent, palette.bg, 0.08)
      palette.bg_chip = color.mix(accent, palette.bg_chip, 0.12)
    end
  end

  return palette
end

-- ---------------------------------------------------------------------------
-- Highlight group definitions  (composed after palette is built)
-- ---------------------------------------------------------------------------
local function define_groups(p)
  local groups = {
    -- ── Base ────────────────────────────────────────────────────────────────
    StatusLine = { fg = p.fg, bg = p.bg },
    StatusLineNC = { fg = p.fg_dim, bg = p.bg_dim },
    StatusLineSep = { fg = p.separator, bg = p.bg },
    StatusLineAlt = { fg = p.fg, bg = p.bg_alt },
    StatusLineChip = { fg = p.fg, bg = p.bg_chip },
    StatusLineChipMuted = { fg = p.fg_dim, bg = p.bg_chip },
    StatusLineFill = { fg = p.fill, bg = p.bg },

    -- ── Mode pills ──────────────────────────────────────────────────────────
    StatusLineNormal = { fg = p.fg_on_accent, bg = p.normal, bold = true },
    StatusLineInsert = { fg = p.fg_on_accent, bg = p.insert, bold = true },
    StatusLineVisual = { fg = p.fg_on_accent, bg = p.visual, bold = true },
    StatusLineReplace = { fg = p.fg_on_accent, bg = p.replace, bold = true },
    StatusLineCommand = { fg = p.fg_on_accent, bg = p.command, bold = true },
    StatusLineTerminal = { fg = p.fg_on_accent, bg = p.terminal, bold = true },
    StatusLineSelect = { fg = p.fg_on_accent, bg = p.select, bold = true },

    -- Powerline separators: fg = pill colour, bg = statusline bg
    StatusLineNormalSep = { fg = p.normal, bg = p.bg },
    StatusLineInsertSep = { fg = p.insert, bg = p.bg },
    StatusLineVisualSep = { fg = p.visual, bg = p.bg },
    StatusLineReplaceSep = { fg = p.replace, bg = p.bg },
    StatusLineCommandSep = { fg = p.command, bg = p.bg },
    StatusLineTermSep = { fg = p.terminal, bg = p.bg },
    StatusLineSelectSep = { fg = p.select, bg = p.bg },

    -- ── File ────────────────────────────────────────────────────────────────
    StatusLineFilePath = { fg = p.fg, bg = p.bg, bold = true },
    StatusLineFileIcon = { fg = p.accent, bg = p.bg },
    StatusLineModified = { fg = p.modified, bg = p.bg, bold = true },
    StatusLineReadonly = { fg = p.readonly, bg = p.bg, bold = true },
    StatusLineFileSize = { fg = p.filesize, bg = p.bg },
    StatusLineEncoding = { fg = p.encoding, bg = p.bg },
    StatusLineLineCount = { fg = p.line_count, bg = p.bg },
    StatusLineBufNr = { fg = p.bufnr, bg = p.bg },

    -- ── Git ─────────────────────────────────────────────────────────────────
    StatusLineGitBranch = { fg = p.git_branch, bg = p.bg, bold = true },
    StatusLineGitAdd = { fg = p.git_add, bg = p.bg },
    StatusLineGitMod = { fg = p.git_mod, bg = p.bg },
    StatusLineGitDel = { fg = p.git_del, bg = p.bg },

    -- ── LSP ─────────────────────────────────────────────────────────────────
    StatusLineLSPActive = { fg = p.lsp_active, bg = p.bg, bold = true },
    StatusLineLSPLoad = { fg = p.lsp_loading, bg = p.bg, bold = true },
    StatusLineLSPName = { fg = p.fg_dim, bg = p.bg },
    StatusLineDiagError = { fg = p.diag_error, bg = p.bg, bold = true },
    StatusLineDiagWarn = { fg = p.diag_warn, bg = p.bg },
    StatusLineDiagHint = { fg = p.diag_hint, bg = p.bg },
    StatusLineDiagInfo = { fg = p.diag_info, bg = p.bg },

    -- ── Cursor / progress ───────────────────────────────────────────────────
    StatusLineCursor = { fg = p.fg, bg = p.bg_chip, bold = true },
    StatusLineProgress = { fg = p.progress, bg = p.bg, bold = true },
    StatusLineProgressBar = { fg = p.progress, bg = p.track },
    StatusLineRulerFill = { fg = p.ruler_fill, bg = p.bg },
    StatusLineRulerEmpty = { fg = p.ruler_empty, bg = p.bg },

    -- ── System / context ────────────────────────────────────────────────────
    StatusLineOS = { fg = p.os_icon, bg = p.bg },
    StatusLineCWD = { fg = p.cwd_c, bg = p.bg, italic = true },
    StatusLineMacro = { fg = p.fg_on_accent, bg = p.macro, bold = true },
    StatusLinePaste = { fg = p.fg_on_accent, bg = p.paste, bold = true },
    StatusLineSpell = { fg = p.fg_on_accent, bg = p.spell_c, bold = true },
    StatusLineWrap = { fg = p.wrap_c, bg = p.bg },

    -- ── What is going on, in the middle of the live style ───────────────────
    StatusLineLiveMacro = { fg = p.diag_error, bg = p.bg_chip, bold = true },
    StatusLineLiveSelect = { fg = p.visual, bg = p.bg_chip },
    StatusLineLiveSearch = { fg = p.diag_warn, bg = p.bg_chip },
    StatusLineLiveDebug = { fg = p.select, bg = p.bg_chip, bold = true },

    -- ── Inactive ────────────────────────────────────────────────────────────
    StatusLineInactive = { fg = p.fg_muted, bg = p.bg_dim },
  }

  for name, def in pairs(groups) do
    local opts = {
      fg = def.fg,
      bg = def.bg,
      bold = def.bold or false,
      italic = def.italic or false,
      underline = def.underline or false,
    }
    vim.api.nvim_set_hl(0, name, opts)
  end
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

local applied ---@type string|nil the accent the groups were made with

--- (Re-)apply all highlight groups from the current colorscheme.
--- Call once at startup and again on ColorScheme events.
function M.setup(opts, bufnr)
  applied = project_accent(bufnr) or ""
  local palette = build_palette(opts, bufnr)
  define_groups(palette)
  -- Expose built palette for inspection / debugging
  M._palette = palette
end

--- The same for another buffer: only its accent can differ, and between two
--- files of one language it does not.
function M.enter(opts, bufnr)
  if (project_accent(bufnr) or "") ~= applied then
    M.setup(opts, bufnr)
  end
end

--- Return the %#GroupName# statusline escape string.
function M.hl(name)
  return "%#" .. name .. "#"
end

return M
