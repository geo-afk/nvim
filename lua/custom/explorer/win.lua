-- custom/explorer/win.lua
-- Window creation, highlight groups, keymaps.

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local git = require("custom.explorer.git")
local icons = require("custom.explorer.icons")
local api = vim.api

local M = {}

local function width_limits()
  local c = cfg.get()
  local min_width = math.max(1, tonumber(c.min_width) or tonumber(c.width) or 1)
  local configured_max = tonumber(c.max_width) or tonumber(c.expanded_width) or min_width
  local screen_max = math.max(1, vim.o.columns - 20)
  return math.min(min_width, screen_max), math.max(min_width, math.min(configured_max, screen_max))
end

local function target_width(expanded)
  local c = cfg.get()
  local min_width, max_width = width_limits()
  local width = expanded and (c.expanded_width or c.width) or (S.fitted_width or c.width)
  return math.max(min_width, math.min(width, max_width))
end

function M.measure_lines(lines)
  local wanted = 0
  for _, line in ipairs(lines or {}) do
    wanted = math.max(wanted, vim.fn.strdisplaywidth(line))
  end
  local min_width, max_width = width_limits()
  return math.max(min_width, math.min(wanted + 1, max_width))
end

function M.fit_to_content(lines, opts)
  opts = opts or {}
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return
  end
  local measured = M.measure_lines(lines)
  S.last_measured_width = measured
  local current = api.nvim_win_get_width(S.win)
  local wanted = opts.shrink and measured or math.max(current, measured)
  if wanted == current then
    S.fitted_width = current
    return
  end
  S.fitted_width = wanted
  api.nvim_win_set_width(S.win, wanted)
  M.apply_window_options(S.win)
  require("custom.explorer.search_ui").paint()
end

function M.update_auto_width(lines)
  if cfg.get().width_mode == "fit" then
    M.fit_to_content(lines, { shrink = false })
  end
end

-- ── Highlights ────────────────────────────────────────────────────────────
-- All Explorer* groups live in highlights.lua.

function M.ensure_hl()
  require("custom.explorer.highlights").ensure()
end

---Re-derive every explorer highlight: on ColorScheme, and when the root's
---project type changes (the accent depends on it).
function M.refresh_hl()
  require("custom.explorer.highlights").apply()
  git.clear_sign_cache()
end

-- ── Buffer ────────────────────────────────────────────────────────────────

function M.make_buf()
  local buf = require("custom.ui.buffer").create_raw(false, true)
  pcall(api.nvim_buf_set_name, buf, "explorer://")
  local bo = vim.bo[buf]
  bo.buftype = "nofile"
  bo.bufhidden = "hide"
  bo.buflisted = false
  bo.filetype = "explorer"
  bo.modifiable = false
  bo.swapfile = false
  bo.omnifunc = ""
  bo.completefunc = ""
  vim.b[buf].cmp_enabled = false
  vim.b[buf].completion_enabled = false
  vim.b[buf].completion = false
  return buf
end

-- ── Window ────────────────────────────────────────────────────────────────

-- Async git branch: shows the root name immediately, then adds the branch
-- once the git process responds — never blocks the UI thread.
local function git_branch_async(root, callback)
  vim.system(
    { "git", "-C", root, "branch", "--show-current" },
    { text = true },
    vim.schedule_wrap(function(out)
      if out.code ~= 0 or not out.stdout or vim.trim(out.stdout) == "" then
        callback(nil)
      else
        callback(vim.trim(out.stdout))
      end
    end)
  )
end

local function winbar_string(root_name, branch)
  local function escape_statusline(text)
    return tostring(text or ""):gsub("%%", "%%%%")
  end
  local bar = "%#ExplorerWinbar#  󰉋  " .. escape_statusline(root_name)
  if branch then
    bar = bar .. " %#ExplorerWinbarBranch#   " .. escape_statusline(branch)
  end
  return bar .. "%#ExplorerWinbar#  "
end

local function refresh_winbar_async()
  local root = S.root or vim.fn.getcwd()
  local root_name = vim.fn.fnamemodify(root, ":t")
  if S.win and api.nvim_win_is_valid(S.win) then
    pcall(function()
      vim.wo[S.win].winbar = winbar_string(root_name, nil)
    end)
  end
  git_branch_async(root, function(branch)
    if not (S.win and api.nvim_win_is_valid(S.win)) then
      return
    end
    pcall(function()
      vim.wo[S.win].winbar = winbar_string(root_name, branch)
    end)
  end)
