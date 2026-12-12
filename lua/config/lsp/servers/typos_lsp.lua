local uv = vim.uv -- FIX #13

local typos_config = vim.fn.stdpath("config") .. "/typos.toml"
local has_config = uv.fs_stat(typos_config) ~= nil
local init_options = {
  diagnosticSeverity = "Info",
}

if has_config then
  init_options.config = typos_config
else
  -- FIX #16: Defer notification until UI is ready
  vim.schedule(function()
    vim.notify("[typos-lsp] typos.toml not found at: " .. typos_config, vim.log.levels.WARN)
  end)
end

return {
  cmd = { "typos-lsp" },
  filetypes = {
    "go",
    "lua",
    "javascript",
    "typescript",
    "python",
    "rust",
    "java",
    "groovy",
    "xml",
    "yaml",
    "markdown",
    "text",
  },
  root_markers = { ".git" },
  init_options = init_options,
}
