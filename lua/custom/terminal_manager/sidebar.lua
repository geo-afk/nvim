--------------------------------------------------------------------------------
-- custom/terminal_manager/sidebar.lua
-- Render the sidebar; includes split indicators and venv badges.
--------------------------------------------------------------------------------

local state = require("custom.terminal_manager.state")
local utils = require("custom.terminal_manager.utils")
local hl_mod = require("custom.terminal_manager.highlights")
local text = require("ui.text")
local commands = require("custom.terminal_manager.commands")

local M = {}

-- The sidebar window the cursor was in at the last render.
local entered = nil

function M.render()
  local buf = state.ui.sidebar_buf
  if not utils.buf_ok(buf) then
    return
  end

  local cfg = require("custom.terminal_manager").config
  local w = cfg.sidebar_width
  local sep = ("─"):rep(w - 2)
  local cnt = #state.terminals

  vim.api.nvim_set_option_value("modifiable", true, { buf = buf })

  local lines = {}
  local meta = { term_rows = {}, new_row = nil, profiles_row = nil, help_row = nil }
  local hls = {}

  -- Title – show split mode indicator
  local title_suffix = ""
  if state.display_mode == "float" then
    title_suffix = " [float]"
  elseif state.split_mode then
    title_suffix = " [split]"
  end
  lines[1] = string.format("  ▌ TERMINALS (%d)%s", cnt, title_suffix)
  hls[#hls + 1] = { 0, 0, -1, "TermManagerHeader" }
  lines[2] = ""
  local row = 3

  -- Terminal list
  if cnt == 0 then
    lines[row] = "  (no terminals — press n)"
    hls[#hls + 1] = { row - 1, 0, -1, "TermManagerPlaceholder" }
    row = row + 1
  else
    for i, t in ipairs(state.terminals) do
      meta.term_rows[row] = i

      local alive = utils.term_alive(t.buf)
      local active1 = (t.id == state.active_id)
      local active2 = state.split_mode and (t.id == state.active_id2)
      local active = active1 or active2

      -- Arrow: ▶ for primary, ▷ for secondary split pane
      local arrow = "  "
      if active1 then
        arrow = "▶ "
      elseif active2 then
        arrow = "▷ "
      end

      -- Filled: at its prompt. Half: running something. Empty: no shell.
      local running = commands.running(t)
      local dot = running and "◐" or alive and "●" or "○"
      local icon = (t.profile and t.profile.icon) or "$"

      -- Show venv badge if detected
      local venv_badge = ""
      if t.venv and t.venv.display then
        venv_badge = " " .. (t.venv.display:match("^%S+") or "") -- just the symbol
      end
      -- What a finished shell answered, when it was not fine.
      if not alive and (t.exit_code or 0) ~= 0 then
        venv_badge = venv_badge .. " exit " .. t.exit_code
      end

      -- The last command failed, and nothing has run since.
      local last = commands.last(t)
      if alive and not running and last and (last.code or 0) ~= 0 then
        venv_badge = venv_badge .. " ✗"
      end

      local max_name = math.max(1, w - 9 - text.width(venv_badge))
      local name = t.name
      if text.width(name) > max_name then
        name = text.truncate(name, max_name)
      end

      lines[row] = string.format("  %s%s %s %s%s", arrow, dot, icon, name, venv_badge)

      local line_hl = active and "TermManagerActive" or alive and "TermManagerAlive" or "TermManagerDead"
      hls[#hls + 1] = { row - 1, 0, -1, line_hl }

      if active1 then
        hls[#hls + 1] = { row - 1, 2, 5, "TermManagerArrow" }
      elseif active2 then
        hls[#hls + 1] = { row - 1, 2, 5, "TermManagerWinbarHint" }
      end

      local dot_col = 2 + #arrow
      local dot_hl = alive and hl_mod.accent_hl((t.profile or {}).color) or "TermManagerDead"
      hls[#hls + 1] = { row - 1, dot_col, dot_col + 3, dot_hl }

      row = row + 1
    end
  end

  -- Profile keymaps section
  local km_list = require("custom.terminal_manager.profiles").keymap_list()
  if #km_list > 0 then
    lines[row] = ""
    row = row + 1
    lines[row] = "  " .. sep
    hls[#hls + 1] = { row - 1, 0, -1, "TermManagerSep" }
    row = row + 1
    lines[row] = "  ⌨ profile keys"
    hls[#hls + 1] = { row - 1, 0, -1, "TermManagerHelpHint" }
    row = row + 1
    for _, km in ipairs(km_list) do
      local icon = km.icon or "$"
      local km_str = km.keymap
      local avail = math.max(1, w - 4 - text.width(km_str) - text.width(icon) - 3)
      local name = km.name
      if text.width(name) > avail then
        name = text.truncate(name, avail)
      end
      lines[row] = string.format("  %s  %s %s", km_str, icon, name)
      hls[#hls + 1] = { row - 1, 2, 2 + #km_str, "SpecialKey" }
      hls[#hls + 1] = { row - 1, 2 + #km_str + 2, 2 + #km_str + 2 + #icon, hl_mod.accent_hl(km.color) }
      row = row + 1
    end
  end

  -- Footer
  lines[row] = ""
  row = row + 1
  lines[row] = "  " .. sep
  hls[#hls + 1] = { row - 1, 0, -1, "TermManagerSep" }
  row = row + 1

  meta.new_row = row
  lines[row] = "  + new terminal"
  hls[#hls + 1] = { row - 1, 2, 3, "TermManagerNew" }
  row = row + 1

  meta.profiles_row = row
  lines[row] = "  ≡ profiles"
  hls[#hls + 1] = { row - 1, 2, 3, "TermManagerHelpHint" }
  row = row + 1

  meta.help_row = row
  lines[row] = "  ? help"
  hls[#hls + 1] = { row - 1, 2, 3, "TermManagerHelpHint" }

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_set_option_value("modifiable", false, { buf = buf })

  vim.api.nvim_buf_clear_namespace(buf, state.ns, 0, -1)
  for _, h in ipairs(hls) do
    require("ui.render").add_highlight(buf, state.ns, h[4], h[1], h[2], h[3])
  end

  state.sidebar_meta = meta

  -- Leave the cursor alone while the list is being used.
  local using = utils.win_ok(state.ui.sidebar_win) and vim.api.nvim_get_current_win() == state.ui.sidebar_win
  if using and entered == state.ui.sidebar_win then
    return
  end
  entered = using and state.ui.sidebar_win or nil
  if utils.win_ok(state.ui.sidebar_win) and state.active_id then
    for r, i in pairs(meta.term_rows) do
      if state.terminals[i] and state.terminals[i].id == state.active_id then
        pcall(vim.api.nvim_win_set_cursor, state.ui.sidebar_win, { r, 0 })
        break
      end
    end
  end
end

function M.cursor_term_idx()
  if not utils.win_ok(state.ui.sidebar_win) then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(state.ui.sidebar_win)[1]
  return state.sidebar_meta.term_rows[row]
end

function M.select()
  local idx = M.cursor_term_idx()
  if idx then
    local t = state.terminals[idx]
    -- Sidebar always targets primary panel pane on <CR>
    require("custom.terminal_manager.terminal").show(t, "panel")
    return
  end
  if not utils.win_ok(state.ui.sidebar_win) then
    return
  end
  local row = vim.api.nvim_win_get_cursor(state.ui.sidebar_win)[1]
  local meta = state.sidebar_meta
  if row == meta.new_row then
    require("custom.terminal_manager").new_term()
  elseif row == meta.profiles_row then
    require("custom.terminal_manager.profile_manager").open()
  elseif row == meta.help_row then
    require("custom.terminal_manager.help").open()
  end
end

function M.select_pane2()
  -- Place selected terminal in pane 2 (split mode).
  local idx = M.cursor_term_idx()
  if not idx then
    return
  end
  local t = state.terminals[idx]
  require("custom.terminal_manager.split").show_in_pane(t, 2)
end

function M.float_selected()
  local idx = M.cursor_term_idx()
  if not idx then
    return
  end
  state.active_id = state.terminals[idx].id
  require("custom.terminal_manager").set_mode("float")
end

function M.delete()
  local idx = M.cursor_term_idx()
  local t = idx and state.terminals[idx]
  if t then
    utils.unless_busy(t, "Close", function()
      require("custom.terminal_manager").delete_term(t.id)
    end)
  end
end

function M.rename()
  local idx = M.cursor_term_idx()
  if not idx then
    return
  end
  local t = state.terminals[idx]
  vim.ui.input({ prompt = "Rename: ", default = t.name, zindex = 160 }, function(name)
    vim.schedule(function()
      if name and name ~= "" then
        t.name = name
        M.render()
        require("custom.terminal_manager.winbar").update_all()
      end
    end)
  end)
end

function M.restart()
  local idx = M.cursor_term_idx()
  local t = idx and state.terminals[idx]
  if t then
    utils.unless_busy(t, "Restart", function()
      require("custom.terminal_manager.terminal").restart(t)
    end)
  end
end

function M.move(delta)
  if not utils.win_ok(state.ui.sidebar_win) then
    return
  end
  local rows = {}
  for r in pairs(state.sidebar_meta.term_rows) do
    rows[#rows + 1] = r
  end
  if #rows == 0 then
    return
  end
  table.sort(rows)
  local cur = vim.api.nvim_win_get_cursor(state.ui.sidebar_win)[1]
  local pos = 1
  for i, r in ipairs(rows) do
    if r >= cur then
      pos = i
      break
    end
    pos = i
  end
  local new_pos = math.max(1, math.min(#rows, pos + delta))
  vim.api.nvim_win_set_cursor(state.ui.sidebar_win, { rows[new_pos], 0 })
end

return M
