-- The file watcher of the language servers: every change is told, a busy file
-- is looked at again, and many changes at once do not hold the editor up.
vim.opt.runtimepath:prepend(vim.fn.getcwd())
if vim.fn.has("win32") ~= 1 or not (vim._watch and vim._watch.active) then
  print("LSP watch tests skipped")
  return
end

local watch = require("utils.lsp_watch")
local types = vim._watch.FileChangeType

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s: expected %s, got %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local dir = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(dir .. "/skip", "p")
dir = vim.fs.normalize(vim.uv.fs_realpath(dir))

local function write(name, text)
  local file = assert(io.open(dir .. "/" .. name, "w"))
  file:write(text or "x")
  file:close()
end

local function start(rules, seen, errors)
  return watch.watch(rules, {
    uvflags = { recursive = true },
    exclude_pattern = { "**/skip/**" },
    on_error = function(err)
      errors[#errors + 1] = err
    end,
  }, function(path, change)
    seen[path] = change
  end)
end

local function has(tbl, key)
  return function()
    return tbl[key] ~= nil
  end
end

-- Who asked for what; two that watch the same directory share it.
local java, all, errors = {}, {}, {}
local stop_java = start({ { path = dir, pattern = "**/*.java" } }, java, errors)
local stop_all = start({ { path = dir, pattern = "**/*", events = { types.Created, types.Deleted } } }, all, errors)
vim.wait(300) -- the thread has to be up
write("A.java")
write("b.txt")
write("skip/C.java")
vim.wait(3000, function()
  return java[dir .. "/A.java"] and all[dir .. "/b.txt"]
end)
eq(java, { [dir .. "/A.java"] = types.Created }, "only what was asked for")
eq(all[dir .. "/b.txt"], types.Created, "a new file")
eq(all[dir .. "/skip/C.java"], nil, "what is excluded is not told")

vim.uv.fs_unlink(dir .. "/b.txt")
vim.wait(3000, function()
  return all[dir .. "/b.txt"] == types.Deleted
end)
eq(all[dir .. "/b.txt"], types.Deleted, "a deleted file")

write("Busy.java")
vim.wait(3000, has(java, dir .. "/Busy.java"))
eq(java[dir .. "/Busy.java"], types.Created, "a file that is written")
eq(errors, {}, "and nothing failed")

-- A build: every file is told, and no turn of the loop takes long.
for i = 1, 1500 do
  write(("Gen%d.java"):format(i))
  if i % 10 == 0 then
    vim.wait(1) -- another program would write them: Windows only holds so many changes
  end
end
local worst, last = 0, vim.uv.hrtime()
local timer = assert(vim.uv.new_timer())
timer:start(0, 1, function()
  local now = vim.uv.hrtime()
  worst, last = math.max(worst, (now - last) / 1e6), now
end)
local function told()
  local count = 0
  for i = 1, 1500 do
    count = count + (java[("%s/Gen%d.java"):format(dir, i)] and 1 or 0)
  end
  return count
end
vim.wait(20000, function()
  return told() == 1500
end, 100)
timer:close()
eq(told(), 1500, "every file of a build is told")
local budget = 60 * (tonumber(vim.env.NVIM_TEST_BUDGET_FACTOR) or 1)
assert(worst < budget, ("the loop stood still for %.0f ms"):format(worst))

-- One that stops leaves the other; a directory that is not there is an error.
stop_all()
java = {}
write("After.java")
vim.wait(500)
eq(all[dir .. "/After.java"], nil, "nothing after it was stopped")
stop_java()
eq(watch.active(), 0, "nothing is left behind")
start({ { path = dir .. "/nowhere", pattern = "**/*" } }, {}, errors)()
eq({ #errors, errors[1]:match("^ENOENT") }, { 1, "ENOENT" }, "a missing directory is reported")

vim.fn.delete(dir, "rf")
print(("LSP watch tests passed (longest turn %.0f ms)"):format(worst))
