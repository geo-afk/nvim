--------------------------------------------------------------------------------
-- custom/terminal_manager/terminal.lua
-- Spawn and display terminals; attach links + venv detection.
--------------------------------------------------------------------------------

local state = require("custom.terminal_manager.state")
local utils = require("custom.terminal_manager.utils")
local profiles = require("custom.terminal_manager.profiles")
local env_file = require("custom.terminal_manager.env")

local M = {}

--- Where a shell starts: the folder it was last in, or its profile's.
local function resolve_cwd(t)
  if t.cwd and vim.fn.isdirectory(t.cwd) == 1 then
    return t.cwd
  end
  local cwd = (t.profile or {}).cwd
  if not cwd or cwd == "" then
    return vim.fn.getcwd()
  end
  if cwd == "git_dir" then
    return vim.fs.root(vim.api.nvim_buf_get_name(0), ".git") or vim.fn.getcwd()
  end
  return vim.fn.expand(cwd)
end

local function spawn_in_win(t, win)
  if not utils.win_ok(win) then
    return
  end

  local profile = t.profile or {}
  local cmd = profiles.profile_cmd(profile)
  local env = profiles.profile_env(profile)
  local cwd = resolve_cwd(t)
  t.exit_code = nil
  t.cwd = nil
  env = env_file.apply(env, vim.uv.cwd())

  -- Detect venv and inject its env.
  local venv = require("custom.terminal_manager.venv").detect(cwd)
  t.venv = venv
  if venv and venv.env then
    env = vim.tbl_extend("force", env, venv.env)
  end

  local plain = cmd
  if require("custom.terminal_manager").config.shell_integration then
    local extra
    cmd, extra = require("custom.terminal_manager.shell").wrap(cmd)
    env = extra and vim.tbl_extend("force", env, extra) or env
  end
  require("custom.terminal_manager.commands").attach(t)

  local buf = t.buf
  vim.api.nvim_win_call(win, function()
    vim.fn.jobstart(cmd, {
      term = true,
      env = env,
      cwd = cwd,
      on_exit = function(_, code)
        vim.schedule(function()
          -- The answer of a shell that was restarted since is old news.
          if t.buf and t.buf ~= buf then
            return
          end
          t.exit_code = code
          t.pending = nil
          -- `exit` closes a terminal; one that failed stays to be read. (Neovim
          -- does the former itself for a shell started with no arguments.)
          if profile.close_on_exit or (code == 0 and (cmd ~= plain or plain == vim.o.shell)) then
            require("custom.terminal_manager.api").exited(t)
          else
            require("custom.terminal_manager.sidebar").render()
            require("custom.terminal_manager.winbar").update_all()
          end
        end)
      end,
    })
  end)

  -- Attach link detection to the new buffer.
  vim.schedule(function()
    require("custom.terminal_manager.links").attach(t.buf)
  end)

  if profile.startup_command and profile.startup_command ~= "" then
    vim.defer_fn(function()
      utils.send(t.buf, { profile.startup_command })
    end, 120)
  end
end

local function ensure_buf(t)
  if not utils.buf_ok(t.buf) then
    t.buf = require("ui.buffer").create_raw(false, false)
    utils.buf_opt(t.buf, "bufhidden", "hide")
  end
end

function M.show_in_win(t, win)
  if not t or not utils.win_ok(win) then
    return
  end

  ensure_buf(t)
  vim.api.nvim_win_set_buf(win, t.buf)
  if not utils.term_alive(t.buf) then
    spawn_in_win(t, win)
  end
  -- After the shell has started, which turns the column off.
  local cfg = require("custom.terminal_manager").config
  utils.win_opt(win, "signcolumn", cfg.shell_integration and cfg.command_marks and "yes:1" or "no")
  require("custom.terminal_manager.winbar").follow(win)

  require("custom.terminal_manager.sidebar").render()
  require("custom.terminal_manager.winbar").update_all()
end

-- ── Public ────────────────────────────────────────────────────────────────────

--- Show terminal `t` in the primary pane, rebuilding the panel if needed.
---@param t table terminal entry
---@param mode "float"|"panel"|nil optional mode override
function M.show(t, mode)
  if not t then
    return false
  end

  local target_mode = mode or state.display_mode
  if target_mode == "float" then
    return require("custom.terminal_manager.float").open(t)
  end

  if not require("custom.terminal_manager.panel").ensure() then
    return false
  end

  state.active_id = t.id
  M.show_in_win(t, state.ui.term_win)

  if utils.win_ok(state.ui.term_win) then
    vim.api.nvim_set_current_win(state.ui.term_win)
    vim.cmd("startinsert")
  end
  return true
end

--- Kill the shell and restart in the same slot.
function M.restart(t)
  if utils.buf_ok(t.buf) then
    pcall(vim.api.nvim_buf_delete, t.buf, { force = true })
  end
  t.buf = nil
  t.venv = nil
  M.show(t)
end

return M
