-- custom/explorer/index.lua
--
-- Cached list of every file under a root, used by the live filter so typing
-- never touches the disk.  The list comes from an external lister that
-- respects .gitignore (rg → fd → git ls-files).  When none is available,
-- get() reports nil and tree.lua falls back to walking the directories.
--
-- Entries are paths relative to the root with "/" separators.  The cache is
-- invalidated by the file watcher on create/delete/rename events, by
-- refresh, and when hidden files are toggled (part of the cache key).

local M = {}

---@type table<string, {files?: string[], waiting?: function[]}>
local cache = {}

local function key(root, show_hidden)
  return root .. "\n" .. tostring(show_hidden)
end

---@return string[]? argv, boolean? ok_codes_include_1
local function lister(show_hidden)
  local exe = vim.fn.executable
  if exe("rg") == 1 then
    local cmd = { "rg", "--files", "--color", "never", "--path-separator", "/" }
    if show_hidden then
      vim.list_extend(cmd, { "--hidden", "--glob", "!.git" })
    end
    return cmd, true -- rg exits 1 when there are no files
  end
  if exe("fd") == 1 then
    local cmd = { "fd", "--type", "f", "--color", "never", "--path-separator", "/" }
    if show_hidden then
      vim.list_extend(cmd, { "--hidden", "--exclude", ".git" })
    end
    return cmd, false
  end
  if exe("git") == 1 then
    return { "git", "ls-files", "--cached", "--others", "--exclude-standard" }, false
  end
  return nil
end

---Is an external lister available?
function M.available()
  return lister(false) ~= nil
end

---Get the file list for `root`, building it once and sharing the result with
---concurrent callers.  `cb(files|nil)`; nil means "no lister available or it
---failed" and the caller should fall back.
---@param root string normalised absolute root
---@param show_hidden boolean
---@param cb fun(files: string[]|nil)
function M.get(root, show_hidden, cb)
  local k = key(root, show_hidden)
  local entry = cache[k]
  if entry and entry.files then
    cb(entry.files)
    return
  end
  if entry and entry.waiting then
    table.insert(entry.waiting, cb)
    return
  end

  local cmd, code1_ok = lister(show_hidden)
  if not cmd then
    cb(nil)
    return
  end

  entry = { waiting = { cb } }
  cache[k] = entry
  local ok = pcall(vim.system, cmd, { cwd = root, text = true }, function(out)
    vim.schedule(function()
      local files
      if out.code == 0 or (code1_ok and out.code == 1) then
        files = {}
        for line in (out.stdout or ""):gmatch("[^\r\n]+") do
          files[#files + 1] = (line:gsub("\\", "/"):gsub("^%./", ""))
        end
      end
      -- Only cache successes; a failed lister is retried next time.
      if cache[k] == entry then
        cache[k] = files and { files = files } or nil
      end
      for _, waiting_cb in ipairs(entry.waiting) do
        waiting_cb(files)
      end
    end)
  end)
  if not ok then
    cache[k] = nil
    cb(nil)
  end
end

---Size of the already-cached list for `root`, or nil when nothing has been
---indexed yet.  Synchronous and allocation-free: the search field paints on
---every keystroke and must never trigger a scan just to show a total.
---@param root string normalised absolute root
---@param show_hidden boolean
---@return integer?
function M.cached_count(root, show_hidden)
  local entry = cache[key(root, show_hidden)]
  return entry and entry.files and #entry.files or nil
end

---Drop cached lists for `root` (or everything when nil), including lists of
---roots nested inside it or containing it.
---@param root string?
function M.invalidate(root)
  if not root then
    cache = {}
    return
  end
  for k in pairs(cache) do
    local r = k:match("^(.*)\n")
    if r and (r == root or vim.startswith(r, root .. "/") or vim.startswith(root, r .. "/")) then
      cache[k] = nil
    end
  end
end

return M
