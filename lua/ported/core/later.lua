--- A module named at the top of a file and loaded the first time it is used.
---
--- A deferred feature's `setup` registers commands and keys; the parsers,
--- clients and renderers behind them are needed when one is used. A top-level
--- `require` loads them all the moment the feature is set up — `rest` loaded
--- twenty-six modules to register eight commands — and every feature set up
--- after VimEnter does it inside the one scheduled callback the first
--- keystroke waits behind. `later.require` keeps the line that names the
--- module and moves the load to the first `x.field`.
---
--- For namespace modules used as `x.field` and `x.fn()`: the stand-in has no
--- fields of its own, so `pairs(x)`, `#x` and `x == require(...)` see the
--- stand-in, not the module. It asks `require` on every use rather than
--- keeping what it got, so a module replaced in `package.loaded` — a live
--- update does that — is the one used. A `require` that finds its module in
--- `package.loaded` is a table lookup.
local M = {}

--- A stand-in for `require(name)`.
--- @param name string
--- @return table
function M.require(name)
  return setmetatable({}, {
    __index = function(_, key) return require(name)[key] end,
    __newindex = function(_, key, value) require(name)[key] = value end,
    __call = function(_, ...) return require(name)(...) end,
  })
end

return M
