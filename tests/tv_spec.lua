-- tests/tv_spec.lua
-- What is chosen in Television reaches the channel's action.  Uses a stand-in
-- for tv that behaves as it does: draws on stderr, answers on stdout.

local function ok(value, message)
  if not value then error(message, 2) end
end

local dir = vim.fn.tempname() .. " with a space"
vim.fn.mkdir(dir, "p")
local fake
if vim.fn.has("win32") == 1 then
  fake = dir .. "\\faketv.cmd"
  vim.fn.writefile({
    "@echo off\r", "echo drawing 1>&2\r",
    'if "%1"=="files" (echo tv:one.txt& echo tv:two words.txt)\r',
    'if "%1"=="pwsh-history" echo typed query\r', 'if "%1"=="broken" exit /b 3\r', "exit /b 0\r",
  }, fake)
else
  fake = dir .. "/faketv"
  vim.fn.writefile({
    "#!/bin/sh", "echo drawing >&2",
    'case "$1" in files) printf "tv:one.txt\\ntv:two words.txt\\n";; pwsh-history) echo typed query;; broken) exit 3;; esac',
  }, fake)
  vim.uv.fs_chmod(fake, 493)
end

local tv = require("custom.tv")
tv.setup({ tv_binary = fake, keybindings = false, picker_key = "" })
local home = vim.api.nvim_get_current_win()

local function run(channel)
  local got, win
  local finished = false
  local terminal = require("ui.terminal")
  local create = terminal.create_terminal
  terminal.create_terminal = function(cmd, opts)
    local on_exit = opts.on_exit
    opts.on_exit = function(code) on_exit(code); finished = true end
    return create(cmd, opts)
  end
  tv.open(channel, { action = function(entries) got, win = entries, vim.api.nvim_get_current_win() end })
  terminal.create_terminal = create
  ok(vim.wait(10000, function() return finished end, 20), channel .. ": tv never finished")
  return got, win
end

local got, win = run("files")
ok(vim.deep_equal(got, { "one.txt", "two words.txt" }), "every chosen entry arrives: " .. vim.inspect(got))
ok(win == home, "the action runs in the window tv was opened from")
ok(#vim.api.nvim_list_wins() == 1, "tv's window is gone by then")

ok(run("nothing") == nil, "cancelling runs no action")
ok(#vim.api.nvim_list_wins() == 1, "and closes the window")

ok(run("pwsh-history") == nil, "a query that matched nothing is not a result to run")

ok(run("broken") == nil, "a failure runs no action")
ok(#vim.api.nvim_list_wins() == 2, "and stays on screen to be read")
vim.cmd("silent! only!")

vim.fn.delete(dir, "rf")
print("tv_spec: ok")
