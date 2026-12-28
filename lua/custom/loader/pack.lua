-- lua/custom/loader/pack.lua
-- Startup bytecode pack.
--
-- vim.loader answers each require by stat'ing the source and reading one
-- luac file from stdpath("cache"); with ~400 modules per start that is
-- hundreds of small file opens, which dominate startup on Windows.  This
-- module reads ONE pack file holding the bytecode of the modules the last
-- start used, and answers require from package.preload (the first place
-- require looks).
--
-- Correctness rules (a packed module is only served when a normal require
-- would load the very same file):
--   • its runtimepath root is on 'runtimepath' now, spelled as when packed
--     (a plugin that vim.pack has not added yet falls through and loads
--     normally once it is on the path)
--   • the source file has the same size and mtime as when packed
--   • its top-level name existed under exactly one root when packed, so no
--     other root could win
--   • the pack was built by the same LuaJIT version/arch and Neovim binary
--     (path, size, mtime): bytecode is not portable
-- Anything else returns nil from the preload lookup and require continues
-- with its normal searchers (vim.loader included) — nothing in
-- package.loaders is changed.
--
-- The hook is a metatable __index on package.preload (chained with any
-- existing one).  About two seconds after deferred setup finishes, the pack
-- is rewritten in small batches if this start loaded packable modules that
-- were missing or found stale entries; then the packed bytes are dropped.

local uv = vim.uv

local M = {}

local FORMAT = 1
local REBUILD_DELAY_MS = 2000
local REBUILD_SLICE_MS = 5 -- of work at a time, so that keys are still answered
local REBUILD_PAUSE_MS = 15
local MAX_ENTRIES = 1200

local S = {
  enabled = false,
  index = nil, -- name -> entry
  data = nil, -- whole pack file contents
  base = 0, -- byte offset of the blob inside data
  hits = 0,
  stale = 0,
  served = {}, -- names served from the pack this start
  requested = {}, -- names that reached the hook (candidates for packing)
  unpackable = {}, -- names the last rebuild could not pack: not a reason for another
  finished = false,
}

local function pack_path()
  return vim.fs.joinpath(vim.fn.stdpath("cache"), "custom-loader", "startup.pack")
end

local function binary_key()
  local st = uv.fs_stat(vim.v.progpath)
  return table.concat({
    "clp" .. FORMAT,
    jit and jit.version or _VERSION,
    jit and jit.arch or "?",
    vim.v.progpath,
    st and st.size or 0,
    st and st.mtime.sec or 0,
    st and st.mtime.nsec or 0,
  }, "|")
end

-- ── Reading ───────────────────────────────────────────────────────────────

local function read_all(path)
  local fd = uv.fs_open(path, "r", 438)
  if not fd then
    return nil
  end
  local st = uv.fs_fstat(fd)
  local data = st and uv.fs_read(fd, st.size, 0)
  uv.fs_close(fd)
  return data
end

-- Layout: <key>\n<header length>\n<header json><blob>
local function load_pack()
  local data = read_all(pack_path())
  if not data then
    return
  end
  local nl1 = data:find("\n", 1, true)
  if not nl1 or data:sub(1, nl1 - 1) ~= binary_key() then
    return -- different binary / format: ignore, it will be rebuilt
  end
  local nl2 = data:find("\n", nl1 + 1, true)
  local hlen = nl2 and tonumber(data:sub(nl1 + 1, nl2 - 1))
  if not hlen then
    return
  end
  local ok, header = pcall(vim.json.decode, data:sub(nl2 + 1, nl2 + hlen))
  if not ok or type(header) ~= "table" or type(header.entries) ~= "table" then
    return
  end
  local index = {}
  for _, e in ipairs(header.entries) do
    index[e.name] = e
  end
  S.index, S.data, S.base = index, data, nl2 + hlen
  for _, name in ipairs(header.unpackable or {}) do
    S.unpackable[name] = true
  end
end

-- ── Serving ───────────────────────────────────────────────────────────────

local rtp_string, rtp_set
local function on_runtimepath(root)
  local current = vim.o.runtimepath
  if current ~= rtp_string then
    rtp_string, rtp_set = current, {}
    for entry in current:gmatch("[^,]+") do
      rtp_set[entry] = true
    end
  end
  return rtp_set[root] == true
end

local function lookup(name)
  if not S.index or type(name) ~= "string" then
    return nil
  end
  S.requested[name] = true
  local e = S.index[name]
  if not e or not on_runtimepath(e.root) then
    return nil
  end
  local st = uv.fs_stat(e.path)
  if not (st and st.size == e.size and st.mtime.sec == e.sec and st.mtime.nsec == e.nsec) then
    S.stale = S.stale + 1
    return nil
  end
  local chunk = load(S.data:sub(S.base + e.off + 1, S.base + e.off + e.len), "@" .. e.path, "b")
  if not chunk then
    S.stale = S.stale + 1
    return nil
  end
  S.hits = S.hits + 1
  S.served[name] = true
  local path = e.path
  return function(modname)
    return chunk(modname, path)
  end
end

local function install_hook()
  local mt = getmetatable(package.preload)
  if not mt then
    mt = {}
    setmetatable(package.preload, mt)
  end
  local previous = mt.__index
  mt.__index = function(t, name)
    if previous ~= nil then
      local found
      if type(previous) == "function" then
        found = previous(t, name)
      else
        found = previous[name]
      end
      if found ~= nil then
        return found
      end
    end
    return lookup(name)
  end
end

-- ── Rebuilding ────────────────────────────────────────────────────────────

local function normalize(p)
  return (p:gsub("\\", "/"):gsub("/+$", ""))
