-- =============================================================================
--  plugins/mason.lua  ·  Mason + mason-lspconfig + mason-tool-installer
--
--  Server list and mason package names sourced from the user's lsp.lua.
--  mason.nvim handles download/installation; vim.lsp.config/enable() (0.12)
--  handles the runtime wiring (see config/lsp.lua).
-- =============================================================================

vim.pack.add({
  { src = "https://github.com/mason-org/mason.nvim" },
  { src = "https://github.com/mason-org/mason-lspconfig.nvim" },
  { src = "https://github.com/WhoIsSethDaniel/mason-tool-installer.nvim" },
})

-- vim.lsp server name -> Mason package name
local lsp_to_mason = {
  lua_ls = "lua-language-server",
  jdtls = "jdtls",
  spring_boot = "vscode-spring-boot-tools",
  lemminx = "lemminx",
  yamlls = "yaml-language-server",
  angularls = "angular-language-server",
  emmet_language_server = "emmet-language-server",
  vtsls = "vtsls",
  gopls = "gopls",
  html = "html-lsp",
  cssls = "css-lsp",
  sqls = "sqls",
  tailwindcss = "tailwindcss-language-server",
  codebook = "codebook",
  marksman = "marksman",
  jsonls = "json-lsp",
  just_lsp = "just-lsp",
  typos_lsp = "typos-lsp",
  clangd = "clangd",
  pyright = "pyright",
  docker_language_server = "docker-language-server",
}

local mason_tools = {
  "gofumpt",
  "goimports",
  "golines",
  "staticcheck",
  "gomodifytags",
  "biome",
  "prettierd",
  "stylua",
  "ruff",
  "cpptools",
  "java-debug-adapter",
  "java-test",
  "google-java-format",
  "checkstyle",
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

-- plugins/init.lua's PackChanged hook sets this when vim.pack installed or
-- updated mason.nvim.  :MasonUpdate only exists now that setup() has required
-- mason.api.command, so run it here rather than from the hook.
if vim.g.mason_registry_update_pending then
  vim.g.mason_registry_update_pending = nil
  vim.schedule(function()
    pcall(vim.cmd, "MasonUpdate")
  end)
end

vim.keymap.set("n", "<leader>pm", "<cmd>Mason<CR>", { desc = "Mason UI" })

local mlsp_ok, mason_lspconfig = pcall(require, "mason-lspconfig")
if mlsp_ok then
  -- Installation only. config.lsp (and plugins.jdtls for Java) own runtime
  -- vim.lsp.config()/vim.lsp.enable() calls.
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

  -- mason-tool-installer calls run_on_start() from a VimEnter autocmd in its
  -- own plugin/ file -- and setup() does not call it.  This module loads in
  -- the loader's deferred phase, i.e. after VimEnter, so vim.pack.add sources
  -- that plugin/ file too late: the autocmd is registered for an event that
  -- has already fired and never runs again.  Start the check ourselves in
  -- that case (it honours run_on_start/start_delay), and leave it to the
  -- plugin's own autocmd if we ever do load before VimEnter.
  if vim.v.vim_did_enter == 1 then
    mti.run_on_start()
  end
end
