--- What is asked of Maven Central, and how its answers are read.
---
--- Two places answer. search.maven.org's index finds an artifact by name;
--- its `latestVersion` is months behind (Guava's said 33.4.8 when 33.8.0
--- was out), so it is never shown. An artifact's versions come from its
--- maven-metadata.xml in the repository itself, which is what Maven reads.
---
--- Pure: argv lists in, parsed answers out.
local M = {}

M.CURL = "curl"
M.SEARCH = "https://search.maven.org/solrsearch/select"
M.REPOSITORY = "https://repo1.maven.org/maven2"

--- The search index answers in a fifth of a second, and about one time in
--- six takes the connection and says nothing (measured 2026-11-10): a short
--- wait and another try, `SEARCH_TRIES` in all, beats one long wait. The
--- repository is a file server behind a CDN.
M.SEARCH_TIMEOUT = 6
M.SEARCH_TRIES = 3
M.METADATA_TIMEOUT = 15

--- curl's exit code for a request that ran out of time.
M.TIMED_OUT = 28

--- How many results are asked for, and ranked: a name's real artifact is
--- not always in the index's first page.
M.ROWS = 40

local http = require("ported.utils.curl")

--- curl's flags every request starts with (utils.curl.argv), and the status
--- on a line of its own after the body.
local function curl(opts, timeout)
  return vim.list_extend(http.argv((opts or {}).curl or M.CURL, timeout), { "-w", "\n%{http_code}" })
end

--- Search the index for `query`.
--- @param query string
--- @param opts {curl: string|nil, search: string|nil}|nil
--- @return string[]
function M.search_argv(query, opts)
  local argv = curl(opts, M.SEARCH_TIMEOUT)
  vim.list_extend(argv, {
    "-G", "--data-urlencode", "q=" .. query, "--data", "rows=" .. M.ROWS, "--data", "wt=json",
    (opts or {}).search or M.SEARCH,
  })
  return argv
end

--- Fetch an artifact's maven-metadata.xml.
--- @param group string
--- @param artifact string
--- @param opts {curl: string|nil, repository: string|nil}|nil
--- @return string[]
function M.metadata_argv(group, artifact, opts)
  local base = ((opts or {}).repository or M.REPOSITORY):gsub("/+$", "")
  local argv = curl(opts, M.METADATA_TIMEOUT)
  argv[#argv + 1] = ("%s/%s/%s/maven-metadata.xml"):format(base, group:gsub("%.", "/"), artifact)
  return argv
end

--- The body and the HTTP status of output written with `-w '\n%{http_code}'`.
--- 0 is curl saying nothing answered.
M.split_status = http.split_status

--- @class maven_central.Result
--- @field group string
--- @field artifact string
--- @field versions integer  how many it has published
--- @field updated integer|nil  epoch seconds of its last

--- The artifacts a search found, or nil and why not.
--- @param body string
--- @return maven_central.Result[]|nil
--- @return string|nil
function M.parse_search(body)
  local ok, decoded = pcall(vim.json.decode, body or "", { luanil = { object = true, array = true } })
  local docs = ok and type(decoded) == "table" and type(decoded.response) == "table" and decoded.response.docs
  if type(docs) ~= "table" then return nil, "Maven Central's search did not answer with results" end
  local out = {}
  for _, doc in ipairs(docs) do
    if type(doc.g) == "string" and type(doc.a) == "string" then
      out[#out + 1] = {
        group = doc.g, artifact = doc.a,
        versions = tonumber(doc.versionCount) or 0,
        updated = tonumber(doc.timestamp) and math.floor(tonumber(doc.timestamp) / 1000) or nil,
      }
    end
  end
  return out
end

--- `results` best first: an artifact named as asked before one that is
--- not, and the more versions it has published the better within each. The
--- index's own order is by its score, which put a one-version fork of
--- jackson-databind first and Jackson's own sixth; how long an artifact has
--- been published for is what tells the real one from its copies. An exact
--- name a tenth as used is not preferred: a Gradle plugin called `lombok`
--- is not what `lombok` means.
--- @param results maven_central.Result[]
--- @param query string
--- @return maven_central.Result[]
function M.rank(results, query)
  local wanted = vim.trim(query or ""):lower():gsub("%s+", "-")
  local most = 0
  for _, result in ipairs(results) do most = math.max(most, result.versions) end
  local function score(result)
    local named = result.artifact:lower() == wanted and result.versions * 10 >= most
    return (named and 1 or 0), result.versions, result.updated or 0
  end
  local out = vim.list_extend({}, results)
  table.sort(out, function(a, b)
    local na, va, ua = score(a)
    local nb, vb, ub = score(b)
    if na ~= nb then return na > nb end
    if va ~= vb then return va > vb end
    return ua > ub
  end)
  return out
end

-- ---------------------------------------------------------------------------
-- The Gradle Plugin Portal
-- ---------------------------------------------------------------------------

--- Where a plugin's versions are: its marker artifact, `<id>:<id>.gradle.plugin`.
M.PORTAL = "https://plugins.gradle.org/m2"
M.PORTAL_SEARCH = "https://plugins.gradle.org/search"

--- Search the portal for `query`. It has no search API: this is its page.
--- @param query string
--- @param opts {curl: string|nil, portal_search: string|nil}|nil
--- @return string[]
function M.plugin_search_argv(query, opts)
  local argv = curl(opts, M.SEARCH_TIMEOUT)
  vim.list_extend(argv, { "-G", "--data-urlencode", "term=" .. query, (opts or {}).portal_search or M.PORTAL_SEARCH })
  return argv
end

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }

