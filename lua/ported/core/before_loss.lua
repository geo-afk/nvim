--- A last look at a file before this configuration deletes or overwrites it.
---
--- Writers that fire no autocmds call `tell` first. Who listens is set from
--- above (`history`), so no writer has to know of it.
local M = {}

--- @type fun(path: string)|nil
M.listener = nil

--- @param path string  a file, or a folder and all in it
function M.tell(path)
  if M.listener then require("ported.core.safe").call("Copy before a loss failed", M.listener, path) end
end

return M
