-- =============================================================================
--  plugins/formatting.lua  ·  conform.nvim
-- =============================================================================

vim.pack.add({ { src = "https://github.com/stevearc/conform.nvim" } })

local ok, conform = pcall(require, "conform")
if not ok then
  return
end

conform.setup({
  notify_on_error = true,
  log_level = vim.log.levels.WARN,

  format_on_save = function()
    return { timeout_ms = 1500, lsp_format = "fallback" }
  end,

  formatters_by_ft = {
    java = { "google-java-format" },
    lua = { "stylua" },
    sql = { "sleek" },
    json = { "lsp" },
    jsonc = { "lsp" },
    yaml = { "lsp" },
    xml = { "lsp" },
    sh = { "shfmt" },
    bash = { "shfmt" },
    just = { "just" },
  },

  formatters = {
    ["google-java-format"] = {
      prepend_args = { "--aosp" },
    },
    sleek = {
      command = "sleek",
      args = { "--uppercase=true", "--indent-spaces=3", "--trailing-newline=false" },
      stdin = true,
    },
  },
})
