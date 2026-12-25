-- =============================================================================
-- statusline/init.lua  — dirty-flag partial update wiring
-- =============================================================================
--
-- Every autocmd now targets a specific component by id rather than calling
-- mark_dirty_all(). This means a DiagnosticChanged event only re-renders the
-- "lsp" segment; scrolling only re-renders "cursor" and "mode"; a git change
-- only re-renders "git". All other segments return their cached strings.
--
-- WHAT "PARTIAL UPDATE" MEANS IN THIS SYSTEM
-- ═══════════════════════════════════════════
-- At the terminal level: impossible — Neovim always repaints the full row.
-- At the Lua level: each component has a dirty flag. builder.render() only
-- calls the component's render function if dirty==true. The rest return
-- their last cached string. See builder.lua for the full explanation and
-- cost table.
--
-- EVENT → DIRTY COMPONENT MAPPING
-- ════════════════════════════════
--  BufEnter / WinEnter / WinLeave …            → ALL (active hl changes)
--  BufWritePost / BufReadPost                  → file, git
--  FocusGained / TermClose / DirChanged …      → git
--  OptionSet(paste,spell,wrap)                 → system
--  OptionSet(fileencoding,fileformat)          → file
--  RecordingEnter / RecordingLeave             → system
--  VimResized                                  → ALL (width tiers change)
--  DirChanged                                  → system (CWD display)
--  LspAttach / LspDetach / DiagnosticChanged   → lsp
--  ColorScheme                                 → ALL (highlights rebuilt)
--  ModeChanged                                 → mode  (always-fresh; kept
--                                                        for the redraw nudge)
-- Typing has no line here: the file section is keyed on what it changes
-- (FACTS in builder.lua).
-- =============================================================================

local M = {}
local uv = vim.uv

local builder, git_comp, lsp_comp
local opts_ref

-- ---------------------------------------------------------------------------
-- Time-gated redraw (16 ms minimum between explicit redraws)
-- ---------------------------------------------------------------------------
local REDRAW_MIN_MS = 16
local _last_redraw = 0
local _pending = false

local function redraw_now()
  _last_redraw = uv.now()
  vim.cmd("redrawstatus")
end

local function schedule_redraw()
  if _pending then
    return
  end
  local gap = uv.now() - _last_redraw
  _pending = true
  if gap >= REDRAW_MIN_MS then
    vim.schedule(function()
      _pending = false
      redraw_now()
    end)
  else
    vim.defer_fn(function()
      _pending = false
      redraw_now()
    end, REDRAW_MIN_MS - gap + 1)
  end
end

M.schedule_redraw = schedule_redraw

-- ---------------------------------------------------------------------------
-- Eval bridge
-- ---------------------------------------------------------------------------
function M.eval()
  local winid = vim.g.statusline_winid or vim.api.nvim_get_current_win()
  local ok, result = pcall(builder.render, winid)
  if ok then
    return result
  end
  return " [statusline error: " .. tostring(result):gsub("[\r\n]+", " "):gsub("%%", "%%%%") .. "] "
end

-- ---------------------------------------------------------------------------
-- Autocmds — each targets the MINIMUM set of dirty components
-- ---------------------------------------------------------------------------
local function setup_autocmds()
  local group = vim.api.nvim_create_augroup("CustomStatusline", { clear = true })

  -- ── Window / buffer transitions ──────────────────────────────────────────
  -- Active-window highlight changes: mark ALL dirty because the base hl
  -- (StatusLine vs StatusLineNC) affects every segment's appearance.
  vim.api.nvim_create_autocmd({
    "BufEnter",
    "BufLeave",
    "WinEnter",
    "WinLeave",
  }, {
    group = group,
    callback = function()
      builder.mark_dirty_all()
      schedule_redraw()
    end,
  })

  -- ── Mode changes ──────────────────────────────────────────────────────────
  -- Mode is always-fresh, so no dirty-flag needed. Just nudge a redraw so
  -- the mode pill colour updates even if no other data changed.
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    callback = schedule_redraw,
  })

  -- ── Reading and writing ───────────────────────────────────────────────────
  vim.api.nvim_create_autocmd({ "BufWritePost", "BufReadPost" }, {
    group = group,
    callback = function()
      builder.mark_dirty("file")
    end,
  })

  -- ── Entering a buffer: the accent is its language's ───────────────────────
  vim.api.nvim_create_autocmd({ "BufEnter", "FileType" }, {
    group = group,
    callback = function(args)
      if args.buf == vim.api.nvim_get_current_buf() then
        require("ui.statusline.highlights").enter(opts_ref, args.buf)
      end
    end,
  })

  -- ── Option changes ────────────────────────────────────────────────────────
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "paste,spell,wrap",
    callback = function()
      builder.mark_dirty("system")
      schedule_redraw()
    end,
  })

  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "fileencoding,fileformat",
    callback = function(args)
      builder.mark_dirty("file")
      schedule_redraw()
    end,
  })

  -- ── Macro recording ───────────────────────────────────────────────────────
  vim.api.nvim_create_autocmd({ "RecordingEnter", "RecordingLeave" }, {
    group = group,
    callback = function()
      builder.mark_dirty("system")
      schedule_redraw()
    end,
  })

  -- ── Window resize ─────────────────────────────────────────────────────────
  -- Width-tier may change for every component → mark all dirty.
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      builder.mark_dirty_all()
      schedule_redraw()
    end,
  })

  -- ── Directory change: system (CWD display) ──────────────────────────
  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    callback = function()
      require("ui.statusline.components.system").invalidate_cwd()
      builder.mark_dirty("system")
      schedule_redraw()
    end,
  })

  -- ── Git ───────────────────────────────────────────────────────────────────
  -- git_comp.update asks in the background and draws when it has the answer.
  -- Coming back from another program or a terminal: git was perhaps used there.
  vim.api.nvim_create_autocmd({ "BufWritePost", "BufEnter", "DirChanged", "FocusGained", "TermClose", "ShellCmdPost" }, {
    group = group,
    callback = function(args)
      if args.event == "DirChanged" or args.event == "TermClose" then
        git_comp.forget_roots()
      end
      builder.mark_dirty("git")
      git_comp.update()
    end,
  })

  -- ── LSP attach / detach ───────────────────────────────────────────────────
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
      lsp_comp.invalidate_clients(args.buf)
      builder.mark_dirty("lsp")
      schedule_redraw()
    end,
  })

  vim.api.nvim_create_autocmd("LspDetach", {
    group = group,
    callback = function(args)
      lsp_comp.invalidate_clients(args.buf)
      builder.mark_dirty("lsp")
      schedule_redraw()
    end,
  })

  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "LspProblemsChanged",
    callback = function()
      schedule_redraw()
    end,
  })

  -- ── Diagnostics ───────────────────────────────────────────────────────────
  -- Neovim's own diagnostics item redraws the whole window, at once, whenever a
  -- server reports: for each server, after each key. This statusline draws its
  -- own, so that one goes.
  pcall(vim.api.nvim_del_augroup_by_name, "nvim.diagnostic.status")
  vim.api.nvim_create_autocmd("DiagnosticChanged", {
    group = group,
    callback = function(args)
      lsp_comp.invalidate_diags(args.buf)
      builder.mark_dirty("lsp")
      schedule_redraw()
    end,
  })

  -- ── Colorscheme ───────────────────────────────────────────────────────────
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      vim.schedule(function()
        require("ui.statusline.highlights").setup(opts_ref, vim.api.nvim_get_current_buf())
        builder.mark_dirty_all()
        schedule_redraw()
      end)
    end,
  })
