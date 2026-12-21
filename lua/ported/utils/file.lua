--- Reading and writing files the way the editor would, from anywhere.
---
--- `vim.fn.readfile` is the obvious way to do this and does not exist on a
--- worker thread, so anything that wants to read files off the main thread
--- needs its own. Rather than each such module growing one, there is this:
--- `vim.uv` underneath, `readfile` semantics on top, one set of tests.
local M = {}

--- When `path` was last modified, in whole seconds; nil when it is not there.
--- @param path string
--- @return integer|nil
function M.mtime(path)
  local stat = vim.uv.fs_stat(path)
  return stat and stat.mtime.sec or nil
end

--- The whole of `path` as it is — "" when it is empty — or nil and why when
--- it cannot be read (absent, a folder, no permission). What a module that
--- keeps or sends a file's bytes wants: a version store, an image, a
--- certificate.
--- @param path string
--- @return string|nil bytes, string|nil err
function M.bytes(path)
  local fd, err = vim.uv.fs_open(path, "r", 420)
  if not fd then return nil, err end
  local stat = vim.uv.fs_fstat(fd)
  local data, rerr = "", nil ---@type string|nil, string|nil
  if not stat or stat.type ~= "file" then
    data, rerr = nil, "not a file: " .. path
  elseif stat.size > 0 then
    data, rerr = vim.uv.fs_read(fd, stat.size, 0)
  end
  vim.uv.fs_close(fd)
  return data, rerr
end

--- Read the whole of `path`, or nil when there is nothing to read.
---
--- Split out from `read_lines` because splitting is the expensive half and
--- not every caller needs it: over this configuration's own `lua/`, reading
--- all 310 files is 3.1 ms and turning them into 89,423 line strings is 31.
--- `comment.scan` answers "could this file hold a tagged comment" from the
--- bytes, so the project scan splits only the files that could. An empty
--- file is nil here; `bytes` keeps it as "".
---
--- @param path string
--- @return string|nil
function M.read(path)
  local data = M.bytes(path)
  if not data or data == "" then return nil end
  return data
end

--- The first `count` bytes of `path` (fewer when it is shorter, "" when it
--- is empty), or nil when it cannot be opened: enough to tell what a file is
--- without reading all of it.
--- @param path string
--- @param count integer
--- @return string|nil
function M.read_head(path, count)
  local file = io.open(path, "rb")
  if not file then return nil end
  local data = file:read(count)
  file:close()
  return data or ""
end

--- The first `count` lines of `path`, or none when it cannot be read:
--- enough to learn how a file is written without reading all of it.
--- @param path string
--- @param count integer
--- @return string[]
function M.head_lines(path, count)
  local ok, lines = pcall(vim.fn.readfile, path, "", count)
  return ok and lines or {}
end

