--- Older versions of every file, with git or without: the one place this
--- configuration keeps them.
---
--- A copy is kept when a file is opened, before and after a save, and before
--- this configuration deletes it; outside home, only the newest save. Each
--- save is named by the hash its undo file holds (`uhash`), so the undo file
--- is a cache rebuilt from here when another program changes the file
--- (`outside.bridge`). A project's snapshots, keeps, undos and put backs are
--- versions too, under its folder's path and a "/" (`outside.store`).
--- `;zh` lists this file's versions, `;zH` the project's files, deleted ones
--- too. <CR> fills the buffer and writes nothing.
---
--- Not a backup: the copies are on the same disk.
local rules = require("ported.history.rules")
local store = require("ported.history.store")

local M = {}
--- What a live edit of this file must not forget: lua/live/swap.lua.
M._keep = { "seen" }

M.home = vim.uv.fs_realpath(vim.uv.os_homedir() or "/") or "/"
M.MAX_BYTES = rules.MAX_BYTES
--- Seconds since its last change before a file's size and time are trusted.
M.REST = 1
--- What one folder about to be deleted may take.
M.MAX_FILES, M.MAX_FOLDER_BYTES = 2000, 64 * 1024 * 1024
M.SWEEP_AFTER, M.SWEEP_EVERY = 60000, 86400

local notify = require("ported.errors").notifier("History")

--- Path -> the file on disk last copied, as size and time.
local seen = {} ---@type table<string, string>

local function in_store(path)
  return path == store.directory or vim.startswith(path, store.directory .. "/")
end

--- What a file outside home is kept for: the text its undo file was
--- written for, so another program's edit can still be undone.
local NEWEST_WHY = { save = true, outside = true }

--- `path` with links followed, and its class (`history.rules.class`), when
--- it may be copied.
--- @return string|nil, "full"|"newest"|nil
local function allowed(path)
  local real = vim.uv.fs_realpath(path)
  if not real or in_store(real) then return nil end
  local class = rules.class(real, M.home)
  if not class then return nil end
  return real, class
end

--- Copy one file. 1 when a version was added; else 0.
local function keep_file(path, why, extra)
  local real, class = allowed(path)
  if class == "newest" then
    if not NEWEST_WHY[why] then return 0 end
    extra = vim.tbl_extend("force", extra or {}, { class = "newest" })
  end
  local stat = real and vim.uv.fs_stat(real)
  if not real or not stat or stat.type ~= "file" or stat.size > M.MAX_BYTES then return 0, stat end
  local mark = ("%d:%d:%d:%d"):format(stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec)
  if seen[real] == mark then return 0, stat end
  local text = store.slurp(real)
  if not text then return 0, stat end
  local added = store.add(real, text, why, nil, extra)
  -- A file changed just now may change again in the same tick of its clock,
  -- at the same size: it is read again until it has rested.
  seen[real] = os.time() - stat.mtime.sec > M.REST and mark or nil
  return added and 1 or 0, stat
end

local function keep_folder(folder, why)
  local added, files, bytes = 0, 0, 0
  local full = false
  local function walk(directory)
    for name, kind in vim.fs.dir(directory) do
      local path = directory .. "/" .. name
      if full then return end
      if kind == "directory" and select(2, allowed(path)) == "full" then
        walk(path)
      elseif kind == "file" then
        local one, stat = keep_file(path, why)
        if one == 1 and stat then added, files, bytes = added + 1, files + 1, bytes + stat.size end
        full = files >= M.MAX_FILES or bytes >= M.MAX_FOLDER_BYTES
      end
    end
  end
  walk(folder)
  if full then notify("too much to copy: only part of " .. vim.fs.basename(folder) .. " was kept", vim.log.levels.WARN) end
  return added
end

--- Copy `path` as it is on disk: a file, or a folder and what is in it.
--- @param extra table|nil  what the version says beside its text: `history.store.EXTRA`
--- @return integer added
function M.keep(path, why, extra)
  local real = allowed(path)
  local stat = real and vim.uv.fs_stat(real)
  if not real or not stat then return 0 end
  if stat.type == "directory" then return keep_folder(real, why) end
  return (keep_file(real, why, extra))
