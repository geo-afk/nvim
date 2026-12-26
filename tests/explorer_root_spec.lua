-- The root the user sets is there again after a restart, with a session or
-- without, and a project without Git is still found.

local function eq(actual, expected, message)
  if actual ~= expected then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local config = vim.fn.getcwd():gsub("\\", "/")
local base = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")):gsub("\\", "/") .. "/roots"
local project = base .. "/shop"
local plain = base .. "/plain"
local session = base .. "/session.vim"
local deep = project .. "/src/main/java/dev/App.java"
for _, file in ipairs({ deep, project .. "/pom.xml", project .. "/docs/a.md", plain .. "/one/two/x.txt", base .. "/away/pom.xml", base .. "/away/src/B.java" }) do
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  vim.fn.writefile({ "x" }, file)
end

local chan
local function lua(code, ...)
  return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
end
local function start(cwd)
  if chan then
    vim.fn.jobstop(chan)
  end
  chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "-u", "NONE", "-i", "NONE", "--cmd",
    "set noswapfile hidden runtimepath^=" .. config:gsub(" ", "\\ ") },
    { rpc = true, cwd = cwd, env = { XDG_DATA_HOME = base .. "/data", XDG_STATE_HOME = base .. "/data" } })
  vim.rpcrequest(chan, "nvim_ui_attach", 140, 45, { rgb = true })
  lua([[
    vim.o.sessionoptions = "blank,buffers,curdir,folds,help,tabpages,winsize,localoptions,skiprtp"
    require("utils.session_panels").setup()
    require("custom.loader").register({ { mod = "custom.explorer", config = function(m) m.setup() end } })
    require("custom.loader").load("custom.explorer")
  ]])
end
local function edit(file)
  lua("vim.cmd('noautocmd edit ' .. vim.fn.fnameescape(...))", file)
end
local function open(file)
  if file then
    edit(file)
  end
  lua("require('custom.explorer').open()")
end
local function root()
  return lua("return require('custom.explorer.state').root")
end
local function act(name)
  lua("require('custom.explorer.actions')[...]()", name)
end

start(project)
open(deep)
eq(root(), project, "a Maven project without Git is found by its pom.xml")
act("go_up")
eq(root(), base, "- goes up")
lua("vim.cmd('mksession! ' .. vim.fn.fnameescape(...))", session)

start(project)
open(deep)
eq(root(), base, "the root set is there after a restart")
eq(lua("return require('custom.explorer.state').home_root"), project, "and = still knows the project")

start(project)
lua("vim.cmd('silent source ' .. vim.fn.fnameescape(...))", session)
vim.wait(8000, function() return root() ~= vim.NIL and root() ~= nil end, 50)
eq(root(), base, "also when a session brings the explorer back")

act("reset_view")
start(project)
open(deep)
eq(root(), project, "= is remembered too")
lua("vim.cmd('Explorer')")
lua("vim.cmd('Explorer ' .. vim.fn.fnameescape(...))", project .. "/docs")

start(project)
open(deep)
eq(root(), project .. "/docs", "a narrower root stays, though the file is elsewhere in the project")
lua("require('custom.explorer').close()")
open()
eq(root(), project .. "/docs", "and when the explorer is closed and opened")
lua("require('custom.explorer').reveal(...)", deep)
eq(root(), project, "asking for the file does show it")
lua("require('custom.explorer').close()")
open(base .. "/away/src/B.java")
eq(root(), base .. "/away", "a file of another project shows that project")

start(plain)
open(plain .. "/one/two/x.txt")
eq(root(), plain, "without any marker: the working directory, not the file's folder")

vim.fn.jobstop(chan)
vim.fn.delete(base, "rf")
print("explorer_root_spec: ok")
