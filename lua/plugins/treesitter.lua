-- =============================================================================
-- plugins/treesitter.lua · nvim-treesitter
-- =============================================================================

local parsers = {
  "lua",
  "java",
  "javadoc",
  "xml",
  "groovy",
  "properties",
  "typescript",
  "tsx",
  "javascript",
  "go",
  "gomod",
  "gowork",
  "gotmpl",
  "json",
  "html",
  "yaml",
  "css",
  "scss",
  "markdown",
  "markdown_inline",
  "regex",
  "vim",
  "vimdoc",
  "query",
  "toml",
  "sql",
  "bash",
  "angular",
  "python",
}

local ft_to_lang = {
  javascriptreact = "tsx",
  typescriptreact = "tsx",
  dotenv = "bash",
  jproperties = "properties",
  gradle = "groovy",
}

local handled_filetypes = {
  angular = true,
  java = true,
  xml = true,
  groovy = true,
  gradle = true,
  properties = true,
  jproperties = true,
  python = true,
  yaml = true,
  bash = true,
  sh = true,
  css = true,
  dotenv = true,
  go = true,
  gomod = true,
  gowork = true,
  gotmpl = true,
  html = true,
  javascript = true,
  javascriptreact = true,
  json = true,
  jsonc = true,
  lua = true,
  markdown = true,
  query = true,
  regex = true,
  scss = true,
  sql = true,
  toml = true,
  typescript = true,
  typescriptreact = true,
  vim = true,
}

local ok_utils, utils = pcall(require, "utils")
utils = ok_utils and utils or {}

local function get_buf_path(bufnr)
  return vim.api.nvim_buf_get_name(bufnr)
end

local function should_use_angular(bufnr)
  local path = get_buf_path(bufnr)
  if path == "" then
    return false
  end

  if type(utils.should_use_angular_parser) ~= "function" then
    return false
  end

  local ok, result = pcall(utils.should_use_angular_parser, path)
  return ok and result or false
end

local function resolve_lang(bufnr, ft)
  if ft == "html" and should_use_angular(bufnr) then
    return "angular"
  end

  -- Registered names cover the rest: a `sh` file is parsed by `bash`.
  return ft_to_lang[ft] or vim.treesitter.language.get_lang(ft) or ft
end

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

-- On Windows the tree-sitter CLI defaults to MSVC (cl.exe). When that isn't on
-- PATH (no VS dev shell), fall back to a GNU-style compiler so `tree-sitter
-- build` can still compile parsers. An explicit $CC always wins.
-- Looking for a program that is not there walks the whole PATH (90 ms, before
-- the file is drawn), so the answer is kept for as long as PATH stays the same.
if vim.fn.has("win32") == 1 and (vim.env.CC == nil or vim.env.CC == "") then
  local cache = vim.fs.joinpath(vim.fn.stdpath("cache"), "treesitter-cc")
  local key = vim.fn.sha256(vim.env.PATH or "")
  local ok, lines = pcall(vim.fn.readfile, cache)
  local cc = ok and lines[1] == key and lines[2] or nil
  if not cc then
    cc = ""
    if vim.fn.executable("cl") == 0 then
      cc = vim.iter({ "gcc", "clang" }):find(function(name)
        return vim.fn.executable(name) == 1
      end) or ""
    end
    pcall(vim.fn.writefile, { key, cc }, cache)
  end
  if cc ~= "" then
    vim.env.CC = cc
  end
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

  local lang = resolve_lang(bufnr, ft)
  start_treesitter(bufnr, lang)
end

vim.api.nvim_create_autocmd("FileType", {
  group = group,
  pattern = vim.tbl_keys(handled_filetypes),
  callback = function(ev)
    handle_buffer(ev.buf)
  end,
})

vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile" }, {
  group = group,
  pattern = { "*.component.html", "*.html" },
  callback = function(ev)
    handle_buffer(ev.buf)
  end,
  desc = "Apply Angular Treesitter parser or fallback",
})

-- ── Installing parsers ──────────────────────────────────────────────────────
-- :TSUpdate only refreshes parsers that are there, so nothing used to put the
-- first ones in place and every language but Neovim's own few went without.

--- The parsers above that are not installed.
local function missing_parsers()
  local installed = {}
  for _, lang in ipairs(ts.get_installed("parsers")) do
    installed[lang] = true
  end
  return vim.tbl_filter(function(lang)
    return not installed[lang]
  end, parsers)
end

local function install_missing()
  local missing = missing_parsers()
  -- Not in scripted runs: a test must not start thirty compilers.
  if #missing == 0 or #vim.api.nvim_list_uis() == 0 then
    return
  end
  if vim.fn.executable("tree-sitter") == 0 then
    return
  end

  -- One that cannot be built is tried again tomorrow, not at every start.
  local stamp = vim.fs.joinpath(vim.fn.stdpath("state"), "treesitter-install")
  local attempt = os.date("%Y-%m-%d ") .. table.concat(missing, " ")
  local ok_read, last = pcall(vim.fn.readfile, stamp)
  if ok_read and last[1] == attempt then
    return
  end
  vim.fn.mkdir(vim.fs.dirname(stamp), "p")
  pcall(vim.fn.writefile, { attempt }, stamp)

  vim.notify(("Installing %d Treesitter parsers in the background"):format(#missing), vim.log.levels.INFO)
  ts.install(missing, { max_jobs = 4 }):await(vim.schedule_wrap(function()
    local left = missing_parsers()
    if #left > 0 then
      vim.notify("Treesitter parsers not installed: " .. table.concat(left, ", "), vim.log.levels.WARN)
    else
      vim.notify("Treesitter parsers installed", vim.log.levels.INFO)
    end
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(bufnr) then
        handle_buffer(bufnr)
      end
    end
  end))
end

vim.schedule(install_missing)

-- If this module was loaded by the loader's FileType trigger, the current
-- buffer's FileType event has already fired before the autocmd above exists.
-- Apply once immediately so the first buffer opened from the explorer is not
-- missed.
if vim.api.nvim_get_current_buf() ~= 0 then
  handle_buffer(vim.api.nvim_get_current_buf())
end
