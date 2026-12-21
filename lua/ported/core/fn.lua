--- Small, dependency-free functional primitives.
--- Keep transformations here pure; Neovim API calls belong at module boundaries.
local M = {}

--- Return a new list containing only non-nil values.
function M.compact(values)
  local result = {}
  for _, value in ipairs(values) do
    if value ~= nil then
      result[#result + 1] = value
    end
  end
  return result
end

--- Return the first value (and its index) for which predicate returns true.
function M.find(values, predicate)
  for index, value in ipairs(values) do
    if predicate(value, index) then
      return value, index
    end
  end
end

--- Concatenate two lists into a new one without mutating either.
function M.extend(left, right)
  local result = vim.list_extend({}, left)
  return vim.list_extend(result, right)
end

--- Concatenate any number of lists into a new one, in order, mutating none.
function M.concat(...)
  local out = {}
  for _, list in ipairs({ ... }) do
    for _, item in ipairs(list) do out[#out + 1] = item end
  end
  return out
end

--- Return a new list produced by applying transform to every element.
function M.map(values, transform)
  local result = {}
  for index, value in ipairs(values) do
    result[#result + 1] = transform(value, index)
  end
  return result
end

--- Return a new list containing only elements for which predicate is truthy.
function M.filter(values, predicate)
  local result = {}
  for index, value in ipairs(values) do
    if predicate(value, index) then
      result[#result + 1] = value
    end
  end
  return result
end

--- Split a list into values that do not match and values that do match.
--- Both returned lists are new; `values` is never mutated.
function M.partition(values, predicate)
  local unmatched, matched = {}, {}
  for index, value in ipairs(values) do
    local target = predicate(value, index) and matched or unmatched
    target[#target + 1] = value
  end
  return unmatched, matched
end

--- Fold `values` left-to-right with `fn(accumulator, value, index)`.
--- `initial` is the starting accumulator.
function M.reduce(values, fn, initial)
  local acc = initial
  for index, value in ipairs(values) do
    acc = fn(acc, value, index)
  end
  return acc
end

--- Return true when predicate is truthy for at least one element.
function M.any(values, predicate)
  for index, value in ipairs(values) do
    if predicate(value, index) then return true end
  end
  return false
end

--- Return true when predicate is truthy for every element.
--- Vacuously true for empty lists.
function M.all(values, predicate)
  for index, value in ipairs(values) do
    if not predicate(value, index) then return false end
  end
  return true
end

--- Return a memoised version of `transform` (keyed by a single value).
--- Also returns a `clear` function to invalidate the cache.
function M.memoize(transform)
  local cache = {}
  local function get(key)
    if cache[key] == nil then
      cache[key] = transform(key)
    end
    return cache[key]
  end
  return get, function()
    cache = {}
  end
end

--- Partially apply `effect` with `...` pre-pended to every future call.
--- Uses table.move to avoid two separate ipairs traversals.
function M.bind(effect, ...)
  local bound = { ... }
  -- select("#", ...), not #bound: a bound arg of nil makes #bound's length
  -- border undefined and would silently drop whatever follows it.
  local bound_n = select("#", ...)
  return function(...)
    local call_n = select("#", ...)
    local all = {}
    table.move(bound, 1, bound_n, 1, all)
    table.move({ ... }, 1, call_n, bound_n + 1, all)
    return effect(unpack(all, 1, bound_n + call_n))
  end
end

--- Adapt an effect for use as a Neovim user-command callback that receives a
--- single string argument (`command_args.args`).
function M.with_args(effect)
  return function(command_args) return effect(command_args.args) end
end

--- Adapt an effect for use as a Neovim user-command callback that receives
--- multiple arguments (`command_args.fargs`).
function M.with_fargs(effect)
  return function(command_args) return effect(unpack(command_args.fargs)) end
end

--- Wrap an effect so that any arguments passed to the wrapper are ignored.
--- Useful when passing M-style functions directly as zero-argument callbacks.
---
--- The wrapper takes anything, which is the whole point: it exists to sit
--- where Neovim will hand a callback a command table.
---
--- @param effect function
--- @return fun(...): any
function M.without_args(effect)
  return function() return effect() end
end

--- Wrap `effect` so its return value is always discarded (the wrapper
--- itself always returns nil), while forwarding every argument through.
---
--- Needed for `nvim_create_autocmd` callbacks in particular:
--- `nvim_create_autocmd` deletes an autocmd (like `++once`) the moment its
--- callback returns a truthy value. Effects that legitimately return
--- `true`/`false` to their own direct callers -- "did I take an action" --
--- must have that signal stop here rather than leak into the autocmd
--- machinery and self-delete the registration.
function M.void(effect)
  return function(...)
    effect(...)
  end
end

--- Guard an autocmd callback so it only fires when the autocmd buffer is the
--- one currently displayed in the active window.
---
--- Always returns nil, regardless of what `effect` returns. This is
--- deliberate: `nvim_create_autocmd` deletes an autocmd (like `++once`)
--- when its callback returns a truthy value, and effects such as
--- `window_manager.arrange_file` return `true` to tell their own direct
--- callers "an action was taken" -- a signal that must never leak into the
--- autocmd machinery, or the effect's own autocmd self-deletes the first
--- time it succeeds.
function M.when_current_buffer(effect)
  return function(args)
    local window = vim.api.nvim_get_current_win()
    if vim.api.nvim_win_get_buf(window) == args.buf then
      effect(window)
    end
  end
end

--- Compose functions left-to-right.
function M.pipe(...)
  local fns = { ... }
  return function(x)
    local result = x
    for _, f in ipairs(fns) do
      result = f(result)
    end
    return result
  end
end

--- Compose functions right-to-left.
function M.compose(...)
  local fns = { ... }
  return function(x)
    local result = x
    for i = #fns, 1, -1 do
      result = fns[i](result)
    end
    return result
  end
end

return M
