-- tests/ui_spec.lua
-- lua/ui is the only place the interface lives.  Prompts and pickers are driven
-- through an embedded Neovim with real keystrokes, because what breaks in them
-- (the mode they open in, what they are drawn over) only shows with a UI loop.

local root = vim.fs.normalize(vim.fn.getcwd())

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

-- ── Every module loads ──────────────────────────────────────────────────────
-- messages/showcase act on load and are covered by a full start.
local skip = { ["ui.messages"] = true, ["ui.showcase"] = true }
local sources = {}
for _, dir in ipairs({ "lua", "tests" }) do
  for name, kind in vim.fs.dir(root .. "/" .. dir, { depth = 10 }) do
    if kind == "file" and name:sub(-4) == ".lua" then
      local path = dir .. "/" .. name:gsub("\\", "/")
      sources[path] = table.concat(vim.fn.readfile(root .. "/" .. path), "\n")
    end
  end
end
for path in pairs(sources) do
  local mod = path:match("^lua/(ui/.+)%.lua$")
  if mod then
    mod = mod:gsub("/init$", ""):gsub("/", ".")
    if not skip[mod] then
      local ok, err = pcall(require, mod)
      assert(ok, mod .. " must load: " .. tostring(err))
    end
  end
end

-- ── Nothing points at where the UI used to be ───────────────────────────────
local gone = {
  "custom%.ui%f[^%w_]", "ported%.ui%f[^%w_]", "ported%.theme", "custom%.statusline", "custom%.tabline",
  "custom%.cmdline", "custom%.float_term", "custom%.right_menu", "config%.ui%f[^%w]",
}
for path, source in pairs(sources) do
  if path ~= "tests/ui_spec.lua" then
    for _, pattern in ipairs(gone) do
      assert(not source:find("[\"']" .. pattern), path .. " still refers to " .. pattern)
    end
  end
end

-- ── Every Ui* group that is drawn with exists ───────────────────────────────
require("ui.form_buffer")
for path, source in pairs(sources) do
  if path:match("^lua/ui/") or path:match("^lua/ported/") then
    for group in source:gmatch("[\"'](Ui%u%l%w*)[\"']") do
      local namespace = group == "UiCanvas" or group == "UiTyped" or group == "UiAnsi" or group:match("^UiForm")
      if not namespace then
        assert(next(vim.api.nvim_get_hl(0, { name = group })), ("%s draws in %s, which is not defined"):format(path, group))
      end
    end
  end
end