end

local function keep_quietly(path, why, extra)
  require("ported.core.safe").call("File history failed", M.keep, path, why, extra)
end

--- The hash `buffer`'s undo file was just written for, read from its
--- header: Neovim writes the undo file before BufWritePost. Nil when there
--- is none, or it is older than the file (persistent undo deferred).
--- @return string|nil
function M.undo_hash(buffer, path)
  if not vim.bo[buffer].undofile or vim.o.undodir:find(",") then return nil end
  local name = vim.fn.undofile(path)
  local undo, file = vim.uv.fs_stat(name), vim.uv.fs_stat(path)
  if not undo or not file or undo.mtime.sec < file.mtime.sec
    or (undo.mtime.sec == file.mtime.sec and undo.mtime.nsec < file.mtime.nsec) then
    return nil
  end
  local undofile = require("ported.history.undofile")
  local fd = vim.uv.fs_open(name, "r", 0)
  if not fd then return nil end
  local bytes = vim.uv.fs_read(fd, undofile.HEADER_BYTES, 0)
  vim.uv.fs_close(fd)
  local header = undofile.header(bytes)
  return header and header.hash
end

local function lines_of(text, buffer)
  local encoding = vim.bo[buffer].fileencoding
  if encoding ~= "" and encoding ~= "utf-8" then text = vim.fn.iconv(text, encoding, "utf-8") end
  if vim.bo[buffer].fileformat == "dos" then text = text:gsub("\r\n", "\n") end
  return vim.split((text:gsub("\n$", "")), "\n", { plain = true })
end

--- Make `path` what it was. A file that is gone is written again; one that is
--- there has its buffer filled, unsaved, so `u` takes it back.
--- @return boolean ok, string|nil why
function M.restore(path, version)
  local text = store.read(version.hash)
  if not text then return false, "this version cannot be read any more" end
  if not vim.uv.fs_lstat(path) then
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    -- "wx": never over a file that came back meanwhile.
    local fd, why = vim.uv.fs_open(path, "wx", tonumber("644", 8))
    if not fd then return false, why end
    local wrote, failed = vim.uv.fs_write(fd, text)
    vim.uv.fs_close(fd)
    if wrote ~= #text then return false, failed or "the disk is full" end
    if text:find("%z") then return true end
    require("ported.finder").jump({ path = path }, "edit")
    return true
  end
  if text:find("%z") then return false, "a binary file is put back only where it is gone: move this one first" end
  M.keep(path, "restore")
  local buffer = vim.fn.bufadd(path)
  require("ported.finder").jump({ path = path, buffer = vim.api.nvim_buf_is_loaded(buffer) and buffer or nil }, "edit")
  buffer = vim.api.nvim_get_current_buf()
  if not vim.bo[buffer].modifiable then return false, "this buffer cannot be changed" end
  -- Writing 'undolevels' ends the undo step: one `u` takes back this alone.
  vim.bo[buffer].undolevels = vim.bo[buffer].undolevels
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines_of(text, buffer))
  return true
end

local function current_text(path)
  -- By name, not bufnr(): that reads a path as a pattern.
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buffer) and vim.api.nvim_buf_get_name(buffer) == path then
      return table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), "\n") .. "\n"
    end
  end
  return store.slurp(path) or ""
end

local function preview(path, version)
  local text = store.read(version.hash)
  if not text then return { lines = { "this version cannot be read any more" } } end
  if text:find("%z") then return { lines = { "binary" } } end
  local now = current_text(path)
  -- What restoring would do to the file as it is.
  local diff = vim.text.diff(now, text:gsub("\r\n", "\n"), { result_type = "unified", ctxlen = 3 }) --[[@as string]]
  if diff == "" then return { lines = { "the same as now" } } end
  return { lines = vim.split(diff, "\n", { plain = true, trimempty = true }), filetype = "diff", key = "history:" .. version.hash }
end