end

function M.apply_window_options(win)
  if not (win and api.nvim_win_is_valid(win)) then
    return
  end
  local wo = vim.wo[win]
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.winfixwidth = true
  wo.wrap = false
  wo.spell = false
  wo.list = false
  wo.cursorline = true
  -- Reserve the overlay's visual height around the cursor while the tree
  -- scrolls, preventing selected rows from disappearing underneath it.
  wo.scrolloff = require("custom.explorer.search_ui").HEADER_LINES
  wo.fillchars = "eob: "
  pcall(function()
    wo.statuscolumn = ""
  end)
  pcall(function()
    wo.foldcolumn = "0"
  end)
  wo.winhl = table.concat({
    "Normal:ExplorerNormal",
    "NormalNC:ExplorerNormal",
    "EndOfBuffer:ExplorerNormal",
    "CursorLine:ExplorerCursorLine",
    "WinBar:ExplorerWinbar",
    "WinBarNC:ExplorerWinbar",
  }, ",")
end

function M.make_win(buf)
  M.ensure_hl()
  local c = cfg.get()
  local side = c.side == "right" and "botright" or "topleft"
  vim.cmd(side .. " " .. target_width(false) .. "vsplit")
  local win = api.nvim_get_current_win()
  api.nvim_win_set_buf(win, buf)
  M.apply_window_options(win)
  S.icon_fn = icons.resolve()
  -- Async winbar: root shows immediately; branch appended once git replies
  refresh_winbar_async()
  return win
end

function M.update_winbar()
  refresh_winbar_async()
end

function M.set_expanded(expanded)
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    S.width_expanded = false
    return
  end
  S.width_expanded = expanded == true
  api.nvim_win_set_width(S.win, target_width(S.width_expanded))
  M.apply_window_options(S.win)
  require("custom.explorer.search_ui").paint()
end

function M.toggle_width()
  M.set_expanded(not S.width_expanded)
end

function M.reset_width()
  if S.width_expanded and cfg.get().width_mode ~= "fit" then
    M.set_expanded(false)
  end
end

-- ── Keymaps ───────────────────────────────────────────────────────────────

function M.setup_keymaps(buf)
  local km = cfg.get().keymaps
  local A = require("custom.explorer.actions")
  local opts = { noremap = true, silent = true, buffer = buf }

  local function map(keys, action)
    if type(keys) == "string" then
      keys = { keys }
    end
    for _, k in ipairs(keys) do
      if k and k ~= "" then
        vim.keymap.set("n", k, action, opts)
      end
    end
  end

  map(km.open, A.open_or_toggle)
  map(km.close_dir, A.close_dir)
  map(km.go_up, A.go_up)
  map(km.vsplit, A.vsplit)
  map(km.split, A.split)
  map(km.tab, A.tab_open)
  map(km.add, A.add)
  map(km.delete, A.delete)
  map(km.rename, A.rename)
  map(km.copy, A.copy)
  map(km.move, A.move)
  map(km.toggle_hidden, A.toggle_hidden)
  map(km.toggle_width, A.toggle_width)
  map(km.fit_width, function()
    require("custom.explorer.render").fit_width(true)
  end)
  map(km.refresh, A.refresh)
  map(km.add_project, A.add_project)
  map(km.copy_path, A.copy_path)
  map(km.file_info, A.file_info)
  map(km.mark, A.toggle_mark)
  map(km.collapse_all, A.collapse_all)
  map(km.expand_all, function()
    -- Use expand_all_depth from config (default 2) rather than a hardcoded 1.
    -- Depth 1 only opens immediate children of root, which is rarely useful.
    A.expand_all(cfg.get().expand_all_depth or 2)
  end)
  map(km.git_stage, A.git_stage)
  map(km.git_restore, A.git_restore)
  map(km.help, A.show_help)
  map(km.search, function()
    require("custom.explorer.search").activate()
  end)
  map(km.projects, function()
    require("custom.explorer.projects").open()
  end)
  map(km.quit, function()
    if S.close_fn then
      S.close_fn()
    end
  end)
end

return M
