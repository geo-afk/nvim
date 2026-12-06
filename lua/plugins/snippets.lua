-- =============================================================================
--  plugins/snippets.lua  ·  LuaSnip + friendly-snippets (Java / general)
-- =============================================================================

vim.pack.add({
  {
    src = "https://github.com/L3MON4D3/LuaSnip",
    build = (function()
      if vim.fn.executable("make") == 1 then
        return "make install_jsregexp"
      end
    end)(),
  },
  { src = "https://github.com/rafamadriz/friendly-snippets" },
})

local ok, luasnip = pcall(require, "luasnip")
if not ok then
  return
end

-- ── Core config ───────────────────────────────────────────────────────────────
luasnip.config.setup({
  history = true,
  update_events = "TextChanged,TextChangedI",
  delete_check_events = "TextChanged",
  region_check_events = "CursorMoved",
})

-- ── Load snippet collections ──────────────────────────────────────────────────
pcall(require("luasnip.loaders.from_vscode").lazy_load, {
  exclude = vim.g.vscode_snippets_exclude or {},
})

if vim.g.vscode_snippets_path and vim.g.vscode_snippets_path ~= "" then
  pcall(require("luasnip.loaders.from_vscode").lazy_load, {
    paths = vim.g.vscode_snippets_path,
  })
end

pcall(require("luasnip.loaders.from_snipmate").lazy_load, {
  paths = vim.g.snipmate_snippets_path or "",
})

pcall(require("luasnip.loaders.from_lua").lazy_load, {
  paths = vim.g.lua_snippets_path or "",
})

-- ── Unlink snippet session on InsertLeave ────────────────────────────────────
vim.api.nvim_create_autocmd("InsertLeave", {
  group = vim.api.nvim_create_augroup("LuaSnipSession", { clear = true }),
  callback = function()
    local session = luasnip.session
    local bufnr = vim.api.nvim_get_current_buf()
    if session.current_nodes[bufnr] and not session.jump_active then
      luasnip.unlink_current()
    end
  end,
  desc = "LuaSnip: unlink current snippet on InsertLeave",
})
