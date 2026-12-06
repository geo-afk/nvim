---@module "lspconfig"
---@type vim.lsp.Config
return {
  cmd = { "codebook-lsp", "serve" },
  filetypes = {
    "gitcommit",
    "groovy",
    "java",
    "lua",
    "markdown",
    "sql",
    "text",
    "toml",
    "xml",
    "yaml",
  },
  root_markers = { ".git", "codebook.toml", ".codebook.toml" },
}
