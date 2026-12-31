-- =============================================================================
-- lua/custom/diffbandit.lua
-- DiffBandit (https://github.com/CoreyKaylor/diffbandit): side-by-side diffs,
-- staging, commit graph and 3-way merge, in a floating terminal.
--
--   <leader>gv            the changes of this repository
--   :DiffBandit [args]    anything its command line takes:
--                           log · show HEAD · compare main · --staged
--                           diff % other.lua      two files, no repository needed
--   :DiffBanditInstall    install it, or update it
--
-- When the program is missing, it offers to install it and then opens.
--
-- Its own install.ps1 is not offered: as of 0.3.0 PowerShell cannot parse it.
-- Nor are the README's --theme, --transparent and config.toml used: they are
-- newer than 0.3.0, which stops at an option it does not know.
-- =============================================================================

local nvim = require("utils.nvim")

local M = {}

M.config = {
  key = "<leader>gv", -- false for none
  args = {}, -- before every call's own, e.g. { "--fold" } or { "--cells" }
}

local REPO = "CoreyKaylor/diffbandit"
local TITLE = "DiffBandit"

-- ── Finding the program ──────────────────────────────────────────────────────

---Where the installers below put it.  Neovim's PATH is from before the install.
---@return string[]
function M.bin_dirs()
  local home = vim.uv.os_homedir() or ""
  return {
    require("ported.utils.mise_paths").data_dir(vim.env, home) .. "/shims",
    (vim.env.CARGO_HOME or home .. "/.cargo") .. "/bin",
    home .. "/.local/bin",
  }
end

---@return string|nil path
function M.find()
  local path = vim.fn.exepath("diffbandit")
  for _, dir in ipairs(path == "" and M.bin_dirs() or {}) do
    path = vim.fn.exepath(dir .. "/diffbandit")
    if path ~= "" then
      break
    end
  end
  return path ~= "" and path or nil
end

-- ── Installing it ────────────────────────────────────────────────────────────

---The ways to install it that work on this machine, best first.
---@return { label: string, cmd: string[] }[]
function M.installers()
  local all = {
    { needs = "mise", label = "mise (prebuilt)", cmd = { "mise", "use", "-g", "github:" .. REPO } },
    { needs = "brew", label = "Homebrew", cmd = { "brew", "install", "coreykaylor/tap/diffbandit" } },
    { needs = "cargo-binstall", label = "cargo binstall (prebuilt)", cmd = { "cargo", "binstall", "diffbandit" } },
    { needs = "cargo", label = "cargo (compiles it)", cmd = { "cargo", "install", "--locked", "diffbandit" } },
  }
  return vim.tbl_filter(function(way)
    return vim.fn.executable(way.needs) == 1
  end, all)
end

---Ask how to install it, do so in a terminal, then call `done`.
---@param done fun()|nil
function M.install(done)
  local ways = M.installers()
  if #ways == 0 then
    vim.notify(
      "DiffBandit needs mise or cargo to be installed from here.\nDownloads: https://github.com/" .. REPO .. "/releases",
      vim.log.levels.WARN
    )
    return
  end
  ways[#ways + 1] = { label = "Not now" }

  vim.ui.select(ways, {
    prompt = M.find() and "Install DiffBandit again with:" or "DiffBandit is not installed. Install it with:",
    format_item = function(way)
      return way.cmd and ("%s:  %s"):format(way.label, table.concat(way.cmd, " ")) or way.label
    end,
  }, function(way)
    if not (way and way.cmd) then
      return
    end
    require("ui.terminal").create_terminal(way.cmd, {
      title = "Install DiffBandit",
      close_on_success = true, -- a failure stays there to be read
      on_exit = function(code)
        if code ~= 0 then
          vim.notify("DiffBandit was not installed", vim.log.levels.ERROR)
        elseif not M.find() then
          vim.notify("DiffBandit is installed, but not on PATH: restart Neovim", vim.log.levels.WARN)
        else
          vim.notify("DiffBandit is installed")
          if done then
            vim.schedule(done)
          end
        end
      end,
    })
  end)
end

-- ── Opening it ───────────────────────────────────────────────────────────────

local TAKES_FILES = { diff = true, folder = true, edit = true }

---@param args string[]|nil its command line
function M.open(args)
  args = vim.deepcopy(args or {})
  if TAKES_FILES[args[1]] then
    -- It runs at the repository, the names are from Neovim's folder.
    for i = 2, #args do
      args[i] = vim.fn.fnamemodify(vim.fn.expand(args[i]), ":p")
    end
  end
  local cwd = require("custom.git_tui").root()

  local function run()
    local cmd = vim.list_extend({ M.find() }, M.config.args)
    require("custom.git_tui").open(vim.list_extend(cmd, args), { title = TITLE, cwd = cwd, pass_esc = true })
  end
  if M.find() then
    run()
  else
    M.install(run)
  end
end

local SUBCOMMANDS = { "log", "show", "compare", "reflog", "pr", "ops", "diff", "folder", "edit", "merge", "--staged", "--fold" }

local function complete(lead, line)
  local first = line:match("^%s*%S+%s+(%S+)%s")
  if first then
    return TAKES_FILES[first] and vim.fn.getcompletion(lead, "file") or {}
  end
  return vim.tbl_filter(function(name)
    return vim.startswith(name, lead)
  end, SUBCOMMANDS)
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  nvim.command("DiffBandit", function(call)
    M.open(call.fargs)
  end, { nargs = "*", complete = complete, desc = "DiffBandit: diffs, staging, log, merge" })
  nvim.command("DiffBanditInstall", function()
    M.install()
  end, { desc = "Install or update DiffBandit" })
  nvim.map("n", M.config.key, function()
    M.open()
  end, { desc = "DiffBandit" })
end

return M
