local M = {}

--- The styles, in the order :StatuslineStyle offers them.
M.STYLES = { "live", "classic" }

M.defaults = {
  -- "live"     the function the cursor is in, in the middle; there too the
  --            selection, the search, the macro or the debugger while there is one
  -- "classic"  the file with its size, lines and encoding; made of `sections`
  style = "live",
  -- How far into the file, in the live style:
  --   "gauge"    a small upright one that fills from the bottom, in eighths
  --   "bar"      a bar that fills by an eighth of a cell at a time
  --   "line"     a thin line, heavy for what is behind
  --   "percent"  the number alone
  progress = "gauge",
  global = true,
  transparent = true,
  -- separators = {
  --   wide = " ║ ",
  --   compact = " ",
  --   sharp = "▐",
  -- },
  separators = {
    wide = " ┇ ",
    compact = " ",
    sharp = "●",
  },
  density = {
    target_padding = 2,
    left_bias = 0.58,
  },
  theme = {
    project_aware = true,
    language_aware = true,
    accent_scope = "statusline",
  },
  sections = {
    { side = "left", comp = "mode", priority = 100, required = true },
    { side = "left", comp = "file", priority = 95, required = true },
    { side = "left", comp = "git", priority = 70, required = false },
    { side = "right", comp = "lsp", priority = 65, required = false },
    { side = "right", comp = "system", priority = 25, required = false },
    { side = "right", comp = "cursor", priority = 90, required = true },
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", M.defaults, opts or {})
  return M.options
end

return M
