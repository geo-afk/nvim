-- tests/line_spec.lua
-- Statusline + tabline (see docs/line-eval.md).
--
-- The defect that prompted this file -- an autocmd registered for an event that
-- does not exist in Neovim 0.13 -- was invisible at runtime: the tabline still
-- drew, so nothing looked wrong, while five user commands and the ColorScheme
-- hook had silently failed to register.  The event-name check below is the
-- durable guard for that whole class.

local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed", 2)
  end
end

local function assert_eq(got, want, message)
  if got ~= want then
    error(
      ("%s\n  expected: %s\n  got:      %s"):format(message or "values differ", vim.inspect(want), vim.inspect(got)),
      2
    )
  end
end

vim.o.lines, vim.o.columns = 40, 160

-- ---------------------------------------------------------------------------
-- setup() must complete
--
-- tabline.setup() called setup_autocmds() last and nvim_utils.autocmd() does
-- not pcall, so one rejected event name aborted the rest of setup.
-- ---------------------------------------------------------------------------

local statusline = require("ui.statusline")
local tabline = require("ui.tabline")

do
  local ok, err = pcall(statusline.setup)
  assert_ok(ok, "statusline.setup() must not throw: " .. tostring(err))
  local ok2, err2 = pcall(tabline.setup)
  assert_ok(ok2, "tabline.setup() must not throw: " .. tostring(err2))
end

-- ---------------------------------------------------------------------------
-- Every autocmd event this config registers must exist in THIS Neovim
--
-- "BufModifiedSet" does not exist in 0.13; nvim_create_autocmd() rejects it.
-- ---------------------------------------------------------------------------

