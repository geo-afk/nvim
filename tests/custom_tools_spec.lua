-- tests/custom_tools_spec.lua
-- Terminal manager, plugin manager, LSP keymapper, Swagger highlighting and
-- the quick fix.  See docs/CUSTOM_TOOLS_REVIEW.md for what each once did.

local windows = vim.fn.has("win32") == 1

local function ok(value, message)
  if not value then error(message, 2) end
end
local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

-- What a question is answered with; nil fails the test if one is asked.
local answer, asked
vim.ui.select = function(items, opts, cb)
  asked = opts.prompt
  ok(answer, "unexpected question: " .. tostring(opts.prompt))
  cb(items[answer], answer)
end

-- ── Plugin updates ──────────────────────────────────────────────────────────
do
  local updates = require("custom.pack_manager.updates")
  ok(updates.is_breaking("feat!: drop 0.11", ""), "feat!: is breaking")
  ok(updates.is_breaking("feat(api)!: rename", ""), "feat(scope)!: is breaking")
  ok(updates.is_breaking("fix: x", "BREAKING CHANGE: y"), "the footer is too")
  ok(not updates.is_breaking("fix: wow!: no", ""), "an exclamation mark elsewhere is not")

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local function git(where, ...)
    local out = vim.system({ "git", "-C", where, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }, { text = true }):wait()
    ok(out.code == 0, "git " .. table.concat({ ... }, " ") .. ": " .. (out.stderr or ""))
    return vim.trim(out.stdout)
  end
  git(dir, "init", "-q", "-b", "main", "source")
  git(dir .. "/source", "commit", "-q", "--allow-empty", "-m", "first")
  git(dir, "clone", "-q", "source", "plugin")
  git(dir .. "/source", "commit", "-q", "--allow-empty", "-m", "fix: small")
  git(dir .. "/source", "commit", "-q", "--allow-empty", "-m", "feat!: new setup()")

  local failed, last
  updates.fetch({ { name = "plugin", path = dir .. "/plugin" }, { name = "gone", path = dir .. "/gone" } }, function(done, total)
    last = done .. "/" .. total
  end, function(f)
    failed = f
  end)
  ok(vim.wait(20000, function() return failed ~= nil end), "the check finishes")
  eq(last, "2/2", "with its progress reported")
  ok(failed.gone and not failed.plugin, "what could not be checked is named")

  local logs
  updates.logs({
    { spec = { name = "plugin" }, path = dir .. "/plugin", rev = git(dir .. "/plugin", "rev-parse", "HEAD"), rev_to = git(dir .. "/plugin", "rev-parse", "origin/main") },
  }, function(l) logs = l end)
  ok(vim.wait(20000, function() return logs ~= nil end), "the log is read")
  eq({ #logs.plugin.commits, logs.plugin.breaking, logs.plugin.commits[1].subject }, { 2, 1, "feat!: new setup()" }, "newest first, breaking counted")

  -- Where it stands, as vim.pack would say it.
  git(dir .. "/source", "tag", "-a", "v1.2.0", "-m", "v1.2.0", "HEAD~1")
  git(dir .. "/source", "tag", "v2.0.0")
  git(dir .. "/plugin", "fetch", "-q", "--tags", "origin")
  local where
  local function stands(version)
    where = nil
    updates.inspect({ { name = "plugin", path = dir .. "/plugin", version = version } }, function(i) where = i.plugin end)
    ok(vim.wait(20000, function() return where ~= nil end), "it is inspected")
    return where.rev_to
  end
  local source = dir .. "/source"
  eq(stands(nil), git(source, "rev-parse", "main"), "no version: the default branch")
  eq({ where.rev, where.tags }, { git(dir .. "/plugin", "rev-parse", "HEAD"), 2 }, "with the revision checked out, and the tags")
  eq(stands("main"), git(source, "rev-parse", "main"), "a branch by name")
  eq(stands(vim.version.range("1")), git(source, "rev-parse", "HEAD~1"), "a range: its newest tag, as a commit")
  vim.fn.delete(dir, "rf")
end

-- ── LSP keymapper ───────────────────────────────────────────────────────────
do
  vim.g.mapleader = " "
  local keymaps = require("custom.lsp_keymapper.keymap")
  local buf = vim.api.nvim_get_current_buf()
  vim.keymap.set("n", "<leader>xy", function() end, { buffer = buf, desc = "mine" })
  local map = keymaps.lookup("<leader>xy", "n", buf)
  eq(map and map.desc, "mine", "a <leader> key is found")
  eq(keymaps.lookup("<Leader>xz", "n", buf), nil, "and a free one is free")
  keymaps.unset(buf, { "n" }, "<leader>xy")
  eq(keymaps.lookup("<leader>xy", "n", buf), nil, "a binding can be removed")

  -- A capability bound to another key than the suggested one.
  local caps = require("custom.lsp_keymapper.capabilities")
  local ui = require("custom.lsp_keymapper.ui")
  local store = { load = function() return { { cap_key = "hoverProvider", lhs = "<leader>xh" } } end }
  keymaps.set(buf, { "n" }, "<leader>xh", function() end, caps.registry.hoverProvider.label)
  local bound = ui.get_existing_map({ name = "fake" }, buf, { "hoverProvider" }, store).hoverProvider
  eq({ bound and bound.lhs, bound and bound.saved }, { "<leader>xh", true }, "is shown as bound, there")

  -- A taken key is asked about before it is replaced.
  vim.ui.input = function(_, cb) cb("<leader>xh") end
  answer = nil
  local saved
  local opts = { persist = true, _store = { save = function(_, key) saved = key end } }
  local pressed = false
  local def = { label = "Something else", modes = { "n" }, fn = function() pressed = true end, suggested = "" }
  local tries = 0
  answer = 3
  vim.ui.select = function(_, o, cb) asked, tries = o.prompt, tries + 1; cb(nil, nil) end
  ui.prompt_and_bind({ name = "fake" }, buf, "x", def, opts)
  ok(asked:find("is taken", 1, true) and tries == 1 and saved == nil, "declining leaves it alone")
  eq(keymaps.lookup("<leader>xh", "n", buf).desc, caps.registry.hoverProvider.label, "with the old binding in place")
  vim.ui.select = function(items, o, cb) asked = o.prompt; ok(answer, "unexpected question: " .. o.prompt); cb(items[answer], answer) end
  answer = 1
  ui.prompt_and_bind({ name = "fake" }, buf, "x", def, opts)
  eq({ saved, keymaps.lookup("<leader>xh", "n", buf).desc }, { "x", "Something else" }, "accepting takes it over")
end

-- ── Quick fix ───────────────────────────────────────────────────────────────
do
  local lsp = require("custom.code_action.lsp")
  local window = require("custom.code_action.window")
  local offered, applied, opened
  local real_request, real_apply, real_open, real_notify = lsp.request, lsp.apply, window.open, vim.notify
  lsp.request = function(_, _, _, _, _, cb, opts)
    eq(opts.only, { "quickfix" }, "only quick fixes are asked for")
    cb(offered)
  end
  lsp.apply = function(item) applied = item.action.title end
  window.open = function(items) opened = #items end
  vim.notify = function() end
  local function fix(...)
    offered, applied, opened = { ... }, nil, nil
    require("custom.code_action").fix()
    return { applied, opened }
  end
  local a, b = { action = { title = "a" } }, { action = { title = "b" } }
  eq(fix(a), { "a" }, "the only fix is applied")
  eq(fix(a, { action = { title = "best", isPreferred = true } }), { "best" }, "the preferred one of several is")
  eq(fix(a, b)[2], 2, "with no preference the menu asks")
  eq(fix(a, { action = { title = "off", disabled = { reason = "" } } }), { "a" }, "a disabled one does not count")
  eq(fix(), {}, "and nothing happens without one")
  lsp.request, lsp.apply, window.open, vim.notify = real_request, real_apply, real_open, real_notify
end

-- ── Swagger highlighting follows edits ──────────────────────────────────────
if pcall(vim.treesitter.language.add, "go") and pcall(vim.treesitter.language.inspect, "go") then
  vim.cmd("filetype on")
  require("custom.golang.swag").setup()
  local file = vim.fn.tempname() .. ".go"
  vim.fn.writefile({ "package a", "", "func B() {}" }, file)
  vim.cmd("edit " .. vim.fn.fnameescape(file))
  vim.api.nvim_buf_set_lines(0, 1, 2, false, { "// @Summary hello" })
  vim.cmd("doautocmd TextChanged")
  local ns = vim.api.nvim_get_namespaces().swag_annotations
  ok(vim.wait(1000, function() return #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}) > 0 end), "an annotation typed later is highlighted")
  vim.cmd("bwipeout!")
end

-- ── Terminals, in a Neovim with a screen ────────────────────────────────────
local child = vim.fn.jobstart({ vim.v.progpath, "--embed", "-u", "NONE", "-i", "NONE", "--cmd",
  "set noswapfile runtimepath^=" .. vim.fn.getcwd():gsub("\\", "/"):gsub(" ", "\\ ") }, { rpc = true })
local function lua(code, ...) return vim.rpcrequest(child, "nvim_exec_lua", code, { ... }) end
vim.rpcrequest(child, "nvim_ui_attach", 120, 40, { rgb = true })

local shell = windows and "pwsh" or "sh"
if vim.fn.executable(shell) == 1 then
  local out = vim.fn.tempname():gsub("\\", "/")
  lua([[
    vim.g.mapleader = " "
    vim.o.shell = ...
    _G.tm = require("custom.terminal_manager")
    tm.config.restore = false
    _G.st = require("custom.terminal_manager.state")
    _G.ut = require("custom.terminal_manager.utils")
    if ... == "pwsh" then tm.config.profiles[1].args = { "-NoLogo", "-NoProfile" } end
    vim.ui.select = function(items, o, cb) _G.asked = o.prompt; cb(items[_G.answer], _G.answer) end
  ]], shell)
  local first = windows and ("'one' | Set-Content '%s'"):format(out) or ("echo one > '%s'"):format(out)
  local second = windows and ("'two' | Add-Content '%s'"):format(out) or ("echo two >> '%s'"):format(out)
  local function written()
    return vim.fn.filereadable(out) == 1 and vim.fn.readfile(out) or {}
  end

  -- No terminal is open: sending opens one, and every line runs, in order.
  lua("_G.home = vim.api.nvim_get_current_win(); tm._send_lines(...)", { first, second })
  ok(vim.wait(25000, function() return #written() == 2 end, 50), "the lines run: " .. vim.inspect(written()))
  eq(written(), { "one", "two" }, "in the order sent")
  ok(lua("return vim.api.nvim_get_current_win() == home"), "and focus stays in the editor")

  lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { ... }); tm.send_line()", second)
  ok(vim.wait(10000, function() return #written() == 3 end, 50), "a single line can be sent")
  lua("tm.send_last()")
  ok(vim.wait(10000, function() return #written() == 4 end, 50), "and sent again")

  -- Closing asks only while something runs.
  eq(lua("return ut.running(st.terminals[1].buf) or 'idle'"), "idle", "at the prompt nothing is running")
  lua("ut.send(st.terminals[1].buf, { ... })", windows and "ping -n 60 127.0.0.1" or "sleep 60")
  ok(vim.wait(10000, function() return lua("return ut.running(st.terminals[1].buf) ~= nil") end, 50), "a running program is noticed")
  local function close() lua("local t = st.terminals[1]; ut.unless_busy(t, 'Close', function() tm.delete_term(t.id) end)") end
  lua("_G.answer = 2")
  close()
  eq({ lua("return #st.terminals"), lua("return asked:match('is running') ~= nil") }, { 1, true }, "it asks, and no keeps it")

  -- The floating title is text, not codes.
  lua("st.terminals[1].name = '100% done'; tm.set_mode('float')")
  local bar = lua("local e = vim.api.nvim_eval_statusline(vim.wo[st.ui.float_win].winbar, { winid = st.ui.float_win, maxwidth = 200 }); return e.str")
  ok(bar:find("100% done", 1, true) and bar:find("[float]", 1, true), "the title reads as written: " .. bar)
  ok(not bar:find("#", 1, true), "with no highlight codes in it: " .. bar)

  lua("_G.answer = 1")
  close()
  eq(lua("return #st.terminals"), 0, "yes closes it")
end
vim.fn.jobstop(child)

print("custom_tools_spec: ok")