-- ── Debounce ────────────────────────────────────────────────────────────────
do
  local calls = {}
  local run, cancel = require("ui.debounce")(15, function(...)
    calls[#calls + 1] = { n = select("#", ...), ... }
  end)
  run("a")
  run("b", nil)
  vim.wait(300, function() return #calls > 0 end)
  eq(calls, { { n = 2, "b" } }, "only the last call runs, with its nils")
  run("c")
  cancel()
  vim.wait(60)
  eq(#calls, 1, "a cancelled call does not run")
  run("d")
  vim.wait(300, function() return #calls > 1 end)
  eq(calls[2][1], "d", "it works again after a cancel")
  cancel()
end

-- ── Real keystrokes ─────────────────────────────────────────────────────────
local child = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE", "--cmd",
  "set noswapfile runtimepath^=" .. root:gsub(" ", "\\ ") }, { rpc = true })
local function lua(code, ...) return vim.rpcrequest(child, "nvim_exec_lua", code, { ... }) end
local function type_keys(keys)
  vim.rpcrequest(child, "nvim_input", keys)
end
local function answers(count)
  vim.wait(1500, function() return lua("return #_G.answers") >= count end, 10)
  vim.wait(40) -- a second, wrong answer would arrive here
  return lua("return _G.answers")
end
local function ask(code)
  lua("_G.answers = {}; " .. code)
end
local record = "function(v, i) table.insert(_G.answers, { v == nil and 'nil' or v, i }) end"

lua([[require("ui").setup()
vim.o.columns, vim.o.lines = 120, 40]])

-- The keys after a panel closes are ordinary keys: nothing may take them. First,
-- while no other panel has been open: that is when the watcher goes away.
do
  lua([[
    _G.pressed = 0
    vim.keymap.set("n", "Z", function() _G.pressed = _G.pressed + 1 end, { nowait = true })
    vim.ui.select({ "a", "b" }, { prompt = "Pick" }, function() end)
  ]])
  vim.wait(50)
  type_keys("q")
  vim.wait(100)
  for press = 1, 3 do
    type_keys("Z")
    vim.wait(100)
    eq(vim.rpcrequest(child, "nvim_get_mode").blocking, false, "Neovim is not left waiting for a key")
    eq(lua("return _G.pressed"), press, "key " .. press .. " after a panel arrives")
  end
end

ask("vim.ui.input({ prompt = 'Name: ', default = 'ab' }, " .. record .. ")")
type_keys("cé<BS>d<CR>")
eq(answers(1), { { "abcd" } }, "typing, rubbing out a two-byte character, accepting")

for _, key in ipairs({ "<Esc>", "<C-c>" }) do
  ask("vim.ui.input({ prompt = 'Name: ' }, " .. record .. ")")
  type_keys("x" .. key)
  eq(answers(1), { { "nil" } }, key .. " answers nil, once")
end

-- Opened while inserting: the panel's keys are normal-mode mappings.
lua("vim.keymap.set('i', '<F5>', function() vim.ui.input({ prompt = 'Name' }, " .. record .. ") end)")
ask("")
type_keys("i<F5>")
vim.wait(50)
type_keys("hi<CR>")
eq(answers(1), { { "hi" } }, "a prompt opened from insert mode reads typing")
type_keys("<Esc>")

-- Over the terminal manager's wizard, which sits at 150, and with its case kept.
local top = lua([[
  local b = vim.api.nvim_create_buf(false, true)
  local w = vim.api.nvim_open_win(b, true, { relative = "editor", row = 1, col = 1, width = 30, height = 5, zindex = 150 })
  vim.ui.input({ prompt = 'Rename "README" to： ' }, function() end)
  local c = vim.api.nvim_win_get_config(0)
  local title = ""
  for _, chunk in ipairs(c.title) do title = title .. chunk[1] end
  return { c.zindex > 150, title }
]])
eq(top, { true, ' Rename "README" to ' }, "a question is drawn over the float that asked it")
type_keys("<Esc>")
vim.wait(50)
lua("vim.cmd('silent! only!')")

local items = "{ { n = 'one' }, { n = 'two' }, { n = 'three' } }, { prompt = 'Pick:', format_item = function(i) return i.n end }"
ask("vim.ui.input({ prompt = 'Name' }, " .. record .. ")")
type_keys("aé漢<Left>b<CR>")
eq(answers(1), { { "aéb漢" } }, "characters no key is mapped to are typed too")

ask("vim.ui.select(" .. items .. ", " .. record .. ")")
type_keys("2")
eq(answers(1), { { { n = "two" }, 2 } }, "a digit chooses its row")
ask("vim.ui.select(" .. items .. ", " .. record .. ")")
type_keys("jj<CR>")
eq(answers(1), { { { n = "three" }, 3 } }, "the item and its index come back")
ask("vim.ui.select(" .. items .. ", " .. record .. ")")
type_keys("q")
eq(answers(1), { { "nil" } }, "declining answers nil, once")

-- ── The two lists that used the old custom picker ───────────────────────────
lua([[
  local state = require("custom.workspace_manager.state")
  state.push({ provider = "generic", label = "First", meta = {} })
  state.push({ provider = "generic", label = "Second", meta = {} })
  require("custom.workspace_manager.picker").open()
]])
local before = lua("return #require('custom.workspace_manager.state').list()")
type_keys("d")
vim.wait(1000, function() return lua("return #require('custom.workspace_manager.state').list()") < before end, 10)
eq(lua("return #require('custom.workspace_manager.state').list()"), before - 1, "d forgets a stashed window")
vim.wait(100)
eq(lua("return vim.bo.filetype"), "qolpicker", "and the list opens again on what is left")
type_keys("q")
vim.wait(50)

lua([[
  local tv = require("custom.tv")
  tv.open = function(name) _G.channel = name end
  tv.open_picker()
]])
type_keys("git br<CR>")
vim.wait(1000, function() return lua("return _G.channel ~= nil") end, 10)
eq(lua("return _G.channel"), "git-branch", "a Television channel is found by typing")

-- ── The right-click menu ────────────────────────────────────────────────────
lua([[
  vim.cmd("silent! only! | enew!")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "first", "second" })
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  _G.origin = vim.api.nvim_get_current_win()
  require("ui.menu").show()
]])
local menu = lua("local c = vim.api.nvim_win_get_config(0); return { c.row, c.col, c.width }")
assert(menu[1] >= 1 and menu[1] <= 3 and menu[2] <= 2, "the menu opens at the cursor: " .. vim.inspect(menu))
assert(menu[3] < 50, "and is no wider than a menu: " .. menu[3])
type_keys("<CR>") -- the first entry, "Cut line"
vim.wait(1000, function() return lua("return vim.api.nvim_buf_line_count(0)") == 1 end, 10)
eq(lua("return { vim.api.nvim_buf_get_lines(0, 0, -1, false), vim.api.nvim_get_current_win() == _G.origin }"),
  { { "first" }, true }, "an entry acts on the line and window the menu was opened from")

