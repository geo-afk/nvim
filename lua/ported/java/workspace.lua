--- One jdtls workspace per project, not per project folder name.
---
--- The workspace was `stdpath('cache')/jdtls/<folder name>/workspace`, the
--- name LazyVim's Java extra gives it. Two projects in folders of the same
--- name — `demo`, `app`, `shop` — shared it, and opening one made jdtls
--- delete the other from the workspace and import this one from scratch:
--- "Deleting '/demo'" was 1.3 s of a cold start, and the other project paid
--- it back on its next start. Fourteen of the twenty workspaces on the
--- machine this was found on held another folder's project, or none.
---
--- So the name is the folder's and a hash of its path. A workspace under the
--- old name whose projects are all inside this project's folder is this
--- project's, and is moved to the new name rather than built again.
local uf = require("ported.utils.file")
local M = {}

--- The workspace's name for the project at `root`.
--- @param root string  absolute path
--- @return string
function M.key(root)
  root = root:gsub("/+$", "")
  return ("%s-%s"):format(vim.fs.basename(root), vim.fn.sha256(root):sub(1, 8))
end

--- jdtls's own project for files outside any build; it lives in the
--- workspace and says nothing about whose workspace it is.
local SCRATCH = "jdt.ls-java-project"

--- Whether every project recorded in the workspace at `dir` is at `root` or
--- under it, and there is at least one.
--- @param dir string  the `workspace` directory
--- @param root string
--- @return boolean
function M.holds(dir, root)
  local projects = vim.fs.joinpath(dir, ".metadata", ".plugins", "org.eclipse.core.resources", ".projects")
  local found = false
  for name, kind in vim.fs.dir(projects) do
    if kind == "directory" and name ~= SCRATCH then
      local record = uf.bytes(vim.fs.joinpath(projects, name, ".location")) or ""
      -- `URI//file:<path>`, then a NUL: Eclipse's binary record.
      local location = record:match("URI//file:([^%z]+)")
      if not location then return false end
      location = location:gsub("/+$", "")
      if location ~= root and location:sub(1, #root + 1) ~= root .. "/" then return false end
      found = true
    end
  end
  return found
end

--- The workspace name for `root` under `cache` (`stdpath('cache')/jdtls`),
--- moving this project's workspace from its old name when there is one.
--- @param root string
--- @param cache string
--- @return string
function M.name(root, cache)
  root = root:gsub("/+$", "")
  local key = M.key(root)
  local new = vim.fs.joinpath(cache, key)
  local old = vim.fs.joinpath(cache, vim.fs.basename(root))
  if not vim.uv.fs_stat(new) and vim.uv.fs_stat(old) and M.holds(vim.fs.joinpath(old, "workspace"), root) then
    vim.uv.fs_rename(old, new)
  end
  return key
end

return M
