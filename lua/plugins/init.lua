-- =============================================================================
--  lua/plugins/init.lua  ·  Plugin loader
--
--  Each file in this directory is self-contained:
--    1. Declares its plugin(s) via vim.pack.add()
--    2. Runs its own setup() with pcall guards
-- =============================================================================

-- Build hooks (must be registered before vim.pack.add)
vim.api.nvim_create_autocmd("PackChanged", {
  group = vim.api.nvim_create_augroup("pack_changed", { clear = true }),
  callback = function(ev)
    if ev.data.kind == "delete" then
      return
    end
    local name = ev.data.spec.name
    if name == "nvim-treesitter" then
      pcall(function()
        vim.cmd("TSUpdate")
      end)
    elseif name == "mason.nvim" then
      pcall(function()
        vim.cmd("MasonUpdate")
      end)
    end
  end,
})

local loader = require("custom.loader")

loader.register({
  -- Core / UI foundation: needed before config.ui, statusline, and tabline draw.
  { mod = "plugins.icons", priority = "critical" },
  { mod = "plugins.colorscheme", priority = "critical" },

  -- General UI and key discovery.
  { mod = "plugins.which-key", defer = true },
  {
    mod = "plugins.auto-session",
    priority = "critical",
    keys = {
      { "<leader>k", group = "Session", icon = { icon = "󱂬 ", hl = "MiniIconsOrange" } },
      { "<leader>kf", "<cmd>AutoSession load<CR>", desc = "Find session" },
      { "<leader>ks", "<cmd>AutoSession save<CR>", desc = "Save session" },
      { "<leader>kr", "<cmd>AutoSession restore<CR>", desc = "Restore session" },
      { "<leader>kd", "<cmd>AutoSession delete<CR>", desc = "Delete session" },
      { "<leader>ka", "<cmd>AutoSession toggle<CR>", desc = "Toggle autosave" },
    },
  },
  { mod = "plugins.tint-diagnostic", defer = true },
  { mod = "plugins.smear", defer = true },
  { mod = "plugins.color-highlight", defer = true },

  -- Syntax/parsing and language affordances.
  {
    mod = "plugins.treesitter",
    ft = {
      "bash",
      "dotenv",
      "gradle",
      "groovy",
      "java",
      "jproperties",
      "json",
      "lua",
      "markdown",
      "properties",
      "query",
      "regex",
      "sh",
      "sql",
      "toml",
      "vim",
      "xml",
      "yaml",
    },
  },
  { mod = "plugins.rainbow", defer = true, deps = { "plugins.treesitter" } },
  { mod = "plugins.lazydev", ft = "lua" },
  {
    mod = "plugins.jdtls",
    ft = "java",
    cmd = { "JavaInfo" },
    deps = { "config.lsp", "plugins.completion", "plugins.dap", "plugins.which-key" },
    keys = {
      { "<leader>j", group = "Java", icon = { icon = " ", hl = "MiniIconsOrange" } },
      { "<leader>jo", desc = "Organize imports" },
      { "<leader>jv", desc = "Extract variable" },
      { "<leader>jc", desc = "Extract constant" },
      { "<leader>jm", desc = "Extract method" },
      { "<leader>ju", desc = "Update project config" },
      { "<leader>jr", desc = "Set JDK runtime" },
      { "<leader>jb", desc = "Incremental compile" },
      { "<leader>jB", desc = "Full compile" },
      { "<leader>jw", desc = "Wipe workspace & restart" },
      { "<leader>jt", desc = "Debug/run nearest test" },
      { "<leader>jT", desc = "Debug/run test class" },
    },
  },
  {
    mod = "plugins.markdown",
    ft = { "markdown", "html", "yaml", "latex", "typst" },
    keys = {
      { "<leader>m", group = "Markview", icon = { icon = "󰽉 ", hl = "MiniIconsYellow" } },
      { "<leader>mv", desc = "Toggle Markview" },
      { "<leader>ms", desc = "Toggle split preview" },
      { "<leader>mh", desc = "Toggle hybrid mode" },
      { "<leader>me", desc = "Enable Markview" },
      { "<leader>md", desc = "Disable Markview" },
    },
  },
  -- LSP and completion stack.
  {
    mod = "plugins.mason",
    cmd = "Mason",
    keys = { { "<leader>pm", desc = "Mason UI" } },
  },
  { mod = "plugins.lsp", defer = true, priority = "high" },
  { mod = "plugins.snippets", event = "InsertEnter" },
  {
    mod = "plugins.completion",
    event = "InsertEnter",
    cmd = { "BlinkRestart", "BlinkReload" },
    keys = { { "<leader>cb", desc = "Restart Blink.cmp" } },
    deps = { "plugins.snippets", "plugins.lazydev" },
  },

  -- Formatting / linting / VCS.
  { mod = "plugins.formatting", defer = true },
  { mod = "plugins.linting", defer = true },
  { mod = "plugins.gitsigns", idle = true },

  -- Heavy navigation: command/key stubs load the real modules on first use.
  {
    mod = "plugins.telescope",
    cmd = "Telescope",
    keys = {
      "<leader><leader>",
      "<leader>sf",
      "<leader>sg",
      "<leader>sw",
      "<leader>sd",
      "<leader>sk",
      "<leader>sh",
      "<leader>ss",
      "<leader>sr",
      "<leader>s.",
      "<leader>si",
      "<leader>sn",
      "<leader>s/",
    },
  },
  {
    mod = "plugins.flash",
    defer = true,
    deps = { "plugins.treesitter" },
  },
  {
    mod = "plugins.trouble",
    cmd = "Trouble",
    keys = { "<leader>xx", "<leader>xX", "<leader>xs", "<leader>xl", "<leader>xL", "<leader>xQ" },
  },

  -- Tasks and Debugging.
  {
    mod = "plugins.overseer",
    cond = function()
      return vim.fs.root(0, {
        "pom.xml",
        "mvnw",
        "mvnw.cmd",
        "build.gradle",
        "build.gradle.kts",
        "settings.gradle",
        "settings.gradle.kts",
        "gradlew",
        "gradlew.bat",
        ".git",
        "justfile",
        "Justfile",
        ".justfile",
        "Taskfile.yml",
        "Taskfile.yaml",
      }) ~= nil or vim.tbl_contains({ "java", "xml", "groovy", "gradle", "sql" }, vim.bo.filetype)
    end,
    cmd = { "OverseerRun", "OverseerToggle", "OverseerBuild" },
    keys = {
      { "<leader>o", group = "Tasks", icon = { icon = "󱗗 ", hl = "MiniIconsAzure" } },
      { "<leader>or", desc = "Run task" },
      { "<leader>oj", desc = "Java tasks" },
      { "<leader>om", desc = "Maven tasks" },
      { "<leader>og", desc = "Gradle tasks" },
      { "<leader>ot", desc = "Toggle panel" },
      { "<leader>oo", desc = "Open output" },
      { "<leader>ol", desc = "Rerun last" },
      { "<leader>ob", desc = "Task builder" },
      { "<leader>os", desc = "Save bundle" },
      { "<leader>oL", desc = "Load bundle" },
      { "<leader>oQ", desc = "Quickfix last" },
      { "<leader>r", group = "Run / Maven / Gradle", icon = { icon = "󱂬 ", hl = "MiniIconsOrange" } },
      { "<leader>rr", desc = "Run app / Spring Boot" },
      { "<leader>rb", desc = "Build (Maven/Gradle)" },
      { "<leader>rt", desc = "Test suite (Maven/Gradle)" },
      { "<leader>rT", desc = "Test current class" },
      { "<leader>rd", desc = "Run debug server (:5005)" },
      { "<leader>rm", desc = "Maven tasks" },
      { "<leader>rg", desc = "Gradle tasks" },
      { "<leader>rj", desc = "Java tasks" },
    },
  },
  {
    mod = "plugins.dap",
    cond = function()
      return vim.fs.root(0, {
        "pom.xml",
        "mvnw",
        "mvnw.cmd",
        "build.gradle",
        "build.gradle.kts",
        "settings.gradle",
        "settings.gradle.kts",
        "gradlew",
        "gradlew.bat",
        ".project",
        ".git",
        "justfile",
      }) ~= nil or vim.bo.filetype == "java"
    end,
    cmd = { "DapContinue", "DapToggleBreakpoint", "DapStepOver", "DapStepInto", "DapStepOut" },
    keys = {
      { "<leader>d", group = "Debug", icon = { icon = "󰃤 ", hl = "MiniIconsRed" } },
      { "<leader>dc", desc = "Continue" },
      { "<leader>dC", desc = "Run to cursor" },
      { "<leader>dq", desc = "Terminate" },
      { "<leader>dr", desc = "Restart" },
      { "<leader>dp", desc = "Pause" },
      { "<leader>dl", desc = "Run last" },
      { "<leader>dn", desc = "Step over" },
      { "<leader>di", desc = "Step into" },
      { "<leader>do", desc = "Step out" },
      { "<leader>db", desc = "Step back" },
      { "<leader>dB", desc = "Toggle breakpoint" },
      { "<leader>dX", desc = "Clear all" },
      { "<leader>dh", desc = "Hover variable" },
      { "<leader>du", desc = "Toggle UI" },
      { "<leader>de", desc = "Eval expr" },
    },
    deps = { "plugins.overseer" },
  },

  -- Built-in 0.12 optional plugins.
  {
    mod = "plugins.builtin_undotree",
    cmd = "Undotree",
    keys = { { "<leader>uu", "<cmd>Undotree<CR>", desc = "Undotree" } },
  },
  {
    mod = "plugins.builtin_difftool",
    cmd = "DiffTool",
    keys = { { "<leader>nd", "<cmd>DiffTool<CR>", desc = "DiffTool" } },
  },
  {
    mod = "plugins.builtin_tohtml",
    cmd = "TOhtml",
  },
})

vim.keymap.set("n", "<leader>pu", function()
  vim.pack.update()
end, { desc = "Update plugins" })
