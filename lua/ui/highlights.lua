-- Lightweight highlight registry synced with the active colorscheme.
-- Also defines baseline `Ui*` highlight groups used by ported `ui.*` panels.
local M = {}

local registry = {}
local pending = false
local group_id = nil

local function link(name, target)
  pcall(vim.api.nvim_set_hl, 0, name, { link = target })
end

local function define_ui_defaults()
  local tokens = require("ui.theme.vocab").tokens({})
  local set = vim.api.nvim_set_hl
  set(0, "UiTitle", { fg = tokens.accent, bold = true })
  set(0, "UiSubtitle", { fg = tokens.fg_dim })
  set(0, "UiMuted", { fg = tokens.fg_dim })
  set(0, "UiFaint", { fg = tokens.fg_faint })
  set(0, "UiDim", { fg = tokens.fg_dim })
  set(0, "UiAccent", { fg = tokens.accent, bold = true })
  set(0, "UiKey", { fg = tokens.keyword, bold = true })
  set(0, "UiHint", { fg = tokens.fg_faint })
  set(0, "UiOk", { fg = tokens.success_fg })
  set(0, "UiSuccess", { fg = tokens.success_fg, bold = true })
  set(0, "UiInfo", { fg = tokens.info_fg })
  set(0, "UiWarn", { fg = tokens.warning_fg, bold = true })
  set(0, "UiError", { fg = tokens.error_fg, bold = true })
  set(0, "UiDanger", { fg = tokens.error_fg, bold = true })
  set(0, "UiSelected", { bg = tokens.cursorline, bold = true })
  set(0, "UiMatch", { fg = tokens.warning_fg, bold = true })
  set(0, "UiRule", { fg = tokens.fg_faint })
  set(0, "UiBadge", { fg = tokens.bg, bg = tokens.accent, bold = true })
  set(0, "UiBar", { fg = tokens.accent })
  set(0, "UiBarEmpty", { fg = tokens.fg_faint })
  set(0, "UiText", { fg = tokens.fg })
  set(0, "UiHeader", { fg = tokens.accent, bold = true })
  set(0, "UiPath", { fg = tokens.fg_dim })
  set(0, "UiNumber", { fg = tokens.number })
  set(0, "UiDuration", { fg = tokens.number })
  set(0, "UiRunning", { fg = tokens.info_fg })
  set(0, "UiSeparator", { fg = tokens.fg_faint })
  set(0, "UiResize", { fg = tokens.accent, bold = true })
  set(0, "UiTabActive", { fg = tokens.bg, bg = tokens.accent, bold = true })
  link("UiWarning", "UiWarn")
  link("UiNormal", "NormalFloat")
  link("UiBorder", "FloatBorder")
  link("UiCursorLine", "CursorLine")
  link("UiComment", "Comment")
end

local function sorted()
  local list = {}
  for _, provider in pairs(registry) do
    list[#list + 1] = provider
  end
  table.sort(list, function(a, b)
    if a.priority ~= b.priority then
      return a.priority < b.priority
    end
    return a.name < b.name
  end)
  return list
end

function M.register(name, build, opts)
  opts = opts or {}
  registry[name] = {
    name = name,
    build = build,
    priority = tonumber(opts.priority) or 0,
  }
  M.invalidate()
end

function M.unregister(name)
  registry[name] = nil
  M.invalidate()
end

function M.invalidate()
  if pending then
    return
  end
  pending = true
  vim.schedule(M.flush)
end

function M.flush()
  pending = false
  M.apply({})
end

function M.forget() end

function M.apply(theme)
  theme = theme or {}
  define_ui_defaults()
  for _, provider in ipairs(sorted()) do
    local ok, defs = pcall(provider.build, theme)
    if ok and type(defs) == "table" then
      for _, def in ipairs(defs) do
        if type(def) == "table" and type(def[1]) == "string" and type(def[2]) == "table" then
          pcall(vim.api.nvim_set_hl, 0, def[1], def[2])
        end
      end
    end
  end
end

function M.refresh()
  M.apply({})
end

function M.current()
  return {}
end

function M.providers()
  local out = {}
  for _, p in ipairs(sorted()) do
    out[#out + 1] = p.name
  end
  return out
end

function M.reset()
  registry = {}
  pending = false
end

function M.setup()
  if group_id then
    return
  end
  group_id = vim.api.nvim_create_augroup("PortedUiHighlights", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group_id,
    callback = function()
      M.apply({})
    end,
  })
  M.apply({})
end

-- Auto-arm ColorScheme sync on first require.
M.setup()

return M
