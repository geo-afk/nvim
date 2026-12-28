-- =============================================================================
--  lua/plugins/init.lua  ·  Plugin loader
--
--  Each file in this directory is self-contained:
--    1. Declares its plugin(s) via vim.pack.add()
--    2. Runs its own setup() with pcall guards
-- =============================================================================

-- Build hooks (must be registered before vim.pack.add).
-- vim.pack has no `build` field in its specs, so post-install steps live here.

---Run a shell build step inside a plugin directory and report the outcome.
---@param name string
---@param path string
---@param cmd string[]
local function run_build(name, path, cmd)
  if vim.fn.executable(cmd[1]) ~= 1 then
    vim.notify(("[pack] %s: skipped build, `%s` not found"):format(name, cmd[1]), vim.log.levels.WARN)
    return
  end
  vim.system(cmd, { cwd = path, text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        vim.notify(("[pack] %s: built"):format(name), vim.log.levels.INFO)
      else
        vim.notify(
          ("[pack] %s: build failed (%d)\n%s"):format(name, res.code, res.stderr or ""),
          vim.log.levels.ERROR
        )
      end
    end)
  end)
end

---Load a lazily registered plugin so its commands exist, then run one.
---@param name string
---@param command string
local function run_plugin_command(name, command)
  pcall(vim.cmd.packadd, name)
  local ok, err = pcall(vim.cmd, command)
  if not ok then
    vim.notify(("[pack] %s: %s failed: %s"):format(name, command, err), vim.log.levels.WARN)
  end
end

local builds = {
  ["telescope-fzf-native.nvim"] = function(name, path)
    run_build(name, path, { "make" })
  end,
  ["LuaSnip"] = function(name, path)
    run_build(name, path, { "make", "install_jsregexp" })
  end,
  ["nvim-treesitter"] = function(name)
    run_plugin_command(name, "TSUpdate")
  end,
  ["mason.nvim"] = function()
    -- :MasonUpdate is created by `require("mason.api.command")`, which only
    -- runs inside mason.setup(); mason.nvim ships no plugin/ directory, so
    -- `packadd` + :MasonUpdate always failed with E492.  Flag it instead and
    -- let plugins.mason refresh the registries right after it calls setup().
    vim.g.mason_registry_update_pending = true
  end,
}

vim.api.nvim_create_autocmd("PackChanged", {
  group = vim.api.nvim_create_augroup("pack_changed", { clear = true }),
  callback = function(ev)
    if ev.data.kind == "delete" then
      return
    end
    local name = ev.data.spec.name
    local build = builds[name]
    if build then
      build(name, ev.data.path)
    end
  end,
})

local loader = require("custom.loader")

