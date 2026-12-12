-- =============================================================================
--  plugins/colorscheme.lua  ·  astrotheme (astrodark)
--
--  Theme-specific highlight tweaks live in the ColorScheme autocmd in
--  config/autocmds.lua and derive their colours from the active theme.
-- =============================================================================
vim.pack.add({ { src = "https://github.com/AstroNvim/astrotheme" } })
vim.pack.add({ { src = "https://github.com/geo-afk/theme.nvim" } })

-- To switch to theme.nvim:
-- local c_ok, c_theme = pcall(require, "theme")
-- if c_ok then
--   c_theme.setup()
-- end

local ok, astro = pcall(require, "astrotheme")
if ok then
  astro.setup()
  vim.cmd("colorscheme astrodark")
end
