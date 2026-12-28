-- A file that is busy for a moment is looked at again; a watcher that fails is reported.
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local watch = require("utils.lsp_watch")

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s: expected %s, got %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local EPERM = "EPERM: operation not permitted"
eq(watch.busy_file(EPERM .. ": C:/p/target/A.class (watching C:/p)"), "C:/p/target/A.class", "the file is found")
eq(watch.busy_file(EPERM .. " (watching C:/p)"), nil, "a failing watcher has no file")
eq(watch.busy_file("ENOENT: no such file or directory: C:/p/x (watching C:/p)"), nil, "other errors are not ours")

local there = vim.fn.tempname()
vim.fn.writefile({ "x" }, there)
there = vim.fs.normalize(there)
local gone = there .. "-gone"

local on_error, cancelled
local reported, changes = {}, {}
local cancel = watch.wrap(function(_, opts)
  on_error = opts.on_error
  return function()
    cancelled = true
  end
end)({}, {
  on_error = function(err)
    reported[#reported + 1] = err
  end,
}, function(path, change_type)
  changes[path] = change_type
end)

on_error(EPERM .. ": " .. there .. " (watching C:/p)")
on_error(EPERM .. ": " .. gone .. " (watching C:/p)")
on_error(EPERM .. " (watching C:/p)")
vim.wait(3000, function()
  return changes[there] and changes[gone]
end)
local types = vim._watch.FileChangeType
eq(changes, { [there] = types.Created, [gone] = types.Deleted }, "both changes are sent")
eq(reported, { EPERM .. " (watching C:/p)" }, "only the failing watcher is reported")

changes = {}
on_error(EPERM .. ": " .. there .. " (watching C:/p)")
cancel()
vim.wait(400)
eq({ changes, cancelled }, { {}, true }, "nothing is sent after the watcher is stopped")

vim.fn.delete(there)
print("LSP watch tests passed")
