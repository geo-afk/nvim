-- tests/diffbandit_spec.lua
-- custom.diffbandit: asking to install it, and what it is started with.
-- Nothing is installed: the programs are stand-ins.

local windows = vim.fn.has("win32") == 1

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local dir = vim.fs.normalize(vim.fn.tempname())
local bin, late, repo = dir .. "/bin", dir .. "/late", dir .. "/repo"
for _, d in ipairs({ bin, late, repo .. "/.git", repo .. "/src" }) do
  vim.fn.mkdir(d, "p")
end

local function program(where, name)
  local path = where .. "/" .. name .. (windows and ".cmd" or "")
  vim.fn.writefile(windows and { "@echo off" } or { "#!/bin/sh" }, path)
  vim.uv.fs_chmod(path, 493)
  return path
end

local old_path = vim.env.PATH
vim.env.PATH = bin

local ran, asked, answer = {}, nil, nil
local terminal = require("ui.terminal")
terminal.create_terminal = function(cmd, opts)
  ran[#ran + 1] = { cmd = cmd, opts = opts }
  return 1, vim.api.nvim_create_buf(false, true), 0
end
vim.ui.select = function(items, opts, cb)
  asked = { prompt = opts.prompt, items = vim.tbl_map(opts.format_item, items) }
  cb(answer and items[answer])
end
local told
vim.notify = function(text) told = text end

local diffbandit = require("custom.diffbandit")
diffbandit.bin_dirs = function() return { late } end
diffbandit.setup()

vim.cmd.edit(repo .. "/src/a.txt")
local function same_file(a, b, message)
  eq(vim.fs.normalize(a):lower(), vim.fs.normalize(b):lower(), message)
end

-- ── Missing ─────────────────────────────────────────────────────────────────
vim.cmd("DiffBandit")
eq({ #ran, asked }, { 0, nil }, "with nothing to install it with, nothing is asked")
assert(told:find("mise or cargo", 1, true), "but it says what is needed")

program(bin, "mise")
program(bin, "cargo")
answer = 3
vim.cmd("DiffBandit")
eq(asked.items, {
  "mise (prebuilt):  mise use -g github:CoreyKaylor/diffbandit",
  "cargo (compiles it):  cargo install --locked diffbandit",
  "Not now",
}, "what is offered, with the command that will run")
eq(#ran, 0, "Not now runs nothing")
answer = nil
vim.cmd("DiffBandit")
eq(#ran, 0, "nor does closing the question")

answer = 1
vim.cmd("DiffBandit log")
eq(ran[1].cmd, { "mise", "use", "-g", "github:CoreyKaylor/diffbandit" }, "the chosen one runs")
ran[1].opts.on_exit(1)
eq({ #ran, told }, { 1, "DiffBandit was not installed" }, "a failure is said and nothing opens")

-- Installed where Neovim's PATH does not reach, while another file is shown.
local installed = program(late, "diffbandit")
vim.cmd.enew()
ran[1].opts.on_exit(0)
vim.wait(200, function() return #ran == 2 end)
eq(#ran, 2, "once installed it opens")
same_file(ran[2].cmd[1], installed, "from where it was put")
eq(ran[2].cmd[2], "log", "with what was asked for")
same_file(ran[2].opts.cwd, repo, "at the repository it was asked for in")

-- ── Installed ───────────────────────────────────────────────────────────────
asked = nil
vim.cmd.edit(repo .. "/src/a.txt")
vim.api.nvim_feedkeys(vim.keycode(vim.fn.maparg("<leader>gv", "n") ~= "" and "<leader>gv" or "\\gv"), "mx", false)
eq({ #ran, asked }, { 3, nil }, "the key opens it without a question")

vim.cmd("DiffBandit diff % b.txt")
local cmd = ran[4].cmd
same_file(cmd[3], repo .. "/src/a.txt", "% is the current file")
same_file(cmd[4], vim.fn.getcwd() .. "/b.txt", "names are from Neovim's folder, not the repository")

vim.cmd("DiffBandit show HEAD~1")
eq({ ran[5].cmd[2], ran[5].cmd[3] }, { "show", "HEAD~1" }, "revisions are passed as they are")
eq(vim.fn.getcompletion("DiffBandit lo", "cmdline"), { "log" }, "subcommands complete")

-- ── The terminal both Git programs share ────────────────────────────────────
require("custom.lazygit").setup()
local key = vim.fn.maparg("<leader>gg", "n", false, true)
key.callback()
eq(ran[6].cmd, "lazygit", "lazygit still opens")
same_file(ran[6].opts.cwd, repo, "at the repository")
eq({ ran[6].opts.title, ran[6].opts.close_on_success }, { "LazyGit", true }, "as before")

vim.env.PATH = old_path
vim.cmd("%bwipeout!")
vim.fn.delete(dir, "rf")
print("diffbandit_spec: ok")
