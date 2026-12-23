-- nvim-cmdline/colors.lua
-- Per-mode accent colours, from the colourscheme, without bleeding into input.
-- Badge:  fg-only accent (no bg)  →  no colour block in the input area.
-- Title:  bg accent segments in the border only  →  correct containment.
-- Hints:  no explicit bg  →  inherits window bg, fg accents pop cleanly.

local M = {}

-- ---------------------------------------------------------------------------
-- Palette
-- ---------------------------------------------------------------------------

local P = {}
local project_accent = nil -- set per project by update_accent()

---Fill `P` from the colourscheme.  In place: callers hold on to the table.
local function load_palette()
  local t = require("ui.theme.vocab").tokens({})
  local mix = require("ui.theme.color").mix
  local function tint(hue)
    return mix(hue, t.bg, 0.16)
  end

  for key, value in pairs({
    -- Backgrounds
    bg = "NONE",
    popup_bg = t.float,
    sel_bg = mix(t.accent, t.bg, 0.28),
    muted_bg = mix(t.fg, t.bg, 0.03),
    border_dim = mix(t.fg, t.bg, 0.3),
    border_glow = mix(t.fg, t.accent, 0.2),
    chip_bg = mix(t.fg, t.bg, 0.08),
    chip_bg_soft = mix(t.fg, t.bg, 0.05),

    -- Foregrounds
    fg = t.fg,
    fg2 = mix(t.fg, t.fg_dim, 0.8),
    sub = mix(t.fg, t.fg_dim, 0.4),
    dim = t.fg_dim,

    -- Accent hues
    cyan = t.info_fg,
    cyan2 = t.accent,
    blue = t.accent,
    amber = t.warning_fg,
    amber2 = mix(t.warning_fg, t.bg, 0.85),
    green = t.success_fg,
    green2 = mix(t.success_fg, t.bg, 0.85),
    lime = t.string,
    red = t.error_fg,
    rose = mix(t.fg, t.error_fg, 0.2),
    lavender = t.keyword,
    pink = t.namespace,
    orange = t.number,
    teal = t.type,

    -- Tints behind a mode's badge and title
    tbg_cmd = tint(t.accent),
    tbg_search = tint(t.warning_fg),
    tbg_lua = tint(t.keyword),
    tbg_shell = tint(t.success_fg),
    tbg_help = tint(t.accent),
    tbg_opts = tint(t.type),
    tbg_subst = tint(t.number),
    tbg_filter = tint(t.error_fg),
    tbg_file = tint(t.string),
    tbg_output = tint(t.accent),
    tbg_output_soft = mix(t.accent, t.bg, 0.1),
    tbg_error = tint(t.error_fg),

    -- Completion kinds, scrollbar, live preview
    kind_bg = mix(t.fg, t.bg, 0.1),
    kind_sel_bg = mix(t.accent, t.bg, 0.24),
    scroll_thumb = mix(t.accent, t.bg, 0.55),
    scroll_track = mix(t.fg, t.bg, 0.1),
    preview_del_bg = tint(t.error_fg),
    preview_add_bg = tint(t.success_fg),

    accent = project_accent or t.accent,
  }) do
    P[key] = value
  end
end

load_palette()

-- ---------------------------------------------------------------------------
-- Public: raw palette access
-- ---------------------------------------------------------------------------

function M.get_palette()
  return P
end

---Update the accent color based on project context.
---@param color string?
function M.update_accent(color)
  -- setup_highlights() issues 148 nvim_set_hl calls.  It used to run on every
  -- ":" press via ui.open(); the accent only actually changes when the cwd
  -- moves to a project of a different type, so bail out when nothing changed.
  if color == nil or color == P.accent then
    return
  end
  project_accent = color
  P.accent = color
  M.setup_highlights()
end

---Force a full re-apply regardless of the current accent.
---Used by the ColorScheme hook, where every group must be rewritten.
function M.refresh()
  load_palette()
  M.setup_highlights()
  pcall(M.setup_preview_highlights)
end

-- ---------------------------------------------------------------------------
-- Highlight helper
-- ---------------------------------------------------------------------------

local function hl(name, opts)
  vim.api.nvim_set_hl(0, name, opts)
end

-- ---------------------------------------------------------------------------
-- Highlight definitions
-- ---------------------------------------------------------------------------