local function ago(time) return require("ported.ui.format").relative_time(math.max(0, os.time() - time)) end

--- `;zh`: this file's versions, newest first.
--- @param opts table|nil  { path, query }
function M.file(opts)
  opts = opts or {}
  local path = opts.path or vim.api.nvim_buf_get_name(0)
  if path == "" then return notify("this buffer is not a file") end
  path = vim.uv.fs_realpath(path) or path
  local items, versions = {}, store.versions(path)
  for index = #versions, 1, -1 do
    local version = versions[index]
    items[#items + 1] = {
      label = os.date("%Y-%m-%d %H:%M:%S", version.time),
      detail = ("%s · %s · %s"):format(ago(version.time), version.why, require("ported.ui.format").bytes(version.size)),
      version = version,
    }
  end
  return require("ported.finder").open(items, {
    name = "FinderHistory",
    title = require("ported.ui.title")("history", vim.fs.basename(path)),
    prompt = "version",
    query = opts.query,
    empty = "no versions of this file yet",
    select_hint = "bring back",
    on_select = function(item)
      vim.schedule(function()
        local ok, why = M.restore(path, item.version)
        if not ok then notify(why or "not restored", vim.log.levels.WARN) end
      end)
    end,
    preview = function(item) return item and preview(path, item.version) end,
    reopen = function(query) return M.file({ path = path, query = query }) end,
  })
end

