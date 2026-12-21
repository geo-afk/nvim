--- utils/tick_cache.lua
--- Pure "has this changed since last time" tracker, keyed by an arbitrary
--- key (typically a buffer handle) against an arbitrary monotonic value
--- (typically `nvim_buf_get_changedtick`).
---
--- Exists to stop expensive per-buffer work (parsing, analysis, a
--- filesystem walk) from re-running on every `BufEnter`/`BufWritePost` when
--- the buffer hasn't actually changed since the last run — e.g. alt-
--- tabbing between two files repeatedly re-triggers the autocmd on every
--- switch even though neither buffer's content moved.
local M = {}

--- @return table  a fresh, empty store
function M.new()
  return {}
end

--- Has `key` changed to a new `tick` since the last call for that key?
--- Pure aside from mutating `store` itself (the store is the explicit,
--- passed-in state — no module-level globals). Records `tick` as a side
--- effect of answering "yes", so the next call with the same tick reports
--- "no change".
--- @param store table
--- @param key any
--- @param tick number
--- @return boolean  true if this is a new tick for `key` (caller should act)
function M.changed(store, key, tick)
  if store[key] == tick then return false end
  store[key] = tick
  return true
end

--- Forget `key`, so the next `changed()` call for it always reports true
--- regardless of tick. Use when external state invalidates the cached
--- result without the tick itself moving (e.g. a manual `:Clear` command).
--- @param store table
--- @param key any
function M.forget(store, key)
  store[key] = nil
end

--- @param store table
function M.clear(store)
  for key in pairs(store) do
    store[key] = nil
  end
end

return M
