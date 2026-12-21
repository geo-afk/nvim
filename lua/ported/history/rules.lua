--- Which files have a history, and which of their versions stay. Pure.
local M = {}

M.MAX_VERSIONS = 100
--- Past this a file has no copies, and large-file mode starts
--- (`config.autocmds.LARGE_FILE_BYTES`): one cap, so no size falls between.
M.MAX_BYTES = 1.5 * 1024 * 1024
M.MAX_AGE = 30 * 86400
--- Younger than this, every version stays.
M.FRESH = 3600
M.BUCKET = 60

---@class HistoryVersion
---@field time integer
---@field hash string
---@field size integer
---@field why string  "open", "before save", "save", "before change", "restore", "outside", "keep", "undo", "put back", "snapshot"
---@field uhash string|nil  the hash Neovim's undo file holds for this text
---@field label string|nil  a name given to it: never thinned
---@field group string|nil  shared by what one action did to several files
---@field of string|nil  the version an "undo" or "put back" answers
---@field class string|nil  "newest": only the newest is kept
---@field note string|nil  what a list shows for it
---@field named { hash: string, size: integer }[]|nil  the texts a record names: worked out by a sweep, never stored

local FOLDERS = {}
for _, name in ipairs({ ".git", ".hg", ".svn", "node_modules", "__pycache__", ".venv", "venv", ".gradle", ".cache",
  ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".m2", ".cargo", ".rustup", ".local", ".Trash" }) do
  FOLDERS[name] = true
end

--- Lower case.
local SECRETS = {
  "^%.env$", "^%.env%.", "%.env$", "%.pem$", "%.key$", "%.p12$", "%.pfx$", "%.jks$", "%.keystore$", "%.kdbx$",
  "^id_rsa", "^id_dsa", "^id_ecdsa", "^id_ed25519", "^%.netrc$", "^%.npmrc$", "^%.pypirc$", "^%.pgpass$", "^%.htpasswd$",
  "^%.git%-credentials$", "^credentials", "^secrets?%.", "%.tfstate", "%.tfvars$", "^auth%.json$", "^service[-_]account",
}
local BUILT = {
  "%.o$", "%.a$", "%.so$", "%.dylib$", "%.class$", "%.jar$", "%.pyc$", "^%.ds_store$",
}

local function any(name, patterns)
  for _, pattern in ipairs(patterns) do
    if name:find(pattern) then return true end
  end
  return false
end

--- Whether a file called `name` is likely a secret.
--- @param name string  without its folder
function M.secret_name(name) return any(name:lower(), SECRETS) end

--- How much of `path` is kept, the one rule every store follows: "full"
--- history under home, the "newest" save elsewhere (what its undo file was
--- written for), nil for secrets, generated files and tool folders. A folder
--- answers for all that is in it.
--- @param path string  absolute, links followed
--- @param home string
--- @return "full"|"newest"|nil
function M.class(path, home)
  local under = path:sub(1, #home + 1) == home .. "/"
  local inside = under and path:sub(#home + 2) or path
  if M.excluded(inside) then return nil end
  if under and not inside:match("^Library/") then return "full" end
  return "newest"
end

--- Whether `relative` is never kept, and why: a tool "folder" on its way,
--- a "secret" or "built" file at its end. The rule `M.class` and a
--- project's snapshot share.
--- @param relative string
--- @return boolean, "folder"|"secret"|"built"|nil
function M.excluded(relative)
  for part in relative:gmatch("[^/]+") do
    if FOLDERS[part] then return true, "folder" end
  end
  local name = (relative:match("[^/]+$") or ""):lower()
  if M.secret_name(name) then return true, "secret" end
  if any(name, BUILT) then return true, "built" end
  return false
end

--- What a project's record says it is: a manifest of its files.
M.SNAPSHOT_WHY = { snapshot = true, keep = true }

--- Whether `path` has a full history.
--- @param path string  absolute
--- @param home string
function M.wanted(path, home) return M.class(path, home) == "full" end

--- The versions that stay, of a list oldest first. Buckets are fixed minutes
--- of the clock: a window that slides with each save could go on replacing.
--- @param versions HistoryVersion[]
--- @param now integer
--- @return HistoryVersion[]
function M.thin(versions, now)
  local newest = versions[#versions]
  if newest and newest.class == "newest" then
    return vim.tbl_filter(function(version) return version == newest or version.label ~= nil end, versions)
  end
  local last_of, current = {}, nil
  for index, version in ipairs(versions) do
    if version.why == "save" then last_of[math.floor(version.time / M.BUCKET)] = index end
    -- A project's snapshot now: what its changes are measured from.
    if M.SNAPSHOT_WHY[version.why] then current = index end
  end
  local kept = {}
  for index, version in ipairs(versions) do
    local age = now - version.time
    local thinned = age > M.FRESH and version.why == "save" and last_of[math.floor(version.time / M.BUCKET)] ~= index
    if index == #versions or index == current or version.label or (age <= M.MAX_AGE and not thinned) then
      kept[#kept + 1] = version
    end
  end
  -- The cap takes the oldest of what has no label.
  local over = #kept - M.MAX_VERSIONS
  if over <= 0 then return kept end
  local last, base = kept[#kept], current and versions[current]
  return vim.tbl_filter(function(version)
    if over > 0 and not version.label and version ~= last and version ~= base then
      over = over - 1
      return false
    end
    return true
  end, kept)
end

--- What to drop, oldest first, for every text stored to fit in `cap` bytes.
--- A version's `named` texts ({ hash, size }: a snapshot's files) count too,
--- each text once however many name it. Each file's newest is spared, and
--- a project's current snapshot, even when that leaves too much.
--- @param files table<string, HistoryVersion[]>
--- @param cap integer
--- @return table<string, table<integer, true>>  file -> index -> true
function M.over_cap(files, cap)
  local uses, sizes, total, queue = {}, {}, 0, {}
  local function use(hash, size, by)
    if not uses[hash] then
      sizes[hash] = size
      total = total + size
    end
    uses[hash] = (uses[hash] or 0) + by
    if uses[hash] == 0 then total = total - sizes[hash] end
  end
  for file, versions in pairs(files) do
    local current
    for index, version in ipairs(versions) do
      if M.SNAPSHOT_WHY[version.why] then current = index end
    end
    for index, version in ipairs(versions) do
      use(version.hash, version.size, 1)
      for _, text in ipairs(version.named or {}) do use(text.hash, text.size, 1) end
      if index < #versions and index ~= current then queue[#queue + 1] = { file = file, index = index, version = version } end
    end
  end
  table.sort(queue, function(a, b)
    if a.version.time ~= b.version.time then return a.version.time < b.version.time end
    if a.file ~= b.file then return a.file < b.file end
    return a.index < b.index
  end)
  local dropped = {}
  for _, entry in ipairs(queue) do
    if total <= cap then break end
    dropped[entry.file] = dropped[entry.file] or {}
    dropped[entry.file][entry.index] = true
    use(entry.version.hash, entry.version.size, -1)
    for _, text in ipairs(entry.version.named or {}) do use(text.hash, text.size, -1) end
  end
  return dropped
end

return M
