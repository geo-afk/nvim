-- =============================================================================
--  plugins/lsp.lua  ·  LSP keymap shims + compatibility commands
--
--  All server configuration is delegated to config/lsp.lua which uses
--  the native 0.12 vim.lsp.config() / vim.lsp.enable() APIs.
--  nvim-lspconfig is NOT used and NOT declared here.
-- =============================================================================

-- Compatibility shims for muscle-memory commands removed in 0.12
vim.api.nvim_create_user_command("LspInfo", "checkhealth vim.lsp", { desc = "[0.12] LSP info" })
vim.api.nvim_create_user_command("LspRestart", "lsp restart", { desc = "[0.12] Restart LSP" })
vim.api.nvim_create_user_command("LspStop", "lsp stop", { desc = "[0.12] Stop LSP" })
vim.api.nvim_create_user_command("LspLog", function()
  vim.cmd("edit " .. vim.fs.joinpath(vim.fn.stdpath("state"), "lsp.log"))
end, { desc = "[0.12] Open LSP log" })
