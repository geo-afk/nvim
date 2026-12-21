--- kv/init.lua
--- A small key-value store for facts that are expensive to work out, the
--- same in every editor, and worked out again by every editor that starts:
--- package sizes, toolchain search paths, JDK versions, the man page index.
---
---   kv.get(ns, key, cb)          cb(value|nil), always on a later turn
---   kv.peek(ns, key)             value|nil now, never waiting
---   kv.set(ns, key, value, ttl)  fire and forget; ttl in seconds
---   kv.del(ns, key)
---
--- Values are anything JSON can hold. Where they are kept is
--- `vim.g.kv_backend`:
---
---   "memory"  this editor only — what every cache here was before; the
---             default when nothing is configured, and what specs get
---   "file"    `stdpath("cache")/kv`, one file per key, shared by every
---             editor on the machine (`kv.file`)
---   "redis"   a local Redis server (`kv.redis`), opt-in
---
--- In front of a shared backend sits this editor's own memory, so a value is
--- fetched once per editor however often it is asked for, and a backend that
--- is not there (Redis stopped) leaves the editor exactly where it was before
--- any of this existed: it works a fact out once and remembers it.
---
--- Nothing here is loaded at startup. Callers require it when they first
--- have a fact to look up, and the backend is built on that first call.
local codec = require("ported.kv.codec")
local memory = require("ported.kv.memory")

local M = {}

local pure_hex

--- sha256 as hex. `vim.fn.sha256` is eight times faster but may not be
--- called from a libuv callback, and a Vimscript string cannot hold a NUL;
--- `kv_spec` holds the two to the same answer.
local function digest(text)
  if vim.in_fast_event() or text:find("\0", 1, true) then
    pure_hex = pure_hex or require("ported.cacert.sha256").hex
    return pure_hex(text)
  end
  return vim.fn.sha256(text)
end

--- A store over `backend`.
--- @param opts { backend: table, clock?: fun(): number }
function M.new(opts)
  local backend = assert(opts.backend, "kv.new needs a backend")
  local clock = opts.clock or os.time
  -- A memory backend is its own near copy.
  local near = backend.name ~= "memory" and memory.new({ clock = clock }) or nil
  local store = { backend = backend }

  --- The value in a payload, deleting it everywhere if it is not one.
  local function open(full, payload)
    local value, state, expires = codec.unwrap(payload, clock())
    if state == "corrupt" then
      if near then near.del(full) end
      backend.del(full)
    end
    return value, expires
  end

  local function remember(full, payload, expires)
    if near then near.set(full, payload, expires - clock()) end
  end

  function store.peek(namespace, key)
    local full = codec.key(namespace, key, digest)
    local payload = near and near.peek(full)
    if payload then
      local value = open(full, payload)
      if value ~= nil then return value end
    end
    payload = backend.peek and backend.peek(full)
    if not payload then return nil end
    local value, expires = open(full, payload)
    if value ~= nil then remember(full, payload, expires) end
    return value
  end

  function store.get(namespace, key, cb)
    local full = codec.key(namespace, key, digest)
    local payload = near and near.peek(full)
    if payload then
      local value = open(full, payload)
      if value ~= nil then return vim.schedule(function() cb(value) end) end
    end
    backend.get(full, function(found)
      vim.schedule(function()
        if not found then return cb(nil) end
        local value, expires = open(full, found)
        if value ~= nil then remember(full, found, expires) end
        cb(value)
      end)
    end)
  end

  function store.set(namespace, key, value, ttl)
    local full = codec.key(namespace, key, digest)
    local payload = codec.wrap(value, clock() + ttl)
    if not payload then return end
    if near then near.set(full, payload, ttl) end
    backend.set(full, payload, ttl)
  end

  function store.del(namespace, key)
    local full = codec.key(namespace, key, digest)
    if near then near.del(full) end
    backend.del(full)
  end

  function store.close() backend.close() end

  return store
end

-- ---------------------------------------------------------------------------
-- The editor's store
-- ---------------------------------------------------------------------------

local default

--- The backend `vim.g.kv_backend` names. Anything unknown is memory: a typo
--- costs the sharing, never an error.
local function configured_backend()
  local name = vim.g.kv_backend
  if name == "file" then
    return require("ported.kv.file").new({ root = vim.g.kv_root or (vim.fn.stdpath("cache") .. "/kv") })
  end
  if name == "redis" then
    local redis = require("ported.kv.redis")
    local backend = redis.new(redis.endpoint({
      NVIM_REDIS_SOCKET = vim.env.NVIM_REDIS_SOCKET,
      NVIM_REDIS_PORT = vim.env.NVIM_REDIS_PORT,
    }))
    vim.api.nvim_create_autocmd("VimLeavePre", {
      group = vim.api.nvim_create_augroup("kv_redis", { clear = true }),
      callback = function() backend.close() end,
      desc = "kv: close the Redis connection",
    })
    return backend
  end
  return memory.new()
end

local function editor_store()
  if not default then default = M.new({ backend = configured_backend() }) end
  return default
end

--- Building the Redis store registers a `VimLeavePre` autocmd, which a
--- libuv callback may not do (E5560); the first call from one is moved to
--- the next turn.
local function deferred()
  return not default and vim.in_fast_event()
end

function M.get(namespace, key, cb)
  if deferred() then return vim.schedule(function() M.get(namespace, key, cb) end) end
  editor_store().get(namespace, key, cb)
end

function M.peek(namespace, key)
  if deferred() then return nil end
  return editor_store().peek(namespace, key)
end

function M.set(namespace, key, value, ttl)
  if deferred() then return vim.schedule(function() M.set(namespace, key, value, ttl) end) end
  editor_store().set(namespace, key, value, ttl)
end

function M.del(namespace, key)
  if deferred() then return vim.schedule(function() M.del(namespace, key) end) end
  editor_store().del(namespace, key)
end

--- The name of the backend in use: "memory", "file" or "redis".
function M.backend()
  return editor_store().backend.name
end

--- Close the store and forget it; the next call builds it again from
--- `vim.g.kv_backend`.
function M.reset()
  if default then default.close() end
  default = nil
end

return M