--- `;zH`: the project's files that have versions, deleted ones first.
--- @param opts table|nil  { root, query }
function M.project(opts)
  opts = opts or {}
  local root = vim.fs.normalize(opts.root or require("ported.finder").root())
  root = vim.uv.fs_realpath(root) or root
  local items = {}
  for path, versions in pairs(store.all()) do
    -- A path ending in "/" is a project's record of snapshots, not a file.
    if vim.startswith(path, root .. "/") and path:sub(-1) ~= "/" and #versions > 0 then
      local gone = not vim.uv.fs_lstat(path)
      local newest = versions[#versions].time
      items[#items + 1] = {
        label = path:sub(#root + 2), label_kind = "path", path = path, gone = gone, newest = newest,
        detail = ("%s%s · %s"):format(gone and "deleted · " or "", require("ported.ui.format").plural(#versions, "version"), ago(newest)),
      }
    end
  end
  table.sort(items, function(a, b)
    if a.gone ~= b.gone then return a.gone end
    if a.newest ~= b.newest then return a.newest > b.newest end
    return a.path < b.path
  end)
  return require("ported.finder").open(items, {
    name = "FinderHistoryProject",
    title = require("ported.ui.title")("history", vim.fs.basename(root)),
    prompt = "file",
    query = opts.query,
    empty = "no versions of files here yet",
    select_hint = "versions",
    on_select = function(item) vim.schedule(function() M.file({ path = item.path }) end) end,
    preview = function(item)
      local versions = item and store.versions(item.path)
      return versions and versions[1] and preview(item.path, versions[#versions])
    end,
    reopen = function(query) return M.project({ root = root, query = query }) end,
  })
end

--- Forget every version of `path`, after asking.
function M.purge(path)
  path = path ~= "" and vim.fn.fnamemodify(path, ":p") or vim.api.nvim_buf_get_name(0)
  path = vim.uv.fs_realpath(path) or path
  local count = #store.versions(path)
  if count == 0 then return notify("no versions of this file") end
  local question = ("forget %s of %s? they cannot be got back"):format(require("ported.ui.format").plural(count, "version"), vim.fs.basename(path))
  require("ported.ui.prompt").select({ "forget", "keep" }, { prompt = question }, function(choice)
    if choice ~= "forget" then return end
    store.purge(path)
    seen[path] = nil
    notify("forgotten: " .. vim.fs.basename(path))
  end)
end

--- Whether an undo file's name (its file's path, every "/" written "%") can
--- name a file that is there. A "%" may be the name's own, so each one is
--- tried both ways; a "/" only where the folder before it exists.
local function names_a_file(name)
  local parts = vim.split(name, "%", { plain = true })
  local function try(index, path)
    if index > #parts then return vim.uv.fs_stat(path) ~= nil end
    local part = parts[index]
    -- As a folder: the path so far must be one.
    local folder = path == "" and "/" or path
    local stat = vim.uv.fs_stat(folder)
    if stat and stat.type == "directory" and try(index + 1, (path == "/" and "" or path) .. "/" .. part) then return true end
    -- As the name's own "%".
    return index > 1 and path ~= "" and try(index + 1, path .. "%" .. part)
  end
  -- The name starts with "%": the root.
  return parts[1] == "" and try(2, "") or false
end

--- Remove undo files older than `rules.MAX_AGE` whose file is gone: no
--- version or undo there can come back by `u` once the file is gone, and
--- file history keeps its text. Only with one 'undodir'.
--- @param now integer
function M.sweep_undo(now)
  if vim.o.undodir:find(",") then return end
  local folder = vim.fs.dirname(vim.fn.undofile("/x"))
  for name, kind in vim.fs.dir(folder) do
    local path = folder .. "/" .. name
    local stat = kind == "file" and vim.uv.fs_stat(path)
    if stat and now - stat.mtime.sec > rules.MAX_AGE and not names_a_file(name) then vim.uv.fs_unlink(path) end
  end
end

--- Once a day, a little at a time.
function M.sweep()
  local marker = store.directory .. "/swept"
  local stat = vim.uv.fs_stat(marker)
  if not vim.uv.fs_stat(store.directory) or (stat and os.time() - stat.mtime.sec < M.SWEEP_EVERY) then return end
  -- Before the work: another editor then leaves it to this one.
  vim.fn.writefile({}, marker)
  local thread
  thread = coroutine.create(function()
    M.sweep_undo(os.time())
    store.sweep(os.time(), function()
      vim.defer_fn(function() require("ported.core.safe").call("History sweep failed", function() assert(coroutine.resume(thread)) end) end, 10)
      coroutine.yield()
    end)
  end)
  assert(coroutine.resume(thread))
end

function M.start()
  require("ported.core.before_loss").listener = function(path) M.keep(path, "before change") end
  local autocmd = require("ported.core.autocmd")
  autocmd.register(autocmd.group("History"), {
    { event = "BufReadPost", desc = "Keep the file as it was opened", opts = { callback = function(args)
      if vim.bo[args.buf].buftype ~= "" then return end
      vim.schedule(function() keep_quietly(args.match, "open") end)
    end } },
    { event = "BufWritePre", desc = "Keep what a save goes over", opts = {
      callback = function(args) keep_quietly(args.match, "before save") end } },
    { event = "BufWritePost", desc = "Keep what was saved", opts = {
      callback = function(args)
        local ok, uhash = pcall(M.undo_hash, args.buf, args.match)
        keep_quietly(args.match, "save", { uhash = ok and uhash or nil })
      end } },
  })
  -- A file named on the command line was read before this was listening.
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buffer)
    if name ~= "" and vim.api.nvim_buf_is_loaded(buffer) and vim.bo[buffer].buftype == "" then
      vim.schedule(function() keep_quietly(name, "open") end)
    end
  end
end

function M.setup()
  require("ported.core.command").register({
    { name = "HistoryFile", callback = function() M.file() end, opts = { desc = "Older versions of this file" } },
    { name = "HistoryProject", callback = function() M.project() end,
      opts = { desc = "Files here with older versions, deleted ones too" } },
    { name = "HistoryPurge", callback = function(args) M.purge(args.args) end,
      opts = { nargs = "?", complete = "file", desc = "Forget every version of a file" } },
  })
  -- Remapped to <leader>u* to avoid colliding with target's <leader>zh TerminalHide.
  vim.keymap.set("n", "<leader>uh", function() M.file() end, { desc = "File history (versions)" })
  vim.keymap.set("n", "<leader>uH", function() M.project() end, { desc = "Project file history" })
  M.start()
  vim.defer_fn(function() require("ported.core.safe").call("History sweep failed", M.sweep) end, M.SWEEP_AFTER)
end

return M
