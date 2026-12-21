--- A project's files at one moment: path -> { hash, size, mode, sec, nsec }.
---
--- Kept in the history store as one text, so a snapshot is a version like
--- any other: its files' texts are store objects, named by `hash`. `sec` and
--- `nsec` are the file's time when it was hashed, so an unchanged file is not
--- read again. Pure.
local M = {}

--- 2: secrets and large files are listed (`not_kept`). A manifest with no
--- version is 1, from before: it never names a secret.
M.VERSION = 2

---@class ManifestFile
---@field hash string
---@field size integer
---@field mode string  "100644" or "100755"
---@field sec integer
---@field nsec integer
---@field not_kept string|nil  "secret" (never read: `hash` is its size and time) or "too large" (hashed, not stored)

--- One text for `files`, the same for the same files: sorted by path.
--- @param files table<string, ManifestFile>
--- @return string
function M.encode(files)
  local names = vim.tbl_keys(files)
  table.sort(names)
  local rows = {}
  for index, name in ipairs(names) do
    local file = files[name]
    rows[index] = { name, file.hash, file.size, file.mode, file.sec or 0, file.nsec or 0, file.not_kept }
  end
  return vim.json.encode({ version = M.VERSION, files = rows })
end

--- The files of a text `M.encode` made, or nil; and its version.
--- @param text string|nil
--- @return table<string, ManifestFile>|nil, integer|nil
function M.decode(text)
  local ok, value = pcall(vim.json.decode, text or "")
  if not ok or type(value) ~= "table" or type(value.files) ~= "table" then return nil end
  local out = {}
  for _, row in ipairs(value.files) do
    if type(row) == "table" and type(row[1]) == "string" and type(row[2]) == "string" then
      out[row[1]] = { hash = row[2], size = tonumber(row[3]) or 0, mode = tostring(row[4] or "100644"),
        sec = tonumber(row[5]) or 0, nsec = tonumber(row[6]) or 0, not_kept = type(row[7]) == "string" and row[7] or nil }
    end
  end
  return out, tonumber(value.version) or 1
end

--- `base` as the rules of now would have made it: a manifest of version 1
--- never named a secret, so the secrets in `now` are taken as they are.
--- @param base table<string, ManifestFile>
--- @param version integer
--- @param now table<string, ManifestFile>
--- @return table<string, ManifestFile>
function M.upgrade(base, version, now)
  if version >= 2 then return base end
  local out = vim.deepcopy(base)
  for name, file in pairs(now) do
    if file.not_kept == "secret" and not out[name] then out[name] = vim.deepcopy(file) end
  end
  return out
end

--- What changed from `base` to `now`, a file once, in path order: its
--- entry `before` (nil when added) and `after` (nil when deleted).
--- @param base table<string, ManifestFile>
--- @param now table<string, ManifestFile>
--- @return { file: string, before: ManifestFile|nil, after: ManifestFile|nil }[]
function M.diff(base, now)
  local names = {}
  for name in pairs(base) do names[name] = true end
  for name in pairs(now) do names[name] = true end
  local sorted = vim.tbl_keys(names)
  table.sort(sorted)
  local out = {}
  for _, name in ipairs(sorted) do
    local a, b = base[name], now[name]
    if not a or not b or a.hash ~= b.hash or a.mode ~= b.mode then
      out[#out + 1] = { file = name, before = a, after = b }
    end
  end
  return out
end

--- Every text a record names: the files of a manifest, or the files before
--- and after each change of an undo (`{ changes = { { before, after } } }`).
--- @param text string
--- @return table<string, integer>  hash -> size
function M.hashes(text)
  local out = {}
  local files = M.decode(text)
  if files then
    for _, file in pairs(files) do out[file.hash] = file.size end
    return out
  end
  local ok, value = pcall(vim.json.decode, text)
  if not ok or type(value) ~= "table" or type(value.changes) ~= "table" then return out end
  for _, change in ipairs(value.changes) do
    for _, side in ipairs({ "before", "after" }) do
      if type(change) == "table" and type(change[side]) == "table" and type(change[side].hash) == "string" then
        out[change[side].hash] = tonumber(change[side].size) or 0
      end
    end
  end
  return out
end

return M