end

---Runtimepath root (as spelled in 'runtimepath') that `modpath` lives under.
local function root_of(modpath)
  local norm = normalize(modpath):lower()
  for entry in vim.o.runtimepath:gmatch("[^,]+") do
    local prefix = normalize(entry):lower() .. "/lua/"
    if norm:sub(1, #prefix) == prefix then
      return entry
    end
  end
end

local unique_cache = {}
---True when `top` (a top-level module name) exists under exactly one root.
local function top_is_unique(top)
  if unique_cache[top] == nil then
    local rtp = vim.o.runtimepath
    local n = #vim.fn.globpath(rtp, "lua/" .. top, false, true) + #vim.fn.globpath(rtp, "lua/" .. top .. ".lua", false, true)
    unique_cache[top] = n == 1
  end
  return unique_cache[top]
end

local function packable(name)
  local found = vim.loader.find(name)[1]
  local modpath = found and found.modpath
  if not (modpath and modpath:match("%.lua$")) then
    return nil
  end
  local root = root_of(modpath)
  if not root or not top_is_unique(name:match("^[^.]+")) then
    return nil
  end
  local st = uv.fs_stat(modpath)
  local chunk = st and loadfile(modpath)
  if not chunk then
    return nil
  end
  return {
    name = name,
    path = normalize(modpath),
    root = root,
    size = st.size,
    sec = st.mtime.sec,
    nsec = st.mtime.nsec,
    code = string.dump(chunk),
  }
end

local function write_pack(entries, unpackable)
  local parts, offset = {}, 0
  local header = { entries = {}, unpackable = unpackable }
  for _, e in ipairs(entries) do
    header.entries[#header.entries + 1] = {
      name = e.name,
      path = e.path,
      root = e.root,
      size = e.size,
      sec = e.sec,
      nsec = e.nsec,
      off = offset,
      len = #e.code,
    }
    parts[#parts + 1] = e.code
    offset = offset + #e.code
  end
  local hjson = vim.json.encode(header)
  local path = pack_path()
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  -- One per process: two Neovims that write the same file at once leave mixed
  -- bytecode behind, and LuaJIT crashes on it at every start from then on.
  local tmp = ("%s.%d.tmp"):format(path, uv.os_getpid())
  local f = io.open(tmp, "wb")
  if not f then
    return false
  end
  f:write(binary_key(), "\n", tostring(#hjson), "\n", hjson, table.concat(parts))
  f:close()
  if not uv.fs_rename(tmp, path) then
    uv.fs_unlink(tmp)
    return false
  end
  return true
end

local function drop()
  S.index, S.data = nil, nil
end

---Decide whether this start warrants a rewrite, then drop the packed bytes.
function M.finish()
  if S.finished then
    return
  end
  S.finished = true

  -- Candidates: everything loaded this start that went through require.
  local names = {}
  local missing = false
  for name in pairs(S.requested) do
    if package.loaded[name] ~= nil then
      names[#names + 1] = name
      if not S.served[name] and not S.unpackable[name] then
        missing = true
      end
    end
  end
  if S.index and not missing and S.stale == 0 then
    drop() -- pack already matches this start
    return
  end
  -- What other starts used stays packed: a start with a Java file must not
  -- throw out the modules of one with a Go file, and the other way round.
  local kept = {}
  for name, e in pairs(S.index or {}) do
    if package.loaded[name] == nil then
      kept[#kept + 1] = { e = e, code = S.data:sub(S.base + e.off + 1, S.base + e.off + e.len) }
    end
  end
  drop()
  table.sort(names)

  local entries, unpackable, i, k = {}, {}, 0, 0
  ---Pack one more module; false when there is none left.
  local function one()
    i = i + 1
    local name = names[i]
    if name then
      local ok, e = pcall(packable, name)
      if ok and e then
        entries[#entries + 1] = e
      else
        unpackable[#unpackable + 1] = name
      end
      return true
    end
    k = k + 1
    local old = kept[k]
    if not old or #entries >= MAX_ENTRIES then
      return false
    end
    local st = uv.fs_stat(old.e.path)
    if st and st.size == old.e.size and st.mtime.sec == old.e.sec and st.mtime.nsec == old.e.nsec then
      entries[#entries + 1] = vim.tbl_extend("force", old.e, { code = old.code })
    end
    return true
  end

  local function step()
    local started = uv.hrtime()
    repeat
      if not one() then
        write_pack(entries, unpackable)
        return
      end
    until uv.hrtime() - started > REBUILD_SLICE_MS * 1e6
    vim.defer_fn(step, REBUILD_PAUSE_MS)
  end
  vim.defer_fn(step, REBUILD_PAUSE_MS)
end

function M.stats()
  return { hits = S.hits, stale = S.stale, enabled = S.enabled, loaded = S.index ~= nil }
end

---Call right after vim.loader.enable(), before other requires.
function M.enable()
  if S.enabled then
    return
  end
  S.enabled = true
  load_pack()
  -- Even without a pack, the hook records what this start requires so the
  -- first pack can be written.
  if not S.index then
    S.index, S.data, S.base = {}, "", 0
  end
  install_hook()

  vim.api.nvim_create_autocmd("User", {
    pattern = "LoaderDeferredDone",
    once = true,
    callback = function()
      vim.defer_fn(M.finish, REBUILD_DELAY_MS)
    end,
  })
  vim.api.nvim_create_autocmd("VimEnter", {
    once = true,
    callback = function()
      vim.defer_fn(M.finish, REBUILD_DELAY_MS + 5000) -- deferred setup never reported done
    end,
  })
end

return M
