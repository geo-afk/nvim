--- Which GitLab, and which project on it, a git remote names. Pure.
---
--- The remote is the only place the answer already is: `origin`'s URL says
--- the host and the project's full path, in one of git's three spellings.
--- The API is on HTTPS at that host — an SSH remote's port is sshd's, not the
--- web server's — except for a remote that was cloned over plain HTTP, which
--- says exactly where the web server is.
local M = {}

local function clean_path(path)
  path = (path or ""):gsub("^/+", ""):gsub("/+$", ""):gsub("%.git$", "")
  if path == "" or not path:find("/", 1, true) then return nil end
  return path
end

--- `{ host, path, api }` for a remote URL, or nil when it is not one that a
--- web API could be behind (a local path, `file://`, no project).
--- @param url string|nil
--- @return { host: string, path: string, api: string }|nil
function M.parse(url)
  if type(url) ~= "string" or url == "" then return nil end
  local scheme, rest = url:match("^(%a[%w+.-]*)://(.+)$")
  local host, path
  local api_scheme = "https"
  if scheme then
    scheme = scheme:lower()
    if scheme ~= "ssh" and scheme ~= "https" and scheme ~= "http" and scheme ~= "git+ssh" then return nil end
    local authority, tail = rest:match("^([^/]+)(/.*)$")
    if not authority then return nil end
    authority = authority:gsub("^.*@", "")
    if scheme == "http" or scheme == "https" then
      host, api_scheme = authority, scheme
    else
      host = authority:gsub(":%d+$", "")
    end
    path = tail
  else
    -- scp-like: [user@]host:path, which git reads only when the part before
    -- the colon has no slash in it.
    local before, after = url:match("^([^/:]+):(.*)$")
    if not before then return nil end
    host, path = before:gsub("^.*@", ""), after
  end
  path = clean_path(path)
  if not host or host == "" or not path then return nil end
  return { host = host, path = path, api = ("%s://%s/api/v4"):format(api_scheme, host) }
end

--- The remote, with what the user set in its place: `host`, `project` (its
--- full path) and `api` (the base URL, for an instance behind a proxy).
--- @param url string|nil
--- @param overrides { host: string|nil, project: string|nil, api: string|nil }|nil
function M.resolve(url, overrides)
  overrides = overrides or {}
  local found = M.parse(url) or {}
  local host = overrides.host or found.host
  local path = overrides.project and clean_path(overrides.project) or found.path
  if not (host and path) then return nil end
  local api = overrides.api
    or (overrides.host and ("https://%s/api/v4"):format(host))
    or found.api
  return { host = host, path = path, api = api }
end

--- Percent-encode everything but RFC 3986's unreserved characters.
--- @param value string|number
--- @return string
function M.encode(value)
  return (tostring(value):gsub("[^%w%-%._~]", function(c) return ("%%%02X"):format(c:byte()) end))
end

--- A project's path as the one URL segment GitLab takes in place of its id.
--- @param path string|number
--- @return string
function M.project_id(path) return M.encode(path) end

return M
