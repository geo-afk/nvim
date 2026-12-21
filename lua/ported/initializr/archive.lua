--- What may be unpacked from a project archive, and which file to open after.
---
--- The archive is asked for with `baseDir=<artifact>`, so every entry in it
--- belongs under that one directory. This checks the listing (`tar -tzf`)
--- says so before anything is unpacked. It is one of two guards: the listing
--- cannot show where a symbolic link points, so the boundary also unpacks
--- into an empty staging directory and moves only `<artifact>/` out of it.
---
--- Pure: listing text and names in, answers out.
local M = {}

--- The entries of a `tar -tzf` listing: one per line, without a directory's
--- trailing slash, a leading `./` or a carriage return.
--- @param listing string
--- @return string[]
function M.entries(listing)
  local out = {}
  for line in tostring(listing or ""):gmatch("[^\n]+") do
    line = line:gsub("\r$", ""):gsub("^%./", ""):gsub("/+$", "")
    if line ~= "" then out[#out + 1] = line end
  end
  return out
end

local function inside(entry, base)
  if entry ~= base and entry:sub(1, #base + 1) ~= base .. "/" then return false end
  -- Backslashes and drive letters are a Windows path, which this archive
  -- never holds; `..` anywhere is a way out.
  if entry:find("\\", 1, true) or entry:find(":", 1, true) then return false end
  for part in entry:gmatch("[^/]+") do
    if part == ".." then return false end
  end
  return true
end

--- Whether every entry is `base` or under it.
--- @param entries string[]
--- @param base string
--- @return true|nil
--- @return string|nil why not
function M.check(entries, base)
  if #entries == 0 then return nil, "the archive is empty" end
  for _, entry in ipairs(entries) do
    if not inside(entry, base) then
      return nil, ("the archive has a file outside %s/: %s"):format(base, entry)
    end
  end
  return true
end

local EXTENSION = { java = "java", kotlin = "kt", groovy = "groovy" }

--- The file to open once the project is there: the application class in the
--- chosen language, or else the build file.
--- @param entries string[]
--- @param base string
--- @param language string
--- @return string|nil  a path relative to where the archive was unpacked
function M.application(entries, base, language)
  local source = ("^%s/src/main/%s/.+Application%%.%s$"):format(
    vim.pesc(base), vim.pesc(language), vim.pesc(EXTENSION[language] or language))
  local build
  for _, entry in ipairs(entries) do
    if entry:match(source) then return entry end
    local name = entry:sub(#base + 2)
    if not build and (name == "build.gradle.kts" or name == "build.gradle" or name == "pom.xml") then
      build = entry
    end
  end
  return build
end

return M
