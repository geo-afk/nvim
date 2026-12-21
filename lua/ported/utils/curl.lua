--- The curl argv every HTTP request here starts with, and how its status
--- line is read back. Pure: nothing here runs anything.
local M = {}

--- curl's flags every request starts with. `-q` first, because curl only
--- honours it there: it skips ~/.curlrc, which could otherwise put headers
--- (`--include`) into the body or a progress bar into stderr.
--- @param program string  the curl to run
--- @param timeout number  seconds, `--max-time`
--- @return string[]
function M.argv(program, timeout)
  return {
    program, "-q", "-sS", "--globoff", "--proto", "=http,https",
    "--max-time", tostring(timeout),
  }
end

--- The body and the HTTP status of output written with `-w '\n%{http_code}'`,
--- or `-w '%{http_code}'` alone. The status is nil when the last line is not
--- a number; 0 is curl saying nothing answered.
--- @param stdout string
--- @return string body
--- @return integer|nil status
function M.split_status(stdout)
  stdout = tostring(stdout or "")
  local body, code = stdout:match("^(.*)\n(%d%d%d)$")
  if not body then
    code = stdout:match("^(%d%d%d)$")
    body = code and "" or stdout
  end
  return body, tonumber(code)
end

return M
