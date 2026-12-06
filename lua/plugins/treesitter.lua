-- =============================================================================
-- plugins/treesitter.lua · nvim-treesitter (Java + config formats)
-- =============================================================================

local parsers = {
  "java",
  "javadoc",
  "xml",
  "groovy",
  "properties",
  "lua",
  "json",
  "yaml",
  "markdown",
  "markdown_inline",
  "regex",
  "vim",
  "vimdoc",
  "query",
  "toml",
  "sql",
  "bash",
  "dotenv",
}

local ft_to_lang = {
  dotenv = "bash",
  jproperties = "properties",
  gradle = "groovy",
}

local handled_filetypes = {
  java = true,
  xml = true,
  groovy = true,
  gradle = true,
  properties = true,
  jproperties = true,
  yaml = true,
  bash = true,
  dotenv = true,
  json = true,
  lua = true,
  markdown = true,
  query = true,
  regex = true,
  sh = true,
  sql = true,
  toml = true,
  vim = true,
}

local function has_query(lang, query_name)
  local ok, query = pcall(vim.treesitter.query.get, lang, query_name)
  return ok and query ~= nil
end

local function start_treesitter(bufnr, lang)
  if not lang or lang == "" then
    return
  end

  local ok_parser = pcall(vim.treesitter.get_parser, bufnr, lang)
  if not ok_parser then
    return
  end

  pcall(vim.treesitter.start, bufnr, lang)

  if has_query(lang, "highlights") then
    vim.bo[bufnr].syntax = "off"
  end

  if has_query(lang, "indents") then
    vim.bo[bufnr].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
  end
end

vim.pack.add({
  {
    src = "https://github.com/nvim-treesitter/nvim-treesitter",
    version = "main",
  },
})

local ok_ts, ts = pcall(require, "nvim-treesitter")
if not ok_ts then
  return
end

ts.setup({
  install_dir = vim.fs.joinpath(vim.fn.stdpath("data"), "site"),
})

local group = vim.api.nvim_create_augroup("nvim_treesitter_setup", { clear = true })

local function handle_buffer(bufnr)
  local ft = vim.bo[bufnr].filetype
  if not handled_filetypes[ft] then
    return
  end

  local lang = ft_to_lang[ft] or ft
  start_treesitter(bufnr, lang)
end

vim.api.nvim_create_autocmd("FileType", {
  group = group,
  pattern = vim.tbl_keys(handled_filetypes),
  callback = function(ev)
    handle_buffer(ev.buf)
  end,
})

-- If this module was loaded by the loader's FileType trigger, the current
-- buffer's FileType event has already fired before the autocmd above exists.
if vim.api.nvim_get_current_buf() ~= 0 then
  handle_buffer(vim.api.nvim_get_current_buf())
end
