-- utils/lsp_priority.lua
-- jdtls and the Spring server use every core while they start and import a
-- project, and the editor waits its turn like any other program. They run a
-- step below normal priority instead: as fast as before when the machine has
-- time, and behind the editor when it has not.

local M = {}

--- Call `start`, which starts a language server, and lower the priority of
--- the processes that it starts.
---@generic T
---@param start fun(): T
---@return T
function M.low(start)
  -- A client does not say which process is its server, so vim.system is
  -- listened to. Asking the system for our children takes 20 ms for each.
  local system = vim.system
  vim.system = function(...)
    local process = system(...)
    if process and process.pid then
      pcall(vim.uv.os_setpriority, process.pid, vim.uv.constants.PRIORITY_BELOW_NORMAL or 10)
    end
    return process
  end
  local ok, result = pcall(start)
  vim.system = system
  if not ok then
    error(result, 0)
  end
  return result
end

return M
