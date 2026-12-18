-- nvim-cmdline/init.lua
-- Public entry point.
--
-- PATH-INDEPENDENT: all sibling requires use (...) so this module loads
-- correctly regardless of what directory the user placed it in.
-- e.g.  require("custom.cmdline")          → (...)="custom.cmdline"
--       require("plugins.nvim-cmdline")     → (...)="plugins.nvim-cmdline"
--       require("nvim-cmdline")             → (...)="nvim-cmdline"
--
-- Usage:
--   require("your.path.here").setup({ ... })

---@type string  full module path, e.g. "custom.cmdline"
local _pkg = (...)

local cmdline_config = require(_pkg .. ".config")
local colors = require(_pkg .. ".colors")
local ui = require(_pkg .. ".ui")
local vim_ui = require(_pkg .. ".vim_ui")
local nvim_utils = require("utils.nvim")

local M = {}

-- ---------------------------------------------------------------------------
-- setup()
-- ---------------------------------------------------------------------------

---Configure and activate nvim-cmdline.
---@param opts table?  Partial config merged over defaults.
function M.setup(opts)
  -- Defaults, validation and the user-facing -> runtime key mapping all live in
  -- config.lua, so there is exactly one place to change when a field is added.
  local cfg = cmdline_config.resolve(opts)
  ui.config = cmdline_config.to_ui_config(cfg)

  colors.refresh()

  -- Override vim.ui.input / vim.ui.select with floating popups.
  vim_ui.setup()

  nvim_utils.autocmd("ColorScheme", {
    group = "NvimCmdlineColors",
    callback = function()
      -- refresh() rewrites every group unconditionally. update_accent() must
      -- not be used here: it short-circuits when the accent is unchanged, and
      -- a colorscheme change invalidates the groups, not the accent.
      colors.refresh()
    end,
  })

  -- Engine-agnostic commands go in BEFORE the branch below.  The native path
  -- returns early, and registering these after it meant native mode silently
  -- lost every :NvimCmdline* command -- including :NvimCmdlineErrors, which is
  -- the only way to read the log that native.lua itself writes to through
  -- log.try().  Same defect as the tabline's aborted setup (docs/line-eval.md).
  nvim_utils.command("NvimCmdlineErrors", function()
    -- Decoration failures are non-fatal by design, so they are recorded rather
    -- than raised.  This is how you see them.
    local log = require(_pkg .. ".log")
    vim.api.nvim_echo(
      vim.tbl_map(function(line)
        return { line .. "\n" }
      end, log.render()),
      true,
      {}
    )
  end, {})

  -- The native engine lets Neovim own the cmdline, so the ":" "/" "?" remaps
  -- that route into the float must not be installed.
  local native = require(_pkg .. ".native")
  if cfg.engine == "native" then
    if native.enable() then
      vim.g.nvim_cmdline_engine = "native"
      vim.g.nvim_cmdline_setup_done = 1
      return
    end
    -- enable() already warned; fall through to the float engine.
  end
  native.disable()
  vim.g.nvim_cmdline_engine = "float"

  if cfg.replace_cmdline then
    nvim_utils.map("n", ":", function()
      ui.open("cmd")
    end, { noremap = true, silent = true })

    if cfg.visual_range then
      nvim_utils.map("x", ":", function()
        local vwin = vim.api.nvim_get_current_win()
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
        ui.open("cmd", { default = "'<,'>", prev_win = vwin })
      end, { noremap = true, silent = true })
    end
  end

  if cfg.replace_search then
    nvim_utils.map("n", "/", function()
      ui.open("search_fwd")
    end, { noremap = true, silent = true })

    nvim_utils.map("n", "?", function()
      ui.open("search_bwd")
    end, { noremap = true, silent = true })
  end

  nvim_utils.command("NvimCmdline", function(a)
    ui.open(a.args ~= "" and a.args or "cmd")
  end, {
    nargs = "?",
    complete = function()
      return { "cmd", "search_fwd", "search_bwd" }
    end,
  })

  nvim_utils.command("NvimCmdlineClose", ui.close, {})
  nvim_utils.command("NvimCmdlineLastOutput", function()
    require(_pkg .. ".output").show_last()
  end, {})

  vim.g.nvim_cmdline_setup_done = 1
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

M.open = ui.open
M.close = ui.close

return M
