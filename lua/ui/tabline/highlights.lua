-- tabline/highlights.lua
-- The bar's colours, taken from the active colorscheme.

local M = {}

local color = require("ui.theme.color")
local contrast = require("ui.theme.contrast")

--- Groups made on demand, by what they look like. :colorscheme clears them all.
---@type table<string, boolean>
local made = {}

---@class TablinePalette
---@field bar string        the bar's own background
---@field page string       the editor's background
---@field text string       the editor's text
---@field dim string        a tab that is not on screen
---@field faint string      separators, close buttons
---@field on_accent string  text on a project's colour
---@field error string
---@field warn string
---@type TablinePalette
M.palette = nil

--- Whether the bar has the page's own background, as the statusline does.
local flat = false

--- Set or reapply the groups. Called on setup and on ColorScheme.
---@param on_page boolean|nil whether to change `flat`, and to what
function M.setup(on_page)
  if on_page ~= nil then
    flat = on_page
  end
  local tokens = require("ui.theme.vocab").tokens({})
  -- The editor's background, a shade darker.
  local bar = flat and tokens.bg or color.scale(tokens.bg, vim.o.background == "dark" and 0.86 or 0.93)
  local function readable(fg)
    return contrast.ensure(fg, bar, contrast.LEVELS.AA)
  end
  local dim = readable(tokens.fg_dim)
  M.palette = {
    bar = bar,
    page = tokens.bg,
    text = tokens.fg,
    dim = dim,
    faint = color.mix(dim, bar, 0.6),
    on_accent = tokens.on_accent,
    error = readable(tokens.error_fg),
    warn = readable(tokens.warning_fg),
  }

  vim.api.nvim_set_hl(0, "TabLineFill", { bg = bar })
  vim.api.nvim_set_hl(0, "TabLine", { bg = bar, fg = dim })
  vim.api.nvim_set_hl(0, "TabLineSel", { bg = tokens.bg, fg = tokens.fg, bold = true })
  made = {}
end

--- A group with these colours.
---@param fg string
---@param bg string
---@param bold boolean|nil
---@return string
function M.on(fg, bg, bold)
  local name = "TabLine_" .. fg:sub(2) .. "_" .. bg:sub(2) .. (bold and "_b" or "")
  if not made[name] then
    vim.api.nvim_set_hl(0, name, { fg = fg, bg = bg, bold = bold })
    made[name] = true
  end
  return name
end

return M
