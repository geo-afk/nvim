-- custom/explorer/actions.lua

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local tree = require("custom.explorer.tree")
local render = require("custom.explorer.render")
local git = require("custom.explorer.git")
local marks = require("custom.explorer.marks")
local clipboard = require("custom.explorer.clipboard")
local move_picker = require("custom.explorer.move")
local store = require("custom.explorer.project_store")
local ui = require("custom.explorer.ui")
local search_ui = require("custom.explorer.search_ui")
local fileops = require("custom.explorer.fileops")
local undo = require("custom.explorer.undo")

local api = vim.api
local fn = vim.fn

local A = {}

local function path_exists(path)
  return path and vim.uv.fs_stat(path) ~= nil
end

local function shell_quote_pwsh(path)
  return "'" .. tostring(path):gsub("'", "''") .. "'"
end

local function selected_paths(paths)
  local seen = {}
  local out = {}
  table.sort(paths, function(a, b)
    if #a ~= #b then
      return #a < #b
    end
    return a < b
  end)
  for _, path in ipairs(paths) do
    path = tree.norm(path)
    if path ~= "" and not seen[path] and path_exists(path) then
      local nested = false
      for _, kept in ipairs(out) do
        if tree.within(path, kept) then
          nested = true
          break
        end
      end
      if not nested then
        seen[path] = true
        out[#out + 1] = path
      end
    end
  end
  return out
end

local function is_explorer_like_buffer(buf)
  if not (buf and api.nvim_buf_is_valid(buf)) then
    return false
  end
  local ft = vim.bo[buf].filetype
  return ft == "explorer" or ft == "explorer_projects" or ft == "explorer_prompt" or ft == "explorer_popup"
end

local function rel_to_root(path)
  if not S.root or not path then
    return path
  end
  if path == S.root then
    return ""
  end
  local prefix = tree.prefix(S.root)
  if vim.startswith(path, prefix) then
    return path:sub(#prefix + 1)
  end
  return path
end

local function is_subpath(path, parent)
  if not path or not parent then
    return false
  end
  path = tree.norm(path)
  parent = tree.norm(parent)
  return tree.within(path, parent)
end

---Delete for good.
local function remove_path_async(path, cb)
  local stat = vim.uv.fs_lstat(path)
  if not stat then
    cb(true)
    return
  end

  if stat.type ~= "directory" then
    vim.uv.fs_unlink(path, vim.schedule_wrap(function(err)
      cb(err == nil, err)
    end))
    return
  end

  -- A folder can hold any amount: leave it to a process, off the main loop.
  local cmd
  if fn.has("win32") == 1 then
    cmd = {
      "powershell",
      "-NoProfile",
      "-NonInteractive",
      "-Command",
      ("Remove-Item -LiteralPath %s -Recurse -Force"):format(shell_quote_pwsh(path)),
    }
  else
    cmd = { "rm", "-rf", path }
  end

  vim.system(cmd, { text = true }, vim.schedule_wrap(function(out)
    if out.code == 0 then
      cb(true)
    else
      cb(false, (out.stderr and vim.trim(out.stderr) ~= "" and vim.trim(out.stderr)) or "failed to delete: " .. path)
    end
  end))
end

local function copy_path_async(src, dest, cb)
  src = tree.norm(src)
  dest = tree.norm(dest)
  if dest == src then
    cb(false, "destination is the same as source")
    return
  end
  if path_exists(dest) then
    cb(false, "destination already exists")
    return
  end

  local stat = vim.uv.fs_stat(src)
  if not stat then
    cb(false, "source does not exist")
    return
  end

  local is_dir = stat.type == "directory"
  if is_dir and is_subpath(dest, src) then
    cb(false, "cannot copy a folder into itself")
    return
  end

  local parent = tree.parent(dest)
  if parent and parent ~= "" then
    fn.mkdir(parent, "p")
  end

  if not is_dir then
    -- `excl`: never over a file that appeared since the check above.
    vim.uv.fs_copyfile(src, dest, { excl = true }, vim.schedule_wrap(function(err)
      cb(err == nil, err)
    end))
    return
  end

  local cmd = fn.has("win32") == 1 and { "robocopy", src, dest, "/e", "/ndl", "/nfl", "/njh", "/njs" }
    or { "cp", "-r", src, dest }

  vim.system(cmd, { text = true }, vim.schedule_wrap(function(out)
    local code = out.code or 0
    local ok = false
    if fn.has("win32") == 1 then
      ok = code < 8 -- robocopy: 8 and up are failures
    else
      ok = code == 0
    end

    if ok then
      cb(true)
    else
      cb(false, (out.stderr and vim.trim(out.stderr) ~= "") and vim.trim(out.stderr) or "copy command failed")
    end
  end))
end

---Send `paths` to the Recycle Bin in as few processes as fit on a command
---line: starting PowerShell costs far more than the deletion.
---@param cb fun(errors: table<string, string>) by path
local function recycle_async(paths, cb)
  local BATCH = 60
  local errors = {}
  local function batch(from)
    if from > #paths then
      cb(errors)
      return
    end
    local slice = vim.list_slice(paths, from, from + BATCH - 1)
    local script = ([[
      Add-Type -AssemblyName Microsoft.VisualBasic
      $fs = [Microsoft.VisualBasic.FileIO.FileSystem]
      foreach ($p in @(%s)) {
        try {
          if (Test-Path -LiteralPath $p -PathType Container) { $fs::DeleteDirectory($p, 'OnlyErrorDialogs', 'SendToRecycleBin') }
          else { $fs::DeleteFile($p, 'OnlyErrorDialogs', 'SendToRecycleBin') }
        } catch { [Console]::Error.WriteLine($_.Exception.Message) }
      }]]):format(table.concat(vim.tbl_map(shell_quote_pwsh, slice), ","))
    vim.system(
      { "powershell", "-NoProfile", "-NonInteractive", "-Command", script },
      { text = true },
      vim.schedule_wrap(function(out)
        -- What is still there was not recycled, whatever the exit code says.
        for _, p in ipairs(slice) do
          if vim.uv.fs_lstat(p) then
            local why = vim.trim(out.stderr or "")
            errors[p] = "failed to recycle " .. p .. (why ~= "" and (": " .. why) or "")
          end
        end
        batch(from + BATCH)
      end)
    )
  end
  batch(1)
end

local function delete_path_async(path, cb)
  if not path_exists(path) then
    cb(true)
    return
  end

  if cfg.get().delete_to_trash ~= false then
    if fn.has("win32") == 1 then
      recycle_async({ path }, function(errors)
        cb(errors[path] == nil, errors[path])
      end)
      return
    end

    local trash_cmds = { "gio", "trash-put", "trash" }
    local function try_trash(idx)
      if idx > #trash_cmds then
        remove_path_async(path, cb)
        return
      end
      local cmd = trash_cmds[idx]
      if fn.executable(cmd) == 1 then
        vim.system(
          { cmd, path },
          { text = true },
          vim.schedule_wrap(function(out)
            if out.code == 0 then
              cb(true)
            else
              try_trash(idx + 1)
            end
          end)
        )
      else
        try_trash(idx + 1)
      end
    end
    try_trash(1)
    return
  end

  remove_path_async(path, cb)
end

---Rename one path on disk with the full LSP + buffer handshake.
---@return boolean ok, string? err
local function rename_path(src, dest)
  local is_dir = fn.isdirectory(src) == 1
  local pair = { { old = src, new = dest, is_dir = is_dir } }
  fileops.will_rename(pair) -- lets servers update imports first
  fn.mkdir(tree.parent(dest), "p")
  if fn.rename(src, dest) ~= 0 then
    return false, "rename failed: " .. src .. " -> " .. dest
  end
  fileops.rename_buffers(pair)
  fileops.did_rename(pair)
  return true
end

---Run `step(item, cb)` for each item in order; `done(errors)` at the end.
local function run_sequence(items, step, done)
  local errors = {}
  local i = 0
  local function next_item()
    i = i + 1
    if i > #items then
      done(errors)
      return
    end
    step(items[i], function(ok, err)
      if not ok then
        errors[#errors + 1] = tostring(err)
      end
      next_item()
    end)
  end
  next_item()
end

---Delete every path (to the trash when configured).
---@param done fun(deleted: string[], errors: string[])
local function delete_paths_async(paths, done)
  local errors = {}
  local function finish()
    local deleted = vim.tbl_filter(function(p)
      return vim.uv.fs_lstat(p) == nil
    end, paths)
    done(deleted, errors)
  end
  if cfg.get().delete_to_trash ~= false and fn.has("win32") == 1 then
    recycle_async(paths, function(failed)
      errors = vim.tbl_values(failed)
      finish()
    end)
    return
  end
  run_sequence(paths, delete_path_async, function(failed)
    errors = failed
    finish()
  end)
end

---Undo entry that sends `paths` (created or copied items) to the trash.
local function push_trash_undo(label, paths)
  undo.push({
    label = label .. " (undo moves it to the trash)",
    revert = function(done)
      fileops.close_buffers(paths)
      delete_paths_async(paths, function(_, errors)
        done(#errors == 0, table.concat(errors, "\n"))
      end)
    end,
  })
end

---Undo entry that renames `moved` ({old, new} pairs) back, newest first.
local function push_rename_undo(label, moved)
  undo.push({
    label = label,
    revert = function(done)
      local errors = {}
      for i = #moved, 1, -1 do
        local m = moved[i]
        if vim.uv.fs_stat(m.old) then
          errors[#errors + 1] = "already exists: " .. m.old
        else
          local ok, err = rename_path(m.new, m.old)
          if not ok then
            errors[#errors + 1] = err
          end
        end
      end
      done(#errors == 0, table.concat(errors, "\n"))
    end,
  })
end

A._ops = {
  copy = function(...)
    return copy_path_async(...)
  end,
  delete_all = function(...)
    return delete_paths_async(...)
  end,
  rename = function(...)
    return rename_path(...)
  end,
  run_sequence = run_sequence,
  push_trash_undo = function(...)
    return push_trash_undo(...)
  end,
  push_rename_undo = function(...)
    return push_rename_undo(...)
  end,
}

local function move_paths(paths, dest_dir)
  paths = selected_paths(paths)
  dest_dir = tree.norm(dest_dir or "")
  if dest_dir == "" then
    return false, "missing destination folder"
  end

  local stat = vim.uv.fs_stat(dest_dir)
  if not stat or stat.type ~= "directory" then
    return false, "destination is not a directory: " .. dest_dir
  end

  -- Everything is checked before anything moves.
  local jobs, taken = {}, {}
  for _, src in ipairs(paths) do
    local dest = tree.join(dest_dir, fn.fnamemodify(src, ":t"))
    if dest == src then
      return false, "source is already in that folder: " .. src
    end
    if is_subpath(dest, src) then
      return false, "cannot move a folder into itself: " .. src
    end
    if vim.uv.fs_stat(dest) then
      return false, "destination already exists: " .. dest
    end
    if taken[dest] then
      return false, "two of the items are named " .. fn.fnamemodify(src, ":t")
    end
    taken[dest] = true
    jobs[#jobs + 1] = { old = src, new = dest }
  end

  local moved, failure = {}, nil
  for _, job in ipairs(jobs) do
    local ok, err = rename_path(job.old, job.new)
    if not ok then
      failure = err
      break
    end
    moved[#moved + 1] = job
  end

  -- Also after a failure: what did move can be moved back.
  if #moved > 0 then
    push_rename_undo(
      #moved == 1 and ("move " .. rel_to_root(moved[1].old) .. " → " .. rel_to_root(moved[1].new))
        or ("move " .. #moved .. " items"),
      moved
    )
  end
  if failure then
    return false, #moved > 0 and ("%s (%d of %d moved)"):format(failure, #moved, #jobs) or failure
  end
  return true, moved
end

function A.current_item()
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return nil
  end
  local row = api.nvim_win_get_cursor(S.win)[1] -- 1-based
  local idx = search_ui.item_index_from_line(row)
  if not idx then
    return nil
  end
  return S.items[idx]
end

---Float anchor on the row of `item` (inputs open on the row being edited).
local function anchor_for(item)
  if not item then
    return nil
  end
  for i, it in ipairs(S.items) do
    if it == item then
      return { row = search_ui.row_for_item(i), col = it._col_name or 0 }
    end
  end
end

function A.jump_to(path)
  for i, it in ipairs(S.items) do
    if it.path == path then
      pcall(api.nvim_win_set_cursor, S.win, { search_ui.line_for_item(i), 0 })
      return true
    end
  end
  return false
end

local function target_win()
  local function usable(w)
    if not (w and api.nvim_win_is_valid(w)) then
      return false
    end
    if w == S.win then
      return false
    end
    if api.nvim_win_get_config(w).relative ~= "" then
      return false
    end
    local buf = api.nvim_win_get_buf(w)
    if is_explorer_like_buffer(buf) then
      return false
    end
    if vim.bo[buf].buftype ~= "" then
      return false
    end
    if vim.wo[w].previewwindow then
      return false
    end
    return true
  end
  if S.prev_win and api.nvim_win_is_valid(S.prev_win) and usable(S.prev_win) then
    return S.prev_win
  end
  for _, w in ipairs(api.nvim_list_wins()) do
    if usable(w) then
      return w
    end
  end
end

-- Export so search.lua can use it for <CR> open-in-place
A.target_win = target_win

local function open_in(path, cmd)
  local tw = target_win()
  if tw then
    api.nvim_set_current_win(tw)
  else
    vim.cmd((cfg.get().side == "right" and "aboveleft" or "belowright") .. " vsplit")
    tw = api.nvim_get_current_win()
  end
  if tw and api.nvim_win_is_valid(tw) then
    S.prev_win = tw
  end
  vim.cmd(cmd .. " " .. fn.fnameescape(path))
end

function A.open_or_toggle()
  local item = A.current_item()
  if not item then
    return
  end
  if item.is_dir then
    tree.set_open(item, not item.is_open)
    render.render()
  else
    open_in(item.path, "edit")
    if S.win and api.nvim_win_is_valid(S.win) then
      vim.schedule(function()
        if S.win and api.nvim_win_is_valid(S.win) and A.current_item() == nil and #S.items > 0 then
          pcall(api.nvim_win_set_cursor, S.win, { search_ui.line_for_item(1), 0 })
        end
      end)
    end
    if cfg.get().auto_close then
      require("custom.explorer").close()
    end
  end
end

function A.close_dir()
  local item = A.current_item()
  if not item then
    return
  end
  if item.is_dir and item.is_open then
    tree.set_open(item, false)
    render.render()
    return
  end
  if item._nest_parent or (item._nested and item._nest_open) then
    A.toggle_nested()
    return
  end
  local par = tree.parent(item.path)
  if par == S.root then
    return
  end
  local parent_item = { path = par }
  for _, it in ipairs(S.items) do
    if it.is_dir and it.path == par then
      parent_item = it
    end
  end
  -- The row stays where it is, also when a compact one ("src/main/java")
  -- closes to its first folder, so the cursor does too.
  A.jump_to(par)
  tree.set_open(parent_item, false)
  render.render()
end

function A.go_up()
  local up = tree.parent(S.root)
  if up == S.root then
    vim.notify("[explorer] already at the top: " .. S.root, vim.log.levels.INFO)
    return
  end
  local old = S.root
  -- switch_root restarts the watcher, records the recent root, refreshes the
  -- git repo cache, winbar and accent.  Keep the old root expanded.
  require("custom.explorer").switch_root(up, { keep_open_dirs = true, browse = true, remember = true })
  S.open_dirs[old] = true
  S._reveal_target = old -- the folder just left, once the new tree is built
  render.render()
  git.fetch()
end

---The folder a row stands for: itself, or the one a file is in.
local function folder_of(item)
  if not item then
    return S.root
  end
  return item.is_dir and item.path or tree.parent(item.path)
end

---Make the folder under the cursor the root (`-` goes back up).
function A.root_here()
  local item = A.current_item()
  local dir = folder_of(item)
  if dir == S.root then
    return
  end
  local keep = item and not item.is_dir and item.path or nil
  require("custom.explorer").switch_root(dir, { keep_open_dirs = true, browse = true, remember = true })
  S._reveal_target = keep
  render.render()
  git.fetch()
end

---Put focus in an editor window, for a picker that opens files from there.
local function leave_for_editor()
  local win = target_win()
  if win then
    api.nvim_set_current_win(win)
  end
end

---Go to the file being edited, wherever in the tree it is.
function A.go_to_open_file()
  local win = target_win()
  local name = win and api.nvim_buf_get_name(api.nvim_win_get_buf(win)) or ""
  if name == "" then
    vim.notify("[explorer] no file is open", vim.log.levels.INFO)
    return
  end
  require("custom.explorer").reveal(name)
end

---Back to where the explorer was opened: the project as root, no filter, no
---changes view, the cursor on the open file.  Folders opened inside the
---project stay open; the ones opened on the way out are forgotten.
function A.reset_view()
  local home = S.home_root
  if not (home and fn.isdirectory(home) == 1) then
    return
  end
  if S.filter and S.filter ~= "" then
    require("custom.explorer.search").clear()
  end
  S.view = nil
  for path in pairs(S.open_dirs) do
    if path == home or not tree.within(path, home) then
      S.open_dirs[path] = nil
    end
  end
  require("custom.explorer").switch_root(home, { keep_open_dirs = true, remember = true })
  local win = target_win()
  local name = win and api.nvim_buf_get_name(api.nvim_win_get_buf(win)) or ""
  local open_file = name ~= "" and tree.norm(fn.fnamemodify(name, ":p")) or nil
  if open_file and tree.within(open_file, home) and path_exists(open_file) then
    S.active_buf_path = open_file
    local dir = tree.parent(open_file)
    while dir ~= home and tree.within(dir, home) do
      S.open_dirs[dir] = true
      dir = tree.parent(dir)
    end
    S._reveal_target = open_file
  elseif S.win and api.nvim_win_is_valid(S.win) then
    pcall(api.nvim_win_set_cursor, S.win, { 1, 0 })
  end
  require("custom.explorer.win").render_winbar()
  render.render()
  git.fetch()
end

---Unfold or fold a file's companions; on a folder, open or close it.
function A.toggle_nested()
  local item = A.current_item()
  if not item then
    return
  end
  if item.is_dir then
    A.open_or_toggle()
    return
  end
  local parent = item._nest_parent or (item._nested and item.path)
  if not parent then
    return
  end
  S.open_nests[parent] = not S.open_nests[parent] or nil
  A.jump_to(parent)
  render.render()
end

---Compare two files side by side in a new tab: the two marked ones, or the
---one picked first and the one under the cursor.
function A.compare()
  local item = A.current_item()
  local marked = vim.tbl_filter(function(path)
    return fn.isdirectory(path) == 0
  end, vim.tbl_keys(S.marks))
  local left, right
  if #marked == 2 then
    table.sort(marked)
    left, right = marked[1], marked[2]
  elseif not item or item.is_dir then
    vim.notify("[explorer] compare: put the cursor on a file", vim.log.levels.INFO)
    return
  elseif not S.compare_path or S.compare_path == item.path or not path_exists(S.compare_path) then
    -- The same file again: changed your mind.
    S.compare_path = S.compare_path ~= item.path and item.path or nil
    require("custom.explorer.gutter").paint()
    if S.compare_path then
      vim.notify("[explorer] compare " .. item.name .. " with… (same key on the other file)", vim.log.levels.INFO)
    end
    return
  else
    left, right = S.compare_path, item.path
  end
  S.compare_path = nil
  marks.clear()
  leave_for_editor()
  vim.cmd("tabedit " .. fn.fnameescape(left))
  vim.cmd("rightbelow vertical diffsplit " .. fn.fnameescape(right))
end

---What is not written yet, the file under the cursor first.
function A.unsaved()
  local item = A.current_item()
  local at = { item and item.path }
  for _, companion in ipairs(item and item._companions or {}) do
    at[#at + 1] = companion.path
  end
  require("custom.explorer.unsaved").open(at)
end

---Versions of the file kept by the editor itself, with or without Git.
function A.local_history()
  local item = A.current_item()
  if not item or item.is_dir then
    return
  end
  leave_for_editor()
  require("ported.history").file({ path = item.path })
end

function A.open_external()
  local item = A.current_item()
  if not item then
    return
  end
  local _, err = vim.ui.open(item.path)
  if err then
    vim.notify("[explorer] " .. err, vim.log.levels.ERROR)
  end
end

---Show the item, selected where the system can, in its file manager.
function A.show_in_files()
  local item = A.current_item()
  local path = item and item.path or S.root
  if fn.has("win32") == 1 then
    -- One argument, backslashes, and an exit code that says nothing.
    vim.system({ "explorer.exe", "/select," .. path:gsub("/", "\\") }, { detach = true })
  elseif fn.has("mac") == 1 then
    vim.system({ "open", "-R", path }, { detach = true })
  else
    vim.ui.open(tree.parent(path))
  end
end

function A.grep_folder()
  local dir = folder_of(A.current_item())
  local ok, builtin = pcall(function()
    require("custom.loader").load("plugins.telescope", { trigger = "explorer" })
    return require("telescope.builtin")
  end)
  if not ok then
    vim.notify("[explorer] searching a folder needs telescope.nvim", vim.log.levels.WARN)
    return
  end
  leave_for_editor()
  builtin.live_grep({ search_dirs = { dir }, prompt_title = "Search in " .. (rel_to_root(dir) ~= "" and rel_to_root(dir) or fn.fnamemodify(dir, ":t")) })
end

function A.terminal_here()
  local dir = folder_of(A.current_item())
  leave_for_editor()
  require("custom.terminal_manager").open_at(dir)
end

function A.collapse_all()
  S.open_dirs = {}
  render.render()
end

-- FIX: was synchronous uv.fs_scandir in a tight loop — blocked the main
-- thread on large directory trees.  Now uses async fs_scandir with a
-- recursive continuation so Neovim stays responsive throughout.
-- Never auto-expanded: huge, generated, or tool-internal folders. They can
-- still be opened by hand.
local EXPAND_SKIP = {
  [".git"] = true,
  node_modules = true,
  vendor = true,
  dist = true,
  build = true,
  target = true,
  __pycache__ = true,
  [".venv"] = true,
  venv = true,
}

function A.expand_all(max_depth)
  max_depth = max_depth or 1
  -- Adds to the folders already open instead of replacing them.
  local show_hidden = cfg.get().show_hidden

  local function expand_async(path, depth, done)
    if depth > max_depth then
      done()
      return
    end
    vim.uv.fs_scandir(
      path,
      vim.schedule_wrap(function(err, handle)
        if err or not handle then
          done()
          return
        end
        local subdirs = {}
        while true do
          local name, t = vim.uv.fs_scandir_next(handle)
          if not name then
            break
          end
          local hidden = name:sub(1, 1) == "." and not show_hidden
          if t == "directory" and not hidden and not EXPAND_SKIP[name] then
            local abs = tree.join(path, name)
            S.open_dirs[abs] = true
            subdirs[#subdirs + 1] = abs
          end
        end
        -- Process subdirectories sequentially to avoid stack overflow on
        -- deeply nested trees and to keep the I/O observable.
        local i = 0
        local function next_dir()
          i = i + 1
          if i > #subdirs then
            done()
          else
            expand_async(subdirs[i], depth + 1, next_dir)
          end
        end
        next_dir()
      end)
    )
  end

  expand_async(S.root, 1, function()
    render.render()
  end)
end

function A.vsplit()
  local i = A.current_item()
  if i and not i.is_dir then
    open_in(i.path, "vsplit")
  end
end
function A.split()
  local i = A.current_item()
  if i and not i.is_dir then
    open_in(i.path, "split")
  end
end
function A.tab_open()
  local i = A.current_item()
  if i and not i.is_dir then
    open_in(i.path, "tabedit")
  end
end

function A.add()
  local item = A.current_item()
  local dir = item and (item.is_dir and item.path or tree.parent(item.path)) or S.root
  local default = rel_to_root(dir)
  if default ~= "" then
    default = default .. "/"
  end
  ui.rooted_path_input({
    title = " New ",
    prompt = "",
    root = S.root,
    default = default,
    footer = " end with / for a folder ",
    anchor = anchor_for(item),
  }, function(name)
    if not name or name == "" then
      return
    end
    -- Check for trailing slash BEFORE tree.norm strips it —
    -- that's what signals "the user wants a directory".
    local is_dir = vim.endswith(name, "/")
    name = tree.norm(name)
    if name == "" then
      return
    end
    -- Never touch an existing entry: io.open(…, "w") would empty a file.
    if path_exists(name) then
      vim.notify("[explorer] already exists: " .. name, vim.log.levels.ERROR)
      return
    end
    local created = { { path = name, is_dir = is_dir } }
    fileops.will_create(created)
    if is_dir then
      if fn.mkdir(name, "p") == 0 then
        vim.notify("[explorer] failed to create directory: " .. name, vim.log.levels.ERROR)
        return
      end
    else
      fn.mkdir(tree.parent(name), "p")
      local f = io.open(name, "w")
      if not f then
        vim.notify("[explorer] failed to create file: " .. name, vim.log.levels.ERROR)
        return
      end
      f:close()
    end
    fileops.did_create(created)
    push_trash_undo("create " .. rel_to_root(name), { name })
    A.refresh()
    vim.schedule(function()
      require("custom.explorer").reveal(name)
    end)
  end)
end

function A.delete()
  local item = A.current_item()
  marks.prune()
  local mc = marks.count()

  local paths
  if mc > 0 then
    paths = vim.tbl_keys(require("custom.explorer.state").marks)
  elseif item then
    paths = { item.path }
  else
    return
  end
  paths = selected_paths(paths)
  if #paths == 0 then
    return
  end

  local label = mc > 0 and (mc .. " marked item" .. (mc == 1 and "" or "s"))
    or (fn.fnamemodify(paths[1], ":t") .. (item and item.is_dir and "/" or ""))

  ui.confirm({
    prompt = "Delete " .. label,
    title = " Delete Confirmation ",
    footer = " y delete   <Esc> cancel ",
    danger = true,
  }, function(confirmed)
    if not confirmed then
      return
    end

    -- LSP first (servers may want to edit references), then close buffers
    -- so a later :w cannot recreate a deleted file.
    fileops.will_delete(paths)
    local kept = fileops.close_buffers(paths)
    if #kept > 0 then
      vim.notify(
        "[explorer] left open (unsaved changes):\n" .. table.concat(kept, "\n"),
        vim.log.levels.WARN
      )
    end

    local was_dir = {}
    for _, p in ipairs(paths) do
      was_dir[p] = fn.isdirectory(p) == 1
    end
    delete_paths_async(paths, function(deleted, errors)
      if #errors > 0 then
        vim.notify("[explorer] errors during deletion:\n" .. table.concat(errors, "\n"), vim.log.levels.ERROR)
      end
      if #deleted > 0 then
        fileops.did_delete(vim.tbl_map(function(p)
          return { path = p, is_dir = was_dir[p] }
        end, deleted))
      end
      marks.clear()
      A.refresh()
    end)
  end)
end

function A.rename()
  local item = A.current_item()
  if not item then
    return
  end
  ui.rooted_path_input({
    title = " Rename ",
    prompt = "",
    root = S.root,
    default = item.path,
    anchor = anchor_for(item),
    select_stem = not item.is_dir,
  }, function(dest)
    if not dest or dest == "" or dest == item.path then
      return
    end
    dest = tree.norm(dest)
    if vim.uv.fs_stat(dest) then
      vim.notify("[explorer] rename target already exists: " .. dest, vim.log.levels.ERROR)
      return
    end
    if item.is_dir and is_subpath(dest, item.path) then
      vim.notify("[explorer] cannot move a folder into itself: " .. item.path, vim.log.levels.ERROR)
      return
    end
    local ok, err = rename_path(item.path, dest)
    if not ok then
      vim.notify("[explorer] " .. err, vim.log.levels.ERROR)
      return
    end
    marks.replace(item.path, dest)
    push_rename_undo("rename " .. rel_to_root(item.path) .. " → " .. rel_to_root(dest), {
      { old = item.path, new = dest },
    })
    A.refresh()
    vim.schedule(function()
      require("custom.explorer").reveal(dest)
    end)
  end)
end

A._move_paths = move_paths

function A.move()
  local item = A.current_item()
  marks.prune()
  local mc = marks.count()

  -- Marked items, or the item under the cursor (file or directory).
  local paths
  if mc > 0 then
    paths = vim.tbl_keys(S.marks)
  elseif item then
    paths = { item.path }
  else
    return
  end
  paths = selected_paths(paths)
  if #paths == 0 then
    return
  end

  move_picker.open({
    start_dir = #paths == 1 and tree.parent(paths[1]) or S.root,
    on_confirm = function(dest_dir)
      local ok, result = move_paths(paths, dest_dir)
      if not ok then
        vim.notify("[explorer] " .. tostring(result), vim.log.levels.ERROR)
        A.refresh()
        return
      end
      marks.clear()
      A.refresh()
      local last = result[#result]
      if last then
        vim.schedule(function()
          require("custom.explorer").reveal(last.new)
        end)
      end
      vim.notify("[explorer] moved " .. #result .. " item" .. (#result == 1 and "" or "s"), vim.log.levels.INFO)
    end,
  })
end

function A.copy()
  local item = A.current_item()
  local paths = marks.selection(item)
  paths = selected_paths(paths)
  if #paths == 0 then
    return
  end
  if #paths == 1 then
    ui.rooted_path_input({
      title = " Copy to ",
      prompt = "",
      root = S.root,
      default = paths[1],
      anchor = anchor_for(item),
      select_stem = item and not item.is_dir,
    }, function(dest)
      if not dest or dest == "" or dest == paths[1] then
        return
      end
      dest = tree.norm(dest)
      copy_path_async(paths[1], dest, function(ok, err)
        if not ok then
          vim.notify("[explorer] copy failed: " .. tostring(err), vim.log.levels.ERROR)
        else
          push_trash_undo("copy → " .. rel_to_root(dest), { dest })
          A.refresh()
        end
      end)
    end)
  else
    ui.rooted_path_input({
      title = " Copy " .. #paths .. " items to ",
      prompt = "",
      root = S.root,
      default = "",
      anchor = anchor_for(item),
    }, function(dest)
      if not dest or dest == "" then
        return
      end
      dest = tree.norm(dest)
      fn.mkdir(dest, "p")

      local pending = #paths
      local errors = {}
      local copied = {}
      local function check_done()
        pending = pending - 1
        if pending == 0 then
          if #errors > 0 then
            vim.notify("[explorer] copy errors:\n" .. table.concat(errors, "\n"), vim.log.levels.ERROR)
          end
          if #copied > 0 then
            push_trash_undo("copy " .. #copied .. " items → " .. rel_to_root(dest), copied)
          end
          marks.clear()
          A.refresh()
        end
      end

      for _, p in ipairs(paths) do
        local target = tree.join(dest, fn.fnamemodify(p, ":t"))
        copy_path_async(p, target, function(ok, err)
          if ok then
            copied[#copied + 1] = target
          else
            errors[#errors + 1] = tostring(err or ("failed to copy " .. p))
          end
          check_done()
        end)
      end
    end)
  end
end

-- ── File clipboard ────────────────────────────────────────────────────────

local function pick_up(mode)
  local paths = selected_paths(marks.selection(A.current_item()))
  if #paths == 0 then
    return
  end
  clipboard.set(mode, paths)
  marks.clear()
  local what = #paths == 1 and fn.fnamemodify(paths[1], ":t") or (#paths .. " items")
  local key = require("custom.explorer.win").keys_for("clip_paste")[1]
  vim.notify(("[explorer] %s %s%s"):format(mode, what, key and (" · " .. key .. " pastes") or ""), vim.log.levels.INFO)
end

function A.clip_cut()
  pick_up("cut")
end

function A.clip_copy()
  pick_up("copy")
end

---Paste into the folder under the cursor (a file's row: the folder it is in).
function A.clip_paste()
  local held = clipboard.get()
  if not held then
    vim.notify("[explorer] nothing to paste", vim.log.levels.INFO)
    return
  end
  local dir = folder_of(A.current_item())

  local function show(path)
    A.refresh()
    if path then
      vim.schedule(function()
        -- Not when the root has changed since: revealing would change it back.
        if S.root and tree.within(path, S.root) then
          require("custom.explorer").reveal(path)
        end
      end)
    end
  end

  if held.mode == "cut" then
    local ok, result = move_paths(held.paths, dir)
    if not ok then
      vim.notify("[explorer] " .. tostring(result), vim.log.levels.ERROR)
      show()
      return
    end
    clipboard.clear()
    show(result[#result] and result[#result].new)
    return
  end

  local jobs, taken = {}, {}
  for _, src in ipairs(held.paths) do
    local is_dir = fn.isdirectory(src) == 1
    local dest = clipboard.free_path(dir, fn.fnamemodify(src, ":t"), is_dir, taken)
    taken[dest] = true
    jobs[#jobs + 1] = { src = src, dest = dest }
  end
  local copied = {}
  run_sequence(jobs, function(job, cb)
    copy_path_async(job.src, job.dest, function(ok, err)
      if ok then
        copied[#copied + 1] = job.dest
      end
      cb(ok, err)
    end)
  end, function(errors)
    if #errors > 0 then
      vim.notify("[explorer] paste errors:\n" .. table.concat(errors, "\n"), vim.log.levels.ERROR)
    end
    if #copied > 0 then
      push_trash_undo("paste " .. (#copied == 1 and rel_to_root(copied[1]) or (#copied .. " items")), copied)
    end
    show(copied[#copied])
  end)
end

function A.toggle_mark()
  local item = A.current_item()
  if not item then
    return
  end
  marks.toggle(item)
  -- Advance to the next item; item lines are offset by the header rows.
  local row = api.nvim_win_get_cursor(S.win)[1]
  local last_line = search_ui.line_for_item(#S.items)
  pcall(api.nvim_win_set_cursor, S.win, { math.min(row + 1, last_line), 0 })
end

function A.clear_filter()
  require("custom.explorer.search").clear()
end

local function git_op(item, args_fn, msg)
  local paths = marks.selection(item)
  paths = selected_paths(paths)
  if #paths == 0 then
    return
  end
  vim.system(vim.list_extend({ "git", "-C", S.root }, args_fn(paths)), { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        vim.notify("[explorer] git error:\n" .. (out.stderr or ""), vim.log.levels.ERROR)
      else
        if msg then
          vim.notify("[explorer] " .. msg, vim.log.levels.INFO)
        end
        marks.clear()
        S.scan_cache = {}
        git.fetch()
        render.render()
      end
    end)
  end)
end

function A.git_stage()
  git_op(A.current_item(), function(p)
    return vim.list_extend({ "add", "--" }, p)
  end, "staged")
end

-- Destructive, so the user picks an explicitly labelled action; there is no
-- default that discards work.  Note `git restore --staged` alone only
-- unstages; discarding staged edits needs --staged --worktree.
function A.git_restore()
  local item = A.current_item()
  local paths = selected_paths(marks.selection(item))
  if #paths == 0 then
    return
  end
  local target = #paths == 1 and rel_to_root(paths[1]) or (#paths .. " items")

  local choices = {
    {
      label = "Unstage only (keep changes in the working tree)",
      args = { "restore", "--staged" },
      msg = "unstaged",
    },
    {
      label = "Discard unstaged changes (cannot be undone)",
      args = { "restore", "--worktree" },
      msg = "discarded unstaged changes",
    },
    {
      label = "Discard staged AND unstaged changes (cannot be undone)",
      args = { "restore", "--staged", "--worktree" },
      msg = "discarded all changes",
    },
  }

  vim.ui.select(choices, {
    prompt = "Git restore " .. target,
    format_item = function(c)
      return c.label
    end,
  }, function(choice)
    if not choice then
      return
    end
    git_op(item, function(p)
      local a = vim.deepcopy(choice.args)
      a[#a + 1] = "--"
      return vim.list_extend(a, p)
    end, choice.msg)
  end)
end

function A.file_info()
  local item = A.current_item()
  if not item then
    return
  end
  ui.file_info(item)
end

function A.toggle_hidden()
  -- cfg.get() may return a shallow copy; write to the authoritative source
  local c = cfg.current or cfg.defaults
  c.show_hidden = not c.show_hidden
  S.scan_cache = {}
  render.render()
end

---Toggle the view that lists only files with git changes.
function A.toggle_changes_view()
  S.view = S.view ~= "changes" and "changes" or nil
  if S.view == "changes" then
    git.fetch()
  end
  render.render()
end

---Cycle the sort mode (name → type → modified → size).
function A.cycle_sort()
  local modes = tree.SORT_MODES
  local cur = tree.sort_mode()
  local next_mode = modes[1]
  for i, m in ipairs(modes) do
    if m == cur then
      next_mode = modes[i % #modes + 1]
    end
  end
  S.sort_mode = next_mode
  S.scan_cache = {} -- listings are cached already sorted
  render.render()
  vim.notify("[explorer] sort: " .. next_mode, vim.log.levels.INFO)
end

function A.toggle_width()
  require("custom.explorer.win").toggle_width()
end

function A.copy_path()
  local item = A.current_item()
  if not item then
    return
  end
  local p = item.path
  vim.ui.select({
    { label = "Absolute", val = p },
    { label = "Relative to CWD", val = fn.fnamemodify(p, ":.") },
    { label = "Home-relative", val = fn.fnamemodify(p, ":~") },
    { label = "Filename", val = fn.fnamemodify(p, ":t") },
    { label = "Stem (no ext)", val = fn.fnamemodify(p, ":t:r") },
  }, {
    prompt = "Copy path:",
    format_item = function(o)
      return ("%-20s  %s"):format(o.label, o.val)
    end,
  }, function(choice)
    if not choice then
      return
    end
    fn.setreg("+", choice.val)
    fn.setreg('"', choice.val)
    vim.notify("[explorer] " .. choice.val, vim.log.levels.INFO)
  end)
end

---Undo the most recent rename / move / copy / create (asks first).
function A.undo()
  local entry = undo.peek()
  if not entry then
    vim.notify("[explorer] nothing to undo", vim.log.levels.INFO)
    return
  end
  ui.confirm({ title = " Undo ", prompt = "Undo " .. entry.label .. "?" }, function(yes)
    if not yes or undo.peek() ~= entry then
      return
    end
    undo.pop()
    entry.revert(function(ok, err)
      if ok then
        vim.notify("[explorer] undone: " .. entry.label, vim.log.levels.INFO)
      else
        vim.notify("[explorer] undo failed: " .. tostring(err), vim.log.levels.ERROR)
      end
      A.refresh()
    end)
  end)
end

function A.refresh()
  S.scan_cache = {}
  require("custom.explorer.index").invalidate(S.root)
  marks.prune()
  git.fetch()
  render.render()
end

function A.add_project()
  local root = S.root
  if not root or root == "" then
    return
  end
  if store.is_pinned(root) then
    vim.notify("[explorer] project already pinned: " .. fn.fnamemodify(root, ":~"), vim.log.levels.INFO)
    return
  end
  store.add_pinned(root)
  vim.notify("[explorer] pinned project: " .. fn.fnamemodify(root, ":~"), vim.log.levels.INFO)
end

function A.show_help()
  ui.help()
end

return A
