--- kv/file.lua
--- A byte store on disk, one file per key, under one root directory
--- (`stdpath("cache")/kv` in the configuration). Every editor on the machine
--- reads the same files, which is the whole point: a fact one editor worked
--- out is there for the next one to start.
---
--- Three decisions, each the answer to a way this could go wrong:
---
---   • **One file per key, not one per namespace.** A namespace file is
---     read, changed and written back, and two editors doing that at once
---     lose one of the changes. A key's file is only ever replaced whole, so
---     two writers race to the same answer, which is the same guarantee as
---     Redis `SET`.
---   • **Written to a temporary file and renamed over the old one.** A
---     rename within a directory is atomic, so a reader sees the old value
---     or the new one, never half of either.
---   • **The expiry is the file's mtime.** It is set to the moment the value
---     stops being good, so no header has to be parsed to know, and a sweep
---     can find what has expired from `stat` alone. An expired file is a
---     miss at once; it is deleted by the sweep a later write in its
---     directory starts, not by the reader — a reader that deleted it could
---     delete the fresh value another editor has just renamed into place.
---
--- Directories are 0700 and files 0600: nothing here is a secret, but
--- nothing here is anybody else's business either.
local M = {}

local DIRECTORY_MODE = 448 -- 0700
local FILE_MODE = 384      -- 0600

--- A temporary file older than this is a write that never finished.
local ABANDONED_SECONDS = 3600

-- Shared by every store in the editor, so two stores over one root never
-- pick the same temporary name.
local sequence = 0

--- The path a key is stored at, or nil for a key that is not one.
---
--- Keys are `segment:segment:…` of letters, digits, `_` and `-` — what
--- `kv.codec.key` makes. Anything else is refused rather than escaped, so no
--- key can name a path outside the root.
--- @param root string
--- @param key string
--- @return string|nil
function M.path(root, key)
  if type(key) ~= "string" or not key:find("^[%w_%-]+[%w_%-:]*$") then return nil end
  if key:find("::", 1, true) or key:sub(-1) == ":" then return nil end
  return root .. "/" .. key:gsub(":", "/")
end

local function parent(path)
  return path:match("^(.+)/[^/]+$")
end

--- Make `dir` and any missing parents, 0700. `cb(ok)`.
local function make_directory(dir, cb)
  vim.uv.fs_mkdir(dir, DIRECTORY_MODE, function(err)
    if not err or err:find("^EEXIST") then return cb(true) end
    local above = err:find("^ENOENT") and parent(dir)
    if not above or above == dir then return cb(false) end
    make_directory(above, function(ok)
      if not ok then return cb(false) end
      vim.uv.fs_mkdir(dir, DIRECTORY_MODE, function(again)
        cb(not again or again:find("^EEXIST") ~= nil)
      end)
    end)
  end)
end

--- @param opts { root: string, clock?: fun(): number }
function M.new(opts)
  local root = assert(opts.root, "kv.file needs a root")
  local clock = opts.clock or os.time
  local made, swept = {}, {}
  local store = { name = "file", root = root }

  --- Delete what has expired in `dir`, and writes abandoned there.
  local function sweep(dir)
    if swept[dir] then return end
    swept[dir] = true
    vim.uv.fs_scandir(dir, function(_, handle)
      if not handle then return end
      local now = clock()
      while true do
        local name = vim.uv.fs_scandir_next(handle)
        if not name then break end
        local path = dir .. "/" .. name
        vim.uv.fs_stat(path, function(_, stat)
          if not stat or stat.type ~= "file" then return end
          local stale
          if name:find("%.tmp$") then
            stale = stat.mtime.sec + ABANDONED_SECONDS < now
          else
            stale = now >= stat.mtime.sec
          end
          if stale then vim.uv.fs_unlink(path, function() end) end
        end)
      end
    end)
  end

  local function ensure_directory(dir, cb)
    if made[dir] then return cb(true) end
    make_directory(dir, function(ok)
      if ok then made[dir] = true end
      cb(ok)
    end)
  end

  function store.peek(key)
    local path = M.path(root, key)
    local fd = path and vim.uv.fs_open(path, "r", 0)
    if not fd then return nil end
    local stat = vim.uv.fs_fstat(fd)
    local data = stat and clock() < stat.mtime.sec and vim.uv.fs_read(fd, stat.size, 0) or nil
    vim.uv.fs_close(fd)
    if not stat or not data or #data ~= stat.size then return nil end
    return data
  end

  function store.get(key, cb)
    local path = M.path(root, key)
    if not path then
      cb(nil)
      return
    end
    vim.uv.fs_open(path, "r", 0, function(_, fd)
      if not fd then return cb(nil) end
      vim.uv.fs_fstat(fd, function(_, stat)
        if not stat or clock() >= stat.mtime.sec then
          vim.uv.fs_close(fd, function() cb(nil) end)
          return
        end
        vim.uv.fs_read(fd, stat.size, 0, function(_, data)
          vim.uv.fs_close(fd, function()
            cb(data and #data == stat.size and data or nil)
          end)
        end)
      end)
    end)
  end

  function store.set(key, payload, ttl, done)
    done = done or function() end
    local path = M.path(root, key)
    if not path then return done() end
    local dir = parent(path)
    ensure_directory(dir, function(ok)
      if not ok then return done() end
      sequence = sequence + 1
      local temporary = ("%s.%d.%d.tmp"):format(path, vim.uv.os_getpid(), sequence)
      local function abandon()
        vim.uv.fs_unlink(temporary, function() done() end)
      end
      vim.uv.fs_open(temporary, "w", FILE_MODE, function(_, fd)
        if not fd then return done() end
        vim.uv.fs_write(fd, payload, 0, function(write_err, written)
          local expires = clock() + ttl
          vim.uv.fs_futime(fd, expires, expires, function(time_err)
            vim.uv.fs_close(fd, function()
              if write_err or time_err or written ~= #payload then return abandon() end
              vim.uv.fs_rename(temporary, path, function(rename_err)
                if rename_err then return abandon() end
                sweep(dir)
                done()
              end)
            end)
          end)
        end)
      end)
    end)
  end

  function store.del(key, done)
    done = done or function() end
    local path = M.path(root, key)
    if not path then return done() end
    vim.uv.fs_unlink(path, function() done() end)
  end

  function store.close() end

  return store
end

return M