function M.setup_highlights()
  local c = P
  local accent = c.accent

  -- ── Main cmdline float ────────────────────────────────────────────────────
  hl("NvimCmdlineNormal", { fg = c.fg, bg = c.bg })
  hl("NvimCmdlineBorder", { fg = accent, bg = c.bg })
  hl("NvimCmdlineFloatTitle", { fg = accent, bg = c.bg, bold = true })
  hl("NvimCmdlineSearchBorder", { fg = c.amber, bg = c.bg })
  hl("NvimCmdlineSearchTitle", { fg = c.amber, bg = c.bg, bold = true })

  -- ── Mode badge icon (fg only — bg comes from the column strip below) ─────────
  hl("NvimCmdlineBadge", { fg = accent, bold = true })
  hl("NvimCmdlineBadgeSearch", { fg = c.amber, bold = true })
  hl("NvimCmdlinePromptIcon", { fg = accent, bold = true })

  -- Vertical separator between badge column and typed text.
  hl("NvimCmdlineSep", { fg = accent })
  hl("NvimCmdlineSepSearch", { fg = c.amber2 })

  -- ── Commander layout — solid left column (6 display cells = PROMPT_LEN) ──────
  -- Column background: accent-tinted dark bg for the space cells flanking the icon.
  -- These are ONLY used inside virt_text overlay segments and therefore cannot
  -- bleed past the badge column boundary into the input area.
  hl("NvimCmdlineBadgeCol", { bg = c.tbg_cmd })
  hl("NvimCmdlineBadgeColCmd", { bg = c.tbg_cmd }) -- explicit Cmd variant used by get_badge_hls()
  hl("NvimCmdlineBadgeColSearch", { bg = c.tbg_search })
  hl("NvimCmdlineBadgeColLua", { bg = c.tbg_lua })
  hl("NvimCmdlineBadgeColHelp", { bg = c.tbg_help })
  hl("NvimCmdlineBadgeColShell", { bg = c.tbg_shell })
  hl("NvimCmdlineBadgeColOpts", { bg = c.tbg_opts })
  hl("NvimCmdlineBadgeColSubst", { bg = c.tbg_subst })
  hl("NvimCmdlineBadgeColFilter", { bg = c.tbg_filter })
  hl("NvimCmdlineBadgeColFile", { bg = c.tbg_file })

  -- Label row (second row of badge column) — 3-char mode abbreviation.
  -- bg matches the column strip; fg is the mode accent colour.
  hl("NvimCmdlineBadgeLabel", { fg = c.cyan2, bg = c.tbg_cmd, bold = true })
  hl("NvimCmdlineBadgeLabelCmd", { fg = c.cyan2, bg = c.tbg_cmd, bold = true }) -- explicit Cmd variant
  hl("NvimCmdlineBadgeLabelSearch", { fg = c.amber, bg = c.tbg_search, bold = true })
  hl("NvimCmdlineBadgeLabelLua", { fg = c.lavender, bg = c.tbg_lua, bold = true })
  hl("NvimCmdlineBadgeLabelHelp", { fg = c.blue, bg = c.tbg_help, bold = true })
  hl("NvimCmdlineBadgeLabelShell", { fg = c.green, bg = c.tbg_shell, bold = true })
  hl("NvimCmdlineBadgeLabelOpts", { fg = c.teal, bg = c.tbg_opts, bold = true })
  hl("NvimCmdlineBadgeLabelSubst", { fg = c.orange, bg = c.tbg_subst, bold = true })
  hl("NvimCmdlineBadgeLabelFilter", { fg = c.rose, bg = c.tbg_filter, bold = true })
  hl("NvimCmdlineBadgeLabelFile", { fg = c.lime, bg = c.tbg_file, bold = true })

  -- Completion popup gutter strip — continues the badge column's visual lane
  -- upward into the completion popup so the columns feel structurally connected.
  hl("NvimCmdlineCompGutter", { bg = c.tbg_cmd })
  hl("NvimCmdlineCompGutterSearch", { bg = c.tbg_search })

  -- Prompt spacer (cells between badge and typed text)
  hl("NvimCmdlinePrompt", { fg = c.dim })
  hl("NvimCmdlinePromptSearch", { fg = c.dim })
  hl("NvimCmdlinePromptPad", { bg = c.bg })

  -- ── Hint-line segments ────────────────────────────────────────────────────
  -- No explicit bg — inherits window bg.  fg must be set so segments contrast
  -- properly: keys are bold+bright, descriptions are subdued, separators dim.
  hl("NvimCmdlineHintKey", { fg = c.cyan2, bold = true })
  hl("NvimCmdlineHintKeyCmd", { fg = c.cyan2, bold = true }) -- explicit Cmd variant used by get_hint_key_hl()
  hl("NvimCmdlineHintKeySearch", { fg = c.amber, bold = true })
  hl("NvimCmdlineHintKeyLua", { fg = c.lavender, bold = true })
  hl("NvimCmdlineHintKeyShell", { fg = c.green, bold = true })
  hl("NvimCmdlineHintKeyOpts", { fg = c.teal, bold = true })
  hl("NvimCmdlineHintKeySubst", { fg = c.orange, bold = true })
  hl("NvimCmdlineHintKeyFilter", { fg = c.rose, bold = true })
  hl("NvimCmdlineHintKeyFile", { fg = c.lime, bold = true })
  hl("NvimCmdlineHintKeyHelp", { fg = c.blue, bold = true })
  hl("NvimCmdlineHintDesc", { fg = c.sub })
  hl("NvimCmdlineHintSep", { fg = c.dim }) -- │ between pairs
  hl("NvimCmdlineHintPad", { fg = c.dim }) -- leading/trailing space
  -- Macro recording indicator shown inside the hint line
  hl("NvimCmdlineMacroRec", { fg = c.red, bold = true })
  -- Fallback single-string hint highlight (backwards compat)
  hl("NvimCmdlineHint", { fg = c.dim, italic = true })

  -- ── Search counter ─────────────────────────────────────────────────────────
  hl("NvimCmdlineCounter", { fg = c.green, bold = true })
  hl("NvimCmdlineCounterTotal", { fg = c.sub })
  hl("NvimCmdlineCounterNone", { fg = c.dim, italic = true })
  hl("NvimCmdlineCounterSep", { fg = c.dim })
  hl("NvimCmdlineCounterChip", { fg = c.fg, bg = c.chip_bg, bold = true })
  hl("NvimCmdlineCounterChipEmpty", { fg = c.dim, bg = c.chip_bg_soft, italic = true })

  -- ── Register-paste transient indicator ────────────────────────────────────
  hl("NvimCmdlineRegister", { fg = c.lavender, bold = true })

  -- ── Title accent segments (border title only) ─────────────────────────────
  -- These highlights are ONLY passed to the floating-window title segment API
  -- (ui.window / nvim_win_set_config title field).  They are never used
  -- as buffer extmark or winhighlight groups, so their bg cannot bleed.
  hl("NvimCmdlineTitleIconCmd", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineTitleTextCmd", { fg = accent, bg = c.tbg_cmd, bold = true })
  hl("NvimCmdlineTitleIconSearch", { fg = c.bg, bg = c.amber, bold = true })
  hl("NvimCmdlineTitleTextSearch", { fg = c.amber, bg = c.tbg_search, bold = true })
  hl("NvimCmdlineTitleIconLua", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineTitleTextLua", { fg = accent, bg = c.tbg_lua, bold = true })
  hl("NvimCmdlineTitleIconShell", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineTitleTextShell", { fg = accent, bg = c.tbg_shell, bold = true })
  hl("NvimCmdlineTitleIconHelp", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineTitleTextHelp", { fg = accent, bg = c.tbg_help, bold = true })
  hl("NvimCmdlineTitleIconOpts", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineTitleTextOpts", { fg = accent, bg = c.tbg_opts, bold = true })
  hl("NvimCmdlineTitleIconSubst", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineTitleTextSubst", { fg = accent, bg = c.tbg_subst, bold = true })
  hl("NvimCmdlineTitleIconFilter", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineTitleTextFilter", { fg = accent, bg = c.tbg_filter, bold = true })
  hl("NvimCmdlineTitleIconFile", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineTitleTextFile", { fg = accent, bg = c.tbg_file, bold = true })

  -- ── Completion popup ──────────────────────────────────────────────────────
  hl("NvimCmdlineMenu", { fg = c.fg2, bg = c.popup_bg })
  hl("NvimCmdlineMenuBorder", { fg = accent, bg = c.popup_bg })
  hl("NvimCmdlineMenuSel", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineMenuSep", { fg = c.dim, bg = "NONE" })
  hl("NvimCmdlineMenuMatch", { fg = accent, bg = "NONE", bold = true })
  hl("NvimCmdlineMenuSelMatch", { fg = c.bg, bg = accent, bold = true, underline = true })
  hl("NvimCmdlineMenuHint", { fg = c.dim, bg = c.popup_bg, italic = true })
  hl("NvimCmdlineMenuSelHint", { fg = c.bg, bg = accent, italic = true })
  hl("NvimCmdlineMenuIcon", { fg = accent, bg = c.popup_bg })
  hl("NvimCmdlineMenuSelIcon", { fg = c.bg, bg = accent, bold = true })
  hl("NvimCmdlineMenuMark", { fg = accent, bg = c.popup_bg, bold = true })
  hl("NvimCmdlineMenuSelMark", { fg = accent, bg = "NONE", bold = true })

  -- Kind badge fallback
  hl("NvimCmdlineKindBadge", { fg = c.cyan, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindBadgeSel", { fg = c.green, bg = c.kind_sel_bg, bold = true })

  -- Per-kind accent colours (unselected rows only)
  hl("NvimCmdlineKindCmd", { fg = c.cyan, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindFile", { fg = c.lime, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindDir", { fg = c.amber, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindOpt", { fg = c.teal, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindHelp", { fg = c.blue, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindLua", { fg = c.lavender, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindShell", { fg = c.green, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindBuf", { fg = c.sub, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindColor", { fg = c.pink, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindEvt", { fg = c.orange, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindHl", { fg = c.rose, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindMap", { fg = c.lavender, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindSubst", { fg = c.orange, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindGbl", { fg = c.rose, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindReg", { fg = c.green, bg = c.kind_bg, italic = true })
  hl("NvimCmdlineKindExpr", { fg = c.lavender, bg = c.kind_bg, italic = true })

  -- ── Scrollbar ─────────────────────────────────────────────────────────────
  hl("NvimCmdlineScrollThumb", { fg = c.scroll_thumb, bg = c.popup_bg })
  hl("NvimCmdlineScrollTrack", { fg = c.scroll_track, bg = c.popup_bg })
  hl("NvimCmdlineMenuFooter", { fg = c.dim, bg = c.popup_bg, italic = true })

  -- ── Output / error floats ─────────────────────────────────────────────────
  hl("NvimCmdlineOutput", { fg = c.fg2, bg = c.muted_bg })
  hl("NvimCmdlineOutputBorder", { fg = c.border_dim, bg = c.muted_bg })
  hl("NvimCmdlineError", { fg = c.rose, bg = c.muted_bg })
  hl("NvimCmdlineOutputNormal", { fg = c.fg2, bg = c.bg })
  hl("NvimCmdlineOutputErrorNormal", { fg = c.rose, bg = c.bg })
  hl("NvimCmdlineOutputErrorBorder", { fg = c.rose, bg = c.bg })
  hl("NvimCmdlineOutputTitleBadge", { fg = c.cyan2, bg = c.tbg_output, bold = true })
  hl("NvimCmdlineOutputTitleText", { fg = c.fg, bg = c.tbg_output_soft, bold = true })
  hl("NvimCmdlineOutputTitleCmd", { fg = c.sub, bg = c.bg, italic = true })
  hl("NvimCmdlineOutputTitleBadgeError", { fg = c.rose, bg = c.tbg_error, bold = true })
  hl("NvimCmdlineOutputTitleTextError", { fg = c.fg, bg = c.tbg_error, bold = true })
  hl("NvimCmdlineOutputTitleCmdError", { fg = c.rose, bg = c.bg, italic = true })
  hl("NvimCmdlineOutputFooterLabel", { fg = c.dim, bg = c.chip_bg_soft, bold = true })
  hl("NvimCmdlineOutputFooterValue", { fg = c.fg2, bg = c.bg })
  hl("NvimCmdlineOutputFooterSep", { fg = c.border_dim, bg = c.bg })
  hl("NvimCmdlineOutputFooterHint", { fg = c.sub, bg = c.bg })
  hl("NvimCmdlineOutputHintKey", { fg = c.cyan2, bg = c.bg, bold = true })
  hl("NvimCmdlineOutputHintKeyError", { fg = c.rose, bg = c.bg, bold = true })

  -- ── Live preview extmarks ─────────────────────────────────────────────────
  hl("NvimCmdlinePreviewDel", { fg = c.red, bg = c.preview_del_bg, strikethrough = true })
  hl("NvimCmdlinePreviewAdd", { fg = c.green, bg = c.preview_add_bg })
  hl("NvimCmdlinePreviewLine", { bg = c.preview_del_bg })
  hl("NvimCmdlinePreviewYank", { bg = c.preview_add_bg })

  -- ── Buffer-info footer ────────────────────────────────────────────────────
  hl("NvimCmdlineBufInfoFile", { fg = c.cyan, bg = c.bg, bold = true })
  hl("NvimCmdlineBufInfoFileSearch", { fg = c.amber, bg = c.bg, bold = true })
  hl("NvimCmdlineBufInfoFt", { fg = c.fg2, bg = c.bg })
  hl("NvimCmdlineBufInfoMeta", { fg = c.sub, bg = c.bg })
  hl("NvimCmdlineBufInfoMod", { fg = c.amber, bg = c.bg, bold = true })
  hl("NvimCmdlineBufInfoRO", { fg = c.rose, bg = c.bg, bold = true })
  hl("NvimCmdlineBufInfoSep", { fg = c.border_dim, bg = c.bg })
  hl("NvimCmdlineBufInfoRange", { fg = c.lavender, bg = c.bg, bold = true })
  hl("NvimCmdlineBufInfoIcon", { fg = c.dim, bg = c.bg })
  hl("NvimCmdlineBufInfoChip", { fg = c.sub, bg = c.chip_bg_soft, bold = true })
  hl("NvimCmdlineFooterLabel", { fg = c.dim, bg = c.chip_bg_soft, bold = true })
end

function M.setup_preview_highlights()
  -- All preview highlights are defined in setup_highlights().
end

return M
