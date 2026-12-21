--- kv/memory.lua
--- A byte store in a Lua table, with a time to live. What every cache here
--- was before there was a `kv`: fast, private to one editor, and gone when
--- it exits. It is the default backend, the fallback when another backend
--- cannot answer, and the one the specifications use.
local M = {}

--- @param opts? { clock?: fun(): number }  seconds; `os.time` by default
function M.new(opts)
  local clock = (opts or {}).clock or os.time
  local entries = {}
  local store = { name = "memory" }

  function store.peek(key)
    local entry = entries[key]
    if not entry then return nil end
    if clock() >= entry.expires then
      entries[key] = nil
      return nil
    end
    return entry.payload
  end

  function store.get(key, cb) cb(store.peek(key)) end

  function store.set(key, payload, ttl, done)
    entries[key] = { payload = payload, expires = clock() + ttl }
    if done then done() end
  end

  function store.del(key, done)
    entries[key] = nil
    if done then done() end
  end

  function store.close() entries = {} end

  return store
end

return M
