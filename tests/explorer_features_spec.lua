-- Paths, compact folders, the file clipboard and moves that fail half way.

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

local function read_file(rel)
  local fd = assert(io.open(path(rel), "rb"), rel .. " should exist")
  local text = fd:read("*a")
  fd:close()
  return text
end

local function exists(rel)
  return vim.uv.fs_stat(path(rel)) ~= nil
end

local function wait_for(message, predicate)
  assert_ok(vim.wait(8000, predicate, 20), message)
end

local tree = require("custom.explorer.tree")

-- ── Paths ─────────────────────────────────────────────────────────────────
assert_eq(tree.norm("C:\\"), "C:/", "a drive root keeps its slash: C: is that drive's current folder")
assert_eq(tree.parent("C:/Users"), "C:/", "the parent of a top folder is the drive root")
assert_eq(tree.parent("C:/"), "C:/", "which has no parent")
assert_eq(tree.parent("/home"), "/", "and the same for /")
assert_eq(tree.join("C:/", "Users"), "C:/Users", "joining to a root")
assert_ok(tree.within("C:/Users/a", "C:/"), "everything on the drive is within its root")
assert_ok(tree.within("/home", "/"), "and within /")
assert_ok(not tree.within("/home/ab", "/home/a"), "a longer name is not inside")

-- ── Setup ─────────────────────────────────────────────────────────────────
write_file("app/src/main/java/App.java", "app")
write_file("app/src/main/java/Util.java", "util")
write_file("docs/a.md", "one")
write_file("docs/b.md", "two")
write_file("other/keep.txt", "")

local S = require("custom.explorer.state")
local explorer = require("custom.explorer")
local actions = require("custom.explorer.actions")
local undo = require("custom.explorer.undo")
explorer.setup({ projects = { store_path = path(".projects.json") }, delete_to_trash = false, watch = "per_dir" })

local function item_named(name)
  for i, item in ipairs(S.items) do
    if item.name == name then
      return item, i
    end
  end
end

local function go_to(name)
  local found
  wait_for(name .. " should be listed", function()
    local _, i = item_named(name)
    found = i
    return i ~= nil
  end)
  vim.api.nvim_set_current_win(S.win)
  vim.api.nvim_win_set_cursor(S.win, { found, 0 })
end

local function press(key)
  vim.api.nvim_feedkeys(vim.keycode(key), "xt", false)
end

