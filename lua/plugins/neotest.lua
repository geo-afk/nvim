-- =============================================================================
--  lua/plugins/neotest.lua  ·  Neotest (vim.pack, optional adapters)
--
--  Note: `rcasia/neotest-java` is intentionally disabled because
--  `lua/java/tests.lua` runs Maven/Gradle directly (preserving Spring
--  classpaths, resources, and profiles) with inline signs/diagnostics/quickfix.
-- =============================================================================

vim.pack.add({
  { src = "https://github.com/nvim-neotest/neotest" },
  { src = "https://github.com/nvim-neotest/nvim-nio" },
  { src = "https://github.com/nvim-lua/plenary.nvim" },
  { src = "https://github.com/nvim-treesitter/nvim-treesitter" },
  { src = "https://github.com/nvim-neotest/neotest-python" },
  { src = "https://github.com/nvim-neotest/neotest-jest" },
  { src = "https://github.com/rouge8/neotest-rust" },
  { src = "https://github.com/nvim-neotest/neotest-go" },
  { src = "https://github.com/Issafalcon/neotest-dotnet" },
})

local ok, neotest = pcall(require, "neotest")
if not ok then
  vim.notify("[neotest] neotest not loaded – run :PackUpdate and restart.", vim.log.levels.WARN)
  return
end

local fn = require("ported.core.fn")
local safe = require("ported.core.safe")

local function has_failures(results)
  for _, result in pairs(results or {}) do
    if result.status == "failed" then
      return true
    end
  end
  return false
end

local function adapter(module_name, options)
  local factory = safe.optional_require(module_name)
  return factory and factory(options) or nil
end

local function root(markers)
  return function(directory)
    return vim.fs.root(directory, markers)
  end
end

local status_icons = require("ported.ui.glyphs").set("status")

neotest.setup({
  adapters = fn.compact({
    adapter("neotest-python", {
      dap = { justMyCode = false },
      root = root({ "pyproject.toml", "setup.cfg", "setup.py", "pytest.ini", "tox.ini" }),
    }),
    adapter("neotest-jest", {
      jestCommand = "npm test --",
      jestConfigFile = function(file)
        return vim.fs.find(
          { "jest.config.js", "jest.config.ts", "jest.config.mjs", "package.json" },
          { upward = true, path = file, type = "file" }
        )[1]
      end,
      cwd = function(file)
        local pkg = vim.fs.find("package.json", { upward = true, path = file, type = "file" })[1]
        return pkg and vim.fs.dirname(pkg) or vim.fn.getcwd()
      end,
      env = { CI = true },
    }),
    -- `neotest-java` disabled — replaced by `lua/java/tests.lua`.
    adapter("neotest-rust", {
      args = { "--no-capture" },
      root = root({ "Cargo.toml" }),
    }),
    adapter("neotest-go", {
      experimental = { test_table = true },
      args = { "-count=1", "-timeout=60s" },
      root = root({ "go.mod" }),
    }),
    adapter("neotest-dotnet", {
      dap = { justMyCode = false },
      root = root(function(name)
        return name:match("%.sln$") ~= nil or name:match("%.csproj$") ~= nil
      end),
    }),
  }),
  summary = {
    enabled = true,
    animated = true,
    follow = true,
    expand_errors = true,
    mappings = {
      expand = { "<CR>", "l" },
      expand_all = "L",
      short = "o",
      output = "O",
      run = "r",
      mark = "m",
      run_marked = "R",
      clear_marked = "M",
      target = "t",
      clear_target = "T",
      next_failed = "J",
      prev_failed = "K",
      jumpto = "i",
      stop = "u",
    },
  },
  output = { enabled = true, open_on_run = false },
  output_panel = {
    enabled = true,
    open = "botright split",
  },
  icons = {
    passed = status_icons.passed,
    failed = status_icons.failed,
    running = status_icons.running,
    skipped = status_icons.skipped,
    unknown = status_icons.pending,
  },
  consumers = {
    failure_watcher = function(client)
      client.listeners.results = function(_, results, partial)
        if not partial and has_failures(results) then
          pcall(neotest.output_panel.open)
          require("ported.errors").report("Neotest", "Tests failed — see output panel", vim.log.levels.WARN)
        end
      end
    end,
  },
})

vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("NeotestSummaryExpand", { clear = true }),
  pattern = "neotest-summary",
  callback = function(args)
    vim.defer_fn(function()
      if not vim.api.nvim_buf_is_valid(args.buf) then
        return
      end
      for _, window in ipairs(vim.fn.win_findbuf(args.buf)) do
        vim.api.nvim_win_call(window, function()
          vim.cmd("normal! ggL")
        end)
      end
    end, 80)
  end,
})