-- At the corner of the screen it moves to stay on it, border included.
local corner = lua([[
  local h = require("ui.picker").open({ { label = "one" } }, { width = 20, at = { row = 99, col = 999 } })
  local c = vim.api.nvim_win_get_config(h.window)
  require("ui.window").close(h.window)
  return { c.row + c.height + 2 <= vim.o.lines, c.col + c.width + 2 <= vim.o.columns }
]])
eq(corner, { true, true }, "a panel asked for past the edge stays on the screen")

vim.fn.jobstop(child)

-- ── One of each ─────────────────────────────────────────────────────────────
do -- names are cut between characters, by the statusline too
  local cut = require("ui.statusline.utils").compact_branch("éééééééééé", 6)
  eq({ vim.api.nvim_strwidth(cut), cut:gsub("é", "") }, { 6, "…", 5 }, "a branch is cut at a character")
end

do -- the tabline and the command line agree about a project
  local project = require("ui.project")
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/src", "p")
  vim.fn.writefile({}, dir .. "/go.mod")
  vim.fn.writefile({}, dir .. "/package.json")
  local buffer = vim.fn.bufadd(dir .. "/src/main.go")
  local cwd = vim.fn.getcwd()
  vim.cmd.cd(vim.fn.fnameescape(dir))
  eq({ project.of(buffer).type, project.current().type }, { "go", "go" }, "both see a Go project")
  vim.cmd.cd(vim.fn.fnameescape(cwd))
  vim.fn.delete(dir, "rf")
end

do -- the command line's colours follow the colourscheme
  local colors = require("ui.cmdline.colors")
  vim.api.nvim_set_hl(0, "DiagnosticWarn", { fg = "#123456" })
  colors.refresh()
  eq(colors.get_palette().amber, "#123456", "the search accent is the scheme's warning colour")
end

do -- and its popup obeys the Nerd Font setting it is given
  local config = require("ui.cmdline.config")
  vim.g.have_nerd_font = true
  config.to_ui_config(config.resolve({ nerd_font = false }))
  eq(config.use_nerd_font(), false, "setup() wins over vim.g")
  config.to_ui_config(config.resolve({}))
  eq(config.use_nerd_font(), true, "and vim.g decides when it says nothing")
end
print("ui_spec: ok")
