-- Minimal dispatch helper for runner.jvm, java.test_target, and java.spring_dashboard.
local M = {}

M.quote = require("ported.utils.shell").single

--- Wrap a command string so stderr is merged into stdout for pipe readers.
---@param command string
---@param shell? string
---@return string[]
function M.merged(command, shell)
  local sh = shell or vim.o.shell or "sh"
  local lower = sh:lower()
  if lower:find("pwsh", 1, true) or lower:find("powershell", 1, true) then
    return { sh, "-NoLogo", "-NoProfile", "-Command", "& { " .. command .. " } 2>&1" }
  end
  if lower:find("cmd", 1, true) then
    return { sh, "/c", command .. " 2>&1" }
  end
  return { sh, "-c", "exec 2>&1; " .. command }
end

return M
