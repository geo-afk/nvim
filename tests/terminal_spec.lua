-- tests/terminal_spec.lua
-- What the terminal manager knows of the commands run in it, in real shells
-- where there are any, and the terminals it brings back.

local windows = vim.fn.has("win32") == 1

local function ok(value, message)
  if not value then error(message, 2) end
end
local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

-- ── Reading what a shell says ───────────────────────────────────────────────
do
  local commands = require("custom.terminal_manager.commands")
  eq(commands.parse_cwd("\27]7;file:///C:/a%20b/c"), "C:/a b/c", "a folder with a space, no host")
  eq(commands.parse_cwd("\27]7;file://HOST/home/x"), "/home/x", "a host is left out")
  eq(commands.parse_cwd('\27]9;9;"C:\\x"'), "C:/x", "Windows Terminal's way")
  eq(commands.parse_cwd("\27]133;A"), nil, "a prompt is no folder")
  eq(commands.duration(90), "90ms", "short")
  eq(commands.duration(61500), "1m 01s", "minutes")

  -- Neovim may deliver a prompt's start before the end of the command.
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "$ one", "1", "$ two", "2", "$ " })
  local t = { name = "t", buf = buf }
  for _, mark in ipairs({ { "A", 1, 0 }, { "B", 1, 2 }, { "C;cmdline_url=one", 2, 0 }, { "A", 3, 0 }, { "D;4", 3, 0 }, { "B", 3, 2 },
    { "C;cmdline_url=two", 4, 0 }, { "A", 5, 0 }, { "B", 5, 2 } }) do
    commands.on_request(t, "\27]133;" .. mark[1], { mark[2], mark[3] })
  end
  eq({ t.commands[1].text, t.commands[1].code, commands.output(t, t.commands[1]) }, { "one", 4, { "1" } }, "an end that comes late still counts")
  eq({ t.commands[2].text, t.commands[2].code, #t.commands }, { "two", nil, 2 }, "one that never comes leaves the result open")
  ok(commands.at_prompt(t), "and the shell is at its prompt")

  local wrap = require("custom.terminal_manager.shell").wrap
  eq(wrap({ "pwsh", "-Command", "ls" }), { "pwsh", "-Command", "ls" }, "a shell told what to run is left alone")
  eq(wrap("some-shell"), "some-shell", "so is one it does not know")
  local got = wrap({ "pwsh", "-NoLogo" })
  ok(got[2] == "-NoLogo" and got[3] == "-NoExit" and got[5]:find("integration.ps1", 1, true), "PowerShell loads the script")
end

-- ── In a Neovim with a screen ───────────────────────────────────────────────
local data = vim.fn.tempname():gsub("\\", "/")
vim.fn.mkdir(data, "p")

local function start()
  local chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "-u", "NONE", "-i", "NONE", "--cmd",
    "set noswapfile runtimepath^=" .. vim.fn.getcwd():gsub("\\", "/"):gsub(" ", "\\ ") },
    { rpc = true, env = { XDG_DATA_HOME = data } })
  local function lua(code, ...) return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... }) end
  vim.rpcrequest(chan, "nvim_ui_attach", 140, 40, { rgb = true })
  lua([[
    vim.g.mapleader = " "
    _G.tm = require("custom.terminal_manager")
    _G.st = require("custom.terminal_manager.state")
    _G.cm = require("custom.terminal_manager.commands")
    _G.ut = require("custom.terminal_manager.utils")
    _G.said = {}
    vim.notify = function(m) said[#said + 1] = m end
    function _G.first() return st.terminals[1] end
    function _G.bar(win) return vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, maxwidth = 240 }).str end
    function _G.ran() return vim.tbl_map(function(r) return { r.text, r.code } end, first().commands or {}) end
  ]])
  return chan, lua
end

local function wait(lua, code, message, ms)
  if not vim.wait(ms or 20000, function() return lua("return (" .. code .. ") and true or false") end, 40) then
    error(message .. "\n" .. lua([[
      local t = first()
      return vim.inspect({ t and t.commands, t and t.pending, said }) .. "\n"
        .. table.concat(t and t.buf and vim.api.nvim_buf_get_lines(t.buf, 0, -1, false) or {}, "\n")]]), 2)
  end
