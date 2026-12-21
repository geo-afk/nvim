--- Which certificates a project trusts beyond the JDK's own.
---
--- Pure: lists in, new lists out — nothing is changed in place, so the list a
--- command started from is still there to undo to. Entries are kept sorted by
--- fingerprint, which makes the order they were added in irrelevant to the
--- trust store built from them (and to its digest, see java.certs.plan).
---
--- An entry is { fingerprint, alias, subject, issuer, not_after, pem, source }:
--- the PEM is kept, not just the path it came from, so the store can be built
--- again after the file has moved or the server has rotated its chain.
local M = {}

M.VERSION = 1

local PREFIX = "project-"
local LONGEST = 40

--- keytool's name for a certificate: its common name, in letters, digits and
--- dashes. The prefix keeps it clear of the JDK's own aliases ("… [jdk]") in
--- the same store, and says whose an entry is in `keytool -list`.
--- @param subject string  as cacert.x509 displays it: "O=Corp, CN=Root"
--- @param taken table<string, true>  aliases already used in this project
--- @return string
function M.alias(subject, taken)
  local name = (subject or ""):match("CN=([^,]*)") or ""
  name = name:lower():gsub("[^a-z0-9]+", "-"):gsub("^%-+", "")
  name = name:sub(1, LONGEST):gsub("%-+$", "")
  if name == "" then name = "cert" end
  local alias, n = PREFIX .. name, 1
  while taken[alias] do
    n = n + 1
    alias = ("%s%s-%d"):format(PREFIX, name, n)
  end
  return alias
end

local function by_fingerprint(a, b) return a.fingerprint < b.fingerprint end

--- @param entries table[]
--- @param cert table  cacert.x509's parse, plus `pem`
--- @param source string  where it came from: a path, or host:port
--- @return table[] entries, boolean added  false when it was already there
function M.add(entries, cert, source)
  local taken, out = {}, {}
  for index, entry in ipairs(entries) do
    if entry.fingerprint == cert.fingerprint then return entries, false end
    taken[entry.alias] = true
    out[index] = entry
  end
  out[#out + 1] = {
    fingerprint = cert.fingerprint,
    alias = M.alias(cert.subject, taken),
    subject = cert.subject,
    issuer = cert.issuer,
    not_after = cert.not_after,
    pem = cert.pem,
    source = source,
  }
  table.sort(out, by_fingerprint)
  return out, true
end

--- @return table[] entries, table|nil removed
function M.remove(entries, fingerprint)
  local out, removed = {}, nil
  for _, entry in ipairs(entries) do
    if entry.fingerprint == fingerprint then removed = entry else out[#out + 1] = entry end
  end
  if not removed then return entries, nil end
  return out, removed
end

local function valid(entry)
  return type(entry) == "table" and type(entry.fingerprint) == "string" and type(entry.alias) == "string"
    and type(entry.pem) == "string"
end

local function clean(list)
  local out = {}
  for _, entry in ipairs(type(list) == "table" and list or {}) do
    if valid(entry) then out[#out + 1] = entry end
  end
  table.sort(out, by_fingerprint)
  return out
end

--- @param projects table<string, { entries: table[], previous: table[]|nil }>  by project root
--- @return string
function M.encode(projects)
  return vim.json.encode({ version = M.VERSION, projects = projects })
end

--- Whatever is unreadable is dropped rather than thrown: a damaged file costs
--- the entries it damaged, and a version this does not know costs everything
--- rather than being half-understood.
--- @param text string
--- @return table<string, { entries: table[], previous: table[]|nil }>
function M.decode(text)
  local ok, data = pcall(vim.json.decode, text or "")
  if not ok or type(data) ~= "table" or data.version ~= M.VERSION or type(data.projects) ~= "table" then return {} end
  local out = {}
  for root, project in pairs(data.projects) do
    if type(root) == "string" and type(project) == "table" then
      out[root] = { entries = clean(project.entries), previous = project.previous and clean(project.previous) or nil }
    end
  end
  return out
end

return M
