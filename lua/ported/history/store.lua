--- Versions on disk: each text once, named by its hash, and a log per file.
---
--- Logs are only added to between sweeps, one line in one write, so editors
--- can share the store. A line or a text that cannot be read is skipped; the
--- rest stands. A line added by another editor during the instant a sweep
--- replaces that log is lost; its text goes with a later sweep.
local rules = require("ported.history.rules")
local uf = require("ported.utils.file")

local M = {}
M.directory = vim.fs.joinpath(vim.fn.stdpath("state"), "history")
M.MAX_TOTAL = 256 * 1024 * 1024
--- A text younger than this may belong to a line not written yet.
M.GRACE = 3600

--- What a line may say beside its text, each a string:
--- `uhash`, the hash Neovim's undo file holds for this text (`history.undofile.hash`);
--- `label`, a name the user gave it, which thinning spares;
--- `group`, shared by the versions one action made in several files;
--- `of`, the version (its hash) an "undo" or "put back" answers;
--- `class`, "newest" for a file only its newest version is kept of;
--- `note`, what a list shows for it ("keep 2 changes").
M.EXTRA = { "uhash", "label", "group", "of", "class", "note" }

local uv = vim.uv
local FILE, FOLDER = tonumber("600", 8), "0o700"

--- sha256 of any bytes. `sha256()` takes no NUL, so NUL and \1 are spelt
--- with two bytes each, which keeps different texts different.
function M.hash(text)
  -- Plain searches: a character class here cost four times the hash itself.
  if text:find("\0", 1, true) or text:find("\1", 1, true) then
    text = text:gsub("[%z\1]", { ["\0"] = "\1\1", ["\1"] = "\1\2" })
  end
  return vim.fn.sha256(text)
end

local function log_of(path) return M.directory .. "/logs/" .. M.hash(path) .. ".jsonl" end
local function object_of(hash) return M.directory .. "/objects/" .. hash:sub(1, 2) .. "/" .. hash end

function M.slurp(path) return (uf.bytes(path)) end

local function folder(path)
  if not uv.fs_stat(path) then vim.fn.mkdir(path, "p", FOLDER) end
end

--- Write all of `text`, or raise.
local function write(path, flags, text)
  local fd = assert(uv.fs_open(path, flags, FILE))
  local wrote, why = uv.fs_write(fd, text)
  uv.fs_close(fd)
  if wrote ~= #text then error(why or "the disk is full") end
end

local function replace(path, text)
  local partial = ("%s.%d.tmp"):format(path, uv.os_getpid())
  write(partial, "w", text)
  assert(uv.fs_rename(partial, path))
end

--- Store `text`; its hash. A text already here is marked as used just now,
--- so another editor's sweep does not take it before its line is written.
--- @param hash string|nil  its hash, when known
function M.put(text, hash)
  hash = hash or M.hash(text)
  local path = object_of(hash)
  local now = os.time()
  if M.read(hash) and uv.fs_utime(path, now, now) then return hash end
  folder(M.directory)
  folder(vim.fs.dirname(path))
  replace(path, text)
  return hash
end

--- The text of a version, or nil when it is gone or is not what was stored.
function M.read(hash)
  if type(hash) ~= "string" or not hash:match("^%x+$") or #hash ~= 64 then return nil end
  local text = M.slurp(object_of(hash))
  if text and M.hash(text) == hash then return text end
end

--- version → the line it was read from, decoded whole. A log is shared by
--- every build of this configuration that runs (branches, the spare editor),
--- and a newer one may write fields this one does not know; a rewrite (sweep,
--- purge) starts from this, so it keeps them. Weak: a version nobody holds
--- needs no line.
local line_read = setmetatable({}, { __mode = "k" })