end

local bash = vim.fn.exepath("bash")
if windows then
  bash = ""
  for dir in vim.fs.parents(vim.fs.normalize(vim.fn.exepath("git"))) do
    if bash == "" and vim.uv.fs_stat(dir .. "/bin/bash.exe") then bash = dir .. "/bin/bash.exe" end
  end
end
local shells = {
  pwsh = { exe = "pwsh", args = { "-NoLogo", "-NoProfile" }, hello = "Write-Output 'hello there'",
    fail = windows and "cmd /c exit 7" or "sh -c 'exit 7'", many = "1..90", slow = "Start-Sleep 5" },
  bash = { exe = bash, args = {}, hello = "echo 'hello there'", fail = "(exit 7)", many = "seq 90", slow = "sleep 5" },
}

local tested = {}
for name, shell in pairs(shells) do
  if shell.exe ~= "" and vim.fn.executable(shell.exe) == 1 then
    tested[#tested + 1] = name
    local chan, lua = start()
    lua("local p = tm.config.profiles[1]; p.shell, p.args = ...", shell.exe, shell.args)
    local here = lua("vim.cmd.edit('README.md'); tm.open(); return vim.fs.normalize(vim.fn.getcwd())")
    local function send(line) lua("ut.send(first().buf, { ... })", line) end

    wait(lua, "first().pending and first().pending.line and first().cwd", name .. ": the prompt is marked")
    eq(lua("return first().cwd"):lower(), here:lower(), name .. ": and the folder known")

    send(shell.hello)
    wait(lua, "#ran() == 1", name .. ": a command is recorded")
    wait(lua, "ran()[1][1] ~= ''", name .. ": with what was typed")
    send("")
    send(shell.fail)
    wait(lua, "#ran() == 2", name .. ": and the next")
    wait(lua, "ran()[2][1] ~= ''", name .. ": with what was typed too")
    eq(lua("return ran()"), { { shell.hello, 0 }, { shell.fail, 7 } }, name .. ": as typed, with exit codes; an empty line is none")
    eq(lua("return cm.output(first(), first().commands[1])"), { "hello there" }, name .. ": its output is known")
    eq(lua("return cm.output(first(), first().commands[2]) or false"), false, name .. ": nothing printed, no output")
    ok(lua("return bar(st.ui.term_win)"):find("✗ " .. shell.fail .. " exit 7", 1, true), name .. ": the title says how it ended: " .. lua("return bar(st.ui.term_win)"))
    ok(lua([[return vim.iter(vim.api.nvim_buf_get_lines(st.ui.sidebar_buf, 0, -1, false)):any(function(l) return l:find("✗", 1, true) ~= nil end)]]), name .. ": and so does the list")

    -- A command that is running, for a program and for what the shell does itself.
    send(shell.slow)
    wait(lua, "cm.running(first())", name .. ": a running command is known")
    wait(lua, ("cm.running(first()).text == %q"):format(shell.slow), name .. ": by name")
    lua("vim.ui.select = function(_, o, cb) _G.asked = o.prompt; cb(nil, 2) end; ut.unless_busy(first(), 'Close', function() _G.closed = true end)")
    ok(lua("return asked ~= nil and closed == nil"), name .. ": and asked about before closing")
    lua("tm.clear()")
    ok(lua("return said[#said]:find('still running') ~= nil"), name .. ": it is not cleared under it")
    wait(lua, "not cm.running(first())", name .. ": and seen to end")

    -- The commands in a terminal's normal mode.
    local before = lua("return #first().commands")
    send(shell.many)
    wait(lua, "#first().commands == " .. before + 1, name .. ": ninety lines")
    lua([[
      vim.api.nvim_set_current_win(st.ui.term_win); vim.cmd("stopinsert")
    ]])
    wait(lua, "vim.api.nvim_get_mode().mode == 'nt'", name .. ": normal mode")
    local from, to = unpack(lua("return { cm.output_range(first(), cm.last(first())) }"))
    eq(to - from, 89, name .. ": all of it is output")
    lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", from + 20)
    vim.rpcrequest(chan, "nvim_input", "yio")
    wait(lua, [[#vim.split(vim.fn.getreg('"'), "\n") == 91]], name .. ": yio takes the output")
    lua("vim.cmd('normal! zt')")
    wait(lua, ("bar(st.ui.term_win):find(%q, 1, true)"):format("✓ " .. shell.many), name .. ": scrolled back, the title names the command")
    lua("vim.cmd('normal! gg')")
    wait(lua, ("bar(st.ui.term_win):find(%q, 1, true)"):format("✓ " .. shell.hello), name .. ": and another further up")
    eq(lua("vim.cmd('normal ]]'); return vim.api.nvim_win_get_cursor(0)[1] > 1"), true, name .. ": ]] goes to the next prompt")

    lua("tm.show_output(first(), cm.last(first()))")
    eq(lua("local l = vim.api.nvim_buf_get_lines(0, 0, -1, false); vim.cmd.close(); return { #l, l[1], l[90] }"), { 90, "1", "90" }, name .. ": and it opens in a buffer")

    -- Clearing leaves the list of commands, and marks nothing twice.
    -- At the prompt it clears, whatever the process list says of one just ended.
    wait(lua, "cm.at_prompt(first())", name .. ": back at the prompt")
    lua("local real = ut.running; ut.running = function() return 'a process' end; tm.clear(); ut.running = real")
    wait(lua, "vim.api.nvim_buf_line_count(first().buf) < 60", name .. ": cleared")
    vim.wait(300)
    send(shell.hello)
    wait(lua, "#first().commands == " .. before + 2, name .. ": it goes on")
    wait(lua, "vim.deep_equal(cm.output(first(), cm.last(first())), { 'hello there' })", name .. ": with the right output", 3000)
    eq(lua("return cm.output(first(), first().commands[2]) or false"), false, name .. ": and none for what was cleared")

    -- Out of sight, a long command says when it is done.
    lua("tm.config.notify_after = 0; tm.hide()")
    send(shell.fail)
    wait(lua, "said[#said]:find('failed %(exit 7')", name .. ": it says so")

    -- A second pane is a terminal of its own.
    lua("tm.show(); require('custom.terminal_manager.split').open()")
    eq(lua("return { #st.terminals, st.active_id ~= st.active_id2 }"), { 2, true }, name .. ": a split gets a terminal of its own")

    -- Leaving closes the terminal; the panel stays for the other.
    lua("require('custom.terminal_manager.split').close()")
    send("exit 0")
    wait(lua, "#st.terminals == 1", name .. ": exit removes it", 10000)
    vim.fn.jobstop(chan)
  end
end

-- ── The next time ───────────────────────────────────────────────────────────
do
  local chan, lua = start()
  lua([[
    vim.o.shell = ...
    local api = require("custom.terminal_manager.api")
    require("custom.terminal_manager.sessions").restore()
    api.add("server", nil, vim.fs.normalize(vim.fn.getcwd() .. "/tests"))
    api.add("notes")
    st.active_id = 1
    require("custom.terminal_manager.sessions").save()
  ]], windows and "cmd.exe" or "sh")
  vim.fn.jobstop(chan)

  chan, lua = start()
  lua("vim.o.shell = ...; tm.open()", windows and "cmd.exe" or "sh")
  eq(lua("return vim.tbl_map(function(t) return t.name end, st.terminals)"), { "server", "notes" }, "the terminals are back")
  eq(lua("return { st.active_id, ut.term_alive(first().buf), ut.term_alive(st.terminals[2].buf) }"), { 1, true, false }, "and only the one shown has started")
  vim.fn.jobstop(chan)
end

vim.fn.delete(data, "rf")
print("terminal_spec: ok (" .. table.concat(tested, ", ") .. ")")
