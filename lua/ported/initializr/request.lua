--- The commands the initializer runs, as argv lists, and how their output is
--- read. Pure: nothing here runs anything.
local M = {}

M.CURL = "curl"
M.TAR = "tar"

--- The server's metadata is small and answers fast; an archive is built on
--- the server per request, and a slow network is still a network.
M.METADATA_TIMEOUT = 30
M.ARCHIVE_TIMEOUT = 120

M.ACCEPT = "application/vnd.initializr.v2.2+json"

local http = require("ported.utils.curl")

--- curl's flags every request starts with (utils.curl.argv).
local function curl(opts, timeout)
  return http.argv((opts or {}).curl or M.CURL, timeout)
end

local function root(base)
  return (tostring(base):gsub("/+$", "")) .. "/"
end

--- Ask the server what it offers. The status is written after the body, on
--- a line of its own: see `split_status`.
--- @param base string
--- @param opts {curl: string|nil}|nil
--- @return string[]
function M.metadata_argv(base, opts)
  local argv = curl(opts, M.METADATA_TIMEOUT)
  vim.list_extend(argv, { "-H", "Accept: " .. M.ACCEPT, "-w", "\n%{http_code}", root(base) })
  return argv
end

--- Download a project archive to `path`; stdout is only the status.
--- @param url string
--- @param path string
--- @param opts {curl: string|nil}|nil
--- @return string[]
function M.archive_argv(url, path, opts)
  local argv = curl(opts, M.ARCHIVE_TIMEOUT)
  vim.list_extend(argv, { "-o", path, "-w", "%{http_code}", url })
  return argv
end

--- The body and the HTTP status of output written with `-w '\n%{http_code}'`,
--- or `-w '%{http_code}'` alone. The status is nil when the last line is not
--- a number; 0 is curl saying nothing answered.
M.split_status = http.split_status

--- List an archive's entries.
function M.list_argv(path, opts)
  return { (opts or {}).tar or M.TAR, "-tzf", path }
end

--- Unpack an archive into `directory`.
function M.unpack_argv(path, directory, opts)
  return { (opts or {}).tar or M.TAR, "-xzf", path, "-C", directory }
end

return M
