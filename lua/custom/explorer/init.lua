-- custom/explorer/init.lua
-- Usage: require("custom.explorer").setup()

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local tree = require("custom.explorer.tree")
local render = require("custom.explorer.render")
local git = require("custom.explorer.git")
local win = require("custom.explorer.win")
local search = require("custom.explorer.search")
local search_ui = require("custom.explorer.search_ui")
local icons = require("custom.explorer.icons")
local store = require("custom.explorer.project_store")
local diag = require("custom.explorer.diagnostics")
local nvim_utils = require("utils.nvim")

local api = vim.api
local fn = vim.fn
local M = {}
local did_setup = false

local function path_is_within(path, root)
  return type(path) == "string"
    and type(root) == "string"
    and tree.within(path, root)
end

local ROOT_MARKERS = {
  ".git",
  ".hg",
  ".svn",
  "package.json",
  "go.mod",
  "go.work",
  "Cargo.toml",
  "pyproject.toml",
  "requirements.txt",
  "composer.json",
  "Makefile",
  "tsconfig.json",
  "jsconfig.json",
  "Gemfile",
  "rebar.config",
  ".sln",
}

-- Tried when none of the above is found, in this order: the wrapper and the
-- settings sit at the top of a build, a pom.xml in each of its modules too.
local BUILD_MARKERS = {
  { "mvnw", "gradlew", "settings.gradle", "settings.gradle.kts" },
  { "pom.xml", "build.gradle", "build.gradle.kts" },
}

local function find_project_root(path)
  path = path or api.nvim_buf_get_name(0)
  if path == "" or path:match("^explorer://") then
    path = fn.getcwd()
  end
  path = tree.norm(fn.fnamemodify(path, ":p"))

  -- If it's a file, start from its directory
  if fn.isdirectory(path) == 0 then
    path = tree.parent(path)
  end

  -- A marker in the home directory does not make all of it a project.
  local home = tree.norm(fn.expand("~"))
  for _, markers in ipairs({ ROOT_MARKERS, BUILD_MARKERS[1], BUILD_MARKERS[2] }) do
    local root = vim.fs.root(path, markers)
    root = root and tree.norm(root)
    if root and (root ~= home or path == home) then
      return root
    end
  end

  -- No marker: the folder Neovim works in, rather than the file's own.
  local cwd = tree.norm(fn.getcwd())
  if cwd ~= home and not tree.is_top(cwd) and tree.within(path, cwd) then
    return cwd
  end
  return path
end

---The project Neovim works in: what a chosen root is remembered for.
local function current_project()
  return find_project_root(tree.norm(fn.getcwd()))
end

local function is_regular_edit_window(winid)
  if not (winid and api.nvim_win_is_valid(winid)) then
    return false
  end
  if S.win and winid == S.win then
    return false
  end
  if api.nvim_win_get_config(winid).relative ~= "" then
    return false
  end
  local buf = api.nvim_win_get_buf(winid)
  if not (buf and api.nvim_buf_is_valid(buf)) then
    return false
  end
  if vim.bo[buf].buftype ~= "" then
    return false
  end
  local ft = vim.bo[buf].filetype
  if ft == "explorer" or ft == "explorer_projects" or ft == "explorer_prompt" or ft == "explorer_popup" then
    return false
  end
  if vim.wo[winid].previewwindow then
    return false
  end
  return true
end

M.is_regular_edit_window = is_regular_edit_window

function M.get_edit_win()
  if is_regular_edit_window(S.prev_win) then
    return S.prev_win
  end
  for _, winid in ipairs(api.nvim_tabpage_list_wins(0)) do
    if is_regular_edit_window(winid) then
      return winid
    end
  end
  return nil
end

-- ── File watcher ──────────────────────────────────────────────────────────
--
-- One recursive fs_event on the root (recursive watching works on Windows and
-- macOS; libuv only reports the top level on Linux).  Each event is handled
-- by what it touched instead of rebuilding everything:
--
--   .git/index, .git/HEAD, .git/refs/…   → refresh git status only
--   other .git internals                  → ignored
--   anything under a WATCH_IGNORE folder   → ignored (node_modules, build output)
--   any other path                        → drop the cached listing of its
--                                            directory (and of itself), drop
--                                            the file index on create/delete,
--                                            re-render only if the directory
--                                            is visible, refresh git
--
-- Work is batched behind a short debounce.