loader.register({
  -- Core / UI foundation: needed before ui.messages, statusline, and tabline draw.
  { mod = "plugins.icons", priority = "critical" },
  { mod = "plugins.colorscheme", priority = "critical" },

  -- General UI and key discovery.
  { mod = "plugins.which-key", defer = true },
  {
    mod = "plugins.auto-session",
    -- auto-session only acts at VimEnter when it can restore a session (no
    -- file arguments, or a single directory as in `nvim .`).  Otherwise it
    -- is not needed for the first screen: load it deferred (it still saves
    -- on exit) and keep the key stubs for earlier use.
    priority = (function()
      local argc = vim.fn.argc(-1)
      if argc == 0 or (argc == 1 and vim.fn.isdirectory(vim.fn.argv(0, -1)) == 1) then
        return "critical"
      end
      return "normal"
    end)(),
    defer = true,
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
      "angular",
      "bash",
      "css",
      "dotenv",
      "go",
      "gomod",
      "gotmpl",
      "gowork",
      "gradle",
      "groovy",
      "html",
      "java",
      "javascript",
      "javascriptreact",
      "jproperties",
      "json",
      "jsonc",
      "lua",
      "markdown",
      "properties",
      "python",
      "query",
      "regex",
      "scss",
      "sh",
      "sql",
      "toml",
      "typescript",
      "typescriptreact",
      "vim",
      "xml",
      "yaml",
    },
  },
  { mod = "plugins.ts-error", ft = {
    "typescript",
    "javascript",
  } },
  { mod = "plugins.rainbow", defer = true, deps = { "plugins.treesitter" } },
  { mod = "plugins.ts-autotag", ft = { "html", "javascriptreact", "typescriptreact", "vue", "svelte" } },
  -- lazydev pulls in vim.lsp; it is only useful once lua_ls starts (deferred),
  -- so a Lua file named on the command line must not load it before the
  -- first screen.
  { mod = "plugins.lazydev", ft = "lua", after_enter = true },
  {
    mod = "plugins.gotools",
    ft = { "go", "gomod", "gowork", "gotmpl" },
    deps = { "plugins.which-key" },
    keys = {
      { "<leader>i", group = "Go Tooling", icon = { icon = "", hl = "MiniIconsBlue" } },

      -- Test Generation
      { "<leader>it", group = "Tests" },
      { "<leader>itf", "<cmd>GoTestGenFunc<CR>", desc = "Generate test for func" },
      { "<leader>ita", "<cmd>GoTestGenFile<CR>", desc = "Generate tests for file" },
      { "<leader>itw", "<cmd>GoTestGenWrite<CR>", desc = "Generate & write tests" },

      -- Test Running
      { "<leader>itr", "<cmd>GoTest<CR>", desc = "Run tests" },
      { "<leader>itF", "<cmd>GoTestFunc<CR>", desc = "Run test under cursor" },
      { "<leader>itA", "<cmd>GoTestAll<CR>", desc = "Run all tests" },
      { "<leader>itt", "<cmd>GoTestFile<CR>", desc = "Run tests in file" },
      { "<leader>itl", "<cmd>GoTestLast<CR>", desc = "Run last again" },
      { "<leader>itx", "<cmd>GoTestFailed<CR>", desc = "Rerun failed tests" },
      { "<leader>itd", "<cmd>GoTestDebug<CR>", desc = "Debug test under cursor" },
      { "<leader>itW", "<cmd>GoTestWatch<CR>", desc = "Watch file (toggle)" },
      { "<leader>itS", "<cmd>GoTestStop<CR>", desc = "Stop last run" },
      { "<leader>its", "<cmd>GoTestSummary<CR>", desc = "Test summary" },
      { "<leader>ito", "<cmd>GoTestOutput<CR>", desc = "Test output" },
      { "<leader>itO", "<cmd>GoTestAttach<CR>", desc = "Follow running test" },
      { "<leader>itp", "<cmd>GoTestPanel<CR>", desc = "Output panel" },
      { "<leader>itn", "<cmd>GoTestNextFailed<CR>", desc = "Next failed test" },
      { "<leader>itN", "<cmd>GoTestPrevFailed<CR>", desc = "Previous failed test" },
      { "<leader>itc", "<cmd>GoTestCover<CR>", desc = "Coverage of package" },
      { "<leader>itC", "<cmd>GoTestCoverSummary<CR>", desc = "Coverage per file" },
      { "<leader>itR", "<cmd>GoTestRace<CR>", desc = "Race detector (toggle)" },

      -- Struct Tools
      { "<leader>im", group = "Struct Tools" },
      { "<leader>ims", "<cmd>GoFillStruct<CR>", desc = "Fill struct" },
      { "<leader>imw", "<cmd>GoFillSwitch<CR>", desc = "Fill switch" },
      { "<leader>imt", "<cmd>GoModifyTags<CR>", desc = "Modify tags" },
      { "<leader>ime", "<cmd>GoIfErr<CR>", desc = "Insert if err" },

      -- Toolchain
      { "<leader>ib", "<cmd>GoBuild<CR>", desc = "Go build" },
      { "<leader>ir", "<cmd>GoRun<CR>", desc = "Go run file" },
      { "<leader>iR", "<cmd>GoRunPkg<CR>", desc = "Go run package" },
      { "<leader>if", "<cmd>GoFmt<CR>", desc = "Go fmt" },
      { "<leader>ii", "<cmd>GoImports<CR>", desc = "Go imports" },
      { "<leader>id", "<cmd>GoDoc<CR>", desc = "Go doc" },
      { "<leader>iv", "<cmd>GoVet<CR>", desc = "Go vet" },
      { "<leader>iG", "<cmd>GoGenerate<CR>", desc = "Go generate" },
      { "<leader>iM", "<cmd>GoModTidy<CR>", desc = "Go mod tidy" },

      -- Security
      { "<leader>iV", "<cmd>GoVulnCheck<CR>", desc = "Go vulnerability scan" },

      -- Terminal & Status
      { "<leader>iT", "<cmd>GoTerminal<CR>", desc = "Go terminal" },
      { "<leader>is", "<cmd>GotoolsStatus<CR>", desc = "Gotools status" },
    },
  },
  {
    mod = "plugins.spring-boot",
    ft = { "java", "yaml", "jproperties" },
    paced = true,
    cmd = { "SpringBoot", "SpringSymbols", "SpringStructure" },
    deps = { "config.lsp", "plugins.completion", "plugins.which-key" },
    keys = {
      { "<leader>js", desc = "Spring beans and routes" },
      { "<leader>jS", desc = "Spring structure" },
      { "<leader>jl", desc = "Spring live mark" },
    },
  },
  {
    mod = "plugins.neotest",
    cmd = { "Neotest" },
    deps = { "plugins.treesitter" },
  },
  {
    mod = "plugins.jdtls",
    ft = "java",
    paced = true, -- with what it depends on, two seconds before a file was drawn
    cmd = { "JavaInfo" },
    deps = { "config.lsp", "plugins.completion", "plugins.dap", "plugins.which-key", "plugins.spring-boot" },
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
      { "<leader>js", desc = "Spring Boot symbols" },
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
    -- Must NOT be lazy: mason-tool-installer arms its `ensure_installed` run
    -- from a VimEnter autocmd in its plugin/ file, so a module that loads on
    -- :Mason (always after VimEnter) registers that autocmd too late for it
    -- to ever fire.  mason.setup() is also what puts registries on
    -- mason-registry and creates :MasonInstall/:MasonUpdate/:MasonLog.
    -- `defer = true` loads it in the tick after the first screen is drawn;
    -- the cmd/keys stubs stay so :Mason still works if it is hit earlier.
    mod = "plugins.mason",
    defer = true,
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
      { "<leader><leader>", desc = "Buffer search" },
      { "<leader>sf", desc = "Find files" },
      { "<leader>sg", desc = "Live grep" },
      { "<leader>sw", desc = "Grep current word" },
      { "<leader>sd", desc = "Search diagnostics" },
      { "<leader>sk", desc = "Search keymaps" },
      { "<leader>sh", desc = "Search help tags" },
      { "<leader>ss", desc = "Search pickers" },
      { "<leader>sr", desc = "Resume search" },
      { "<leader>s.", desc = "Recent files" },
      { "<leader>si", desc = "Search hidden files" },
      { "<leader>sn", desc = "Search Neovim config" },
      { "<leader>s/", desc = "Grep open files" },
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
    keys = {
      { "<leader>xx", desc = "Trouble diagnostics" },
      { "<leader>xX", desc = "Trouble buffer diagnostics" },
      { "<leader>xs", desc = "Trouble symbols" },
      { "<leader>xl", desc = "Trouble LSP list" },
      { "<leader>xL", desc = "Trouble location list" },
      { "<leader>xQ", desc = "Trouble quickfix list" },
    },
  },

  -- Tasks and Debugging. No `cond` gate: it was evaluated once at startup, so
  -- launching Neovim outside a project disabled these for the whole session.
  -- They are already lazy (cmd/keys only), so they cost nothing until used.
  {
    mod = "plugins.overseer",
    cmd = {
      "OverseerRun",
      "OverseerToggle",
      "OverseerBuild",
      "OverseerRunGo",
      "OverseerRunPython",
      "OverseerRunNode",
      "OverseerRunAngular",
      "OverseerRunCpp",
      "OverseerRunJava",
      "OverseerRunMaven",
      "OverseerRunGradle",
    },
    keys = {
      { "<leader>o", group = "Tasks", icon = { icon = "󱗗 ", hl = "MiniIconsAzure" } },
      { "<leader>or", desc = "Run task", icon = { icon = "󰐊 ", hl = "MiniIconsGreen" } },
      { "<leader>ot", desc = "Toggle panel", icon = { icon = "󰙅 ", hl = "MiniIconsCyan" } },
      { "<leader>oo", desc = "Open output", icon = { icon = "󰆍 ", hl = "MiniIconsYellow" } },
      { "<leader>ol", desc = "Rerun last", icon = { icon = "󰑓 ", hl = "MiniIconsBlue" } },
      { "<leader>ob", desc = "Task builder", icon = { icon = "󰣪 ", hl = "MiniIconsOrange" } },
      { "<leader>os", desc = "Save bundle", icon = { icon = "󰆓 ", hl = "MiniIconsGreen" } },
      { "<leader>oL", desc = "Load bundle", icon = { icon = "󰝰 ", hl = "MiniIconsCyan" } },
      { "<leader>oQ", desc = "Quickfix last", icon = { icon = "󱨧 ", hl = "MiniIconsRed" } },
    },
  },
  {
    mod = "plugins.dap",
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
