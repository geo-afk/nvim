--- Whether a line of build output says a certificate is missing, and for which
--- host — so the runner can say what to do about it instead of leaving the
--- reader with forty lines of stack trace.
---
--- Pure. The two phrases are the JDK's own: Maven and Gradle repeat them, and
--- so does anything else that fails a handshake on an unknown CA.
local M = {}

local PHRASES = { "PKIX path building failed", "unable to find valid certification path" }

--- @param line string
--- @return { host: string|nil }|nil
function M.failure(line)
  local found = false
  for _, phrase in ipairs(PHRASES) do
    if line:find(phrase, 1, true) then found = true break end
  end
  if not found then return nil end
  local host, port = line:match("https://([%w%.%-]+):?(%d*)")
  if not host then return { host = nil } end
  return { host = ("%s:%s"):format(host, port ~= "" and port or "443") }
end

return M