end

-- ---------------------------------------------------------------------------
-- Configuration
-- ---------------------------------------------------------------------------
local defaults = {
  global = true,
}

local function make_variant_fn(key)
  local mode_comp = require("ui.statusline.components.mode")
  local file_comp = require("ui.statusline.components.file")
  local cursor_comp = require("ui.statusline.components.cursor")
  local sys_comp = require("ui.statusline.components.system")
  local fns = {
    mode = mode_comp.variants,
    file = file_comp.variants,
    git = git_comp.variants,
    lsp = lsp_comp.variants,
    cursor = cursor_comp.variants,
    system = sys_comp.variants,
  }
  return fns[key] or function()
    return {}
  end
end

-- ---------------------------------------------------------------------------
-- Public entry point
-- ---------------------------------------------------------------------------
--- Change how the bar looks, until Neovim is closed; config.lua has the default.
---@param name string
---@return boolean
function M.set_style(name)
  local config = require("ui.statusline.config")
  if not vim.list_contains(config.STYLES, name) then
    vim.notify(
      ("statusline: no style %q; there are %s"):format(tostring(name), table.concat(config.STYLES, ", ")),
      vim.log.levels.ERROR
    )
    return false
  end
  config.options.style = name
  schedule_redraw()
  return true
end

function M.setup(user_opts)
  local opts = require("ui.statusline.config").setup(vim.tbl_deep_extend("force", defaults, user_opts or {}))
  opts_ref = opts

  builder = require("ui.statusline.builder")
  git_comp = require("ui.statusline.components.git")
  lsp_comp = require("ui.statusline.components.lsp")

  builder.reset()
  require("ui.statusline.highlights").setup(opts, vim.api.nvim_get_current_buf())

  if not M.set_style(opts.style) then
    M.set_style(require("ui.statusline.config").defaults.style)
  end
  require("ui.statusline.live").redraw_fn = schedule_redraw

  git_comp.redraw_fn = function()
    builder.mark_dirty("git")
    schedule_redraw()
  end

  -- Register each section with its id so mark_dirty() can target it.
  for _, sec in ipairs(opts.sections) do
    builder.add(sec.side, make_variant_fn(sec.comp), sec.comp, sec)
  end

  vim.o.showmode = false
  vim.o.laststatus = opts.global and 3 or 2
  vim.o.statusline = "%!v:lua.require('ui.statusline').eval()"

  setup_autocmds()
  vim.api.nvim_create_user_command("StatuslineDebug", function()
    vim.print(builder.debug())
  end, { force = true })
  vim.api.nvim_create_user_command("StatuslineStyle", function(o)
    if o.args == "" then
      vim.notify("statusline: " .. require("ui.statusline.config").options.style)
    else
      M.set_style(o.args)
    end
  end, {
    force = true,
    nargs = "?",
    desc = "Statusline: show or change the style",
    complete = function(lead)
      return vim.tbl_filter(function(name)
        return vim.startswith(name, lead)
      end, require("ui.statusline.config").STYLES)
    end,
  })
  git_comp.update()
end

function M.debug()
  return builder and builder.debug() or {}
end

return M
