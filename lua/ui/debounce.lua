--- Coalesce rapid events while keeping callback errors outside libuv's loop.
---
--- The busiest primitive here: `ui.annotate` builds one per annotator and
--- five more modules build their own, and between them they are called on
--- `CursorMoved`, `TextChanged` and `WinScrolled` — several times per
--- keystroke, for as long as the editor is open.
---
--- So the timer's callback is built once, when the debouncer is, and reads
--- the pending arguments from an upvalue. The first version built it inside
--- the returned function: a fresh closure over a fresh argument table,
--- wrapped in a fresh `vim.schedule_wrap` closure, on *every* event — two
--- allocations per call, discarded unfired whenever the next event coalesced
--- them, which is nearly always. Hoisting them halved the per-event cost
--- (0.170 µs to 0.080 µs over 200,000 calls).
--
-- Forward variadic args through `table.unpack` (Lua 5.2+) falling back to
-- the global `unpack` (Lua 5.1 / LuaJIT). Resolution is deferred to call
-- time so it works whether or not the 5.1 compat shim is present in the
-- scheduler callback's environment.
return function(delay, callback)
  local timer = assert(vim.uv.new_timer(), "Unable to create debounce timer")
  -- `count` is nil for "nothing pending" rather than zero, which is a real
  -- pending call that happens to carry no arguments.
  local pending, count = nil, nil

  -- Let go of the arguments as they are forwarded: an upvalue outlives the
  -- call that set it, and a debouncer handed a large table once would
  -- otherwise pin it for the life of the editor.
  local fire = vim.schedule_wrap(function()
    local args, n = pending, count
    pending, count = nil, nil
    -- Nothing pending. The timer fired, `vim.schedule` deferred this to the
    -- main loop, and another call arrived in between — so this run already
    -- happened with that call's arguments, and the timer it restarted is
    -- what is firing now. Coalescing to the latest call is what a debounce
    -- is for, and calling the callback a second time with no arguments is
    -- not it.
    if n == nil or args == nil then return end
    -- Resolve the right `unpack` variant at call time, not at load time.
    local unpack_fn = table.unpack or _G.unpack
    callback(unpack_fn(args, 1, n))
  end)

  --- Coalesce this call with the ones before it.
  local function debounced(...)
    if timer:is_closing() then timer = assert(vim.uv.new_timer(), "Unable to create debounce timer") end
    pending, count = { ... }, select("#", ...)
    timer:stop()
    timer:start(delay, 0, fire)
  end

  --- Drop a pending call and release the timer; a later call makes a new one.
  local function cancel()
    pending, count = nil, nil
    if not timer:is_closing() then
      timer:stop()
      timer:close()
    end
  end

  return debounced, cancel
end