--- Split `data` into lines, the way `vim.fn.readfile` would.
---
--- A trailing newline terminates the last line rather than starting an empty
--- one; a carriage return before it is stripped.
---
--- @param data string|nil
--- @return string[]
function M.lines(data)
  if not data or data == "" then return {} end
  if data:sub(-1) == "\n" then data = data:sub(1, -2) end

  local lines = {}
  for line in (data .. "\n"):gmatch("([^\n]*)\n") do
    lines[#lines + 1] = (line:gsub("\r$", ""))
  end
  return lines
end

--- Read `path` as lines, the way `vim.fn.readfile` would.
---
--- A missing or unreadable file is no lines rather than an error, because a
--- caller walking a project tree will meet both.
---
--- @param path string
--- @return string[]
function M.read_lines(path)
  return M.lines(M.read(path))
end

--- Write `text` to `path` whole: to a file beside it first, renamed into
--- place, so a reader never sees half of it. Nil and why when it could not.
---
--- @param path string
--- @param text string
--- @return true|nil ok, string|nil err
function M.write_atomic(path, text)
  local partial = ("%s.%d.tmp"):format(path, vim.uv.os_getpid())
  local handle, err = io.open(partial, "wb")
  if not handle then return nil, err end
  local wrote, werr = handle:write(text)
  handle:close()
  if not wrote then
    os.remove(partial)
    return nil, werr
  end
  local renamed, rerr = vim.uv.fs_rename(partial, path)
  if not renamed then
    os.remove(partial)
    return nil, rerr
  end
  return true
end

--- The JSON in `path`, decoded; nil and "absent" when there is no such file
--- (or it is empty), nil and "not JSON" when it does not decode — and then
--- the file has been set aside whole (see `load_json`, which this is with
--- the older answer), so a save after it cannot write over it.
--- @param path string
--- @return any|nil value, "absent"|"not JSON"|nil why, string|nil where
function M.read_json(path)
  local value, why, where = M.load_json(path)
  if why == "absent" then return nil, "absent" end
  if why then return nil, "not JSON", where end
  return value
end

--- Write `value` as JSON to `path` whole, replacing what is there: a
--- `save_json` whose change is "this value", so it takes the lock and sets
--- aside a file that did not decode rather than writing over it. A value
--- that does not encode writes nothing, so what was there stays.
--- On the main thread only: the folder is made with `vim.fn.mkdir`.
--- @param path string
--- @param value any
--- @param opts? utils.file.SaveOpts
--- @return true|nil ok, string|nil err
function M.write_json(path, value, opts)
  local ok, encoded = pcall(vim.json.encode, value)
  if not ok then return nil, "could not encode: " .. tostring(encoded) end
  local _, err = M.save_json(path, function() return value end, opts)
  if err then return nil, err end
  return true
end

-- ---------------------------------------------------------------------------
-- State files: load_json / save_json
--
-- Every durable store (notes, tasks, consent answers, layouts…) goes through
-- these two, because each store doing it its own way lost data four ways
-- (plan/data-handling.md, probes of 2026-12-15): a file that did not decode
-- was read as empty and the next save wrote over it; two editors each saved
-- a whole cached copy and erased the other's change; a crash in the middle
-- of `writefile` left half a file; a rewrite rebuilt records from the fields
-- it knew and dropped the rest. So:
--
--   * a file that does not decode is moved whole to `M.quarantine_dir`, under
--     a name that carries its path, and said once — never written over;
--   * a save holds `<path>.lock` (O_EXCL; it holds the pid), re-reads the file
--     under it, hands what is there now to `apply`, and writes what `apply`
--     returns through a temp file and a rename. `apply` edits the table it is
--     given, so fields this build does not know stay where they were;
--   * a lock whose process is gone, or older than `M.LOCK_STALE_S`, is
--     broken; a live one is waited for, up to `M.LOCK_WAIT_MS`, then broken
--     with a warning: a save is never skipped silently;
--   * `durable = true` fsyncs the file before its rename. On macOS libuv's fsync
--     is F_FULLFSYNC, 3.5 ms here, so it is for the user's own words and
--     decisions, never for a cache and never on a keystroke.
-- ---------------------------------------------------------------------------

--- Where files that did not decode are kept. Nil (the default) means
--- `quarantine_for` decides; set, for a spec, it is used for every file.
--- @type string|nil
M.quarantine_dir = nil

local temp_roots
--- The system's temp folder, as `path` spells it, when `path` is in it; nil
--- otherwise. Both spellings count: on macOS it is /var/… and /private/var/….
--- @param path string
--- @return string|nil
function M.temp_root(path)
  if not temp_roots then
    local tmp = vim.uv.os_tmpdir() or "/tmp"
    temp_roots = { vim.fs.normalize(tmp), vim.uv.fs_realpath(tmp) or tmp }
  end
  for _, tmp in ipairs(temp_roots) do
    if path:sub(1, #tmp + 1) == tmp .. "/" then return tmp end
  end
  return nil
end

--- The folder a bad `path` is kept in: stdpath("state")/quarantine, except
--- for a file in the system's temp folder — a spec's, under `nvim --clean`,
--- where stdpath("state") is the real one — which is kept in temp.
--- @param path string
--- @return string
function M.quarantine_for(path)
  if M.quarantine_dir then return M.quarantine_dir end
  local tmp = M.temp_root(path)
  if tmp then return vim.fs.joinpath(tmp, "nvim-quarantine") end
  return vim.fs.joinpath(vim.fn.stdpath("state"), "quarantine")
end
M.LOCK_STALE_S = 5
M.LOCK_WAIT_MS = 2000

local set_aside_said = {}

--- Told once per path per session that `path` was moved to `where`.
--- Replaceable, for a spec.
function M.on_set_aside(path, where)
  local text = ("%s could not be read; it was kept as %s and a new one started."):format(path, where)
  local say = function() vim.notify(text, vim.log.levels.WARN) end
  if vim.in_fast_event() then vim.schedule(say) else say() end
end

--- Move a file that did not decode out of the way, keeping every byte.
--- @return string|nil where, string|nil err
local function set_aside(path)
  local folder = M.quarantine_for(path)
  vim.fn.mkdir(folder, "p")
  local stem = vim.fs.joinpath(folder, (path:gsub("/", "%%")) .. "." .. os.time())
  local where, n = stem, 0
  while vim.uv.fs_stat(where) do
    n = n + 1
    where = stem .. "." .. n
  end
  local moved, err = vim.uv.fs_rename(path, where)
  if not moved then
    -- Across volumes (a project on another disk) a rename cannot move it.
    if not vim.uv.fs_copyfile(path, where, { excl = true }) then return nil, err end
    vim.uv.fs_unlink(path)
  end
  if not set_aside_said[path] then
    set_aside_said[path] = true
    M.on_set_aside(path, where)
  end
  return where
end

--- The files kept in `folder` (default: `quarantine_dir` when set, else the
--- state quarantine), newest first:
--- `{ path, where, time }` each, `path` being where it came from and `time`
--- when it was set aside (epoch s), both read back from the name.
--- @param folder? string
--- @return {path: string, where: string, time: integer}[]
function M.set_aside_list(folder)
  folder = folder or M.quarantine_dir or vim.fs.joinpath(vim.fn.stdpath("state"), "quarantine")
  local out = {}
  for name, kind in vim.fs.dir(folder) do
    -- "<path, / as %>.<epoch>[.<n>]"; an epoch has ten digits until 2286.
    local flat, epoch = name:match("^(.-)%.(%d%d%d%d%d%d%d%d%d+)%.?%d*$")
    if kind == "file" and flat then
      local where = vim.fs.joinpath(folder, name)
      local stat = vim.uv.fs_stat(where)
      out[#out + 1] = { path = (flat:gsub("%%", "/")), where = where, time = tonumber(epoch) --[[@as integer]],
        mtime = stat and stat.mtime.sec or 0 }
    end
  end
  table.sort(out, function(a, b)
    if a.time ~= b.time then return a.time > b.time end
    if a.mtime ~= b.mtime then return a.mtime > b.mtime end
    return a.where > b.where
  end)
  return out
end

--- Decode `text`, or set `path` aside when it does not decode.
local function decode_or_set_aside(path, text)
  if not text or text == "" then return nil, "absent" end
  local ok, value = pcall(vim.json.decode, text)
  if ok then return value end
  local where, err = set_aside(path)
  if not where then return nil, "unreadable: " .. tostring(err) end
  return nil, "set aside", where
end

--- The JSON in `path`. Nil and "absent" when there is no file or it is
--- empty; nil, "set aside" and where it went when it did not decode; nil and
--- "unreadable: …" when it did not decode and could not be moved either — a
--- caller must not save over that.
--- @param path string
--- @return any|nil value, "absent"|"set aside"|string|nil why, string|nil where
function M.load_json(path)
  return decode_or_set_aside(path, M.read(path))
end

local function pid_alive(pid)
  if not pid or pid == vim.uv.os_getpid() then return false end
  local ok = vim.uv.kill(pid, 0)
  return ok == 0
end

--- Take `<path>.lock`, breaking one that is stale. True when held.
local function lock(path)
  local name = path .. ".lock"
  local waited, broke = 0, false
  while true do
    local fd = vim.uv.fs_open(name, "wx", 420)
    if fd then
      vim.uv.fs_write(fd, tostring(vim.uv.os_getpid()), 0)
      vim.uv.fs_close(fd)
      return true, broke
    end
    local stat = vim.uv.fs_stat(name)
    local pid = tonumber(M.read(name) or "")
    -- No pid yet is a lock just made, whose holder has not written its pid:
    -- live, until it is old. (Taking it for stale broke locks under load.)
    local stale = not stat or (pid ~= nil and not pid_alive(pid))
      or os.time() - stat.mtime.sec > M.LOCK_STALE_S
    if stale or waited >= M.LOCK_WAIT_MS then
      broke = broke or (not stale)
      vim.uv.fs_unlink(name)
    else
      vim.uv.sleep(2)
      waited = waited + 2
    end
  end
end

--- Write `text` to `path` through a temp file and a rename.
local function replace(path, text, durable)
  local partial = ("%s.%d.tmp"):format(path, vim.uv.os_getpid())
  local fd, err = vim.uv.fs_open(partial, "w", 420)
  if not fd then return nil, err end
  local wrote, werr = vim.uv.fs_write(fd, text, 0)
  if wrote and durable then vim.uv.fs_fsync(fd) end
  local closed, cerr = vim.uv.fs_close(fd)
  if not wrote or not closed then
    vim.uv.fs_unlink(partial)
    return nil, werr or cerr
  end
  local renamed, rerr = vim.uv.fs_rename(partial, path)
  if not renamed then
    vim.uv.fs_unlink(partial)
    return nil, rerr
  end
  -- The folder is not fsynced. On macOS libuv's fsync is F_FULLFSYNC, which
  -- flushes the whole drive: a second one for the folder took a durable save
  -- from 3.9 to 7.9 ms (2026-12-15), and what it buys is only that a power
  -- cut right after the rename keeps the new file rather than the old one —
  -- whole either way. Neovim's ShaDa makes the same call.
  return true
end

--- Append one line to a JSONL log in a single O_APPEND write, newline first:
--- a crash can leave the last line cut short, and an append straight after it
--- would join the two and lose both; this way the torn line stays alone and a
--- reader that skips lines that do not decode loses only it. `durable`
--- fsyncs (the user's own words). Makes the folder. Main thread only.
--- @param path string
--- @param line string  one JSON value, no newline in it
--- @param opts? { durable?: boolean }
--- @return true|nil ok, string|nil err
function M.append_line(path, line, opts)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local fd, err = vim.uv.fs_open(path, "a", 420)
  if not fd then return nil, err end
  local text = "\n" .. line .. "\n"
  local wrote, werr = vim.uv.fs_write(fd, text)
  if wrote == #text and opts and opts.durable then vim.uv.fs_fsync(fd) end
  vim.uv.fs_close(fd)
  if wrote ~= #text then return nil, werr or "the disk is full" end
  return true
end

--- @class utils.file.SaveOpts
--- @field durable? boolean  fsync the file before the rename (the user's own data)
--- @field indent? string  passed to vim.json.encode
--- @field sort_keys? boolean  passed to vim.json.encode
--- @field empty? "dict"  encode an empty table as {} rather than []

--- Apply one change to the JSON in `path` and write the result whole.
---
--- `apply(current)` gets what is in the file now (nil when it is absent, or
--- when it did not decode and was set aside) and returns the new value, or
--- nil to write nothing. It runs with the lock held, so it should only
--- compute. Edit `current` in place rather than building a new table, so
--- fields this build does not know are kept. An error in `apply` releases
--- the lock and reaches the caller.
---
--- Main thread only (`vim.fn.mkdir`).
--- @param path string
--- @param apply fun(current: any): any
--- @param opts? utils.file.SaveOpts
--- @return any|nil value  what was written (or was there already); nil when nothing was
--- @return string|nil err
function M.save_json(path, apply, opts)
  opts = opts or {}
  return M.with_lock(path, function()
    local before = M.read(path)
    local current, why = decode_or_set_aside(path, before)
    if type(why) == "string" and why:find("^unreadable") then return nil, why end
    if why == "set aside" then before = nil end
    local new = apply(current)
    if new == nil then return nil end
    if opts.empty == "dict" and type(new) == "table" and next(new) == nil then new = vim.empty_dict() end
    local encoded_ok, text = pcall(vim.json.encode, new, { indent = opts.indent, sort_keys = opts.sort_keys })
    if not encoded_ok then return nil, "could not encode: " .. tostring(text) end
    if opts.indent then text = text .. "\n" end
    if text == before then return new end
    local wrote, werr = replace(path, text, opts.durable)
    if not wrote then return nil, ("could not write %s: %s"):format(path, tostring(werr)) end
    return new
  end)
end

--- `save_json` for a file the store keeps as text (a handover note):
--- `apply(current)` gets the text now in `path` (nil when there is none) and
--- returns the new text, or nil to write nothing; it runs with the lock held,
--- and the result is written whole. Makes the folder. Main thread only.
--- @param path string
--- @param apply fun(current: string|nil): string|nil
--- @param opts? { durable?: boolean }
--- @return string|nil text  what was written (or was there already); nil when nothing was
--- @return string|nil err
function M.save_text(path, apply, opts)
  return M.with_lock(path, function()
    local before = M.read(path)
    local new = apply(before)
    if new == nil then return nil end
    if new == before then return new end
    local wrote, werr = replace(path, new, opts and opts.durable)
    if not wrote then return nil, ("could not write %s: %s"):format(path, tostring(werr)) end
    return new
  end)
end

--- Run `fn` holding `<path>.lock`, the lock `save_json` takes, and return
--- what it returns (two values). For a store with its own file layout — the
--- history logs — whose read-change-write must not interleave with another
--- editor's. An error in `fn` releases the lock and reaches the caller.
--- Makes the folder. Main thread only.
--- @param path string
--- @param fn function
--- @return any value, any second
function M.with_lock(path, fn)
  local folder = vim.fs.dirname(path)
  if not vim.uv.fs_stat(folder) then vim.fn.mkdir(folder, "p") end
  local _, broke = lock(path)
  if broke then
    vim.schedule(function()
      vim.notify(("Wrote %s past a lock another editor held for %d s."):format(path, M.LOCK_WAIT_MS / 1000),
        vim.log.levels.WARN)
    end)
  end
  local ok, value, err = pcall(fn)
  vim.uv.fs_unlink(path .. ".lock")
  if not ok then error(value, 0) end
  return value, err
end

--- Write a tree of files under `root`, refusing to touch a path that exists.
---
--- The refusal is the point and is checked before anything is written: this
--- is all that stands between scaffolding a project and writing over one.
--- `java/spring_workflow.lua` and `kmp/workflow.lua` held the same thirteen
--- lines of this, which is two copies of that guarantee.
---
--- Each entry's `content` is written with its own newlines as lines, the way
--- a template is authored. An error says which path and why, because the
--- caller shows it to a person who has just asked for a project.
---
--- @param root string
--- @param files {path:string, content:string}[]
--- @return boolean|nil ok, string|nil err
function M.write_tree(root, files)
  if vim.uv.fs_stat(root) ~= nil then
    return nil, "Refusing to create a project in an existing path: " .. root
  end

  for _, entry in ipairs(files) do
    local path = vim.fs.joinpath(root, entry.path)
    local parent = vim.fs.dirname(path)
    -- `mkdir` does not report a file sitting where a directory has to go by
    -- returning 0: it raises E739, which is why this is a `pcall` and why
    -- the copies this replaces could not reach their own error path — the
    -- caller got `Vim:E739: Cannot create directory ...: file already
    -- exists` instead of being told which path and why.
    local made = pcall(vim.fn.mkdir, parent, "p")
    if not made or vim.fn.isdirectory(parent) == 0 then
      return nil, "Could not create directory: " .. parent
    end
    -- A trailing newline ends the last line; split, it is one more empty
    -- line, which `writefile` would end with a newline of its own.
    local lines = vim.split(entry.content, "\n", { plain = true })
    if lines[#lines] == "" then lines[#lines] = nil end
    local ok, err = pcall(vim.fn.writefile, lines, path)
    if not ok then return nil, ("Could not write %s: %s"):format(entry.path, err) end
  end
  return true
end

return M
