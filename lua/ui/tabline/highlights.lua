-- tabline/highlights.lua
-- Programmatically extracts colors from the active theme and generates
-- dynamic, cached project-specific highlight groups.

local M = {}

---@type table<string, table> Cached definitions for highlights
local dynamic_hl_cache = {}

local color = require("ui.theme.color")

--- The bar's own background: the editor's, a shade darker.
local function bar_background(normal_bg)
  return color.scale(normal_bg, vim.o.background == "dark" and 0.86 or 0.93)
end

--- Set or reapply all primary highlight groups.
--- Called on setup and on ColorScheme change.
function M.setup()
  local tokens = require("ui.theme.vocab").tokens({})
  local normal_bg, normal_fg = tokens.bg, tokens.fg
  local tabline_fg = color.first("TabLine", "fg") or tokens.fg_dim
  local dark_bg = bar_background(normal_bg)

  -- Set core highlight groups
  vim.api.nvim_set_hl(0, "TabLineFill", { bg = dark_bg })
  vim.api.nvim_set_hl(0, "TabLine", { bg = dark_bg, fg = tabline_fg })
  vim.api.nvim_set_hl(0, "TabLineSel", { bg = normal_bg, fg = normal_fg, bold = true })
  vim.api.nvim_set_hl(0, "TabLineSep", { bg = dark_bg, fg = color.scale(tabline_fg, 0.6) })
  vim.api.nvim_set_hl(0, "TabLineTrunc", { bg = dark_bg, fg = tabline_fg })

  -- Close button highlights
  vim.api.nvim_set_hl(0, "TabLineClose", { bg = dark_bg, fg = color.scale(tabline_fg, 0.7) })
  vim.api.nvim_set_hl(0, "TabLineCloseSel", { bg = normal_bg, fg = tokens.error_fg, bold = true })

  -- Custom locks/readonly highlights
  vim.api.nvim_set_hl(0, "TabLineReadOnly", { bg = dark_bg, fg = tokens.warning_fg })
  vim.api.nvim_set_hl(0, "TabLineReadOnlySel", { bg = normal_bg, fg = tokens.warning_fg })

  -- Reset dynamic highlight cache so they are regenerated under the new colorscheme
  dynamic_hl_cache = {}
end

--- Dynamically construct a cached active highlight group with the project accent as the background.
---@param project_color string Hex color of the project accent
---@return string sel_hl, string edge_hl, string close_hl, string ro_hl
function M.get_project_highlights(project_color)
  local key = project_color:gsub("#", "")
  local sel_hl = "TabLineSelProj_" .. key
  local edge_hl = "TabLineProjEdgeSel_" .. key
  local close_hl = "TabLineProjCloseSel_" .. key
  local ro_hl = "TabLineProjRoSel_" .. key

  if dynamic_hl_cache[key] then
    return sel_hl, edge_hl, close_hl, ro_hl
  end

  local tokens = require("ui.theme.vocab").tokens({})
  local on_accent, dark_bg = tokens.on_accent, bar_background(tokens.bg)

  -- 1. Active container body with solid project color as background, high-contrast dark text
  vim.api.nvim_set_hl(0, sel_hl, {
    bg = project_color,
    fg = on_accent,
    bold = true,
  })

  -- 2. Left/right edge slants (rendered as solid slants of project_color on top of dark_bg)
  vim.api.nvim_set_hl(0, edge_hl, {
    bg = dark_bg,
    fg = project_color,
  })

  -- 3. Close button inside the active project tab
  vim.api.nvim_set_hl(0, close_hl, {
    bg = project_color,
    fg = on_accent,
    bold = true,
  })

  -- 4. Readonly lock icon inside the active project tab
  vim.api.nvim_set_hl(0, ro_hl, {
    bg = project_color,
    fg = on_accent,
    bold = true,
  })

  dynamic_hl_cache[key] = true
  return sel_hl, edge_hl, close_hl, ro_hl
end

return M