local function run()
  explorer.open({ root = root })

  -- ── Compact folders ──────────────────────────────────────────────────────
  go_to("app")
  press("<CR>")
  go_to("app/src/main/java")
  local row = item_named("app/src/main/java")
  assert_eq(row.path, path("app/src/main/java"), "the row stands for the deepest folder")
  wait_for("its files are listed under it", function()
    return item_named("App.java") ~= nil
  end)
  assert_eq(item_named("App.java").depth, 1, "one level in, not four")

  go_to("App.java")
  press("h")
  wait_for("h on a file closes the whole row", function()
    return item_named("app") ~= nil and item_named("App.java") == nil
  end)
  assert_eq(actions.current_item().name, "app", "and the cursor stays on it")

  press("<CR>")
  wait_for("it opens again in one step", function()
    return item_named("App.java") ~= nil
  end)
  write_file("app/README.md", "")
  actions.refresh()
  wait_for("with a second entry the folders are listed apart", function()
    return item_named("src/main/java") ~= nil and item_named("app") ~= nil
  end)

  -- ── Copy and paste ───────────────────────────────────────────────────────
  go_to("docs")
  press("<CR>")
  go_to("a.md")
  press("C")
  press("V")
  wait_for("pasting beside the original makes a copy", function()
    -- It exists before it is written: wait for what is in it.
    local ok, text = pcall(read_file, "docs/a copy.md")
    return ok and text == "one"
  end)
  go_to("a.md")
  press("V")
  wait_for("a copy can be pasted again", function()
    return exists("docs/a copy 2.md")
  end)

  -- ── Cut and paste ────────────────────────────────────────────────────────
  go_to("b.md")
  press("x")
  assert_eq(require("custom.explorer.clipboard").mode_of(path("docs/b.md")), "cut", "the row is marked as cut")
  go_to("other")
  press("V")
  wait_for("cut and paste moves", function()
    return exists("other/b.md") and not exists("docs/b.md")
  end)
  assert_eq(require("custom.explorer.clipboard").get(), nil, "once")
  assert_ok(undo.peek().label:find("move", 1, true), "and can be undone")
  undo.pop().revert(function() end)
  wait_for("undo moves it back", function()
    return exists("docs/b.md") and not exists("other/b.md")
  end)

  -- ── A move that fails half way ───────────────────────────────────────────
  local real_rename = vim.fn.rename
  vim.fn.rename = function(from, to)
    return from:find("b.md", 1, true) and 1 or real_rename(from, to)
  end
  local ok, err = actions._move_paths({ path("docs/a.md"), path("docs/b.md") }, path("other"))
  vim.fn.rename = real_rename
  assert_ok(not ok and err:find("1 of 2 moved", 1, true), "it says how far it got: " .. tostring(err))
  undo.pop().revert(function() end)
  assert_ok(exists("docs/a.md"), "and what moved can be moved back")

  -- Nothing moves when one of them cannot.
  write_file("other/b.md", "in the way")
  ok = actions._move_paths({ path("docs/a.md"), path("docs/b.md") }, path("other"))
  assert_ok(not ok and exists("docs/a.md"), "a conflict is found before anything moves")

  -- ── Root, and what a sort shows ──────────────────────────────────────────
  actions.refresh()
  go_to("docs")
  press("+")
  wait_for("+ makes the folder the root", function()
    return S.root == path("docs") and item_named("a.md") ~= nil
  end)
  S.sort_mode = "size"
  actions.refresh()
  local function gutter()
    local text = ""
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(S.buf, require("custom.explorer.gutter").NS, 0, -1, { details = true })) do
      for _, chunk in ipairs(mark[4].virt_text or {}) do
        text = text .. chunk[1]
      end
    end
    return text
  end
  wait_for("sorting by size shows sizes", function()
    return gutter():find("3B", 1, true) ~= nil
  end)
  S.sort_mode = nil
  press("-")
  wait_for("- goes back up", function()
    return S.root == root
  end)

  -- ── Reset the view ───────────────────────────────────────────────────────
  local app = path("app/src/main/java/App.java")
  vim.cmd("wincmd p")
  vim.cmd("edit " .. vim.fn.fnameescape(app))
  -- The explorer follows the file just opened after a short pause; let it.
  wait_for("the explorer follows the open file", function()
    return S.active_buf_path == app and actions.current_item() ~= nil and actions.current_item().path == app
  end)
  vim.api.nvim_set_current_win(S.win)
  local far = vim.fs.dirname(root)
  press("-")
  wait_for("- can leave the project", function()
    local item = actions.current_item()
    return S.root == tree.norm(far) and item ~= nil and item.path == root
  end)
  press("-")
  assert_eq(S.home_root, root, "the project is remembered")
  assert_ok(vim.wo[S.win].winbar:find(vim.fs.basename(root), 1, true), "and the bar says how to get back")
  press("=")
  wait_for("= returns to the project with the open file under the cursor", function()
    local item = actions.current_item()
    return S.root == root and item ~= nil and item.path == app
  end)
  assert_ok(not S.open_dirs[far], "folders opened on the way out are forgotten")
  go_to("docs")
  press("+")
  assert_eq(S.home_root, root, "+ is looking around too")
  explorer.close()
  explorer.open()
  assert_eq(S.home_root, root, "and closing the explorer in between changes nothing")
  press("=")
  wait_for("= works from inside as well", function()
    return S.root == root
  end)

  -- ── File nesting ─────────────────────────────────────────────────────────
  write_file("web/package.json", "{}")
  write_file("web/package-lock.json", "{}")
  write_file("web/list.component.ts", "")
  write_file("web/list.component.html", "")
  write_file("web/list.component.spec.ts", "")
  write_file("web/list.service.ts", "")
  actions.refresh()
  go_to("web")
  press("<CR>")
  go_to("package.json")
  assert_eq(item_named("package.json")._nested, 1, "the lock file is folded under package.json")
  assert_eq(item_named("package-lock.json"), nil, "and not listed")
  assert_eq(item_named("list.component.ts")._nested, 2, "a component folds its template and spec")
  assert_eq(item_named("list.service.ts")._nested, nil, "a similar name is left alone")
  press("<Tab>")
  go_to("package-lock.json")
  press("h")
  wait_for("h folds it again, on the parent", function()
    return item_named("package-lock.json") == nil and actions.current_item().name == "package.json"
  end)
  explorer.reveal(path("web/list.component.html"))
  wait_for("revealing a folded file unfolds it", function()
    local item = actions.current_item()
    return item ~= nil and item.name == "list.component.html"
  end)

  -- Edit mode must see every file, or a folded one would read as deleted.
  press("ge")
  wait_for("edit mode starts", function()
    return S.edit_mode
  end)
  assert_ok(item_named("package-lock.json"), "with every file listed")
  local entries = assert(require("custom.explorer.edit")._parse())
  local plan = assert(require("custom.explorer.edit")._plan(entries))
  assert_eq(#plan.deletes + #plan.moves + #plan.creates, 0, "and nothing to do")
  require("custom.explorer.edit").cancel()
  wait_for("then they fold again", function()
    return item_named("package-lock.json") == nil and item_named("package.json") ~= nil
  end)

  -- ── Unsaved, and compare ─────────────────────────────────────────────────
  local buf = vim.fn.bufnr(app)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "changed" })
  wait_for("a file with unsaved changes says so", function()
    return gutter():find("󰣕", 1, true) ~= nil
  end)
  vim.bo[buf].modified = false
  wait_for("until it is saved", function()
    return gutter():find("󰣕", 1, true) == nil
  end)

  -- Files folded under another are named after it, and speak up from there.
  local nesting = require("custom.explorer.nesting")
  for _, case in ipairs({
    { "package.json", "package-lock.json", "lock" },
    { "list.component.ts", "list.component.spec.ts", "spec" },
    { "list.component.ts", "list.component.html", "html" },
    { "main.go", "main_test.go", "test" },
    { "go.mod", "go.sum", "sum" },
    { "a.ts", "a.d.ts", "d.ts" },
    { "pom.xml", "mvnw.cmd", "mvnw.cmd" },
    { ".env", ".env.local", "local" },
  }) do
    assert_eq(nesting.label(case[1], case[2]), case[3], case[2] .. " under " .. case[1])
  end
  local function row_text(name)
    for i, item in ipairs(S.items) do
      if item.name == name then
        local text = {}
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(S.buf, require("custom.explorer.gutter").NS, { i - 1, 0 }, { i - 1, -1 }, { details = true })) do
          for _, chunk in ipairs(mark[4].virt_text or {}) do
            text[#text + 1] = chunk[1]
          end
        end
        return table.concat(text)
      end
    end
    return ""
  end
  S.open_nests = {}
  actions.refresh()
  wait_for("a folded file is named beside its parent", function()
    return row_text("package.json"):find("▸ lock", 1, true) ~= nil
  end)
  write_file("web/list.component.spec.ts", "one\ntwo\nthree\n")
  local spec_buf = vim.fn.bufadd(path("web/list.component.spec.ts"))
  vim.fn.bufload(spec_buf)
  vim.api.nvim_buf_set_lines(spec_buf, 1, 2, false, { "TWO", "more" })
  wait_for("one with unsaved changes is marked there", function()
    return row_text("list.component.ts"):find("󰣕", 1, true) ~= nil
  end)

  -- Seeing, saving and discarding what is not on the disk yet.
  local unsaved = require("custom.explorer.unsaved")
  local change = unsaved.changes(unsaved.list()[1])
  assert_eq(#unsaved.list(), 1, "one file is waiting")
  assert_eq(("%d %d %d"):format(change.added, change.removed, change.first), "2 1 2", "two lines for one, from line 2")
  assert_ok(vim.tbl_contains(change.lines, "+TWO") and vim.tbl_contains(change.lines, "-two"), "shown as a diff")

  local real_open, listed = require("ui.picker").open, nil
  require("ui.picker").open = function(items, opts)
    listed = { items = items, opts = opts }
  end
  go_to("list.component.ts")
  press("gu")
  assert_eq(listed and #listed.items, 1, "gu lists it")
  assert_ok(vim.tbl_contains(listed.opts.preview(listed.items[1]).lines, "+TWO"), "with its changes beside it")
  listed.opts.actions["<C-s>"][1](listed.items[1])
  assert_eq(read_file("web/list.component.spec.ts"):gsub("\r", ""), "one\nTWO\nmore\nthree\n", "<C-s> writes it")
  assert_eq(#unsaved.list(), 0, "and nothing is waiting")

  vim.api.nvim_buf_set_lines(spec_buf, 0, 1, false, { "oops" })
  press("gu")
  local explorer_ui = require("custom.explorer.ui")
  local real_confirm = explorer_ui.confirm
  explorer_ui.confirm = function(_, answer)
    answer(true)
  end
  listed.opts.actions["<C-x>"][1](listed.items[1])
  explorer_ui.confirm = real_confirm
  assert_eq(vim.api.nvim_buf_get_lines(spec_buf, 0, 1, false)[1], "one", "<C-x> takes the change back")
  assert_eq(vim.bo[spec_buf].modified, false, "leaving nothing to save")
  vim.api.nvim_buf_call(spec_buf, function()
    vim.cmd("silent undo")
  end)
  assert_eq(vim.api.nvim_buf_get_lines(spec_buf, 0, 1, false)[1], "oops", "and undo brings it back")
  vim.api.nvim_buf_delete(spec_buf, { force = true })
  require("ui.picker").open = real_open

  go_to("docs")
  press("<CR>")
  go_to("a.md")
  press("gd")
  go_to("b.md")
  press("gd")
  local names = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    assert_ok(vim.wo[win].diff, "both windows are in diff mode")
    names[#names + 1] = vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)))
  end
  assert_eq(table.concat(names, " "), "a.md b.md", "the two files, first picked on the left")
  vim.cmd("tabclose")

  -- ── Deleting several ─────────────────────────────────────────────────────
  local deleted, errors
  actions._ops.delete_all({ path("docs/a copy.md"), path("docs/a copy 2.md"), path("other") }, function(d, e)
    deleted, errors = d, e
  end)
  wait_for("a batch finishes", function()
    return deleted ~= nil
  end)
  assert_eq(#deleted, 3, "all of them are gone: " .. vim.inspect(errors))
end

local success, err = xpcall(run, debug.traceback)
pcall(explorer.close, { wipe = true })
vim.fn.delete(root, "rf")
if not success then
  error(err)
end
print("explorer_features_spec: ok")
