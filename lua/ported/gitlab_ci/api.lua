--- GitLab's REST API, as curl argument lists, and what its answers mean.
---
--- Pure but for `request`. Each call is `{ method, url, raw }` — `raw` for an
--- answer that is text (a job's log), not JSON, and `body` for one that
--- sends a JSON object. curl is the engine because it is on every machine
--- this configuration runs on and already knows the proxies and
--- certificates; it is handed an argument list, never a shell line.
---
--- What is secret or private goes to it on stdin, as a curl config
--- (`-K -`): the token as a header, and the body — an issue's text is the
--- user's, and an argument list is readable by every process on the machine
--- (`ps`). One stdin holds both, which `--header @-` could not.
local remote = require("ported.gitlab_ci.remote")

local M = {}

--- How long one call may take, in seconds.
M.TIMEOUT = 20
--- How many pipelines the list asks for.
M.PER_PAGE = 20

local function project(r) return r.api .. "/projects/" .. remote.project_id(r.path) end
local function get(url, raw) return { method = "GET", url = url, raw = raw or nil } end
local function post(url) return { method = "POST", url = url } end

--- The newest pipelines, of one ref when `opts.ref` says so.
function M.pipelines(r, opts)
  local url = project(r) .. ("/pipelines?per_page=%d&order_by=id&sort=desc"):format(M.PER_PAGE)
  if opts and opts.ref then url = url .. "&ref=" .. remote.encode(opts.ref) end
  return get(url)
end
function M.pipeline(r, id) return get(("%s/pipelines/%d"):format(project(r), id)) end
function M.jobs(r, id) return get(("%s/pipelines/%d/jobs?per_page=100"):format(project(r), id)) end
function M.trace(r, id) return get(("%s/jobs/%d/trace"):format(project(r), id), true) end
function M.runners(r) return get(project(r) .. "/runners?per_page=100") end
function M.retry_job(r, id) return post(("%s/jobs/%d/retry"):format(project(r), id)) end
function M.cancel_job(r, id) return post(("%s/jobs/%d/cancel"):format(project(r), id)) end
function M.play_job(r, id) return post(("%s/jobs/%d/play"):format(project(r), id)) end
function M.retry_pipeline(r, id) return post(("%s/pipelines/%d/retry"):format(project(r), id)) end
function M.cancel_pipeline(r, id) return post(("%s/pipelines/%d/cancel"):format(project(r), id)) end

-- ---------------------------------------------------------------------------
-- Issues and merge requests
-- ---------------------------------------------------------------------------

--- How many issues or merge requests a page of the list holds.
M.WORK_PER_PAGE = 50

--- The path of each kind's collection.
local COLLECTION = { issue = "issues", merge_request = "merge_requests" }

--- An iid as its URL segment; anything but a positive whole number is a bug
--- in the caller, not a request to make.
local function iid_of(iid)
  if type(iid) ~= "number" or iid < 1 or iid % 1 ~= 0 then
    error(("not an issue or merge request number: %s"):format(tostring(iid)), 2)
  end
  return ("%d"):format(iid)
end

local function list_of(kind)
  --- @param r table
  --- @param opts { state: string|nil, page: integer|nil, scope: string|nil, search: string|nil }|nil
  return function(r, opts)
    opts = opts or {}
    local url = ("%s/%s?per_page=%d&page=%d&order_by=updated_at&sort=desc"):format(
      project(r), COLLECTION[kind], M.WORK_PER_PAGE, opts.page or 1)
    local state = opts.state or "opened"
    if state ~= "all" then url = url .. "&state=" .. remote.encode(state) end
    if opts.scope then url = url .. "&scope=" .. remote.encode(opts.scope) end
    if opts.search and opts.search ~= "" then url = url .. "&search=" .. remote.encode(opts.search) end
    return get(url)
  end
end

local function one_of(kind, method)
  return function(r, iid, body)
    return { method = method, url = ("%s/%s/%s"):format(project(r), COLLECTION[kind], iid_of(iid)), body = body }
  end
end

local function create_of(kind)
  return function(r, body) return { method = "POST", url = project(r) .. "/" .. COLLECTION[kind], body = body } end
end

M.issues, M.merge_requests = list_of("issue"), list_of("merge_request")
M.issue, M.merge_request = one_of("issue", "GET"), one_of("merge_request", "GET")
M.create_issue, M.create_merge_request = create_of("issue"), create_of("merge_request")
M.update_issue, M.update_merge_request = one_of("issue", "PUT"), one_of("merge_request", "PUT")
M.delete_issue, M.delete_merge_request = one_of("issue", "DELETE"), one_of("merge_request", "DELETE")

--- The calls for `kind` by what they do, so the shell names a kind once.
M.WORK = {
  issue = { list = M.issues, get = M.issue, create = M.create_issue, update = M.update_issue,
    delete = M.delete_issue },
  merge_request = { list = M.merge_requests, get = M.merge_request, create = M.create_merge_request,
    update = M.update_merge_request, delete = M.delete_merge_request },
}

--- What the form's `<C-x><C-o>` and its name lookups read.
function M.labels(r) return get(project(r) .. "/labels?per_page=100") end
function M.milestones(r) return get(project(r) .. "/milestones?state=active&per_page=100") end
function M.members(r, query)
  local url = project(r) .. "/members/all?per_page=100"
  if query and query ~= "" then url = url .. "&query=" .. remote.encode(query) end
  return get(url)
end
function M.branches(r, search)
  local url = project(r) .. "/repository/branches?per_page=100"
  if search and search ~= "" then url = url .. "&search=" .. remote.encode(search) end
  return get(url)
end

--- A value as curl's config reads one: in double quotes, where `\\` and
--- `\"` are the escapes and the line's end is the value's end.
local function quoted(value)
  if value:find("[%c]") then error("a line break or control character in a curl config value", 0) end
  return '"' .. value:gsub('[\\"]', "\\%0") .. '"'
end

--- What curl reads on stdin for `call` (`-K -`): the token's header, and a
--- body's JSON, which `vim.json.encode` writes on one line. "" when there is
--- neither.
--- @param call { body: table|nil }
--- @param token string|nil
--- @return string
function M.config(call, token)
  local lines = {}
  if token and token ~= "" then lines[#lines + 1] = "header = " .. quoted("PRIVATE-TOKEN: " .. token) end
  if call.body then
    -- An empty table is a JSON list to the encoder; GitLab wants an object.
    local body = next(call.body) == nil and vim.empty_dict() or call.body
    lines[#lines + 1] = "header = " .. quoted("Content-Type: application/json")
    lines[#lines + 1] = "data-binary = " .. quoted(vim.json.encode(body))
  end
  if #lines == 0 then return "" end
  return table.concat(lines, "\n") .. "\n"
end

--- curl's arguments for `call`, and what to write to its stdin.
--- @param call { method: string, url: string, body: table|nil }
--- @param token string|nil
--- @return string[] argv, string stdin
function M.argv(call, token)
  if token and token:find("[%c]") then error("the GitLab token has a control character in it", 0) end
  -- `-q` first, or ~/.curlrc is read; `-K -` with nothing on stdin is a
  -- config with nothing in it.
  local argv = { "curl", "-q", "--silent", "--show-error", "--location",
    "--max-time", tostring(M.TIMEOUT), "--write-out", "\n%{http_code}",
    "--header", "Accept: application/json", "-K", "-" }
  if call.method ~= "GET" then vim.list_extend(argv, { "-X", call.method }) end
  argv[#argv + 1] = call.url
  return argv, M.config(call, token)
end

--- The body and the HTTP status that `--write-out` put on the last line.
--- @return string body, integer|nil status
function M.split(stdout)
  local body, status = (stdout or ""):match("^(.*)\n(%d%d%d)$")
  if not body then return stdout or "", nil end
  return body, tonumber(status)
end

--- What GitLab said, as `field: what` lines: its `message` is a string, a
--- list of them, or an object of field → reasons.
--- @return string[]
local function messages_of(data)
  if type(data) ~= "table" then return {} end
  local m = data.message or data.error
  if type(m) == "string" then return { m } end
  if type(m) ~= "table" then return {} end
  local parts = {}
  for key, value in pairs(m) do
    parts[#parts + 1] = (type(key) == "string" and key .. ": " or "")
      .. (type(value) == "table" and table.concat(vim.tbl_map(tostring, value), ", ") or tostring(value))
  end
  table.sort(parts)
  return parts
end

--- What each refusal means, in a sentence; `%s` is what GitLab said.
local REFUSAL = {
  [401] = "GitLab refused the token (401) — :GitlabToken stores one",
  [403] = "not allowed (403)%s — the token's user lacks the role for this, or the token lacks the api scope",
  [404] = "not found (404)%s — or the token cannot see it; :GitlabToken stores one",
  [409] = "conflict (409)%s",
  [422] = "GitLab could not do it (422)%s",
}

--- What curl's result says: `{ ok, status, data }` or `{ ok = false,
--- error, messages }` — `messages` what GitLab said, for a form to place
--- on the lines they are about.
--- @param result { code: integer, stdout: string|nil, stderr: string|nil }
--- @param call { raw: boolean|nil }
function M.answer(result, call)
  if result.code ~= 0 then
    local said = vim.trim(result.stderr or "")
    return { ok = false, error = said ~= "" and said or ("curl exited with %d"):format(result.code) }
  end
  local body, status = M.split(result.stdout)
  if not status then return { ok = false, error = "no answer from GitLab" } end
  local decoded_ok, data = pcall(vim.json.decode, body, { luanil = { object = true, array = true } })
  if status >= 200 and status < 300 then
    if call.raw then return { ok = true, status = status, data = body } end
    -- A DELETE answers 204 and nothing else.
    if vim.trim(body) == "" then return { ok = true, status = status, data = nil } end
    if not decoded_ok then return { ok = false, status = status, error = "GitLab's answer was not JSON" } end
    return { ok = true, status = status, data = data }
  end
  local messages = decoded_ok and messages_of(data) or {}
  local said = #messages > 0 and table.concat(messages, "; ") or nil
  local error
  if REFUSAL[status] then
    error = REFUSAL[status]:format(said and (": " .. said) or "")
  else
    error = ("GitLab said %d%s"):format(status, said and (": " .. said) or "")
  end
  return { ok = false, status = status, error = error, messages = messages }
end

--- Make the call; `callback(answer)` on the main loop. `M._system` is
--- `vim.system`, for a spec to stand in.
M._system = function(...) return vim.system(...) end

function M.request(call, token, callback)
  local argv, stdin = M.argv(call, token)
  local ok, err = pcall(M._system, argv, { text = true, stdin = stdin }, function(result)
    vim.schedule(function() callback(M.answer(result, call)) end)
  end)
  if not ok then vim.schedule(function() callback({ ok = false, error = tostring(err) }) end) end
end

return M
