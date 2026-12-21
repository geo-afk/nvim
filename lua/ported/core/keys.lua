-- Lightweight keymap helper compatible with source modules.
local M = {}

local registry = {}

function M.set(modes, lhs, rhs, opts)
  opts = opts or {}
  vim.keymap.set(modes, lhs, rhs, opts)
  for _, mode in ipairs(type(modes) == "table" and modes or { modes }) do
    registry[#registry + 1] = { mode = mode, lhs = lhs, rhs = rhs, opts = opts }
  end
end

function M.forget(mode, lhs)
  pcall(vim.keymap.del, mode, lhs)
  for i = #registry, 1, -1 do
    if registry[i].mode == mode and registry[i].lhs == lhs then
      table.remove(registry, i)
    end
  end
end

function M.owned()
  return registry
end

function M.release(_, _, _) end
function M.released() return {} end
function M.reset() registry = {} end

return M