local WATCH_IGNORE = {
  node_modules = true,
  vendor = true,
  dist = true,
  build = true,
  target = true,
  __pycache__ = true,
  [".venv"] = true,
  venv = true,
  [".cache"] = true,
}

local WATCH_DEBOUNCE_MS = 200

local _watcher, _debounce
local _pending = { render = false, git = false }

local function flush_watch_events()
  _debounce = nil
  if S.search_active then
    -- The filter reads the file index; the tree repaints when search ends.
    _pending.render = false
  end
  if _pending.render then
    render.render()
  end
  if _pending.git then
    git.fetch()
  end
  _pending.render, _pending.git = false, false
end

local function schedule_flush()
  if _debounce then
    _debounce:stop()
  end
  _debounce = vim.defer_fn(flush_watch_events, WATCH_DEBOUNCE_MS)
end

---@param filename string? path relative to the watched root
---@param events {change?: boolean, rename?: boolean}?
local function on_watch_event(filename, events)
  if not S.root then
    return
  end
  if not filename or filename == "" then
    -- Unknown change: fall back to a full refresh.
    S.scan_cache = {}
    require("custom.explorer.index").invalidate(S.root)
    _pending.render, _pending.git = true, true
    schedule_flush()
    return
  end

  local rel = filename:gsub("\\", "/")
  local first = rel:match("^([^/]+)")

  if first == ".git" then
    if rel == ".git/index" or rel == ".git/HEAD" or vim.startswith(rel, ".git/refs/") then
      _pending.git = true
      schedule_flush()
    end
    return
  end
  for part in rel:gmatch("[^/]+") do
    if WATCH_IGNORE[part] then
      return
    end
  end

  local abs = tree.join(S.root, rel)
  local dir = tree.parent(abs)
  tree.invalidate_dir(dir)
  tree.invalidate_dir(abs) -- in case the path itself is a directory
  if not events or events.rename then
    -- Created, deleted or renamed: the set of files changed.
    require("custom.explorer.index").invalidate(S.root)
    if S.filter and S.filter ~= "" then
      _pending.render = true -- a kept filter is built from the index
    end
  end
  if dir == S.root or S.open_dirs[dir] then
    _pending.render = true
  end
  _pending.git = true
  schedule_flush()
end

local function close_handle(h)
  pcall(function()
    h:stop()
  end)
  pcall(function()
    h:close()
  end)
end

-- Recursive fs_event watching exists only on Windows and macOS.  Elsewhere
-- (Linux, BSD) each visible directory gets its own non-recursive watcher:
-- the root, every open folder, and .git (for index/HEAD/refs changes).
-- config.watch = "auto" | "recursive" | "per_dir" overrides the choice.
local function use_recursive()
  local mode = cfg.get().watch or "auto"
  if mode == "recursive" then
    return true
  elseif mode == "per_dir" then
    return false
  end
  -- A whole drive changes all the time; watch only what is shown of it.
  if S.root and tree.is_top(S.root) then
    return false
  end
  return vim.fn.has("win32") == 1 or vim.fn.has("mac") == 1
end

local _dir_watchers = {} -- dir -> fs_event handle (per-directory mode)

