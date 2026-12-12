-- Edit-to-operate mode, undo, sort modes and the changes view.

local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed")
  end
end

local function assert_eq(actual, expected, message)
  if actual ~= expected then
    error((message or "values differ") .. "\nexpected: " .. vim.inspect(expected) .. "\nactual: " .. vim.inspect(actual))
  end
end

local root = vim.fn.tempname():gsub("\\", "/")
vim.opt.swapfile = false
vim.opt.shadafile = "NONE"

-- No git, no external listers: keep the spec hermetic.  File operations
-- (copy/delete run PowerShell or cp/rm) still use the real vim.system.
local real_system = vim.system
vim.system = function(cmd, opts, on_exit)
  local exe = type(cmd) == "table" and cmd[1] or ""
  if exe ~= "git" and exe ~= "rg" and exe ~= "fd" then
    return real_system(cmd, opts, on_exit)
  end
  local result = { code = 1, stdout = "", stderr = "" }
  if on_exit then
    vim.schedule(function()
      on_exit(result)
    end)
  end
  return { wait = function() return result end }
end
vim.lsp.get_clients = function()
  return {}
end

local function path(rel)
  return root .. "/" .. rel
end

local function write_file(rel, text)
  vim.fn.mkdir(vim.fn.fnamemodify(path(rel), ":h"), "p")
  local fd = assert(io.open(path(rel), "wb"))
  fd:write(text or "")
  fd:close()
end

local function exists(rel)
  return vim.uv.fs_stat(path(rel)) ~= nil
end

local function wait_for(message, predicate)
  assert_ok(vim.wait(3000, predicate, 20), message)
end

write_file("src/a.lua", "A")
write_file("src/b.lua", "BBBBBBBB")
write_file("src/inner/i.lua", "I")
write_file("docs/readme.md", "R")
write_file("top.txt", "T")

local explorer = require("custom.explorer")
local S = require("custom.explorer.state")
local E = require("custom.explorer.edit")
local undo = require("custom.explorer.undo")
local render = require("custom.explorer.render")
local actions = require("custom.explorer.actions")

explorer.setup({ projects = { store_path = path(".projects.json") }, delete_to_trash = false })

local function line_index(pattern)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(S.buf, 0, -1, false)) do
    if l:find(pattern, 1, true) then
      return i, l
    end
  end
end

local function set_line(i, text)
  vim.api.nvim_buf_set_lines(S.buf, i - 1, i, false, text and { text } or {})
end

local function rerender_with(open)
  for _, rel in ipairs(open) do
    S.open_dirs[path(rel)] = true
  end
  local tok = S.build_tok
  render.render()
  wait_for("tree should rebuild", function()
    return S.build_tok > tok and #S.items > 0 and not vim.tbl_isempty(S.items[1])
  end)
  vim.wait(100)
end

local function run()
  explorer.open({ root = root })
  wait_for("explorer should populate", function()
    return #S.items >= 3
  end)
  rerender_with({ "src", "src/inner", "docs" })

  -- ── Sort by size: larger files first, folders still first ────────────
  S.sort_mode = "size"
  S.scan_cache = {}
  rerender_with({})
  local a_i, b_i
  for i, it in ipairs(S.items) do
    if it.name == "a.lua" then a_i = i end
    if it.name == "b.lua" then b_i = i end
  end
  assert_ok(b_i < a_i, "size sort should put the larger b.lua first")
  S.sort_mode = nil
  S.scan_cache = {}
  rerender_with({})

  -- ── Changes view lists only files git reports ────────────────────────
  S.git = { [path("docs/readme.md")] = "M" }
  S.view = "changes"
  rerender_with({})
  local names = {}
  for _, it in ipairs(S.items) do
    names[#names + 1] = it.name
  end
  assert_eq(table.concat(names, ","), "docs,readme.md", "changes view should show the changed file and its folder")
  S.view, S.git = nil, {}
  rerender_with({})

  -- ── Edit mode: rename, delete, move, copy (indented), create ──────────
  vim.api.nvim_set_current_win(S.win)
  E.enter()
  assert_ok(S.edit_mode, "edit mode should start")
  assert_eq(vim.bo[S.buf].buftype, "acwrite", "edit buffer should be writable via BufWriteCmd")

  local i, l = line_index("a.lua")
  set_line(i, (l:gsub("a%.lua$", "alpha.lua")))
  i = line_index("b.lua")
  set_line(i, nil)
  i, l = line_index("readme.md")
  set_line(i, nil)
  local si = line_index(" src")
  vim.api.nvim_buf_set_lines(S.buf, si, si, false, { l })
  local _, tl = line_index("top.txt")
  local di = line_index(" docs")
  vim.api.nvim_buf_set_lines(S.buf, di, di, false, { "  " .. tl })
  si = line_index(" src")
  vim.api.nvim_buf_set_lines(S.buf, si, si, false, { "note.md" })

  local entries, perr = E._parse()
  assert_ok(entries, perr)
  local plan, err = E._plan(entries)
  assert_ok(plan, err)
  assert_eq(#plan.copies, 1, "one copy")
  assert_eq(#plan.moves, 2, "rename + move")
  assert_eq(#plan.deletes, 1, "one delete")
  assert_eq(#plan.creates, 1, "one create")

  local done = false
  E._execute(plan, function(errors)
    assert_eq(#errors, 0, table.concat(errors, "\n"))
    done = true
  end)
  wait_for("edit plan should finish", function()
    return done
  end)
  assert_ok(exists("src/alpha.lua") and not exists("src/a.lua"), "rename applied")
  assert_ok(not exists("src/b.lua"), "delete applied")
  assert_ok(exists("src/readme.md") and not exists("docs/readme.md"), "move applied")
  assert_ok(exists("docs/top.txt") and exists("top.txt"), "copy applied, original kept")
  assert_ok(exists("src/note.md"), "create applied")
  E.cancel()
  assert_ok(not S.edit_mode and vim.bo[S.buf].buftype == "nofile", "leaving edit mode restores the tree buffer")

  -- ── Undo reverts the batch (except the delete) ───────────────────────
  local entry = undo.pop()
  assert_ok(entry, "edit batch should be undoable")
  local undone = false
  entry.revert(function(ok, uerr)
    assert_ok(ok, uerr)
    undone = true
  end)
  wait_for("undo should finish", function()
    return undone
  end)
  assert_ok(exists("src/a.lua") and exists("docs/readme.md"), "undo restores renames and moves")
  assert_ok(not exists("docs/top.txt") and not exists("src/note.md"), "undo removes copies and creates")

  -- ── Conflicts are refused before touching the disk ───────────────────
  rerender_with({ "src", "docs" })
  E.enter()
  i, l = line_index(" docs")
  set_line(i, (l:gsub("docs$", "src")))
  local _, conflict = E._plan(E._parse())
  assert_ok(conflict and conflict:find("two entries would be src", 1, true), "duplicate targets should be refused")
  E.cancel()
  assert_ok(exists("docs/readme.md"), "a refused plan must not change anything")

  -- ── Creating an existing name never empties it ───────────────────────
  assert_eq(table.concat(vim.fn.readfile(path("top.txt"))), "T", "top.txt must keep its content")
  _ = actions
end

local ok, e = xpcall(run, debug.traceback)
pcall(explorer.close, { wipe = true })
vim.fn.delete(root, "rf")
if not ok then
  error(e)
end
