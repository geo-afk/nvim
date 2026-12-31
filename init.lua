-- =============================================================================
--  Neovim 0.12 Configuration  ·  init.lua
--  Requires: Neovim >= 0.12.0
--
--  Module load order matters:
--   1. plugins  – vim.pack declares & syncs plugins first
--   2. options  – set vim.opt values (some depend on plugin state)
--   3. keymaps  – global key bindings
--   4. autocmds – event-driven behaviour
--   5. lsp      – language-server setup
--   6. ui       – visual / UX layer (ui2, winborder, statusline …)
-- =============================================================================

-- ── Phase 0: startup infrastructure ──────────────────────────────────────────
-- Must run before any real `require` or libuv work.

-- Bytecode cache first, so every module below (the loader included) is read
-- from stdpath("cache")/luac instead of being parsed from source.
vim.loader.enable()
vim.g.loader_bytecache_enabled = true -- custom.loader skips its own enable()

-- Startup bytecode pack: answers this start's requires from one file instead
-- of one luac file per module (see lua/custom/loader/pack.lua).
require("custom.loader.pack").enable()

-- libuv reads UV_THREADPOOL_SIZE once, when the pool starts (default 4).
if not vim.env.UV_THREADPOOL_SIZE then
  vim.uv.os_setenv("UV_THREADPOOL_SIZE", tostring(math.max(4, math.min(vim.uv.available_parallelism(), 16))))
end

-- Almost nothing allocated on the way to the first screen is garbage yet:
-- pause the collector and resume it once deferred setup is done
-- (User LoaderDeferredDone), with fallbacks so it can never stay paused.
do
  local resumed = false
  local function resume_gc()
    if not resumed then
      resumed = true
      collectgarbage("restart")
    end
  end
  vim.api.nvim_create_autocmd("User", { pattern = "LoaderDeferredDone", once = true, callback = resume_gc })
  vim.api.nvim_create_autocmd("VimEnter", {
    once = true,
    callback = function()
      vim.defer_fn(resume_gc, 3000) -- deferred setup never reported done
    end,
  })
  vim.defer_fn(function()
    if vim.v.vim_did_enter == 0 then
      resume_gc() -- VimEnter never happened (e.g. scripted runs)
    end
  end, 1000)
  collectgarbage("stop")
end

-- The names 0.13 gave (`vim.uri.*`), on a Neovim before it.
require("ported.core.polyfill").install(vim)

-- Guard: abort with a clear message on old Neovim.
if vim.fn.has("nvim-0.12") == 0 then
  vim.notify("This config requires Neovim >= 0.12.  Current: " .. tostring(vim.version()), vim.log.levels.ERROR)
  return
end

vim.g.mapleader = " "
vim.g.maplocalleader = "\\"

-- ── Loader Bootstrap ─────────────────────────────────────────────────────────
-- The custom loader owns require timing for first-frame startup, event hooks,
-- command/key stubs, and on-demand setup callbacks.
local loader = require("custom.loader")

loader.setup({
  profile = true,
  debug = false,
  -- 0: deferred modules start on the first tick after VimEnter (after the
  -- first screen is drawn), one module per tick so input interleaves.
  defer_timeout = 0,
  idle_batch = 3,
})