--- The versions in a log, oldest first, and the file it is about.
local function parse(log)
  local out, path = {}, nil
  for line in (M.slurp(log) or ""):gmatch("[^\n]+") do
    local ok, entry = pcall(vim.json.decode, line)
    if ok and type(entry) == "table" and type(entry.path) == "string" and type(entry.hash) == "string"
      and type(entry.time) == "number" and type(entry.size) == "number" and type(entry.why) == "string"
      and log:sub(-70) == M.hash(entry.path) .. ".jsonl" then
      path = entry.path
      local version = { time = entry.time, hash = entry.hash, size = entry.size, why = entry.why }
      for _, field in ipairs(M.EXTRA) do
        if type(entry[field]) == "string" then version[field] = entry[field] end
      end
      line_read[version] = entry
      out[#out + 1] = version
    end
  end
  return out, path
end

--- @param path string
--- @return HistoryVersion[]
function M.versions(path) return (parse(log_of(path))) end

local function line_of(path, version)
  -- The fields this build knows, over the line as it was read: the rest of
  -- that line (a newer build's) is kept, not rebuilt away.
  local line = {}
  for key, value in pairs(line_read[version] or {}) do line[key] = value end
  line.path, line.time, line.hash, line.size, line.why = path, version.time, version.hash, version.size, version.why
  for _, field in ipairs(M.EXTRA) do line[field] = version[field] end
  return vim.json.encode(line, { sort_keys = true })
end

--- Whether `extra` says nothing `version` does not say already.
local function nothing_new(version, extra)
  for _, field in ipairs(M.EXTRA) do
    if extra[field] ~= nil and extra[field] ~= version[field] then return false end
  end
  return true
end

--- Keep `text` as a version of `path`. False when it is the newest already
--- and `extra` (see `M.EXTRA`) adds nothing to it.
--- Raises when the store cannot be written.
--- @param extra table|nil
function M.add(path, text, why, time, extra)
  extra = extra or {}
  local hash = M.hash(text)
  folder(M.directory .. "/logs")
  -- Under the log's lock (utils.file), as every rewrite is: another editor's
  -- sweep reads the log and renames a new one over it, and an append that
  -- landed between the two was lost (history_contention_spec: 15 of 240).
  return (uf.with_lock(log_of(path), function()
    local versions = M.versions(path)
    local newest = versions[#versions]
    -- Read, not only compared: a text that was damaged is stored again.
    if newest and newest.hash == hash and nothing_new(newest, extra) and M.read(hash) then return false end
    M.put(text, hash)
    local version = { time = time or os.time(), hash = hash, size = #text, why = why }
    for _, field in ipairs(M.EXTRA) do version[field] = extra[field] end
    -- The newline goes first: a line cut short before this one stays alone.
    write(log_of(path), "a", "\n" .. line_of(path, version) .. "\n")
    return true
  end))
end

--- The newest kept text of `path` whose undo hash is `uhash`, or nil. A line
--- written before undo hashes were kept has its hash worked out from its
--- text with `lines_of` (text -> lines, or nil), when given, newest first.
--- @param path string
--- @param uhash string
--- @param lines_of (fun(text: string): string[]|nil)|nil
--- @return string|nil
function M.find(path, uhash, lines_of)
  local versions = M.versions(path)
  for index = #versions, 1, -1 do
    local version = versions[index]
    if version.uhash == uhash then
      local text = M.read(version.hash)
      if text then return text end
    end
  end
  if not lines_of then return nil end
  local undofile, tried = require("ported.history.undofile"), {}
  for index = #versions, 1, -1 do
    local version = versions[index]
    if not version.uhash and not tried[version.hash] then
      tried[version.hash] = true
      local text = M.read(version.hash)
      local lines = text and lines_of(text)
      if lines and undofile.hash(lines) == uhash then return text end
    end
  end
  return nil
end

local function logs() return vim.fn.glob(M.directory .. "/logs/*.jsonl", true, true) end

--- Every file with a history, and its versions.
--- @param pause fun()|nil  called now and then
function M.all(pause)
  local out = {}
  for index, log in ipairs(logs()) do
    local versions, path = parse(log)
    if path then out[path] = versions end
    if pause and index % 20 == 0 then pause() end
  end
  return out
end

--- Rewrite `path`'s log with what `keep(versions)` keeps of it as it is now,
--- read under the log's lock, so no other editor's append falls between the
--- read and the rename. Nothing in `keep` may pause: a pause lets this
--- editor's own saves in, and they would take the lock it holds.
--- @param keep fun(versions: HistoryVersion[]): HistoryVersion[]
--- @return HistoryVersion[] kept
local function rewrite(path, keep)
  -- Most logs lose nothing; they are not worth a lock. A read without it
  -- says whether this one might, and the lock's own read decides.
  local unlocked = M.versions(path)
  local first = keep(unlocked)
  if #first == #unlocked then return first end
  return (uf.with_lock(log_of(path), function()
    local versions = M.versions(path)
    local kept = keep(versions)
    if #kept < #versions then
      local lines = vim.tbl_map(function(version) return line_of(path, version) end, kept)
      replace(log_of(path), table.concat(lines, "\n") .. "\n")
    end
    return kept
  end))
end

--- Remove texts no log names and older than `before`; all of `only` if given.
local function free(used, before, only, pause)
  for index, object in ipairs(vim.fn.glob(M.directory .. "/objects/*/*", true, true)) do
    if pause and index % 100 == 0 then pause() end
    local hash = vim.fs.basename(object)
    local stat = uv.fs_stat(object)
    if stat and not used[hash] and stat.mtime.sec <= before and (not only or only[hash]) then uv.fs_unlink(object) end
  end
end

--- Records whose text names other texts: a snapshot's files, an undo's.
local NAMING = { snapshot = true, keep = true, undo = true }

local function used_by(files)
  local used = {}
  for _, versions in pairs(files) do
    for _, version in ipairs(versions) do
      used[version.hash] = true
      if NAMING[version.why] then
        for hash in pairs(require("ported.history.manifest").hashes(M.read(version.hash) or "")) do used[hash] = true end
      end
    end
  end
  return used
end

--- Drop what is old, then what is over the cap, then texts nothing names.
--- @param now integer
--- @param pause fun()|nil
function M.sweep(now, pause)
  local files = M.all(pause)
  for index, path in ipairs(vim.tbl_keys(files)) do
    if pause and index % 20 == 0 then pause() end
    -- Read again, under the lock: a pause, or another editor, may have let a
    -- line in.
    files[path] = rewrite(path, function(versions) return rules.thin(versions, now) end)
  end
  -- A record's size is its texts' too: a snapshot's files, an undo's.
  for _, versions in pairs(files) do
    for _, version in ipairs(versions) do
      if NAMING[version.why] then
        version.named = {}
        for hash, size in pairs(require("ported.history.manifest").hashes(M.read(version.hash) or "")) do
          version.named[#version.named + 1] = { hash = hash, size = size }
        end
      end
    end
  end
  for path, gone in pairs(rules.over_cap(files, M.MAX_TOTAL)) do
    local lines = {}
    for index in pairs(gone) do lines[line_of(path, files[path][index])] = true end
    -- Read again here too, under the lock: what a pause or another editor
    -- let in is not among `gone`.
    files[path] = rewrite(path, function(versions)
      return vim.tbl_filter(function(version) return not lines[line_of(path, version)] end, versions)
    end)
  end
  free(used_by(files), now - M.GRACE, nil, pause)
end

--- Forget `path`: its log, and at once every text only it had.
function M.purge(path)
  local mine = (uf.with_lock(log_of(path), function()
    local used = used_by({ M.versions(path) })
    uv.fs_unlink(log_of(path))
    return used
  end))
  free(used_by(M.all()), math.huge, mine)
end

return M
