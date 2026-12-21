-- Severity ladder derived from the active colorscheme's Diagnostic* groups.
local M = {}

M.LEVELS = { "fine", "watch", "high", "severe" }

M.STYLES = {
  fine = { italic = true },
  watch = { italic = true },
  high = { bold = true },
  severe = { bold = true },
}

function M.colors(theme)
  local tokens = require("ported.theme.vocab").tokens(theme)
  local contrast = require("ported.theme.contrast")
  local fine = contrast.ensure(tokens.info_fg, tokens.bg, contrast.LEVELS.AA)
  local watch = contrast.ensure(tokens.warning_fg, tokens.bg, contrast.LEVELS.AA)
  local severe = contrast.ensure(tokens.error_fg, tokens.bg, contrast.LEVELS.AA)
  -- Midpoint-ish tint: reuse warning or constant hue for `high`.
  local high = contrast.ensure(tokens.number or tokens.warning_fg, tokens.bg, contrast.LEVELS.AA)
  local pending = contrast.ensure(tokens.fg_faint, tokens.bg, contrast.LEVELS.UI)
  return {
    fine = fine,
    watch = watch,
    high = high,
    severe = severe,
    pending = pending,
  }
end

function M.of(theme, level)
  local colors = M.colors(theme)
  return colors[level] or colors.fine
end

function M.attrs(theme, level)
  local attrs = vim.tbl_extend("force", {}, M.STYLES[level] or M.STYLES.fine)
  attrs.fg = M.of(theme, level)
  return attrs
end

return M