loader.register({
  -- Startup spine: options, plugin declarations that shape first draw, globals.
  { mod = "config.options", priority = "critical" },
  { mod = "plugins", priority = "critical", deps = { "config.options" } },
  { mod = "config.keymaps", priority = "critical", deps = { "config.options" } },
  { mod = "config.autocmds", priority = "critical", deps = { "config.options" } },
  {
    -- Before the first file is read: very large ones ask first.
    mod = "custom.bigfile",
    priority = "critical",
    config = function(bigfile)
      bigfile.setup()
    end,
  },
  { mod = "ui.messages", priority = "critical", deps = { "plugins.colorscheme" } },
  {
    mod = "ui.statusline",
    priority = "critical",
    deps = { "ui.messages", "plugins.icons" },
    config = function(statusline)
      statusline.setup()
    end,
  },
  {
    mod = "ui.tabline",
    priority = "critical",
    deps = { "ui.messages", "ui.statusline" },
    config = function(tabline)
      tabline.setup()
    end,
  },

  -- LSP/runtime services are configured shortly after startup so opening files
  -- from the explorer does not pay the setup cost synchronously.
  {
    mod = "config.lsp",
    defer = true,
    deps = { "plugins.lsp", "plugins.completion" },
    config = function(lsp)
      lsp.setup()
      lsp.setup_lsps()
    end,
  },
  {
    mod = "custom.code_action",
    event = "LspAttach",
    config = function(code_action)
      code_action.setup()
    end,
  },
  {
    mod = "custom.lsp_keymapper",
    event = "LspAttach",
    config = function(keymapper)
      keymapper.setup()
    end,
  },
  {
    mod = "custom.lightbulb",
    event = "LspAttach",
    config = function(lightbulb)
      lightbulb.setup()
    end,
  },

  -- UI tools and editing helpers.
  {
    mod = "ui.cmdline",
    defer = true,
    deps = { "ui.messages" },
    config = function(cmdline)
      require("ui").setup() -- vim.ui.input / vim.ui.select
      -- engine = "native": Neovim runs the cmdline and we only style ui2's
      -- window, which restores c_CTRL-R, the c_CTRL-F cmdline-window, cmdline
      -- blocks for :function/:if/:for, c_CTRL-V, :s///c, 'incsearch',
      -- 'inccommand' and an interactive :!cmd -- none of which the float engine
      -- can support, because it remaps ":" and Neovim never enters cmdline mode.
      -- To go back to the floating prompt, change this to "float".
      cmdline.setup({ engine = "float" })
    end,
  },
  {
    mod = "custom.autoclose",
    event = { "BufReadPost", "BufNewFile", "InsertEnter" },
    keys = {
      { "<leader>aa", desc = "Surround word under cursor" },
      { "<leader>ad", desc = "Delete surrounding pair" },
      { "<leader>ar", desc = "Replace surrounding pair" },
      { "<leader>an", desc = "Surround Treesitter node under cursor" },
      { "<leader>as", desc = "Surround motion" },
    },
    config = function(autoclose)
      autoclose.setup()
    end,
  },
  {
    mod = "custom.fold_imports",
    defer = true,
    cmd = "FoldImports",
    keys = { { "<leader>ui", desc = "Toggle import folds" } },
    config = function(fold_imports)
      fold_imports.setup()
    end,
  },
  {
    mod = "custom.glow",
    ft = "markdown",
    cmd = { "GlowPreview", "GlowURL", "GlowTUI", "GlowTUICwd", "GlowAutoToggle", "GlowVisual" },
    config = function(glow)
      glow.setup()
    end,
  },
  {
    mod = "custom.pack_manager",
    cmd = "PackManager",
    keys = { { "<leader>pp", desc = "Pack manager" } },
    config = function(pack_manager)
      pack_manager.setup()
    end,
  },
  {
    mod = "ui.menu",
    idle = true,
    config = function(menu)
      menu.setup()
    end,
  },

  -- Project/Git, Explorer, Terminal.
  {
    mod = "custom.tv",
    cmd = "Tv",
    keys = {
      { "<leader>t", group = "Television", icon = { icon = "󰸍 ", hl = "MiniIconsGreen" } },
      { "<leader>tv", desc = "Channel picker" },
      { "<leader>ta", desc = "Shell aliases" },
      { "<leader>td", desc = "Directories" },
      { "<leader>tD", desc = "Docker images" },
      { "<leader>t.", desc = "Dotfiles" },
      { "<leader>te", desc = "Environment variables" },
      { "<leader>tf", desc = "Files" },
      { "<leader>tN", desc = "Nushell history" },
      { "<leader>tP", desc = "PowerShell history" },
      { "<leader>ts", desc = "Text search" },
      { "<leader>tT", desc = "TLDR pages" },
      { "<leader>gt", group = "Television", icon = { icon = "󰊢 ", hl = "MiniIconsOrange" } },
      { "<leader>gtb", desc = "Git branches" },
      { "<leader>gtd", desc = "Git diff" },
      { "<leader>gtl", desc = "Git log" },
      { "<leader>gtr", desc = "Git reflog" },
      { "<leader>gtR", desc = "Git repositories" },
    },
    config = function(tv)
      tv.setup()
    end,
  },
  {
    mod = "custom.lazygit",
    keys = { { "<leader>gg", desc = "LazyGit" } },
    config = function(lazygit)
      lazygit.setup()
    end,
  },
  {
    mod = "custom.diffbandit",
    cmd = { "DiffBandit", "DiffBanditInstall" },
    keys = { { "<leader>gv", desc = "DiffBandit" } },
    config = function(diffbandit)
      diffbandit.setup()
    end,
  },
  {
    mod = "custom.explorer",
    cmd = { "Explorer", "ExplorerReveal", "ExplorerProjects", "ExplorerProjectPin", "ExplorerUnsaved" },
    keys = { { "<leader>e", desc = "Toggle explorer" } },
    config = function(explorer)
      explorer.setup()
    end,
  },
  {
    mod = "custom.terminal_manager",
    cmd = {
      "TerminalNew",
      "TerminalProfiles",
      "TerminalProfileNew",
      "TerminalAutomation",
      "TerminalSplit",
      "TerminalCommands",
      "TerminalHide",
      "TerminalSearch",
      "TerminalFloat",
      "TerminalPanel",
      "TerminalEnvAdd",
    },
    keys = {
      { "<leader>zt", desc = "Toggle panel" },
      { "<leader>z|", desc = "Toggle split pane" },
      { "<leader>z<", desc = "Focus primary pane" },
      { "<leader>z>", desc = "Focus secondary pane" },
      { "<leader>zx", desc = "Swap split terminals" },
      { "<leader>zh", desc = "Hide panel" },
      { "<leader>zf", desc = "Toggle floating mode" },
      { "<leader>zn", desc = "New terminal" },
      { "<leader>zT", desc = "Focus sidebar" },
      { "<leader>zp", desc = "New from profile" },
      { "<leader>zP", desc = "Profile manager" },
      { "<leader>zs", mode = "x", desc = "Send selection" },
      { "<leader>zs", desc = "Send line" },
      { "<leader>zr", desc = "Send last again" },
      { "<leader>zc", desc = "Recent commands" },
      { "<leader>zo", desc = "Open command output" },
      { "<leader>zy", desc = "Copy command output" },
      { "<leader>zk", desc = "Clear terminal" },
      { "<leader>zd", desc = "New terminal in file's folder" },
    },
  },

  -- HTML template literal LSP (JS/TS string-component projects).
  {
    mod = "custom.template",
    ft = { "javascript", "javascriptreact", "typescript", "typescriptreact" },
    deps = { "config.lsp", "plugins.completion" },
    config = function(template)
      template.setup()
      -- Register the blink.cmp source for HTML completions inside templates.
      local ok, compl = pcall(require, "custom.template.completion")
      if ok then
        compl.register()
      end
    end,
  },

  -- Context-aware Maven/Gradle/Java keymaps.
  {
    mod = "custom.java_build",
    defer = true,
    deps = { "plugins.which-key" },
    config = function(java_build)
      java_build.setup()
    end,
  },

  -- ── Ported features ────────────────────────────────────────────────────────
  {
    mod = "ported.dotenv",
    defer = true,
    config = function(dotenv)
      dotenv.setup()
    end,
  },
  {
    mod = "ported.quickfix",
    defer = true,
    config = function(qf)
      qf.setup()
    end,
  },
  {
    mod = "ported.manual",
    cmd = { "ManPages", "ManRefresh" },
    keys = { { "<leader>sM", desc = "Search man pages" } },
    config = function(manual)
      manual.setup()
    end,
  },
  {
    mod = "ported.gitlab_ci",
    cmd = { "GitlabCI", "GitlabToken" },
    config = function(gitlab_ci)
      gitlab_ci.setup()
    end,
  },
  {
    mod = "ported.forensics",
    cmd = { "Hotspots", "Coupling" },
    keys = {
      { "<leader>gH", desc = "Git hotspots (change × complexity)" },
      { "<leader>gC", desc = "Git change coupling" },
    },
    config = function(forensics)
      forensics.setup()
    end,
  },
  {
    mod = "ported.history",
    defer = true,
    cmd = { "HistoryFile", "HistoryProject", "HistoryPurge" },
    keys = {
      { "<leader>uh", desc = "File history (versions)" },
      { "<leader>uH", desc = "Project file history" },
    },
    config = function(history)
      history.setup()
    end,
  },
  {
    mod = "ported.cacert",
    cmd = { "CaCerts", "CaVerify" },
    config = function(cacert)
      cacert.setup()
    end,
  },
  {
    mod = "ported.image",
    defer = true,
    config = function(image)
      image.setup()
    end,
  },
  {
    mod = "ported.log",
    defer = true,
    cmd = { "LogView", "LogPatterns", "LogFilter", "LogPaint", "LogFollow", "LogClear" },
    keys = {
      { "<leader>lv", desc = "Log summary" },
      { "<leader>lp", desc = "Log patterns" },
      { "<leader>lf", desc = "Filter log" },
    },
    config = function(log)
      log.setup()
    end,
  },
  {
    mod = "ported.maven_central",
    ft = { "xml", "groovy", "kotlin", "toml" },
    cmd = { "MavenAdd", "GradlePlugin", "MavenUpdate" },
    keys = {
      { "<leader>jM", desc = "Java: Add dependency (Maven Central)" },
      { "<leader>jU", desc = "Java: Choose dependency version" },
      { "<leader>jp", desc = "Java: Apply Gradle plugin" },
    },
    config = function(maven_central)
      maven_central.setup()
    end,
  },
  {
    mod = "ported.java.setup",
    ft = { "java", "kotlin", "groovy", "xml", "yaml", "jproperties" },
    paced = true,
    cmd = {
      "JavaNewType",
      "JavaCerts",
      "JavaToolchain",
      "SpringNew",
      "SpringInit",
      "SpringRun",
      "SpringDebug",
      "SpringApps",
      "SpringLog",
      "SpringStop",
    },
    keys = {
      { "<leader>jn", desc = "Java: New Spring Boot project" },
      { "<leader>ji", desc = "Java: Spring Initializr" },
      { "<leader>jR", desc = "Java: Run Spring Boot" },
      { "<leader>jd", desc = "Java: Debug Spring Boot (attach)" },
      { "<leader>ja", desc = "Java: Spring apps running" },
      { "<leader>jL", desc = "Java: Spring app log (toggle)" },
      { "<leader>jX", desc = "Java: Stop Spring Boot app" },
      { "<leader>jC", desc = "Java: Certificates (cacerts)" },
      { "<leader>Tr", desc = "Run test under cursor (build)" },
      { "<leader>Tt", desc = "Run this file's tests (build)" },
      { "<leader>TT", desc = "Run all tests (build)" },
      { "<leader>Tl", desc = "Run last tests again (build)" },
      { "<leader>Td", desc = "Debug test under cursor (build)" },
      { "<leader>To", desc = "Test output" },
      { "<leader>Tp", desc = "Pick test to run (build)" },
    },
    config = function(java_setup)
      java_setup.setup()
    end,
  },

  -- Language-specific helpers.
  {
    mod = "utils.go",
    ft = { "go", "gomod", "gowork", "gotmpl" },
    config = function(go_utils)
      go_utils.setup()
    end,
  },
  {
    mod = "custom.golang",
    ft = { "go", "gomod", "gowork", "gotmpl" },
    deps = { "utils.go" },
    config = function(golang)
      golang.setup()
    end,
  },

  {
    mod = "custom.workspace_manager",
    cmd = {
      "WorkspaceStash",
      "WorkspaceRestore",
      "WorkspaceToggle",
      "WorkspaceList",
      "WorkspaceRename",
      "WorkspaceTerminate",
      "WorkspaceRemove",
      "WorkspaceClear",
    },
    keys = {
      { "<leader>v", group = "Workspace Manager", icon = { icon = "󰸍 ", hl = "MiniIconsBlue" } },
      { "<leader>vs", desc = "Stash current window" },
      { "<leader>vr", desc = "Restore most recent" },
      { "<leader>vt", desc = "Toggle stash / restore" },
      { "<leader>vp", desc = "Pick a stashed window" },
    },
    config = function(workspace_manager)
      workspace_manager.setup()
    end,
  },
})

-- Load the plugin registry before bootstrap so plugin-level event/cmd/key specs
-- are visible when the loader wires triggers.
loader.load("plugins")

local ok, err = pcall(function()
  loader.bootstrap()
end)

if not ok then
  vim.notify("Error in loader bootstrap: " .. tostring(err), vim.log.levels.ERROR)
end
