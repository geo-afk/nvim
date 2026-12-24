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
  require("ported.core.polyfill").resize(S.win, wanted)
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
  local buf = require("ui.buffer").create_raw(false, true)
  -- Its own name in every Neovim: a session brings back a buffer named like the
  -- explorer of the one that wrote it, and fails when that name is taken.
  pcall(api.nvim_buf_set_name, buf, "explorer://" .. vim.uv.os_getpid())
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

-- ── Winbar ────────────────────────────────────────────────────────────────
--
--   󰉋 nvim                               (normal)
--   󰉋 nvim                    render  3  (filter kept)
--   󰉋 nvim          EDIT :w apply        (edit mode)
--
-- The git branch and changed-file counts are not repeated here: the
-- statusline already shows them.  render_winbar() is synchronous and cheap
-- (called on every paint).

local function esc(text)
  return (tostring(text or ""):gsub("%%", "%%%%"))
end

function M.render_winbar()
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return
  end
  local root = S.root or vim.fn.getcwd()
  local bar = { "%#ExplorerWinbar# 󰉋 ", esc(vim.fn.fnamemodify(root, ":t")) }
  bar[#bar + 1] = "%<%=%#ExplorerWinbar#"
  -- Away from the project: say so, and how to get back.
  if S.home_root and S.root and S.home_root ~= S.root then
    local key = M.keys_for("reset_view")[1]
    if key then
      bar[#bar + 1] = "%#ExplorerWinbarBranch#" .. esc(key .. " " .. vim.fn.fnamemodify(S.home_root, ":t")) .. " "
    end
  end
  local tree_mod = require("custom.explorer.tree")
  if S.edit_mode then
    bar[#bar + 1] = "%#ExplorerPopupDangerTitle# EDIT :w apply "
  end
  if S.view == "changes" then
    bar[#bar + 1] = "%#ExplorerGitModified# changes "
  end
  local unsaved = require("custom.explorer.unsaved")
  local waiting = #unsaved.list()
  if waiting > 0 and not S.edit_mode then
    local key = M.keys_for("unsaved")[1]
    -- In words while there is room for them.
    local alone = #bar == 3 and tree_mod.sort_mode() == "name" and not (S.filter and S.filter ~= "")
    bar[#bar + 1] = "%#ExplorerUnsaved# " .. unsaved.icon() .. " " .. waiting .. (alone and " unsaved" or "") .. " "
    if alone and key then
      bar[#bar + 1] = "%#ExplorerWinbar#" .. esc(key) .. " "
    end
  end
  if tree_mod.sort_mode() ~= "name" then
    bar[#bar + 1] = "%#ExplorerWinbarBranch#󰒺 " .. tree_mod.sort_mode() .. " "
  end
  if S.filter and S.filter ~= "" and not S.search_active then
    local n = require("custom.explorer.search_ui").match_count()
    bar[#bar + 1] = "%#ExplorerSearchCount# " .. esc(S.filter) .. " " .. n .. " "
  end
  pcall(function()
    vim.wo[S.win].winbar = table.concat(bar)
  end)
end

---Kept for callers that refresh the winbar after a root change.
function M.update_winbar()
  M.render_winbar()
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
  -- Keep the cursor below the folders pinned at the top.
  wo.scrolloff = math.max(2, require("custom.explorer.sticky").limit(win))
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

---Run `change`, which adds or removes a full-height window, and give the
---panels beside it (windows of a fixed width) their width back: Neovim takes
---the room from whatever is nearest, down to a single column.  The editor's own
---windows are where that room comes from: one can be marked fixed as well, by a
---session or by being split off a panel, and must not take it from the explorer.
---@param change fun()
function M.keep_panels(change)
  local widths = {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local panel = win ~= S.win and vim.wo[win].winfixwidth and vim.bo[api.nvim_win_get_buf(win)].buftype ~= ""
    if panel and api.nvim_win_get_config(win).relative == "" and api.nvim_win_get_width(win) < vim.o.columns / 2 then
      widths[win] = api.nvim_win_get_width(win)
    end
  end
  change()
  for win, width in pairs(widths) do
    if api.nvim_win_is_valid(win) and api.nvim_win_get_width(win) ~= width then
      require("ported.core.polyfill").resize(win, width)
    end
  end
end

function M.make_win(buf)
  M.ensure_hl()
  local c = cfg.get()
  local side = c.side == "right" and "botright" or "topleft"
  local width = target_width(false)
  M.keep_panels(function()
    vim.cmd(side .. " " .. width .. "vsplit")
  end)
  -- Whatever the others were given, this is the one being opened.
  if api.nvim_win_get_width(0) ~= width then
    require("ported.core.polyfill").resize(api.nvim_get_current_win(), width)
  end
  local win = api.nvim_get_current_win()
  api.nvim_win_set_buf(win, buf)
  M.apply_window_options(win)
  S.icon_fn = icons.resolve()
  M.update_winbar()
  return win
end

function M.set_expanded(expanded)
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    S.width_expanded = false
    return
  end
  S.width_expanded = expanded == true
  require("ported.core.polyfill").resize(S.win, target_width(S.width_expanded))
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

-- One table drives the buffer mappings, their descriptions (shown by
-- which-key) and the help popup.  `key` names a field of config.keymaps.
---@type {section: string, key: string, desc: string, run: fun()}[]
function M.keymap_spec()
  local A = require("custom.explorer.actions")
  local function search()
    return require("custom.explorer.search")
  end
  return {
    { section = "Navigate", key = "open", desc = "Open file / toggle folder", run = A.open_or_toggle },
    { section = "Navigate", key = "close_dir", desc = "Collapse folder / go to parent", run = A.close_dir },
    { section = "Navigate", key = "go_up", desc = "Root up one level", run = A.go_up },
    { section = "Navigate", key = "root_here", desc = "Make this folder the root", run = A.root_here },
    { section = "Navigate", key = "reset_view", desc = "Reset: back to the project and the open file", run = A.reset_view },
    { section = "Navigate", key = "open_file", desc = "Go to the file being edited", run = A.go_to_open_file },
    { section = "Navigate", key = "toggle_nested", desc = "Unfold / fold the files under this one (▸), or a folder", run = A.toggle_nested },
    {
      section = "Navigate",
      key = "expand_all",
      desc = ("Expand folders %d levels"):format(cfg.get().expand_all_depth or 2),
      run = function()
        A.expand_all(cfg.get().expand_all_depth or 2)
      end,
    },
    { section = "Navigate", key = "collapse_all", desc = "Collapse all folders", run = A.collapse_all },
    { section = "Open", key = "vsplit", desc = "Open in vertical split", run = A.vsplit },
    { section = "Open", key = "split", desc = "Open in horizontal split", run = A.split },
    { section = "Open", key = "tab", desc = "Open in new tab", run = A.tab_open },
    { section = "Open", key = "open_external", desc = "Open with the system app", run = A.open_external },
    { section = "Open", key = "show_in_files", desc = "Show in the system file manager", run = A.show_in_files },
    { section = "Open", key = "grep_folder", desc = "Search text in this folder", run = A.grep_folder },
    { section = "Open", key = "terminal_here", desc = "Terminal in this folder", run = A.terminal_here },
    { section = "Files", key = "add", desc = "New file (end with / for folder)", run = A.add },
    { section = "Files", key = "rename", desc = "Rename / move by path", run = A.rename },
    { section = "Files", key = "copy", desc = "Copy item or marked items", run = A.copy },
    { section = "Files", key = "move", desc = "Move into a folder (picker)", run = A.move },
    { section = "Files", key = "clip_cut", desc = "Cut item or marked items", run = A.clip_cut },
    { section = "Files", key = "clip_copy", desc = "Copy item or marked items to paste", run = A.clip_copy },
    { section = "Files", key = "clip_paste", desc = "Paste into this folder", run = A.clip_paste },
    { section = "Files", key = "delete", desc = "Delete item or marked items", run = A.delete },
    { section = "Files", key = "mark", desc = "Toggle mark", run = A.toggle_mark },
    { section = "Files", key = "undo", desc = "Undo last rename/move/copy/create", run = A.undo },
    {
      section = "Files",
      key = "edit_mode",
      desc = "Edit tree as text (:w to apply)",
      run = function()
        require("custom.explorer.edit").enter()
      end,
    },
    {
      section = "Filter",
      key = "search",
      desc = "Filter files (use / for paths)",
      run = function()
        search().activate()
      end,
    },
    {
      section = "Filter",
      key = "clear_filter",
      desc = "Clear a kept filter",
      run = function()
        if S.filter and S.filter ~= "" then
          search().clear()
        end
      end,
    },
    { section = "Git", key = "git_stage", desc = "Stage item or marked items", run = A.git_stage },
    { section = "Git", key = "git_restore", desc = "Unstage / discard changes…", run = A.git_restore },
    { section = "Git", key = "changes_view", desc = "Show only changed files", run = A.toggle_changes_view },
    {
      section = "Projects",
      key = "projects",
      desc = "Project picker",
      run = function()
        require("custom.explorer.projects").open()
      end,
    },
    { section = "Projects", key = "add_project", desc = "Pin current root", run = A.add_project },
    { section = "View", key = "toggle_hidden", desc = "Toggle hidden files", run = A.toggle_hidden },
    { section = "View", key = "cycle_sort", desc = "Sort: name → type → modified → size", run = A.cycle_sort },
    { section = "View", key = "toggle_width", desc = "Toggle wide sidebar", run = A.toggle_width },
    {
      section = "View",
      key = "fit_width",
      desc = "Fit width to content",
      run = function()
        require("custom.explorer.render").fit_width(true)
      end,
    },
    { section = "View", key = "refresh", desc = "Refresh tree and git", run = A.refresh },
    { section = "Info", key = "copy_path", desc = "Copy path…", run = A.copy_path },
    {
      section = "Info",
      key = "preview",
      desc = "Toggle preview",
      run = function()
        require("custom.explorer.preview").toggle()
      end,
    },
    {
      section = "Info",
      key = "preview_down",
      desc = "Scroll preview down",
      run = function()
        require("custom.explorer.preview").scroll(1)
      end,
    },
    {
      section = "Info",
      key = "preview_up",
      desc = "Scroll preview up",
      run = function()
        require("custom.explorer.preview").scroll(-1)
      end,
    },
    { section = "Info", key = "compare", desc = "Compare two files (marked, or pick one then the other)", run = A.compare },
    { section = "Info", key = "unsaved", desc = "Unsaved changes (󰣕): see, save or discard", run = A.unsaved },
    { section = "Info", key = "local_history", desc = "Older versions of this file", run = A.local_history },
    { section = "Info", key = "file_info", desc = "File info", run = A.file_info },
    { section = "Info", key = "help", desc = "This help", run = A.show_help },
    {
      section = "Info",
      key = "quit",
      desc = "Close explorer",
      run = function()
        if S.close_fn then
          S.close_fn()
        end
      end,
    },
  }
end

---Configured keys for a keymap field, as a list.
function M.keys_for(field)
  local k = cfg.get().keymaps[field]
  if type(k) == "string" then
    return k ~= "" and { k } or {}
  end
  return k or {}
end

function M.setup_keymaps(buf)
  for _, spec in ipairs(M.keymap_spec()) do
    for _, key in ipairs(M.keys_for(spec.key)) do
      vim.keymap.set("n", key, spec.run, {
        buffer = buf,
        silent = true,
        nowait = true,
        desc = "Explorer: " .. spec.desc,
      })
    end
  end
end

return M
