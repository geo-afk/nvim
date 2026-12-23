-- Colorscheme-derived token vocabulary (reads active Neovim colorscheme groups).
local M = {}

local function hl(name)
  local ok, def = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return (ok and type(def) == "table") and def or {}
end

local function hex(val, fallback)
  if type(val) == "number" then
    return ("#%06x"):format(val)
  end
  if type(val) == "string" and val:match("^#%x%x%x%x%x%x$") then
    return val
  end
  return fallback
end

function M.tokens(_)
  local normal = hl("Normal")
  local float = hl("NormalFloat")
  local cursorline = hl("CursorLine")
  local comment = hl("Comment")
  local non_text = hl("NonText")
  local err = hl("DiagnosticError")
  local warn = hl("DiagnosticWarn")
  local info = hl("DiagnosticInfo")
  local ok = hl("DiagnosticOk")
  local hint = hl("DiagnosticHint")
  local num = hl("Number")
  local const = hl("Constant")
  local str = hl("String")
  local func = hl("Function")
  local typ = hl("Type")
  local kw = hl("Keyword")
  local bool = hl("Boolean")
  local spec = hl("Special")
  local ns = hl("@module")
  if not ns.fg then
    ns = hl("Identifier")
  end

  local is_light = vim.o.background == "light"
  local bg = hex(normal.bg, is_light and "#f5f5f5" or "#1a1b26")
  local fg = hex(normal.fg, is_light and "#24292e" or "#c0caf5")
  local comment_fg = hex(comment.fg, is_light and "#6a737d" or "#7f849c")

  return {
    bg = bg,
    fg = fg,
    fg_dim = comment_fg,
    fg_faint = hex(non_text.fg, comment_fg),
    float = hex(float.bg, bg),
    cursorline = hex(cursorline.bg, bg),
    comment = comment_fg,
    accent = hex(func.fg, is_light and "#0366d6" or "#7aa2f7"),
    info_fg = hex(info.fg, is_light and "#0366d6" or "#7dcfff"),
    warning_fg = hex(warn.fg, is_light and "#b08800" or "#e0af68"),
    error_fg = hex(err.fg, is_light and "#d73a49" or "#f7768e"),
    success_fg = hex(ok.fg or hint.fg, is_light and "#22863a" or "#9ece6a"),
    on_error = is_light and "#ffffff" or "#1a1b26",
    namespace = hex(ns.fg, is_light and "#6f42c1" or "#bb9af7"),
    number = hex(num.fg, is_light and "#005cc5" or "#ff9e64"),
    constant = hex(const.fg, is_light and "#005cc5" or "#ff9e64"),
    constant_builtin = hex(spec.fg, is_light and "#005cc5" or "#7dcfff"),
    string = hex(str.fg, is_light and "#22863a" or "#9ece6a"),
    string_special = hex(spec.fg, is_light and "#e36209" or "#7dcfff"),
    func = hex(func.fg, is_light and "#6f42c1" or "#7aa2f7"),
    type = hex(typ.fg, is_light and "#e36209" or "#2ac3de"),
    keyword = hex(kw.fg, is_light and "#d73a49" or "#bb9af7"),
    boolean = hex(bool.fg, is_light and "#005cc5" or "#ff9e64"),
  }
end

return M
