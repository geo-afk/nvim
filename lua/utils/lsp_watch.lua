-- utils/lsp_watch.lua
-- On Windows a file that is being deleted or replaced cannot be looked at for
-- a moment: stat says EPERM. Neovim's watcher looks at every file right after
-- it changed, so a Java build that rewrites target/classes gave "file watcher
-- failed: EPERM" for a class file, and the server was never told of the change.
-- Here such a file is looked at again a little later, and the change is sent.
-- A watcher that itself fails is still reported.

local M = {}

local RETRY = 150 -- ms between two looks at a file
local TRIES = 5

--- The file an error is about, or nil when it is about the watcher itself:
--- "EPERM: operation not permitted: <file> (watching <root>)", where a watcher
--- that fails has no file.
---@param err string
---@return string|nil
function M.busy_file(err)
  for _, name in ipairs({ "EPERM", "EBUSY", "EACCES" }) do
    local path = err:match("^" .. name .. ": [^:]+: (.+) %(watching .+%)$")
    if path then
      return path
    end
  end
  return nil
end

--- Look at `path` until it can be seen or is gone, then say which.
---@param path string
---@param callback fun(path: string, change_type: integer)
---@param tries integer
local function look_again(path, callback, tries)
  vim.defer_fn(function()
    local stat, _, name = vim.uv.fs_stat(path)
    local types = vim._watch.FileChangeType
    if stat then
      callback(path, types.Created)
    elseif name == "ENOENT" then
      callback(path, types.Deleted)
    elseif tries > 1 then
      look_again(path, callback, tries - 1)
    end
  end, RETRY)
end

--- Wrap a watch function of vim.lsp._watchfiles.
---@param watch function
---@return function
function M.wrap(watch)
  return function(rules, opts, callback)
    local report = opts and opts.on_error
    if not report then
      return watch(rules, opts, callback)
    end
    local stopped = false
    local function changed(path, change_type)
      if not stopped then
        callback(path, change_type)
      end
    end
    opts = vim.tbl_extend("force", opts, {
      on_error = function(err)
        local path = M.busy_file(err)
        if not path then
          return report(err)
        end
        look_again(path, changed, TRIES)
      end,
    })
    local cancel = watch(rules, opts, callback)
    return function()
      stopped = true
      cancel()
    end
  end
end

function M.setup()
  if vim.fn.has("win32") ~= 1 then
    return
  end
  -- Not a public module: leave it alone if it is not what it was.
  local ok, watchfiles = pcall(require, "vim.lsp._watchfiles")
  if ok and type(watchfiles._watchfunc) == "function" and vim._watch and vim._watch.FileChangeType then
    watchfiles._watchfunc = M.wrap(watchfiles._watchfunc)
  end
end

return M