local function unescape(text)
  return (text:gsub("&(#?)(%w+);", function(hash, name)
    if hash == "#" then return string.char(tonumber(name) or 63) end
    return ENTITIES[name] or ("&" .. name .. ";")
  end))
end

--- The plugins the portal's search page lists, in its order, or nil and why
--- not. A page that neither lists one nor says none were found is not read
--- as none: it is a page that has changed, or an error's.
--- @param html string
--- @return {id: string, description: string}[]|nil
--- @return string|nil
function M.parse_plugin_search(html)
  html = tostring(html or "")
  local out = {}
  for id, rest in html:gmatch('<h3 class="plugin%-id">%s*<a href="/plugin/([^"]+)">.-</h3>(.-)</td>') do
    -- One line: a description written over several is one row of a list.
    local description = unescape(rest:match("<p>(.-)</p>") or ""):gsub("%s+", " ")
    out[#out + 1] = { id = unescape(id), description = vim.trim(description) }
  end
  if #out == 0 and not html:find("No plugins found", 1, true) then
    return nil, "the Gradle Plugin Portal's page did not read as search results"
  end
  return out
end

--- `group:artifact` or `group:artifact:version` as typed, or nothing for
--- words to search for.
--- @param query string
--- @return string|nil group
--- @return string|nil artifact
--- @return string|nil version
function M.coordinates(query)
  local text = vim.trim(query or "")
  local group, artifact, version = text:match("^([%w_.%-]+):([%w_.%-]+):([%w_.%-+]+)$")
  if group then return group, artifact, version end
  group, artifact = text:match("^([%w_.%-]+):([%w_.%-]+)$")
  if group then return group, artifact end
  return nil
end

--- The versions an artifact's maven-metadata.xml lists, in its order, or
--- nil and why not.
--- @param xml string
--- @return string[]|nil
--- @return string|nil
function M.parse_metadata(xml)
  local block = tostring(xml or ""):match("<versions>(.-)</versions>")
  local out = {}
  for v in (block or ""):gmatch("<version>%s*([^<]-)%s*</version>") do out[#out + 1] = v end
  if #out == 0 then return nil, "no versions in its maven-metadata.xml" end
  return out
end

return M
