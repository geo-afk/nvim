--------------------------------------------------------------------------------
-- custom/terminal_manager/winbar.lua
-- Winbar for primary and secondary terminal panes.
-- Shows: status dot, icon, name, profile, venv, keyboard hints.
--------------------------------------------------------------------------------

local state = require("custom.terminal_manager.state")
local utils = require("custom.terminal_manager.utils")
local commands = require("custom.terminal_manager.commands")
local text = require("ui.text")

local M = {}

-- The command each window is scrolled back to; false at the end.
local followed = {} ---@type table<integer, table|false>

local function bar_for(win, t, hints)
  if not t then
    return ""
  end
  local profile = t.profile or {}
  local icon = profile.icon or "$"
  local alive = utils.term_alive(t.buf)
  local dot = alive and "●" or "○"
  local dot_hl = alive and "TermManagerWinbarDot" or "TermManagerDead"
  -- Names are text here, not statusline items.
  local function plain(value)
    return (tostring(value):gsub("%%", "%%%%"))
  end
  local about = {}
  if profile.name and profile.name ~= t.name then
    about[#about + 1] = "[" .. plain(profile.name) .. "]"
  end
  if t.cwd then
    about[#about + 1] = plain(text.elide_path(vim.fn.fnamemodify(t.cwd, ":~"), 40))
  end
  if not alive and t.exit_code then
    about[#about + 1] = t.exit_code == 0 and "finished" or ("exited " .. t.exit_code)
  end

  -- Venv indicator
  local venv_str = ""
  if t.venv and t.venv.display then
    venv_str = string.format(" %%#TermManagerWinbarHint# %s%%*", t.venv.display)
  end

  local mode_str = ""
  if state.display_mode == "float" then
    mode_str = " %#TermManagerWinbarHint#[float]%*"
  elseif state.split_mode then
    mode_str = " %#TermManagerWinbarHint#[split]%*"
  end

  -- The command on the screen: the one whose output is scrolled to, the one
  -- that runs, or the last that ran.
  local command_str = ""
  local rec = followed[win] or commands.running(t) or commands.last(t)
  if alive and rec and rec.text ~= "" then
    local symbol, hl, words = commands.result(rec)
    command_str = string.format(
      "  %%#%s#%s %s%%#TermManagerWinbarHint# %s%%*",
      hl,
      symbol,
      plain(text.truncate(rec.text:match("^[^\n]*"), 40)),
      plain(words)
    )
  end

  local bar = string.format(
    " %%#%s#%s %%#TermManagerWinbar#%s %s%%#TermManagerWinbarHint# %s%%*%s%s%s",
    dot_hl,
    dot,
    plain(icon),
    plain(t.name),
    table.concat(about, " · "),
    venv_str,
    mode_str,
    command_str
  )
  -- The keys only where there is room for them, and not cut in half.
  local used = vim.api.nvim_eval_statusline(bar, { winid = win, maxwidth = 1000 }).width
  if used + text.width(hints) + 4 <= vim.api.nvim_win_get_width(win) then
    bar = bar .. "%=%#TermManagerWinbarHint# " .. hints .. " "
  end
  return bar
end

--- The command at the top of a terminal scrolled back, or nil at its end.
local function scrolled_to(win, t)
  if not t or not utils.buf_ok(t.buf) or not t.commands or #t.commands == 0 then
    return nil
  end
  local info = vim.fn.getwininfo(win)[1]
  if not info or info.botline >= vim.api.nvim_buf_line_count(t.buf) then
    return nil
  end
  return commands.at(t, info.topline - 1)
end

--- Name the command being read while `win` is scrolled back. Only this
--- window's scrolling is watched.
---@param win integer
function M.follow(win)
  local group = vim.api.nvim_create_augroup("TermManagerScroll_" .. win, { clear = true })
  followed[win] = nil
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    pattern = tostring(win),
    desc = "terminal: name the command scrolled to",
    callback = function()
      if not utils.win_ok(win) then
        return
      end
      local t = commands.term_of(vim.api.nvim_win_get_buf(win))
      local rec = scrolled_to(win, t) or false
      if rec ~= (followed[win] or false) then
        followed[win] = rec
        M.update_all()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(win),
    callback = function()
      followed[win] = nil
      vim.schedule(function()
        pcall(vim.api.nvim_del_augroup_by_id, group)
      end)
    end,
  })
end

local PRIMARY_HINTS = "<Esc><Esc> normal  ·  <C-f> search  ·  <leader>zT sidebar"
local SECONDARY_HINTS = "<Esc><Esc> normal  ·  <C-f> search  ·  <leader>z| split"
local FLOAT_HINTS = "<Esc><Esc> normal  ·  <C-f> search  ·  <leader>zf panel"

function M.update_all()
  -- Primary pane
  if utils.win_ok(state.ui.term_win) then
    local t = utils.find_term(state.active_id)
    utils.win_opt(state.ui.term_win, "winbar", bar_for(state.ui.term_win, t, PRIMARY_HINTS))
  end
  -- Secondary pane
  if state.split_mode and utils.win_ok(state.ui.term_win2) then
    local t2 = utils.find_term(state.active_id2)
    utils.win_opt(state.ui.term_win2, "winbar", bar_for(state.ui.term_win2, t2, SECONDARY_HINTS))
  end
  if state.display_mode == "float" and utils.win_ok(state.ui.float_win) then
    local tf = utils.find_term(state.active_id)
    utils.win_opt(state.ui.float_win, "winbar", bar_for(state.ui.float_win, tf, FLOAT_HINTS))
  end
end

-- Keep backward-compat alias used by older callsites
M.update = M.update_all

return M
