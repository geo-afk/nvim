-- custom/explorer/undo.lua
--
-- Undo stack for explorer file operations (session only).
--
-- Each entry: { label = "rename a → b", revert = function(done) end } where
-- revert calls done(ok, err).  actions.lua pushes entries for rename, move,
-- copy and create (and edit-mode batches); deletes are not recorded because
-- they go to the system trash, which is restored from the OS.

local M = {}

local LIMIT = 50
local stack = {}

---@param entry {label: string, revert: fun(done: fun(ok: boolean, err?: string))}
function M.push(entry)
  stack[#stack + 1] = entry
  if #stack > LIMIT then
    table.remove(stack, 1)
  end
end

function M.peek()
  return stack[#stack]
end

function M.pop()
  return table.remove(stack)
end

function M.size()
  return #stack
end

function M.clear()
  stack = {}
end

return M
