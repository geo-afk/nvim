-- =============================================================================
--  plugins/which-key.lua  ·  which-key.nvim (v3)
-- =============================================================================
vim.pack.add({ { src = "https://github.com/folke/which-key.nvim" } })

local ok, wk = pcall(require, "which-key")
if not ok then
  return
end

local function supports(method)
  return function()
    return #vim.lsp.get_clients({ bufnr = 0, method = method }) > 0
  end
end

local function has_map(lhs, mode)
  local expanded = vim.api.nvim_replace_termcodes(lhs, true, true, true)
  return function(ctx)
    local m = mode or (ctx and ctx.mode) or "n"
    local buf = (ctx and ctx.buf) or 0
    for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf, m)) do
      if km.lhs == expanded then
        return true
      end
    end
    for _, km in ipairs(vim.api.nvim_get_keymap(m)) do
      if km.lhs == expanded then
        return true
      end
    end
    return false
  end
end

wk.setup({
  preset = "helix",
  delay = 0,
  show_help = true,
  spec = {
    -- ── Groups ───────────────────────────────────────────────────────────────
    { "<leader>b", group = "Buffer", icon = { icon = "󰓩 ", hl = "MiniIconsCyan" } },
    { "<leader>c", group = "Code / LSP", icon = { icon = "󰘦 ", hl = "MiniIconsGreen" } },
    -- { "<leader>d", group = "Diagnostics", icon = { icon = "󱖫 ", hl = "MiniIconsRed" } },
    { "<leader>e", icon = { icon = "󰙅 ", hl = "MiniIconsBrown" } },
    -- { "<leader>f", group = "Format", icon = { icon = "󰉿 ", hl = "MiniIconsAzure" } },
    { "<leader>g", group = "Git", icon = { icon = "󰊢 ", hl = "MiniIconsOrange" } },
    { "<leader>G", group = "Go Debugger", icon = { icon = "󰃤 ", hl = "MiniIconsRed" } },
    { "<leader>j", group = "Java", icon = { icon = " ", hl = "MiniIconsOrange" } },
    { "<leader>l", group = "Logs", icon = { icon = "󰌱 ", hl = "MiniIconsYellow" } },
    { "<leader>n", group = "Neovim", icon = { icon = " ", hl = "MiniIconsBlue" } },
    { "<leader>o", group = "Tasks", icon = { icon = "󱗗 ", hl = "MiniIconsAzure" } },
    { "<leader>p", group = "Packages / Plugins", icon = { icon = "󰏖 ", hl = "MiniIconsGreen" } },
    { "<leader>r", group = "Run / Server", icon = { icon = "󱂬 ", hl = "MiniIconsOrange" } },
    { "<leader>s", group = "Search / Find", icon = { icon = "󰍉 ", hl = "MiniIconsYellow" } },
    { "<leader>T", group = "Java Tests", icon = { icon = "󰙨 ", hl = "MiniIconsGreen" } },
    { "<leader>z", group = "Terminal", icon = { icon = "󰆍 ", hl = "MiniIconsGrey" } },
    { "<leader>u", group = "Utility / Undo", icon = { icon = "󰕌 ", hl = "MiniIconsPurple" } },
    { "<leader>a", group = "Actions / Autoclose", icon = { icon = "󱗼 ", hl = "MiniIconsGreen" } },
    { "<leader>w", group = "Save", icon = { icon = "󰆓 ", hl = "MiniIconsBlue" } },
    { "<leader>x", group = "Trouble / Lists", icon = { icon = "󱨧 ", hl = "MiniIconsRed" } },

    -- ── Individual Mapping Overrides (optional) ──────────────────────────────
    {
      "<leader>ca",
      icon = { icon = "󱐋 ", hl = "MiniIconsYellow" },
      cond = supports("textDocument/codeAction"),
    },
    {
      "<leader>ce",
      icon = { icon = "󰛔 ", hl = "MiniIconsGreen" },
      cond = supports("textDocument/linkedEditingRange"),
    },
    {
      "<leader>ch",
      icon = { icon = "󰌶 ", hl = "MiniIconsBlue" },
      cond = supports("textDocument/inlayHint"),
    },
    {
      "<leader>ci",
      icon = { icon = "󰦬 ", hl = "MiniIconsGreen" },
      cond = supports("textDocument/codeLens"),
    },
    {
      "<leader>ck",
      icon = { icon = "󰌌 ", hl = "MiniIconsBlue" },
      cond = function()
        return #vim.lsp.get_clients({ bufnr = 0 }) > 0
      end,
    },
    {
      "<leader>cr",
      icon = { icon = "󰑕 ", hl = "MiniIconsGreen" },
      cond = supports("textDocument/rename"),
    },
    -- { "<leader>fi", icon = { icon = "󰋼 ", hl = "MiniIconsBlue" } },
    { "<leader>gg", icon = { icon = "󰊢 ", hl = "MiniIconsGreen" } },
    { "<leader>nd", icon = { icon = "󰙏 ", hl = "MiniIconsBlue" } },
    { "<leader>nr", icon = { icon = "󰜉 ", hl = "MiniIconsBlue" } },
    { "<leader>pm", icon = { icon = "󰏖 ", hl = "MiniIconsGreen" } },
    { "<leader>uu", icon = { icon = "󰕌 ", hl = "MiniIconsPurple" } },
    { "<leader>wa", icon = { icon = "󰆓 ", hl = "MiniIconsBlue" } },
    { "<leader>ww", icon = { icon = "󰆓 ", hl = "MiniIconsBlue" } },
    -- { "<leader>tt", icon = { icon = "󰚈 ", hl = "MiniIconsGrey" } },

    -- Nine rows that all say the same: they work, and are in the terminal's help.
    { "<leader>z1", hidden = true },
    { "<leader>z2", hidden = true },
    { "<leader>z3", hidden = true },
    { "<leader>z4", hidden = true },
    { "<leader>z5", hidden = true },
    { "<leader>z6", hidden = true },
    { "<leader>z7", hidden = true },
    { "<leader>z8", hidden = true },
    { "<leader>z9", hidden = true },

    -- ── Java (<leader>j*) ────────────────────────────────────────────────────
    { "<leader>ja", icon = { icon = "󱂬 ", hl = "MiniIconsCyan" }, cond = has_map("<leader>ja") },
    { "<leader>jb", icon = { icon = "󰔶 ", hl = "MiniIconsYellow" }, cond = has_map("<leader>jb") },
    { "<leader>jB", icon = { icon = "󰑮 ", hl = "MiniIconsOrange" }, cond = has_map("<leader>jB") },
    { "<leader>jc", mode = { "n", "x" }, icon = { icon = "󰏿 ", hl = "MiniIconsPurple" }, cond = has_map("<leader>jc") },
    { "<leader>jC", icon = { icon = "󰒃 ", hl = "MiniIconsYellow" }, cond = has_map("<leader>jC") },
    { "<leader>jd", icon = { icon = "󰃤 ", hl = "MiniIconsRed" }, cond = has_map("<leader>jd") },
    { "<leader>ji", icon = { icon = "󱄅 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>ji") },
    { "<leader>jl", icon = { icon = "󰐊 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>jl") },
    { "<leader>jL", icon = { icon = "󰌱 ", hl = "MiniIconsYellow" }, cond = has_map("<leader>jL") },
    { "<leader>jm", mode = "x", icon = { icon = "󰊕 ", hl = "MiniIconsBlue" }, cond = has_map("<leader>jm", "x") },
    { "<leader>jM", icon = { icon = "󰏖 ", hl = "MiniIconsBlue" }, cond = has_map("<leader>jM") },
    { "<leader>jn", icon = { icon = "󰝒 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>jn") },
    { "<leader>jo", icon = { icon = "󰒺 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>jo") },
    { "<leader>jp", icon = { icon = "󰐱 ", hl = "MiniIconsAzure" }, cond = has_map("<leader>jp") },
    { "<leader>jr", icon = { icon = " ", hl = "MiniIconsOrange" }, cond = has_map("<leader>jr") },
    { "<leader>jR", icon = { icon = "󰐊 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>jR") },
    { "<leader>js", icon = { icon = "󰡄 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>js") },
    { "<leader>jS", icon = { icon = "󰙅 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>jS") },
    { "<leader>jt", icon = { icon = "󰙨 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>jt") },
    { "<leader>jT", icon = { icon = "󰙨 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>jT") },
    { "<leader>ju", icon = { icon = "󰑓 ", hl = "MiniIconsAzure" }, cond = has_map("<leader>ju") },
    { "<leader>jU", icon = { icon = "󰚰 ", hl = "MiniIconsCyan" }, cond = has_map("<leader>jU") },
    { "<leader>jv", mode = { "n", "x" }, icon = { icon = "󰫧 ", hl = "MiniIconsCyan" }, cond = has_map("<leader>jv") },
    { "<leader>jw", icon = { icon = "󰃢 ", hl = "MiniIconsRed" }, cond = has_map("<leader>jw") },
    { "<leader>jX", icon = { icon = "󰓛 ", hl = "MiniIconsRed" }, cond = has_map("<leader>jX") },

    -- ── Tasks / Overseer (<leader>o*) ────────────────────────────────────────
    { "<leader>ob", icon = { icon = "󰣪 ", hl = "MiniIconsOrange" }, cond = has_map("<leader>ob") },
    { "<leader>oc", icon = { icon = "󰅖 ", hl = "MiniIconsRed" }, cond = has_map("<leader>oc") },
    { "<leader>og", icon = { icon = "󰐱 ", hl = "MiniIconsAzure" }, cond = has_map("<leader>og") },
    { "<leader>oI", icon = { icon = "󰋼 ", hl = "MiniIconsBlue" }, cond = has_map("<leader>oI") },
    { "<leader>oj", icon = { icon = " ", hl = "MiniIconsOrange" }, cond = has_map("<leader>oj") },
    { "<leader>ol", icon = { icon = "󰑓 ", hl = "MiniIconsBlue" }, cond = has_map("<leader>ol") },
    { "<leader>oL", icon = { icon = "󰝰 ", hl = "MiniIconsCyan" }, cond = has_map("<leader>oL") },
    { "<leader>om", icon = { icon = "󰏖 ", hl = "MiniIconsOrange" }, cond = has_map("<leader>om") },
    { "<leader>oo", icon = { icon = "󰆍 ", hl = "MiniIconsYellow" }, cond = has_map("<leader>oo") },
    { "<leader>oq", icon = { icon = "󱐋 ", hl = "MiniIconsYellow" }, cond = has_map("<leader>oq") },
    { "<leader>oQ", icon = { icon = "󱨧 ", hl = "MiniIconsRed" }, cond = has_map("<leader>oQ") },
    { "<leader>or", icon = { icon = "󰐊 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>or") },
    { "<leader>os", icon = { icon = "󰆓 ", hl = "MiniIconsGreen" }, cond = has_map("<leader>os") },
    { "<leader>ot", icon = { icon = "󰙅 ", hl = "MiniIconsCyan" }, cond = has_map("<leader>ot") },

    -- ── Root level groups ────────────────────────────────────────────────────
    { "g", group = "Goto", icon = { icon = "󰜉 ", hl = "MiniIconsBlue" } },
    { "m", group = "Marks", icon = { icon = "󰸵 ", hl = "MiniIconsOrange" } },
    { "[", group = "Prev", icon = { icon = "󰅵 ", hl = "MiniIconsGrey" } },
    { "]", group = "Next", icon = { icon = "󰅶 ", hl = "MiniIconsGrey" } },
  },
})

local loader_ok, loader = pcall(require, "custom.loader")
if loader_ok then
  local spec = loader.which_key_specs()
  if #spec > 0 then
    wk.add(spec)
  end
end

vim.keymap.set("n", "<leader>?", function()
  require("which-key").show({ global = false })
end, { desc = "Buffer keymaps" })

-- The keymap for "?" is already in config/keymaps.lua, but keeping it here
-- as a buffer-local helper is also fine. I'll stick to the one in keymaps.lua.
