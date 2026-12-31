-- tests/fold_imports_spec.lua
-- custom.fold_imports: which lines are folded, and when they are left alone.

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
vim.cmd("filetype on")
vim.o.hidden = true
vim.treesitter.language.register("tsx", "typescriptreact") -- nvim-treesitter does this

local fold_imports = require("custom.fold_imports")
fold_imports.setup()

local function settle()
  vim.wait(60)
end

---Closed folds of the current window, as { first, last } pairs.
local function closed()
  local found, lnum = {}, 1
  while lnum <= vim.fn.line("$") do
    local last = vim.fn.foldclosedend(lnum)
    if last ~= -1 then
      found[#found + 1] = { lnum, last }
      lnum = last
    end
    lnum = lnum + 1
  end
  return found
end

local function open(name, lines, at)
  local path = dir .. "/" .. name
  vim.fn.writefile(lines, path)
  vim.cmd("edit " .. (at and "+" .. at .. " " or "") .. vim.fn.fnameescape(path))
  settle()
end

local LUA = { 'local a = require("a")', 'local b = require("b").x', 'local c = require "c"', "", "local n = 1", "print(a)" }

-- ── What is folded ──────────────────────────────────────────────────────────
open("a.lua", LUA)
eq(closed(), { { 1, 3 } }, "the requires, not the code after them")
eq(vim.fn.line("."), 1, "the cursor stays")

open("short.lua", { 'local a = require("a")', 'local b = require("b")', "print(a, b)" })
eq(closed(), {}, "two lines are not worth a fold")

open("setup.lua", { 'local a = require("a").new({', "  x = 1,", "  y = 2,", "})", "print(a)" })
eq(closed(), {}, "a call that spans lines is code")

open("inc.c", { "#include <a.h>", "// ours", "#include <b.h>", "", '#include "c.h"', "", "int x;" })
eq(closed(), { { 1, 5 } }, "comments and blank lines between imports go with them")

local samples = {
  go = { { "package a", "", "import (", '\t"fmt"', '\t"os"', ")", "", "func f() {}" }, { 3, 6 } },
  java = { { "package a;", "", "import a.B;", "import a.C;", "import static a.D.e;", "", "/** Doc. */", "class X {}" }, { 3, 5 } },
  python = { { '"""Doc."""', "import os", "from a import (", "    b,", ")", "", "x = 1" }, { 2, 5 }, "py" },
  javascript = { { 'import a from "a"', 'import b from "b"', 'const { c } = require("c")', "", "a(b, c)" }, { 1, 3 }, "js" },
  typescript = { { "import {", "  a,", '} from "a"', "", "a()" }, { 1, 3 }, "ts" },
  tsx = { { "import {", "  a,", '} from "a"', "", "a()" }, { 1, 3 } },
  scss = { { '@use "a";', '@use "b";', '@import "c";', "", "a { b: c }" }, { 1, 3 } },
  groovy = { { "import a.b", "import a.c", "import a.d", "", "x = 1" }, { 1, 3 } },
}
for lang, sample in pairs(samples) do
  -- Only Neovim's own parsers are there on a machine without the plugins.
  if pcall(vim.treesitter.language.add, lang) and vim.treesitter.language.add(lang) then
    open("sample." .. (sample[3] or lang), sample[1])
    eq(closed(), { sample[2] }, lang)
  else
    print("skipped, no parser: " .. lang)
  end
end

-- ── When it is left alone ───────────────────────────────────────────────────
open("at.lua", LUA, 2)
eq(closed(), {}, "a file opened at an import shows it")

vim.cmd("buffer a.lua")
vim.cmd("1foldopen")
vim.cmd("buffer short.lua")
settle()
vim.cmd("buffer a.lua")
settle()
eq(closed(), {}, "a fold opened by hand stays open")

vim.cmd("new")
vim.wo.foldmethod = "marker"
open("marker.lua", LUA)
eq(closed(), {}, "another 'foldmethod' is left alone")
eq(vim.wo.foldmethod, "marker", "and is not changed")
vim.cmd("close")

-- ── Toggle ──────────────────────────────────────────────────────────────────
vim.cmd("buffer a.lua")
settle()
vim.cmd("FoldImports")
eq(closed(), { { 1, 3 } }, "toggle closes the fold that is there")
eq(vim.fn.foldlevel(2), 1, "and does not put a second one around it")
vim.cmd("FoldImports")
eq(closed(), {}, "toggle opens it")

vim.cmd("normal! zE")
vim.cmd("1,6fold")
vim.cmd("1foldopen")
vim.cmd("FoldImports")
eq(closed(), { { 1, 3 } }, "a larger fold around the imports is not closed for them")

-- ── Imports added while folded ──────────────────────────────────────────────
vim.cmd("normal! zE")
vim.cmd("FoldImports")
vim.api.nvim_buf_set_lines(0, 3, 3, false, { 'local d = require("d")' })
vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'local e = require("e")' })
vim.api.nvim_win_set_cursor(0, { 7, 3 })
vim.cmd("silent write")
settle()
eq(closed(), { { 1, 5 } }, "saving takes them into the fold")
eq(vim.fn.foldlevel(3), 1, "in one fold")
eq(vim.api.nvim_win_get_cursor(0), { 7, 3 }, "with the cursor where it was")

vim.cmd("1foldopen")
vim.api.nvim_buf_set_lines(0, 5, 5, false, { 'local f = require("f")' })
vim.cmd("silent write")
settle()
eq(closed(), {}, "saving never closes an open one")

vim.cmd("%bwipeout!")
vim.fn.delete(dir, "rf")
print("fold_imports_spec: ok")