do
  local valid = {}
  for _, e in ipairs(vim.fn.getcompletion("", "event")) do
    valid[e:lower()] = true
  end

  local pattern = "(nvim_create_autocmd|nvim_utils%.autocmd|utils%.autocmd)"
  local roots = { "lua/ui/statusline", "lua/ui/tabline" }
  local checked, bad = 0, {}

  local function scan(path)
    local fd = io.open(path, "r")
    if not fd then
      return
    end
    local src = fd:read("*a")
    fd:close()
    -- find autocmd call sites and pull the quoted names out of the first arg
    for call in src:gmatch("nvim_utils%.autocmd%s*%((.-)%)") do
      for name in call:gsub('pattern%s*=%s*"[^"]*"', ""):gmatch('"([A-Za-z]+)"') do
        -- skip pattern= values and option names by only accepting CamelCase
        if name:match("^%u") then
          checked = checked + 1
          if not valid[name:lower()] then
            bad[#bad + 1] = ("%s: %s"):format(path, name)
          end
        end
      end
    end
    for call in src:gmatch("nvim_create_autocmd%s*%((.-)%)") do
      for name in call:gsub('pattern%s*=%s*"[^"]*"', ""):gmatch('"([A-Za-z]+)"') do
        if name:match("^%u") then
          checked = checked + 1
          if not valid[name:lower()] then
            bad[#bad + 1] = ("%s: %s"):format(path, name)
          end
        end
      end
    end
  end

  for _, root in ipairs(roots) do
    for _, f in ipairs(vim.fn.glob(root .. "/**/*.lua", false, true)) do
      scan(f)
    end
  end

  assert_ok(checked > 0, "the event scan must actually find some autocmd call sites")
  assert_eq(#bad, 0, "autocmd events that do not exist in this Neovim:\n    " .. table.concat(bad, "\n    "))
end

-- ---------------------------------------------------------------------------
-- The commands and hooks that the aborted setup used to lose
-- ---------------------------------------------------------------------------

do
  local cmds = vim.api.nvim_get_commands({})
  for _, name in ipairs({
    "TablineNext",
    "TablinePrev",
    "TablineClose",
    "TablineMoveLeft",
    "TablineMoveRight",
  }) do
    assert_ok(cmds[name] ~= nil, (":%s must be registered"):format(name))
  end

  local events = {}
  for _, a in ipairs(vim.api.nvim_get_autocmds({ group = "CustomTabline" })) do
    events[a.event] = true
  end
  assert_ok(events.ColorScheme, "the tabline must re-apply highlights on ColorScheme")
  assert_ok(events.OptionSet, "the modified indicator needs OptionSet (the 0.13 replacement for BufModifiedSet)")
end

-- ---------------------------------------------------------------------------
-- Both eval bridges must degrade, not throw
--
-- They are wired as 'statusline' / 'tabline' expressions, so a throwing
-- component errors on EVERY redraw rather than once.
-- ---------------------------------------------------------------------------

do
  local render = require("ui.tabline.render")
  local real = render.render
  render.render = function()
    error("induced failure")
  end
  local ok, result = pcall(tabline.render)
  render.render = real
  assert_ok(ok, "tabline.render() must not propagate a component error")
  assert_ok(type(result) == "string", "tabline.render() must still return a string")
  assert_ok(result:find("error", 1, true) ~= nil, "the failure should be visible in the tabline, not silent")

  local builder = require("ui.statusline.builder")
  local rb = builder.render
  builder.render = function()
    error("induced failure")
  end
  local sl = statusline.eval()
  builder.render = rb
  assert_ok(type(sl) == "string" and sl:find("error", 1, true) ~= nil, "statusline.eval() must degrade to a string")
end

-- ---------------------------------------------------------------------------
-- Render budget
--
-- Both are re-evaluated on every redraw, so they sit directly in the
-- keystroke path.
-- ---------------------------------------------------------------------------

do
  local BUDGET_MS = 5 * (tonumber(vim.env.NVIM_TEST_BUDGET_FACTOR) or 1)
  local builder = require("ui.statusline.builder")
  local win = vim.api.nvim_get_current_win()

  local function ms(fn, n)
    n = n or 100
    fn()
    local t0 = vim.uv.hrtime()
    for _ = 1, n do
      fn()
    end
    return (vim.uv.hrtime() - t0) / 1e6 / n
  end

  local sl_ms = ms(function()
    return builder.render(win)
  end)
  assert_ok(sl_ms < BUDGET_MS, ("statusline render took %.3f ms, over the %d ms budget"):format(sl_ms, BUDGET_MS))

  local tl_ms = ms(function()
    return tabline.render()
  end)
  assert_ok(tl_ms < BUDGET_MS, ("tabline render took %.3f ms, over the %d ms budget"):format(tl_ms, BUDGET_MS))

  -- Cost must not grow with the buffer count: names are cached per buffer.
  for _ = 1, 40 do
    vim.cmd("badd " .. vim.fn.fnameescape(vim.fn.tempname() .. ".lua"))
  end
  local tl_many = ms(function()
    return tabline.render()
  end)
  assert_ok(tl_many < BUDGET_MS, ("tabline render with 40+ buffers took %.3f ms"):format(tl_many))
  assert_ok(
    tl_many < tl_ms * 6 + 1,
    ("tabline render must not scale with buffer count (%.3f ms -> %.3f ms)"):format(tl_ms, tl_many)
  )
end

-- ---------------------------------------------------------------------------
-- Neither may shell out on the render path
-- ---------------------------------------------------------------------------

do
  local blocked = {}
  local real_system, real_popen = vim.fn.system, io.popen
  vim.fn.system = function(...)
    blocked[#blocked + 1] = "vim.fn.system"
    return real_system(...)
  end
  io.popen = function(...)
    blocked[#blocked + 1] = "io.popen"
    return real_popen(...)
  end

  local builder = require("ui.statusline.builder")
  builder.mark_dirty_all()
  builder.render(vim.api.nvim_get_current_win())
  tabline.render()

  vim.fn.system, io.popen = real_system, real_popen
  assert_eq(#blocked, 0, "render must not spawn a process: " .. table.concat(blocked, ", "))
end

-- ---------------------------------------------------------------------------
-- ui2 config keys must still be accepted by THIS Neovim
--
-- lua/ui/messages.lua passed msg.cmd.height and msg.msg.timeout, both removed in
-- 0.13.  ui2.enable() raises on either, which took ui.messages down and with it
-- ui.cmdline (declared as a dependency), so the cmdline subsystem stopped
-- loading entirely.  The autocmd-event check above guards the sibling class;
-- this guards this one.
-- ---------------------------------------------------------------------------

do
  local ok_ui2, ui2 = pcall(require, "vim._core.ui2")
  if ok_ui2 and type(ui2) == "table" and type(ui2.enable) == "function" then
    -- Re-apply exactly what ui/messages.lua applies, and require it not to raise.
    local src = io.open("lua/ui/messages.lua", "r")
    assert_ok(src ~= nil, "lua/ui/messages.lua must be readable")
    local body = src:read("*a")
    src:close()

    -- %b() must begin AT the "(", so capture the whole balanced group.
    local call = body:match("ui2%.enable(%b())")
    assert_ok(call ~= nil, "the ui2.enable() call must be findable in lua/ui/messages.lua")

    local chunk, err = loadstring and loadstring("return " .. call) or load("return " .. call)
    assert_ok(chunk ~= nil, "the ui2.enable() argument must parse: " .. tostring(err))
    local parsed_ok, opts = pcall(chunk)
    assert_ok(parsed_ok and type(opts) == "table", "the ui2.enable() argument must evaluate to a table")

    local enable_ok, enable_err = pcall(ui2.enable, opts)
    assert_ok(
      enable_ok,
      "ui2.enable() rejects a key this config passes -- it was removed upstream: " .. tostring(enable_err)
    )

    -- and 'messagesopt' must accept what ui/messages.lua sets
    local mopt = body:match('vim%.o%.messagesopt%s*=%s*"([^"]+)"')
    if mopt then
      local saved = vim.o.messagesopt
      local mok, merr = pcall(function()
        vim.o.messagesopt = mopt
      end)
      vim.o.messagesopt = saved
      assert_ok(mok, ("'messagesopt' value %q is rejected: %s"):format(mopt, tostring(merr)))
    end
  end
end

-- ---------------------------------------------------------------------------
-- What the file section says is so now, not when the buffer was entered
-- ---------------------------------------------------------------------------

local function bar()
  return vim.api.nvim_eval_statusline(statusline.eval(), { maxwidth = 300 }).str
end

do
  statusline.set_style("classic")
  local path = vim.fn.tempname() .. ".txt"
  vim.fn.writefile({ "one" }, path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  assert_ok(bar():find(" 1L", 1, true), "one line: " .. bar())
  assert_ok(not bar():find("●", 1, true), "nothing unsaved yet: " .. bar())
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
  assert_ok(bar():find("●", 1, true), "unsaved changes must be marked: " .. bar())
  assert_ok(bar():find(" 3L", 1, true), "and the lines counted again: " .. bar())
  vim.cmd("silent write")
  assert_ok(not bar():find("●", 1, true), "and the mark goes when it is saved: " .. bar())
end

-- ---------------------------------------------------------------------------
-- Git: what it says, and that a save is counted
-- ---------------------------------------------------------------------------

do
  local git = require("ui.statusline.components.git")
  local parsed = git.parse(table.concat({
    "# branch.oid 123",
    "# branch.head release/1.2",
    "# branch.upstream origin/release/1.2",
    "# branch.ab +2 -1",
    "1 .M N... 100644 100644 100644 a a changed.txt",
    "1 A. N... 000000 100644 100644 a a Added.txt",
    "1 .D N... 100644 100644 000000 a a deleted.txt",
    "2 R. N... 100644 100644 100644 a a R100 new.txt\told.txt",
    "u UU N... 100644 100644 100644 100644 a a a conflict.txt",
    "? new.txt",
  }, "\n"))
  assert_eq(parsed.branch, "release/1.2", "a branch's whole name, dots too")
  assert_eq(parsed.added, 2, "added and untracked")
  assert_eq(parsed.modified, 3, "changed, renamed and in conflict")
  assert_eq(parsed.removed, 1, "deleted")
  assert_eq(parsed.ahead * 10 + parsed.behind, 21, "commits to push and to pull")

  local repo = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(repo, "p")
  local function run(...)
    local done = vim.system({ "git", "-c", "user.name=t", "-c", "user.email=t@t", ... }, { cwd = repo }):wait()
    assert_eq(done.code, 0, table.concat({ ... }, " ") .. ": " .. done.stderr)
  end
  run("init", "-q", "-b", "fix/merge-dialog")
  vim.fn.writefile({ "a" }, repo .. "/a.txt")
  run("add", ".")
  run("commit", "-qm", "x")

  -- `nvim -l` never enters: ask as if it had.
  local real = vim.v
  vim.v = setmetatable({}, { __index = function(_, key) return key == "vim_did_enter" and 1 or real[key] end })
  local function wait(message, test)
    assert_ok(vim.wait(8000, test, 20), message .. ": " .. vim.inspect(git.cache))
  end
  vim.cmd.edit(vim.fn.fnameescape(repo .. "/a.txt"))
  local root = git.root(0)
  assert_ok(vim.fn.getcwd() ~= root and root ~= "", "the repository of the file, not of the working directory")
  local function entry()
    return git.cache[root] or {}
  end
  wait("the branch", function() return entry().branch == "fix/merge-dialog" end)
  assert_eq(entry().state, nil, "a branch named after a merge is not one")
  vim.fn.writefile({ "changed" }, repo .. "/a.txt")
  vim.cmd("silent edit!")
  vim.cmd("silent write") -- twice within the throttle: the second counts too
  wait("a save soon after another question", function() return entry().modified == 1 end)
  vim.fn.writefile({ "123" }, repo .. "/.git/MERGE_HEAD")
  vim.api.nvim_exec_autocmds("FocusGained", {})
  wait("a merge that is one", function() return entry().state == "MERGE" end)
  statusline.set_style("live")
  assert_ok(bar():find("fix/merge-dialog MERGE  " .. require("ui.glyphs").get("git.changed") .. " 1", 1, true), "live says it too: " .. bar())
  vim.v = real
  vim.cmd("silent bwipeout!")
  vim.fn.delete(repo, "rf")
end

-- ---------------------------------------------------------------------------
-- The live style: the middle says where the cursor is, or what is going on
-- ---------------------------------------------------------------------------

do
  statusline.set_style("live")
  local function has(str, message)
    assert_ok(bar():find(str, 1, true), message .. ": " .. bar())
  end
  local function lacks(str, message)
    assert_ok(not bar():find(str, 1, true), message .. ": " .. bar())
  end

  local dir = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(dir .. "/src/deep", "p")
  vim.fn.writefile({}, dir .. "/go.mod")
  local path = dir .. "/src/deep/a.lua"
  vim.fn.writefile({
    "local M = {}",
    "function M.first()",
    "  local needle = 1",
    "end",
    "M.second = function()",
    "  local needle = 2",
    "  pcall(function()",
    "    return needle",
    "  end)",
    "end",
    "return M",
  }, path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  local file = vim.api.nvim_get_current_buf()
  vim.treesitter.start(file, "lua")
  vim.treesitter.get_parser(file, "lua"):parse()
  local function at(line, col)
    vim.api.nvim_win_set_cursor(0, { line, col or 0 })
  end
  at(1)
  has("src/deep", "the folder, outside of any function")
  lacks("a.lua", "the tabline has the name")
  at(3)
  has("src/deep › M.first()", "the function around the cursor")
  at(6)
  has("M.second()", "a function by what it is given to")
  at(8)
  has("M.second()", "from a callback, the function around that")

  -- A search: on a match, and only there.
  vim.fn.setreg("/", "needle")
  vim.o.hlsearch = true
  vim.cmd("let v:hlsearch = 1")
  at(6, 8)
  has("/needle  2 of 3", "which match this is")
  at(5)
  lacks("/needle", "off a match, where the cursor is again")
  vim.cmd("nohlsearch")

  -- A selection.
  local seen
  vim.keymap.set("x", "<F2>", function() seen = bar() end)
  local function selecting(keys)
    at(3)
    seen = nil
    vim.api.nvim_feedkeys(vim.keycode(keys .. "<F2><Esc>"), "mx", false)
    return seen or ""
  end
  local shown = selecting("Vj")
  assert_ok(shown:find("2 lines", 1, true) and shown:find(" VL ", 1, true), "lines selected: " .. shown)
  shown = selecting("vl")
  assert_ok(shown:find("2 chars", 1, true), "characters selected: " .. shown)
  shown = selecting("<C-v>jl")
  assert_ok(shown:find("2 × 2", 1, true), "a block selected: " .. shown)

  -- A macro.
  local recording
  vim.keymap.set("n", "<F3>", function() recording = bar() end)
  vim.api.nvim_feedkeys(vim.keycode("qz<F3>q"), "mx", false)
  assert_ok(recording and recording:find("recording @z", 1, true), "a macro: " .. tostring(recording))

  -- The debugger.
  local dap = package.loaded["dap"]
  local session = { config = { name = "Launch tests" }, stopped_thread_id = 1 }
  package.loaded["dap"] = {
    session = function() return session end,
    listeners = { after = setmetatable({}, { __index = function(t, k) t[k] = {} return t[k] end }) },
  }
  has("paused: Launch tests", "the debugger, stopped")
  session.stopped_thread_id = nil
  has("running: Launch tests", "and going")
  package.loaded["dap"] = dap

  -- Problems, and what is unusual about the file.
  local ns = vim.api.nvim_create_namespace("line_spec")
  vim.diagnostic.set(ns, file, { { lnum = 0, col = 0, message = "m", severity = 1 } })
  has(require("ui.glyphs").get("severity.error") .. " 1", "errors")
  lacks("UTF-8", "the usual encoding is not worth a word")
  vim.bo[file].fileencoding = "latin1"
  has("LATIN1", "an unusual one is")
  vim.bo[file].fileencoding = "utf-8"

  -- How far into the file, as wide on every line.
  vim.o.lines = 8
  vim.cmd("resize 5 | redraw")
  local options = require("ui.statusline.config").options
  for _, style in ipairs({ "gauge", "bar", "line", "percent" }) do
    options.progress = style
    local widths = {}
    for _, step in ipairs({ { 1, "Top" }, { 6, "50%" }, { 11, "End" } }) do
      at(step[1])
      vim.cmd("redraw")
      has(step[2], style .. " on line " .. step[1])
      local str = bar():match("%d+:%d+ (.*)$")
      widths[#widths + 1] = vim.api.nvim_strwidth(str)
    end
    assert_ok(widths[1] == widths[2] and widths[2] == widths[3], style .. " moves: " .. vim.inspect(widths))
  end
  options.progress = "gauge"
  for _, step in ipairs({ { 2, "▁▁" }, { 6, "▄▄ 50%" }, { 10, "▇▇" }, { 11, "██ End" } }) do
    at(step[1])
    vim.cmd("redraw")
    has(step[2], "the gauge on line " .. step[1])
  end
  options.progress = "bar"
  at(6)
  has("████     50%", "half a bar")
  vim.o.lines, vim.o.cmdheight = 40, 1
  vim.cmd("wincmd _ | normal! gg")
  has("All", "nothing to scroll")
  options.progress = "gauge"

  -- Servers: one not installed, one that ends at once, one not wanted here.
  do
    local servers = require("utils.lsp_problems")
    servers.setup()
    vim.lsp.config("absent", { cmd = { "no-such-server-anywhere" }, filetypes = { "lua" } })
    vim.lsp.config("unwanted", {
      cmd = { "no-such-server-either" }, filetypes = { "lua" }, workspace_required = true, root_markers = { "nope.json" },
    })
    vim.lsp.enable({ "absent", "unwanted" })
    vim.bo[file].filetype = "lua"
    servers.check(file)
    has("absent not installed", "a server that is not there")
    lacks("unwanted", "one not meant for this project is not missed")
    vim.lsp.enable({ "absent", "unwanted" }, false)
    servers.clear("absent")

    local notify = vim.notify
    local said = ""
    vim.notify = function(message) said = said .. message end
    vim.lsp.start({
      name = "faulty",
      cmd = { vim.v.progpath, "--headless", "-u", "NONE", "-c", "cquit 3" },
      filetypes = { "lua" },
      on_exit = servers.on_exit,
    }, { bufnr = file })
    vim.wait(8000, function() return #servers.of(file) > 0 end, 20)
    has("faulty failed to start", "a server that ends while starting")
    said = ""
    servers.show()
    vim.notify = notify
    assert_ok(said:find("exit code 3", 1, true), ":LspProblems says how: " .. said)
    vim.cmd.enew()
    lacks("faulty", "and only in the files it is for")
    vim.cmd.buffer(file)
    servers.clear("faulty")
    lacks("faulty", "gone when it works again")
  end

  -- A panel: named, with the file still told of.
  require("ui.tabline.buffers").active()
  vim.cmd("topleft 30vnew")
  local win = vim.api.nvim_get_current_win()
  vim.bo.buflisted, vim.bo.buftype, vim.bo.filetype = false, "nofile", "explorer"
  has("EXPLORER", "the panel's name")
  has("src/deep", "and the file last worked in")
  has(require("ui.glyphs").get("severity.error") .. " 1", "and its errors")
  vim.api.nvim_win_close(win, true)

  vim.fn.setqflist({}, " ", { title = "grep needle", items = { { bufnr = file, lnum = 1, text = "x" } } })
  vim.cmd("copen")
  has("grep needle", "a list says what it is a list of")
  vim.cmd("cclose")

  -- In the middle, and never wider than the row.
  at(3)
  for _, columns in ipairs({ 30, 50, 80, 120, 200 }) do
    vim.o.columns = columns
    local shown_at = vim.api.nvim_eval_statusline(statusline.eval(), { maxwidth = 1000 })
    assert_ok(shown_at.width <= columns, ("%d cells in %d: %s"):format(shown_at.width, columns, shown_at.str))
  end
  local from, to = bar():find("src/deep › M.first()", 1, true)
  local before = vim.api.nvim_strwidth(bar():sub(1, from - 1))
  local middle = before + vim.api.nvim_strwidth(bar():sub(from, to)) / 2
  assert_ok(math.abs(middle - 100) <= 1, "the middle is at cell " .. middle .. " of 200")
  vim.o.columns = 160

  vim.g.ui_glyph_tier = "ascii"
  assert_ok(not bar():find("[\128-\255]"), "ascii is ascii: " .. bar())
  vim.g.ui_glyph_tier = nil

  local start = vim.uv.hrtime()
  for i = 1, 200 do
    at(i % 10 + 1)
    statusline.eval()
  end
  local ms = (vim.uv.hrtime() - start) / 1e6 / 200
  assert_ok(ms < 3 * (tonumber(vim.env.NVIM_TEST_BUDGET_FACTOR) or 1), ("live took %.2f ms"):format(ms))

  local notified
  local notify = vim.notify
  vim.notify = function(message) notified = message end
  assert_eq(statusline.set_style("nonsense"), false, "a style there is not is refused")
  vim.notify = notify
  assert_ok(notified and notified:find("classic", 1, true), "and the ones there are named")

  vim.cmd("silent bwipeout!")
  vim.fn.delete(dir, "rf")
end

print("line_spec: ok")
