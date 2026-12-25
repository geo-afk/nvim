-- tests/bigfile_spec.lua
-- Very large files ask before they are read; large ones open in light mode.

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

vim.cmd("filetype on")
vim.o.swapfile = false
vim.o.hidden = true
local bigfile = require("custom.bigfile")
bigfile.ASK_BYTES, bigfile.LIGHT_BYTES = 40000, 10000
bigfile.LONG_LINE_BYTES, bigfile.HEAD_BYTES, bigfile.HEAD_LINES = 2000, 5000, 100

local root = vim.fn.tempname():gsub("\\", "/")
vim.fn.mkdir(root, "p")
local function write(name, lines)
  local path = root .. "/" .. name
  vim.fn.writefile(lines, path)
  return path
end
local function rows(n)
  local out = {}
  for i = 1, n do out[i] = ('{"id": %05d}'):format(i) end
  return out
end
local small = write("small.json", rows(100))
local large = write("large.json", rows(1000))
local huge = write("huge.json", rows(5000))
local minified = write("minified.json", { ("x"):rep(3000) })
local named = write("huge_named.json", rows(5000))

vim.fn.bufadd(named) -- there before setup, as a file on the command line is
bigfile.setup()

local function press(keys) vim.api.nvim_feedkeys(vim.keycode(keys), "xt", false) end
local function count() return vim.api.nvim_buf_line_count(0) end
local function text() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n") end

vim.cmd.edit(small)
eq({ vim.bo.filetype, count(), vim.b.bigfile }, { "json", 100, nil }, "a small file is opened as ever")
eq(#vim.api.nvim_get_autocmds({ event = "BufReadCmd", group = "BigFile" }), 1, "and nothing reads it for Neovim")

vim.cmd.edit(large)
eq({ vim.bo.filetype, count(), vim.bo.undofile }, { "bigfile", 1000, false }, "a large one is light")
vim.cmd("BigFileFull")
eq(vim.bo.filetype, "json", ":BigFileFull gives it its filetype")
vim.cmd.edit(minified)
eq(vim.bo.filetype, "bigfile", "a smaller file of very long lines is light too")

vim.cmd.edit(named)
eq(vim.bo.buftype, "nofile", "a file named on the command line asks")

local before = vim.uv.fs_stat(huge).size
vim.cmd.edit(huge)
eq({ vim.bo.buftype, vim.bo.modifiable, vim.bo.modified }, { "nofile", false, false }, "a very large one is not read")
assert(text():find("huge.json is very large", 1, true), "it says so")
pcall(vim.cmd, "silent write!")
pcall(vim.cmd, "silent wall!")
eq(vim.uv.fs_stat(huge).size, before, "the question cannot be saved over the file")

press("p")
eq({ count() <= 100, vim.fn.getline(1), vim.bo.modifiable }, { true, '{"id": 00001}', false }, "p shows the beginning")
pcall(vim.cmd, "silent write!")
eq(vim.uv.fs_stat(huge).size, before, "nor can the beginning")

press("o")
eq({ vim.bo.buftype, vim.bo.filetype, count(), vim.bo.modifiable, vim.bo.modified },
  { "", "bigfile", 5000, true, false }, "o reads all of it, light")
eq(vim.fn.maparg("q", "n"), "", "with the keys as they were")
pcall(vim.cmd, "silent undo")
eq(count(), 5000, "u does not go back to the question")
vim.api.nvim_buf_set_lines(0, 0, 1, false, { "changed" })
vim.cmd("silent write")
eq(vim.fn.readfile(huge, "", 1)[1], "changed", "and it is saved like any file")
vim.cmd("silent edit!")
eq({ vim.bo.buftype, count() }, { "", 5000 }, "reading it again does not ask again")

vim.cmd("bdelete")
vim.cmd.edit(huge)
eq(vim.bo.buftype, "nofile", "opened anew, it asks again")
vim.cmd("vsplit")
local buf = vim.api.nvim_get_current_buf()
press("q")
eq({ vim.api.nvim_buf_is_valid(buf), #vim.api.nvim_list_wins() }, { false, 2 }, "q closes the buffer, not the windows")

vim.api.nvim_create_autocmd("BufReadCmd", { pattern = "*.json", callback = function() vim.fn.setline(1, "own reader") end })
vim.cmd.edit(huge)
eq(vim.fn.getline(1), "own reader", "a kind of file with a reader of its own is left to it")

vim.cmd("silent %bwipeout!")
vim.fn.delete(root, "rf")
print("bigfile_spec: ok")
