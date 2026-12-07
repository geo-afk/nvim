-- =============================================================================
--  plugins/mason.lua  ·  Mason + mason-lspconfig + mason-tool-installer
--
--  Java-focused toolchain: jdtls, java-debug-adapter, java-test,
--  google-java-format, checkstyle, lemminx, plus supporting config LSPs.
--  mason.nvim handles download/installation; vim.lsp.config/enable() (0.12)
--  and nvim-jdtls handle runtime wiring.
-- =============================================================================

vim.pack.add({
  { src = "https://github.com/mason-org/mason.nvim" },
  { src = "https://github.com/mason-org/mason-lspconfig.nvim" },
  { src = "https://github.com/WhoIsSethDaniel/mason-tool-installer.nvim" },
})

-- vim.lsp server name -> Mason package name
local lsp_to_mason = {
  jdtls = "jdtls",
  spring_boot = "vscode-spring-boot-tools",
  lemminx = "lemminx",
  lua_ls = "lua-language-server",
  jsonls = "json-lsp",
  yamlls = "yaml-language-server",
  sqls = "sqls",
  codebook = "codebook",
  marksman = "marksman",
  just_lsp = "just-lsp",
  typos_lsp = "typos-lsp",
}

local mason_tools = {
  "java-debug-adapter",
  "java-test",
  "google-java-format",
  "checkstyle",
  "stylua",
}

local ensure_installed = {}
for _, pkg in pairs(lsp_to_mason) do
  ensure_installed[#ensure_installed + 1] = pkg
end
vim.list_extend(ensure_installed, mason_tools)

local mason_ok, mason = pcall(require, "mason")
if not mason_ok then
  vim.notify("mason.nvim not installed – restart Neovim to install", vim.log.levels.WARN)
  return
end

mason.setup({
  install_root_dir = vim.fn.stdpath("data") .. "/mason",
  ui = {
    border = "rounded",
    width = 0.85,
    height = 0.8,
    icons = {
      package_installed = "✓",
      package_pending = "➜",
      package_uninstalled = "✗",
    },
    keymaps = {
      toggle_package_expand = "<CR>",
      install_package = "i",
      update_package = "u",
      check_package_version = "c",
      update_all_packages = "U",
      check_outdated_packages = "C",
      uninstall_package = "X",
      cancel_installation = "<C-c>",
    },
  },
  pip = { upgrade_pip = true },
})

vim.keymap.set("n", "<leader>pm", "<cmd>Mason<CR>", { desc = "Mason UI" })

local mlsp_ok, mason_lspconfig = pcall(require, "mason-lspconfig")
if mlsp_ok then
  -- Installation only. config.lsp and plugins.jdtls own runtime LSP wiring.
  mason_lspconfig.setup({ automatic_enable = false })
end

local mti_ok, mti = pcall(require, "mason-tool-installer")
if mti_ok then
  mti.setup({
    ensure_installed = ensure_installed,
    auto_update = false,
    run_on_start = true,
    start_delay = 2000,
  })
end