---Start a watcher on `dir`; events are reported relative to S.root.
local function watch_dir(dir, recursive)
  local w = vim.uv.new_fs_event()
  if not w then
    return nil
  end
  local prefix = dir == S.root and "" or dir:sub(#tree.prefix(S.root) + 1) .. "/"
  local ok = w:start(
    dir,
    { recursive = recursive },
    vim.schedule_wrap(function(err, filename, events)
      if not err then
        on_watch_event(filename and (prefix .. filename) or nil, events)
      end
    end)
  )
  if ok == 0 or ok == nil then
    return w
  end
  close_handle(w)
  return nil
end

---Per-directory mode: watch exactly the root, the open folders under it and
---.git.  Called after every repaint (folders opened/closed) and root change.
function M._sync_watchers()
  if not S.root or use_recursive() or not (S.win and vim.api.nvim_win_is_valid(S.win)) then
    return
  end
  local wanted = { [S.root] = true }
  local git_dir = S.root .. "/.git"
  if vim.fn.isdirectory(git_dir) == 1 then
    wanted[git_dir] = true
  end
  for dir, open in pairs(S.open_dirs or {}) do
    if open and dir ~= S.root and tree.within(dir, S.root) and vim.fn.isdirectory(dir) == 1 then
      wanted[dir] = true
    end
  end
  for dir, h in pairs(_dir_watchers) do
    if not wanted[dir] then
      close_handle(h)
      _dir_watchers[dir] = nil
    end
  end
  for dir in pairs(wanted) do
    if not _dir_watchers[dir] then
      _dir_watchers[dir] = watch_dir(dir, false)
    end
  end
end

local function stop_watchers()
  if _watcher then
    close_handle(_watcher)
    _watcher = nil
  end
  for dir, h in pairs(_dir_watchers) do
    close_handle(h)
    _dir_watchers[dir] = nil
  end
end

local function watch_start()
  stop_watchers()
  if use_recursive() then
    _watcher = watch_dir(S.root, true)
  else
    M._sync_watchers()
  end
end

local function watch_stop()
  if _debounce then
    pcall(function()
      _debounce:stop()
    end)
    _debounce = nil
  end
  stop_watchers()
end

-- ── Root switching ────────────────────────────────────────────────────────
--
-- Single place that changes S.root, so every caller (open, go_up, project
-- switch) keeps recents, caches, git, the watcher and the project accent in
-- sync.  Returns true when the root actually changed.
--
-- opts.browse          looking around: the project to come back to stays
-- opts.keep_open_dirs  keep S.open_dirs (go_up wants the old root expanded)
-- opts.remember        the user chose this root: come back to it next time
local function switch_root(new_root, opts)
  opts = opts or {}
  new_root = tree.norm(fn.fnamemodify(new_root, ":p"))
  local old_root = S.root
  if opts.remember then
    store.set_root(current_project(), new_root)
  end
  if not opts.browse then
    S.home_root = new_root
  end
  if old_root == new_root then
    return false
  end

  if old_root then
    store.push_recent(old_root)
  end
  if not opts.keep_open_dirs then
    -- Clear open dirs when switching projects to avoid showing stale state.
    S.open_dirs = {}
  end
  S.scan_cache = {}
  -- The watcher only covers the current root, so a cached index of a root
  -- visited earlier may be stale.
  require("custom.explorer.index").invalidate(new_root)
  -- Re-check whether new_root is (inside) a git repository.
  git.invalidate_repo_cache(new_root)
  if not (S.active_buf_path and path_is_within(S.active_buf_path, new_root)) then
    S.active_buf_path = nil
  end

  S.root = new_root

  -- Only touch the window-dependent pieces once a window exists; open()
  -- starts the watcher and draws the winbar itself on first open.
  if old_root and S.win and api.nvim_win_is_valid(S.win) then
    win.refresh_hl() -- project-aware accent depends on the root
    win.update_winbar()
    watch_start()
  end
  return true
end

M.switch_root = switch_root

---The root the user chose for this project, when it is one to show `path`
---with: `path` is inside it, or elsewhere in the same project.
---@return string|nil root
---@return string|nil project
local function chosen_root(path)
  local project = current_project()
  local root = store.get_root(project)
  root = root and tree.norm(root)
  if not root or fn.isdirectory(root) ~= 1 then
    return nil
  end
  local broad = tree.is_top(project) or project == tree.norm(fn.expand("~"))
  if path == project or tree.within(path, root) or (not broad and tree.within(path, project)) then
    return root, project
  end
end

---The root to show `path` in: the project already open when it is in there,
---else the one its markers point to.
local function root_for(path)
  if S.home_root and tree.within(path, S.home_root) and fn.isdirectory(S.home_root) == 1 then
    return S.home_root
  end
  return find_project_root(path)
end

local function list_to_open_dirs(paths)
  local open_dirs = {}
  if type(paths) ~= "table" then
    return open_dirs
  end
  for _, path in ipairs(paths) do
    if type(path) == "string" and path ~= "" then
      open_dirs[tree.norm(fn.fnamemodify(path, ":p"))] = true
    end
  end
  return open_dirs
end

local function open_dirs_to_list()
  local paths = {}
  for path, is_open in pairs(S.open_dirs or {}) do
    if is_open then
      paths[#paths + 1] = tree.norm(fn.fnamemodify(path, ":p"))
    end
  end
  table.sort(paths)
  return paths
end

local function find_existing_window()
  for _, winid in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_is_valid(winid) and api.nvim_win_get_config(winid).relative == "" then
      local buf = api.nvim_win_get_buf(winid)
      if buf and api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == "explorer" then
        return winid, buf
      end
    end
  end
end

-- ── reveal ────────────────────────────────────────────────────────────────
--
-- Move the explorer cursor to the line corresponding to `path`.
--
-- Design:
--   1. If the file is already visible in S.items (parents open, no filter
--      hiding it), just move the cursor directly — no rebuild needed.
--      This is the common case for follow_file (BufEnter) and is O(n) only.
--
--   2. If the file is NOT in S.items (parent dirs collapsed, or first open),
--      expand all ancestor dirs, register the path as S._reveal_target, and
--      call render.render().  The build callback in render.lua will call
--      render._reveal_cursor() once the tree is repopulated.
--
--   render.render() is debounced with a _scheduled flag, so even if a file-
--   watcher and a reveal both fire within the same event loop tick, they
--   collapse into one tree build.  The reveal target is consumed after that
--   single build completes.

function M.reveal(path)
  if not path or path == "" then
    return
  end
  path = tree.norm(fn.fnamemodify(path, ":p"))

  if S.search_active or S.edit_mode then
    return
  end

  -- If path is outside current root, update project root automatically so reveal works
  if not S.root or not path_is_within(path, S.root) then
    local new_root = root_for(path)
    if new_root then
      M.open({ root = new_root })
      return
    end
  end

  -- ── Fast path: file is already in the rendered tree ───────────────────
  -- Scan S.items first.  If found, just reposition the cursor and center
  -- the viewport — no I/O, no rebuild.
  if S.win and api.nvim_win_is_valid(S.win) then
    for i, it in ipairs(S.items) do
      if it.path == path then
        local cur_row = api.nvim_win_get_cursor(S.win)[1]
        local target_line = search_ui.line_for_item(i)
        if cur_row == target_line then
          return
        end -- already there, nothing to do
        pcall(api.nvim_win_set_cursor, S.win, { target_line, 0 })
        pcall(api.nvim_win_call, S.win, function()
          vim.cmd("normal! zz")
        end)
        return
      end
    end
  end

  -- ── Slow path: tree needs to be rebuilt ───────────────────────────────
  -- Expand every ancestor directory so the file becomes visible after build.
  local rel = path:sub(#tree.prefix(S.root) + 1)
  local parts = vim.split(rel, "/", { plain = true })
  local acc = S.root
  for i = 1, #parts - 1 do
    acc = tree.join(acc, parts[i])
    S.open_dirs[acc] = true
  end

  -- Register the target.  render.render() will pick this up in its build
  -- callback (render._reveal_cursor) after S.items is repopulated.
  S._reveal_target = path
  render.render()
end

-- ── open ─────────────────────────────────────────────────────────────────

function M.open(opts)
  opts = opts or {}
  local cw = api.nvim_get_current_win()
  if is_regular_edit_window(cw) then
    S.prev_win = cw
  end

  -- Determine if we should force a root re-detection.
  -- We re-detect if:
  -- 1. No root is currently set.
  -- 2. The current root directory no longer exists on disk.
  -- 3. The file being edited is outside the existing root.
  -- A root the user chose for this project comes before a detected one.
  --
  -- We intentionally do NOT re-detect just because the explorer window was
  -- closed (toggled off) — the root should be sticky across toggle cycles.
  -- If the user was working in a Go project and closes/reopens the explorer,
  -- we should stay at the project root, not fall back to the current file's
  -- directory.
  local target_win = is_regular_edit_window(cw) and cw or M.get_edit_win()
  local name = target_win and api.nvim_buf_get_name(api.nvim_win_get_buf(target_win)) or ""
  local has_file = name ~= "" and not name:match("^%a[%w+.-]+://")
  local file_path = tree.norm(has_file and fn.fnamemodify(name, ":p") or fn.getcwd())
  local in_root = S.root and tree.within(file_path, S.root)
  local root_exists = S.root and fn.isdirectory(S.root) == 1
  local needs_redetect = not S.root
    or not root_exists
    or (has_file and not in_root)

  local chosen, project
  if not opts.root and needs_redetect then
    chosen, project = chosen_root(file_path)
  end
  if chosen and not S.home_root then
    S.home_root = project -- what "=" goes back to
  end
  local requested_root = opts.root or (not needs_redetect and S.root) or chosen or root_for(file_path)
  local new_root = tree.norm(fn.fnamemodify(requested_root, ":p"))
  -- Reopening on a root that was only being looked at is not choosing it.
  local root_changed = switch_root(new_root, {
    browse = chosen ~= nil or (not opts.root and new_root == S.root and S.home_root ~= nil),
    remember = opts.remember,
  })

  -- Seed the active-buffer path so the indicator appears on first paint.
  do
    local p = api.nvim_buf_get_name(0)
    if p and p ~= "" and not p:match("^explorer://") then
      local np = tree.norm(fn.fnamemodify(p, ":p"))
      if path_is_within(np, new_root) then
        S.active_buf_path = np
      end
    end
  end

  if not (S.buf and api.nvim_buf_is_valid(S.buf)) then
    S.buf = win.make_buf()
    win.setup_keymaps(S.buf)
  end
  S.icon_fn = icons.resolve()

  if not (S.win and api.nvim_win_is_valid(S.win)) then
    if root_changed then
      win.refresh_hl() -- accent of the new project, before the first draw
    end
    S.win = win.make_win(S.buf)
  else
    win.update_winbar()
  end

  -- Wire search keymaps/autocmds to S.buf once per buffer lifetime.
  if S.buf and api.nvim_buf_is_valid(S.buf) and not vim.b[S.buf]._explorer_search_setup then
    search.setup(S.buf)
    vim.b[S.buf]._explorer_search_setup = true
  end

  -- Always schedule a render so the tree is populated.
  render.render()
  search_ui.paint()
  git.fetch()
  watch_start()

  -- Identify the file from the active edit window and reveal it.
  -- Only inside the root: reveal() would switch away from a requested or
  -- chosen one.
  if has_file and path_is_within(file_path, S.root) then
    M.reveal(file_path)
  end

  api.nvim_set_current_win(S.win)
end

-- ── close ────────────────────────────────────────────────────────────────

function M.close(opts)
  opts = opts or {}
  if S.closing then
    return
  end
  S.closing = true

  -- The prompt float may not be closable while it is the current window and
  -- the sidebar is about to go; move focus to a real edit window first.
  if S.search_win and api.nvim_win_is_valid(S.search_win) and api.nvim_get_current_win() == S.search_win then
    local target = is_regular_edit_window(S.prev_win) and S.prev_win or nil
    if not target then
      for _, winid in ipairs(api.nvim_list_wins()) do
        if is_regular_edit_window(winid) then
          target = winid
          break
        end
      end
    end
    if target then
      pcall(api.nvim_set_current_win, target)
    end
  end

  require("custom.explorer.edit").cancel() -- discard unapplied edits
  search.close()
  require("custom.explorer.preview").close()
  require("custom.explorer.sticky").close()
  watch_stop()
  if S.win and api.nvim_win_is_valid(S.win) then
    local w = S.win
    S.win = nil
    win.keep_panels(function()
      pcall(api.nvim_win_close, w, true)
    end)
  else
    S.win = nil
  end
  if opts.wipe and S.buf and api.nvim_buf_is_valid(S.buf) then
    local buf = S.buf
    S.buf = nil
    pcall(api.nvim_buf_delete, buf, { force = true })
  end
  if opts.wipe then
    require("custom.explorer.layout").close({ wipe = true })
  end
  S.closing = false
  -- Floats are composited above split windows. Force a flush after both
  -- regions are gone so the old header cells cannot remain as a ghost frame.
  vim.schedule(function()
    pcall(vim.cmd, "redraw!")
  end)
end

-- ── toggle ───────────────────────────────────────────────────────────────

function M.toggle(opts)
  if S.win and api.nvim_win_is_valid(S.win) then
    M.close()
  else
    M.open(opts)
  end
end

function M.session_snapshot()
  local is_open = S.win and api.nvim_win_is_valid(S.win)
  if not is_open then
    return { open = false }
  end

  local current_buf = api.nvim_get_current_buf()
  local active_path = fn.fnamemodify(api.nvim_buf_get_name(current_buf), ":p")
  if active_path == "" or not vim.startswith(tree.norm(active_path), S.root or "") then
    active_path = nil
  end

  return {
    open = true,
    root = S.root,
    home_root = S.home_root,
    open_dirs = open_dirs_to_list(),
    active_path = active_path,
  }
end

function M.restore_session(snapshot)
  if not did_setup or type(snapshot) ~= "table" or not snapshot.open then
    return false
  end

  local root = snapshot.root and tree.norm(fn.fnamemodify(snapshot.root, ":p")) or nil
  if not root or fn.isdirectory(root) ~= 1 then
    return false
  end

  S.root = root
  local home = snapshot.home_root and tree.norm(snapshot.home_root)
  S.home_root = home and fn.isdirectory(home) == 1 and home or root
  S.scan_cache = {}
  S.open_dirs = list_to_open_dirs(snapshot.open_dirs)
  S.filter = nil
  S.search_active = false
  S._reveal_target = nil

  local winid, buf = find_existing_window()
  if winid and buf then
    S.win = winid
    S.buf = buf
    win.apply_window_options(winid)
    win.setup_keymaps(buf)
    if not vim.b[buf]._explorer_search_setup then
      search.setup(buf)
      vim.b[buf]._explorer_search_setup = true
    end
    win.update_winbar()
  else
    local current = api.nvim_get_current_win()
    local home_root = S.home_root
    M.open({ root = root })
    S.home_root = home_root
    if api.nvim_win_is_valid(current) and current ~= S.win then
      pcall(api.nvim_set_current_win, current)
    end
  end

  S.icon_fn = icons.resolve()
  render.render()
  git.fetch()
  watch_start()

  if snapshot.active_path and snapshot.active_path ~= "" then
    M.reveal(snapshot.active_path)
  end

  return true
end

-- ── setup ────────────────────────────────────────────────────────────────

function M.setup(opts)
  if did_setup then
    return
  end
  did_setup = true
  cfg.current = vim.tbl_deep_extend("force", cfg.defaults, opts or {})
  local c = cfg.current
  local km = c.keymaps
  S.close_fn = M.close

  -- Register the DiagnosticChanged autocmd for folder-level severity badges.
  -- This is a global listener; apply() itself guards on S.buf validity.
  diag.setup()

  nvim_utils.command("Explorer", function(a)
    local root = a.args ~= "" and a.args or nil
    M.toggle({ root = root, remember = root ~= nil })
  end, { nargs = "?", complete = "dir", desc = "Toggle file explorer" })

  nvim_utils.command("ExplorerReveal", function()
    if not (S.win and api.nvim_win_is_valid(S.win)) then
      M.open()
    end
    M.reveal(api.nvim_buf_get_name(0))
  end, { desc = "Reveal current file in explorer" })

  nvim_utils.command("ExplorerUnsaved", function()
    require("custom.explorer.unsaved").open(api.nvim_buf_get_name(0))
  end, { desc = "See, save or discard unsaved changes" })

  nvim_utils.command("ExplorerFitWidth", function()
    render.fit_width(true)
  end, { desc = "Fit explorer width to currently rendered rows" })

  nvim_utils.command("ExplorerProjects", function()
    require("custom.explorer.projects").open()
  end, { desc = "Open project switcher" })

  nvim_utils.command("ExplorerProjectPin", function()
    local root = find_project_root()
    store.add_pinned(root)
    vim.notify("[explorer] pinned project root: " .. fn.fnamemodify(root, ":~"), vim.log.levels.INFO)
  end, { desc = "Pin current project root" })

  if km.toggle and km.toggle ~= "" then
    vim.keymap.set("n", km.toggle, function()
      M.toggle()
    end, { desc = "Toggle explorer" })
  end

  nvim_utils.autocmd("ColorScheme", {
    desc = "explorer: refresh highlights",
    callback = function()
      win.refresh_hl() -- highlights + git sign glyph cache
      S.icon_fn = icons.resolve()
      if S.buf and api.nvim_buf_is_valid(S.buf) then
        render._paint()
        search_ui.paint()
        git.apply()
      end
    end,
  })

  nvim_utils.autocmd({ "VimResized", "WinResized" }, {
    desc = "explorer: reposition persistent search UI",
    callback = function()
      if S.win and api.nvim_win_is_valid(S.win) then
        search_ui.paint()
        -- How much of a row's companions fits depends on the width.
        if vim.v.event.windows == nil or vim.tbl_contains(vim.v.event.windows, S.win) then
          require("custom.explorer.gutter").paint()
          vim.wo[S.win].scrolloff = S.search_active and 0 or math.max(2, require("custom.explorer.sticky").limit(S.win))
          require("custom.explorer.sticky").update(true)
        end
      end
    end,
  })

  nvim_utils.autocmd("WinScrolled", {
    desc = "explorer: repaint header only on width change",
    callback = function()
      if not (S.win and api.nvim_win_is_valid(S.win)) then
        return
      end
      local ev = vim.v.event
      local changed = ev and ev[tostring(S.win)]
      if changed and (changed.width or 0) ~= 0 then
        search_ui.paint()
      end
      if changed then
        require("custom.explorer.sticky").update()
      end
    end,
  })

  -- ── follow_file ────────────────────────────────────────────────────────
  --
  -- Tracks the active buffer and moves the explorer cursor to match.
  --
  -- Debounce: 150ms.  Rapid buffer switches collapse to the last one, so
  -- quickly navigating through a quickfix list doesn't stutter the explorer.
  --
  -- Fast/slow path: M.reveal() first scans S.items in O(n).  If the file is
  -- already visible it just moves the cursor — no rebuild.  Only if a parent
  -- directory needs expanding does it trigger a tree rebuild.
  --
  -- Guard: skip if the event fires because focus moved INTO the explorer
  -- itself (prevents the explorer buffer's BufEnter from triggering a reveal).

  if c.follow_file then
    local _follow_timer = nil
    nvim_utils.autocmd({ "BufEnter", "WinEnter", "TabEnter" }, {
      desc = "explorer: follow active buffer",
      callback = function()
        if not (S.win and api.nvim_win_is_valid(S.win)) then
          return
        end

        local buf = api.nvim_get_current_buf()
        if not (buf and api.nvim_buf_is_valid(buf)) then
          return
        end

        -- If current window is the explorer...
        if api.nvim_get_current_win() == S.win then
          -- If the explorer window was hijacked by a regular buffer (e.g. via tabline click), restore it.
          if buf ~= S.buf and vim.bo[buf].buftype == "" and vim.bo[buf].filetype ~= "explorer" then
            vim.schedule(function()
              if S.win and api.nvim_win_is_valid(S.win) and S.buf and api.nvim_buf_is_valid(S.buf) then
                api.nvim_win_set_buf(S.win, S.buf)
              end
            end)
          end
          return
        end

        if vim.bo[buf].buftype ~= "" then
          return
        end
        if S.search_active then
          return
        end
        local path = api.nvim_buf_get_name(buf)
        if path == "" then
          return
        end

        local norm_path = tree.norm(fn.fnamemodify(path, ":p"))
        -- Skip if active_buf_path is unchanged and cursor is already in place
        if S.active_buf_path == norm_path then
          return
        end

        -- Cancel any pending follow for a previous buffer
        if _follow_timer then
          _follow_timer:stop()
          _follow_timer = nil
        end

        -- Short debounce so rapid buffer switches (quickfix nav, etc.)
        -- don't each trigger a separate tree scan/rebuild.
        _follow_timer = vim.defer_fn(function()
          _follow_timer = nil
          S.active_buf_path = norm_path
          -- Only reveal if within current root during background follow_file
          -- (explicit user calls to M.reveal can still change root if requested)
          if S.root and path_is_within(norm_path, S.root) then
            M.reveal(norm_path)
          else
            if S.buf and api.nvim_buf_is_valid(S.buf) then
              require("custom.explorer.render").apply_active_indicator()
            end
          end
        end, 150)
      end,
    })
  end

  -- Which files have unsaved changes.  0.13 replaced BufModifiedSet with
  -- OptionSet for 'modified'.
  local function repaint_unsaved(ev)
    if
      ev.buf ~= S.buf
      and S.win
      and api.nvim_win_is_valid(S.win)
      and api.nvim_buf_is_valid(ev.buf)
      and vim.bo[ev.buf].buftype == ""
    then
      vim.schedule(function()
        require("custom.explorer.gutter").paint()
        require("custom.explorer.win").render_winbar()
      end)
    end
  end
  if fn.exists("##BufModifiedSet") == 1 then
    nvim_utils.autocmd("BufModifiedSet", { desc = "explorer: unsaved files", callback = repaint_unsaved })
  else
    nvim_utils.autocmd("OptionSet", { pattern = "modified", desc = "explorer: unsaved files", callback = repaint_unsaved })
  end
  nvim_utils.autocmd("BufDelete", { desc = "explorer: unsaved files", callback = repaint_unsaved })

  nvim_utils.autocmd({ "WinEnter", "BufWinEnter" }, {
    desc = "explorer: track previous edit window",
    callback = function()
      if S.win and api.nvim_win_is_valid(S.win) then
        require("custom.explorer.layout").sync()
      end
      local winid = api.nvim_get_current_win()
      if winid == S.win then
        -- Explorer presentation is a window invariant. Reassert it whenever
        -- focus returns from an action popup so unrelated global autocmds or
        -- plugins cannot leak number/status columns into the sidebar.
        win.apply_window_options(winid)
      end
      if is_regular_edit_window(winid) then
        S.prev_win = winid
        -- Keep active_buf_path in sync even when follow_file is off.
        -- This is cheap (no rebuild) — render._paint() reads it on next repaint.
        local p = api.nvim_buf_get_name(api.nvim_win_get_buf(winid))
        if p and p ~= "" and S.root then
          local np = tree.norm(fn.fnamemodify(p, ":p"))
          local target_path = path_is_within(np, S.root) and np or nil
          if S.active_buf_path ~= target_path then
            S.active_buf_path = target_path
            if S.buf and api.nvim_buf_is_valid(S.buf) then
              require("custom.explorer.render").apply_active_indicator()
            end
          end
        end
      end
    end,
  })

  nvim_utils.autocmd("WinClosed", {
    desc = "explorer: cleanup on close",
    callback = function(ev)
      local closed = tonumber(ev.match)
      if closed == S.win then
        S.win = nil
        require("custom.explorer.preview").close()
        watch_stop()
        search.close()
        search_ui.close()
      elseif closed == S.search_win then
        -- The prompt was closed some other way (e.g. :q): end the search
        -- and keep the explorer open.
        S.search_win = nil
        if S.search_active then
          vim.schedule(function()
            search.close()
            render.render()
          end)
        end
      end
      vim.schedule(function()
        local wins = vim.tbl_filter(function(w)
          return api.nvim_win_is_valid(w) and api.nvim_win_get_config(w).relative == ""
        end, api.nvim_list_wins())
        if #wins == 1 and S.win and api.nvim_win_is_valid(S.win) and wins[1] == S.win then
          vim.cmd("quit")
        end
      end)
    end,
  })

  nvim_utils.autocmd({ "WinLeave", "BufLeave" }, {
    desc = "explorer: restore width after focus leaves",
    callback = function(ev)
      if
        S.win
        and api.nvim_win_is_valid(S.win)
        and (api.nvim_get_current_win() == S.win or (S.buf and ev.buf == S.buf))
      then
        win.reset_width()
      end
    end,
  })

  nvim_utils.autocmd("FileType", {
    pattern = "explorer",
    desc = "explorer: enforce buffer options",
    callback = function(ev)
      vim.bo[ev.buf].buflisted = false
    end,
  })
end

return M
