--- What kind of project something belongs to, and the colour it is given.
---
--- The tabline colours a buffer's tab by it and the command line its border.
--- They each had a detector, which disagreed about the same directory.
local accents = require("ui.theme.accents")

local M = {}

--- @class ui.Project
--- @field root string   its directory, "" when there is none
--- @field name string   that directory's name
--- @field type string   a kind below, "generic", or "none"
--- @field color string  hex

--- What marks a kind, first match wins: a Go service with a package.json for
--- its frontend is a Go project.
local KINDS = {
  { "Cargo.toml", "rust" },
  { "go.mod", "go" },
  { "package.json", "web" },
  { "requirements.txt", "python" },
  { "pyproject.toml", "python" },
  { "init.lua", "lua" },
  { "Makefile", "c_cpp" },
}

--- What makes a directory a root. Not init.lua: every Lua module has one.
local ROOTS = { ".git", "Cargo.toml", "go.mod", "package.json", "requirements.txt", "pyproject.toml", "Makefile" }

local NONE = { root = "", name = "", type = "none", color = accents.none }

local by_root, by_buffer = {}, {}

--- @param root string
--- @return ui.Project
function M.at(root)
  local known = by_root[root]
  if known then return known end
  local kind = "generic"
  for _, entry in ipairs(KINDS) do
    if vim.uv.fs_stat(root .. "/" .. entry[1]) then
      kind = entry[2]
      break
    end
  end
  known = { root = root, name = vim.fs.basename(root), type = kind, color = accents[kind] or accents.generic }
  by_root[root] = known
  return known
end

--- The project the editor is in.
--- @return ui.Project
function M.current()
  return M.at(vim.fs.normalize(vim.fn.getcwd()))
end

--- The project `buffer`'s file is in. Cached: the tabline asks on every draw.
--- @param buffer integer
--- @return ui.Project
function M.of(buffer)
  if not buffer or not vim.api.nvim_buf_is_valid(buffer) then return NONE end
  local known = by_buffer[buffer]
  if known then return known end
  local path = vim.api.nvim_buf_get_name(buffer)
  local root = path ~= "" and vim.fs.root(path, ROOTS) or nil
  known = root and M.at(root) or NONE
  by_buffer[buffer] = known
  return known
end

--- Forget what is known: about `buffer`'s project, or everything.
--- @param buffer integer|nil
function M.invalidate(buffer)
  if buffer then
    local known = by_buffer[buffer]
    if known then by_root[known.root] = nil end
    by_buffer[buffer] = nil
  else
    by_root, by_buffer = {}, {}
  end
end

return M
