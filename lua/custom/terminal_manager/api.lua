--------------------------------------------------------------------------------
-- custom/terminal_manager/api.lua
-- Public API – open, close, hide, show, toggle, new_term, delete_term, etc.
--------------------------------------------------------------------------------

local state = require("custom.terminal_manager.state")
local utils = require("custom.terminal_manager.utils")
local profiles = require("custom.terminal_manager.profiles")
local commands = require("custom.terminal_manager.commands")

local M = {}

--- Add a terminal to the list; its shell starts when it is shown.
---@param name string|nil
---@param profile table|nil
---@param cwd string|nil
---@return table terminal entry
function M.add(name, profile, cwd)
  local id = state.next_id
  state.next_id = id + 1
  local entry = {
    id = id,
    name = name and name ~= "" and name or ("terminal " .. id),
    profile = profile or profiles.default_profile(),
    cwd = cwd,
  }
  state.terminals[#state.terminals + 1] = entry
  return entry
end

function M.open(mode)
  local target_mode = mode or "panel"
  if target_mode == "float" then
    if utils.float_open() then
      require("custom.terminal_manager.float").focus()
      return
    end
  elseif target_mode == "panel" and utils.panel_complete() then
    if not state.panel_hidden then
      return
    end
    state.panel_hidden = false
  end

  require("custom.terminal_manager.sessions").restore()
  if #state.terminals == 0 then
    M.add()
  end

  local t = utils.find_term(state.active_id) or state.terminals[1]
  if t then
    require("custom.terminal_manager.terminal").show(t, target_mode)
  end
end

--- Close all panel windows; terminal jobs stay alive (bufhidden=hide).
function M.close()
  require("custom.terminal_manager.float").close()
  if utils.win_ok(state.help_win_h) then
    pcall(vim.api.nvim_win_close, state.help_win_h, true)
    state.help_win_h = nil
  end
  -- Close split pane first
  if state.split_mode and utils.win_ok(state.ui.term_win2) then
    pcall(vim.api.nvim_win_close, state.ui.term_win2, true)
  end
  for _, w in ipairs({ state.ui.sidebar_win, state.ui.term_win }) do
    if utils.win_ok(w) then
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
  utils.reset_panel_handles()
  state.panel_hidden = false
end

--- Hide the panel (same as close but semantically "temporary").
function M.hide()
  if not utils.panel_open() then
    return
  end
  M.close()
  state.panel_hidden = true
end

--- Show a previously hidden panel (or open fresh if never opened).
function M.show()
  if utils.panel_open() then
    return
  end
  state.panel_hidden = false
  M.open("panel")
end

function M.toggle()
  if utils.panel_open() then
    M.hide()
  else
    M.show()
  end
end

function M.set_mode(mode)
  state.display_mode = (mode == "float") and "float" or "panel"
  M.close()
  M.open(state.display_mode)
end

function M.toggle_mode()
  if utils.float_open() then
    require("custom.terminal_manager.float").close()
    state.display_mode = "panel"
  else
    state.display_mode = "float"
    M.open("float")
  end
end

---Create a terminal and show it in the panel.
---@param n string?
---@param profile table?
local function create(n, profile)
  require("custom.terminal_manager.sessions").restore()
  local entry = M.add((n and n ~= "") and n or (profile and profile.name), profile)
  if not require("custom.terminal_manager.terminal").show(entry, "panel") then
    table.remove(state.terminals)
    state.next_id = entry.id
  end
end

---A terminal of the default profile, started in `dir` and named after it.
---@param dir string
function M.open_at(dir)
  create(vim.fs.basename(dir), vim.tbl_extend("force", profiles.default_profile() or {}, { cwd = dir }))
end

function M.new_term(name, prof_name)
  local cfg = require("custom.terminal_manager").config
  local profs = cfg.profiles
  if #profs == 0 then
    vim.notify("TermManager: no profiles configured", vim.log.levels.WARN)
    return
  end

  local function prompt_name(profile)
    if name then
      vim.schedule(function()
        create(name, profile)
      end)
    else
      local default = (profile and profile.name) or ("terminal " .. state.next_id)
      vim.ui.input({ prompt = "Terminal name: ", default = default, zindex = 160 }, function(n)
        if n == nil then
          return
        end
        vim.schedule(function()
          create(n, profile)
        end)
      end)
    end
  end

  if prof_name then
    local prof = profiles.find_profile(prof_name)
    if not prof then
      vim.notify("TermManager: unknown profile '" .. prof_name .. "'", vim.log.levels.WARN)
    end
    prompt_name(prof or profiles.default_profile())
    return
  end

  if #profs <= 1 then
    prompt_name(profiles.default_profile())
    return
  end

  local display = vim.tbl_map(function(p)
    return string.format("%s  %s", p.icon or "$", p.name)
  end, profs)
  vim.ui.select(display, { prompt = "Profile:" }, function(_, idx)
    if not idx then
      return
    end
    vim.schedule(function()
      prompt_name(profs[idx])
    end)
  end)
end

function M.new_automation_term(name)
  M.new_term(name, profiles.automation_profile().name)
end

function M.delete_term(id)
  local t, idx = utils.find_term(id)
  if not t then
    return
  end
  if utils.buf_ok(t.buf) then
    pcall(vim.api.nvim_buf_delete, t.buf, { force = true })
  end
  -- Clear split references if this terminal was in pane 2
  if state.active_id2 == id then
    state.active_id2 = nil
  end
  table.remove(state.terminals, idx)

  if #state.terminals == 0 then
    state.active_id = nil
    require("custom.terminal_manager.float").close()
    require("custom.terminal_manager.sidebar").render()
    require("custom.terminal_manager.winbar").update_all()
    return
  end
  require("custom.terminal_manager.terminal").show(state.terminals[math.min(idx, #state.terminals)])
end

--- Drop a terminal whose shell has ended, and go on to the next one if it was
--- on the screen.
---@param t table terminal entry
function M.exited(t)
  local _, idx = utils.find_term(t.id)
  if not idx then
    return
  end
  local shown = state.active_id == t.id and (utils.panel_open() or utils.float_open())
  if shown and #state.terminals > 1 then
    M.delete_term(t.id)
    return
  end
  if utils.buf_ok(t.buf) then
    pcall(vim.api.nvim_buf_delete, t.buf, { force = true })
  end
  table.remove(state.terminals, idx)
  if state.active_id == t.id then
    state.active_id = nil
  end
  if #state.terminals == 0 then
    M.close()
    return
  end
  require("custom.terminal_manager.sidebar").render()
  require("custom.terminal_manager.winbar").update_all()
end

function M.focus_sidebar()
  if state.display_mode == "float" then
    M.set_mode("panel")
  end
  if not utils.panel_open() then
    M.open()
    vim.schedule(function()
      if utils.win_ok(state.ui.sidebar_win) then
        vim.api.nvim_set_current_win(state.ui.sidebar_win)
      end
    end)
    return
  end
  if utils.win_ok(state.ui.sidebar_win) then
    vim.api.nvim_set_current_win(state.ui.sidebar_win)
  end
end

function M.pick_profile(callback, prompt)
  local profs = vim.list_extend({}, require("custom.terminal_manager").config.profiles)
  vim.list_extend(profs, profiles.detected())
  if #profs == 0 then
    vim.notify("TermManager: no profiles configured", vim.log.levels.WARN)
    return
  end
  if #profs == 1 then
    callback(profs[1])
    return
  end
  local display = vim.tbl_map(function(p)
    return string.format("%s  %s", p.icon or "$", p.name)
  end, profs)
  vim.ui.select(display, { prompt = prompt or "Profile:" }, function(_, idx)
    if idx then
      callback(profs[idx])
    end
  end)
end

function M.show_profiles()
  require("custom.terminal_manager.profile_manager").open()
end

function M.add_env_var()
  require("custom.terminal_manager.env").add_env_var()
end

local last_sent = nil ---@type string[]|nil

--- Send lines to the active terminal, opening one when none is running. Focus
--- stays where it is.
---@param lines string[]
function M._send_lines(lines)
  last_sent = lines
  local t = utils.find_term(state.active_id)
  if t and utils.send(t.buf, lines) then
    return
  end
  local win = vim.api.nvim_get_current_win()
  M.open()
  t = utils.find_term(state.active_id)
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_set_current_win(win)
    vim.cmd("stopinsert")
  end
  -- The shell reads what is typed ahead once it is up.
  if not (t and utils.send(t.buf, lines)) then
    vim.notify("TermManager: could not start a terminal", vim.log.levels.WARN)
  end
end

--- Send the line under the cursor.
function M.send_line()
  local line = vim.api.nvim_get_current_line()
  if line:match("%S") then
    M._send_lines({ line })
  end
end

--- Run again what was sent last or, when nothing was, the last command typed
--- in the terminal: run the tests, edit, run them again.
function M.send_last()
  local typed = commands.last(utils.find_term(state.active_id))
  if last_sent then
    M._send_lines(last_sent)
  elseif typed then
    M._send_lines(vim.split(typed.text, "\n"))
  else
    vim.notify("TermManager: nothing has been run yet", vim.log.levels.INFO)
  end
end

--- Show terminal number `n` of the list.
---@param n integer
function M.go_to(n)
  require("custom.terminal_manager.sessions").restore()
  local t = state.terminals[n]
  if t then
    require("custom.terminal_manager.terminal").show(t)
  else
    vim.notify(("TermManager: there is no terminal %d"):format(n), vim.log.levels.INFO)
  end
end

--- A terminal in the folder of the file being edited.
function M.new_here()
  local name = vim.api.nvim_buf_get_name(0)
  local dir = vim.bo.buftype == "" and name ~= "" and vim.fs.dirname(name) or nil
  if not dir or vim.fn.isdirectory(dir) == 0 then
    dir = vim.fn.getcwd()
  end
  M.open_at(vim.fs.normalize(dir))
end

--- The terminal to act on: the one the cursor is in, or the active one.
local function current()
  return commands.term_of(vim.api.nvim_get_current_buf()) or utils.find_term(state.active_id)
end

--- Empty the terminal: its screen and everything scrolled off it.
function M.clear()
  local t = current()
  if not t or not utils.term_alive(t.buf) then
    vim.notify("TermManager: no running terminal", vim.log.levels.INFO)
    return
  end
  -- Where the shell does not say, whether it has started anything.
  if not commands.at_prompt(t) and (commands.running(t) or utils.running(t.buf)) then
    vim.notify("TermManager: a command is still running", vim.log.levels.INFO)
    return
  end
  local buf = t.buf
  vim.fn.chansend(vim.bo[buf].channel, "\f")
  vim.defer_fn(function()
    if utils.buf_ok(buf) then
      local keep = vim.bo[buf].scrollback
      vim.bo[buf].scrollback = 1
      vim.bo[buf].scrollback = keep
    end
  end, 150)
end

--- Every command run in the terminals, newest first: run one again, or read
--- what it printed.
function M.recent_commands()
  local entries = commands.recent()
  if #entries == 0 then
    vim.notify(
      "TermManager: no commands yet. They are recorded for PowerShell, bash, Nushell and fish",
      vim.log.levels.INFO
    )
    return
  end
  local items = vim.tbl_map(function(entry)
    local rec = entry.rec
    local symbol, hl, words = commands.result(rec)
    return {
      label = (rec.text:gsub("%s*\n%s*", " ⏎ ")),
      detail = table.concat({ words, entry.t.name, rec.cwd and vim.fn.fnamemodify(rec.cwd, ":~") or nil }, " · "),
      icon = symbol,
      group = hl,
      entry = entry,
    }
  end, entries)
  require("ui.picker").open(items, {
    title = " Recent commands ",
    name = "terminal-commands",
    filter = true,
    select_hint = "run again",
    on_select = function(item)
      M._send_lines(vim.split(item.entry.rec.text, "\n"))
    end,
    actions = {
      ["<C-o>"] = {
        function(item)
          M.show_output(item.entry.t, item.entry.rec)
        end,
        "output",
      },
      ["<C-y>"] = {
        function(item)
          vim.fn.setreg("+", item.entry.rec.text)
          vim.notify("TermManager: copied the command", vim.log.levels.INFO)
        end,
        "copy",
      },
    },
  })
end

--- The command meant by "the output": the one under the cursor in a terminal,
--- or else the last that ran.
local function chosen()
  local t = current()
  local rec
  if t and t.buf == vim.api.nvim_get_current_buf() then
    rec = commands.at(t, vim.api.nvim_win_get_cursor(0)[1] - 1)
  end
  return t, rec or commands.running(t) or commands.last(t)
end

--- Open what a command printed in a buffer of its own, to search and copy.
---@param t table|nil
---@param rec table|nil
function M.show_output(t, rec)
  if not rec then
    t, rec = chosen()
  end
  local lines = t and rec and commands.output(t, rec)
  if not lines then
    vim.notify("TermManager: no output to show", vim.log.levels.INFO)
    return
  end
  -- Beside the file being edited, not squeezed into the panel.
  local win = require("custom.terminal_manager.links").editor_win()
  if win then
    vim.api.nvim_set_current_win(win)
  end
  vim.cmd("belowright new")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, ("output %d: %s"):format(buf, rec.text:match("^[^\n]*"):sub(1, 60)))
  vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = buf, nowait = true, desc = "Close" })
end

--- Copy what a command printed.
function M.copy_output()
  local t, rec = chosen()
  local lines = t and rec and commands.output(t, rec)
  if not lines then
    vim.notify("TermManager: no output to copy", vim.log.levels.INFO)
    return
  end
  vim.fn.setreg("+", table.concat(lines, "\n") .. "\n")
  vim.notify(
    ("TermManager: copied %d line%s of `%s`"):format(#lines, #lines == 1 and "" or "s", rec.text:match("^[^\n]*")),
    vim.log.levels.INFO
  )
end

function M.send_selection()
  local anchor = vim.fn.getpos("v")
  local cursor = vim.fn.getpos(".")
  local s_line = math.min(anchor[2], cursor[2])
  local e_line = math.max(anchor[2], cursor[2])
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "x", false)
  local buf_lines = vim.api.nvim_buf_get_lines(0, s_line - 1, e_line, false)
  while #buf_lines > 0 and buf_lines[#buf_lines]:match("^%s*$") do
    buf_lines[#buf_lines] = nil
  end
  if #buf_lines > 0 then
    M._send_lines(buf_lines)
  end
end

return M
