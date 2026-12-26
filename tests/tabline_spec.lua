-- tests/tabline_spec.lua
-- The buffer line: what it draws, what fits, and that closing loses nothing.

local function eq(got, want, message)
  if not vim.deep_equal(got, want) then
    error(("%s\n  expected: %s\n  got:      %s"):format(message, vim.inspect(want), vim.inspect(got)), 2)
  end
end
local function ok(value, message)
  if not value then
    error(message, 2)
  end
end

vim.o.lines, vim.o.columns = 30, 160
vim.o.hidden = true
local tabline = require("ui.tabline")
local buffers = require("ui.tabline.buffers")
tabline.setup({ style = "accent" })

local root = vim.fs.normalize(vim.fn.tempname())
local function file(name)
  local path = root .. "/" .. name
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile({ "text" }, path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  return vim.api.nvim_get_current_buf()
end
local function drawn()
  local bar = tabline.render()
  ok(not bar:find("tabline error", 1, true), "it must draw: " .. bar)
  bar = bar:gsub("%%=", "") -- the filler takes any width it is given
  return vim.api.nvim_eval_statusline(bar, { use_tabline = true, maxwidth = 10000 })
end
local function has(str, message)
  local bar = drawn().str
  ok(bar:find(str, 1, true), message .. ": " .. bar)
end
local function lacks(str, message)
  local bar = drawn().str
  ok(not bar:find(str, 1, true), message .. ": " .. bar)
end

-- Answers the next question; `asked` is what it was, nil when none came.
local asked
local function answer(choice)
  asked = nil
  vim.ui.select = function(_, opts, done)
    asked = opts.prompt
    done(choice)
  end
end

local a, b = file("one/index.ts"), file("two/index.ts")

do -- names
  has("one/index.ts", "files of one name show their folder")
  has("two/index.ts", "files of one name show their folder")
  local long = file("a-folder-with-quite-a-long-name/index.ts")
  has("/index.ts", "a long folder must not cut the file's name off")
  tabline.close_buffer(long)
  -- Zed Mono draws the dots two cells wide: nothing may stand in the second.
  local wordy = file("user-registration-form.component.ts")
  has("… ", "a long name is shortened")
  local shown = drawn().str
  ok(not shown:find("…[^ ]"), "no text right after the dots: " .. shown)
  ok(shown:find("component.ts", 1, true), "and the end of the name is kept: " .. shown)
  tabline.close_buffer(wordy)
  local percent = file("100%done.txt")
  has("100%done.txt", "a percent sign is text")
  tabline.close_buffer(percent)
end

do -- closing asks when there is something to lose
  vim.api.nvim_set_current_buf(b)
  vim.api.nvim_buf_set_lines(b, 0, -1, false, { "changed" })
  has("●", "unsaved changes are marked")
  answer("Cancel")
  TablineHandleClose(b, 1, "l", "")
  ok(asked, "the close button asks")
  answer("Cancel")
  TablineHandleClick(b, 1, "m", "")
  ok(asked, "so does the middle button")
  ok(vim.api.nvim_buf_is_valid(b) and vim.bo[b].modified, "and Cancel keeps the changes")
  answer("Save")
  tabline.close_buffer(b)
  ok(not vim.api.nvim_buf_is_loaded(b), "Save closes it")
  eq(vim.fn.readfile(root .. "/two/index.ts"), { "changed" }, "once it is written")

  local nameless = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_lines(nameless, 0, -1, false, { "x" })
  answer("Save")
  tabline.close_buffer(nameless)
  ok(vim.api.nvim_buf_is_valid(nameless), "what cannot be saved stays open")
  answer("Discard")
  tabline.close_buffer(nameless)
  ok(not vim.api.nvim_buf_is_valid(nameless), "Discard closes it")
  answer("Cancel")
  tabline.close_buffer(file("saved.txt"))
  eq(asked, nil, "a saved file closes without a question")
end

do -- diagnostics
  local ns = vim.api.nvim_create_namespace("tabline_spec")
  local function at(severity)
    return { lnum = 0, col = 0, message = "m", severity = severity }
  end
  vim.diagnostic.set(ns, a, { at(1), at(1), at(2) })
  has(require("ui.glyphs").get("severity.error") .. " 2", "errors are counted")
  vim.diagnostic.set(ns, a, { at(2) })
  has(require("ui.glyphs").get("severity.warn") .. " 1", "warnings when there are no errors")
  vim.diagnostic.reset(ns)
end

do -- pins, order and the session
  local c, d = file("c.txt"), file("d.txt")
  buffers.toggle_pin(d)
  eq(buffers.get_buffers(), { d, a, c }, "a pinned one comes first")
  buffers.move_left(a)
  eq(buffers.get_buffers(), { d, a, c }, "nothing moves past the pins")
  buffers.move_left(c)
  eq(buffers.get_buffers(), { d, c, a }, "the others move among themselves")
  local saved = tabline.save_session()
  buffers.toggle_pin(d)
  buffers.move_right(c)
  tabline.restore_session(saved)
  eq(buffers.get_buffers(), { d, c, a }, "a session brings the order back")
  ok(buffers.is_pinned(d), "and the pins")
  tabline.restore_session("not json")

  vim.api.nvim_buf_set_lines(c, 0, -1, false, { "changed" })
  tabline.close_others(a)
  eq(buffers.get_buffers(), { d, c, a }, "close others keeps the pinned and the unsaved")
  vim.bo[c].modified = false
  tabline.close_others(a)
  eq(buffers.get_buffers(), { d, a }, "and closes the rest")
end

do -- what fits
  local many = {}
  for i = 1, 40 do
    many[i] = file(("many/component-number-%02d.ts"):format(i))
  end
  for _, columns in ipairs({ 60, 100, 160, 240 }) do
    vim.o.columns = columns
    for _, buf in ipairs({ many[1], many[20], many[40] }) do
      vim.api.nvim_set_current_buf(buf)
      local bar = drawn()
      ok(bar.width <= columns, ("%d cells in a row of %d"):format(bar.width, columns))
      ok(bar.str:find(vim.fs.basename(vim.api.nvim_buf_get_name(buf)), 1, true), "the active one shows: " .. bar.str)
      ok(bar.str:find("d.txt", 1, true), "and the pinned one: " .. bar.str)
    end
  end
  vim.o.columns = 100
  vim.api.nvim_set_current_buf(many[20])
  has("‹", "how many are out of sight on the left")
  has("›", "and on the right")
  for _, buf in ipairs(many) do
    tabline.close_buffer(buf)
  end
  vim.o.columns = 160
end

do -- from a panel, the file last worked in stays the active one
  vim.api.nvim_set_current_buf(a)
  tabline.render()
  vim.cmd("topleft 30vnew")
  local win, panel = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  vim.bo[panel].buflisted = false
  vim.bo[panel].buftype = "nofile"
  eq(buffers.active(), a, "the active file")

  local state = require("custom.explorer.state")
  state.win = win
  local bar = drawn()
  ok(vim.startswith(bar.str, "  Explorer"), "the explorer's title is over it: " .. bar.str)
  local first = vim.fn.strdisplaywidth(bar.str:sub(1, bar.str:find("│", 1, true) - 1))
  eq(first, 30, "and as wide as it is")

  -- With only panels on the screen a file must not take one over.
  vim.cmd.only()
  tabline.switch_to_buffer(a)
  eq(vim.api.nvim_win_get_buf(win), panel, "the panel keeps its window")
  eq(vim.api.nvim_get_current_buf(), a, "and the file gets one")
  state.win = nil
  vim.api.nvim_win_close(win, true)
end

do -- the right end
  lacks("stashed", "nothing stashed, nothing said")
  local stash = require("custom.workspace_manager.state")
  local count = stash.count
  stash.count = function() return 2 end
  has("2 stashed", "stashed windows are counted")
  stash.count = count
  vim.cmd("tab split")
  has(" 1  2 ", "tab pages, when there are two")
  vim.cmd.tabclose()
end

do -- a running terminal is not ended unasked
  vim.cmd.enew()
  local job = vim.fn.jobstart({ vim.v.progpath, "--headless", "-u", "NONE" }, { term = true })
  ok(job > 0, "a terminal")
  local term = vim.api.nvim_get_current_buf()
  vim.bo[term].buflisted = true
  answer("Cancel")
  tabline.close_buffer(term)
  ok(asked and vim.api.nvim_buf_is_valid(term), "it asks, and Cancel keeps it")
  answer("End it")
  tabline.close_buffer(term)
  ok(not vim.api.nvim_buf_is_valid(term), "End it closes it")
end

do -- looks: both styles, every tier, and after :colorscheme
  vim.api.nvim_set_current_buf(a)
  for _, style in ipairs({ "accent", "connected", "carousel", "ribbon", "wings", "strip" }) do
    tabline.setup({ style = style })
    for _, tier in ipairs({ "nerd", "unicode", "ascii" }) do
      vim.g.ui_glyph_tier = tier
      has("index.ts", style .. " at " .. tier)
    end
    ok(not drawn().str:find("[\128-\255]"), "ascii is ascii: " .. drawn().str)
    vim.g.ui_glyph_tier = nil
  end
  tabline.setup({ style = "accent" })
  vim.cmd.colorscheme("habamax")
  for _, part in ipairs(vim.api.nvim_eval_statusline(tabline.render(), { use_tabline = true, highlights = true }).highlights) do
    local group = part.group or part.groups[#part.groups]
    ok(next(vim.api.nvim_get_hl(0, { name = group })), group .. " must outlive :colorscheme")
  end
end

do -- the styles with the active file in the middle, by project
  for _, name in ipairs({ "web/package.json", "api/go.mod", "lib/go.mod" }) do
    vim.fn.mkdir(vim.fs.dirname(root .. "/" .. name), "p")
    vim.fn.writefile({}, root .. "/" .. name)
  end
  for _, buf in ipairs(vim.list_extend({}, buffers.get_buffers())) do
    vim.api.nvim_buf_delete(buf, { force = true })
  end
  local w1 = file("web/one.ts")
  local a1 = file("api/main.go")
  local w2, w3 = file("web/two.ts"), file("web/three.ts")
  local a2 = file("api/routes.go")
  for _, buf in ipairs(vim.list_extend({}, buffers.get_buffers())) do
    if vim.api.nvim_buf_get_name(buf) == "" then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end

  tabline.setup()
  eq(buffers.get_buffers(), { w1, w2, w3, a1, a2 }, "the files of a project stand together")
  vim.api.nvim_set_current_buf(w3)
  buffers.move_right(w3)
  eq(buffers.get_buffers(), { w1, w2, w3, a1, a2 }, "and none leaves it")
  tabline.next_buffer()
  eq(vim.api.nvim_get_current_buf(), a1, "next goes on into the next project")
  tabline.render()

  vim.api.nvim_set_current_buf(w2)
  has("api 2", "carousel: another project is folded")
  lacks("main.go", "and its files are not named")
  tabline.go_to(1)
  eq(vim.api.nvim_get_current_buf(), w1, "numbers count within the project")
  tabline.step_project(1)
  eq(vim.api.nvim_get_current_buf(), a1, "a project opens where it was left")
  tabline.go_to(2)
  eq(vim.api.nvim_get_current_buf(), a2, "numbers count within this one now")
  tabline.go_to(9)
  eq(vim.api.nvim_get_current_buf(), a2, "a number nobody has does nothing")

  vim.bo[a2].modified = true
  vim.api.nvim_set_current_buf(w2)
  has("api 2 ●", "a folded project tells of unsaved changes")
  vim.bo[a2].modified = false

  vim.cmd("TablineStyle ribbon")
  has("main.go", "ribbon: files of every project are named")
  tabline.go_to(4)
  eq(vim.api.nvim_get_current_buf(), a1, "numbers count along the bar")
  vim.cmd("TablineStyle strip")
  lacks("routes.go", "strip: only the active one is named")
  has("main.go", "which it is")
  vim.cmd("TablineStyle wings")
  has("web 3", "wings: the other project on the right")
  has("api 1", "and this one's name in the middle")

  -- Two projects of one kind can still be told apart.
  local l1 = file("lib/lib.go")
  tabline.render()
  vim.api.nvim_set_current_buf(l1)

  -- The middle is the middle, whatever is beside it, while there is room.
  vim.o.columns = 160
  for _, style in ipairs({ "ribbon", "strip" }) do
    tabline.set_style(style)
    for _, buf in ipairs({ w2, w3, a1 }) do
      vim.api.nvim_set_current_buf(buf)
      local bar = drawn().str
      local at = bar:find(vim.fs.basename(vim.api.nvim_buf_get_name(buf)), 1, true)
      local cell = vim.api.nvim_strwidth(bar:sub(1, at - 1))
      ok(math.abs(cell - 80) <= 20, ("%s: the active file is at cell %d of 160"):format(style, cell))
    end
  end

  -- Every width, every style, many files: never wider than the screen.
  local many = {}
  for i = 1, 40 do
    many[i] = file(("%s/component-%02d.ts"):format(i % 3 == 0 and "web" or "api", i))
  end
  for _, style in ipairs(require("ui.tabline.config").STYLES) do
    tabline.set_style(style)
    for _, columns in ipairs({ 60, 100, 160, 240 }) do
      vim.o.columns = columns
      for _, buf in ipairs({ w1, many[1], many[21], many[40] }) do
        vim.api.nvim_set_current_buf(buf)
        local bar = drawn()
        local where = ("%s, %d of %d cells: %s"):format(style, bar.width, columns, bar.str)
        ok(bar.width <= columns, "too wide: " .. where)
        ok(bar.str:find(vim.fs.basename(vim.api.nvim_buf_get_name(buf)), 1, true), "no active file: " .. where)
      end
    end
  end

  tabline.set_style("carousel")
  tabline.toggle_pin(many[40])
  local start = vim.uv.hrtime()
  for _ = 1, 50 do
    tabline.render()
  end
  local ms = (vim.uv.hrtime() - start) / 1e6 / 50
  ok(ms < 5 * (tonumber(vim.env.NVIM_TEST_BUDGET_FACTOR) or 1), ("a draw took %.2f ms"):format(ms))

  local notified
  local notify = vim.notify
  vim.notify = function(message) notified = message end
  eq(tabline.set_style("nonsense"), false, "a style there is not is refused")
  tabline.setup({ style = "nonsense" })
  vim.notify = notify
  ok(notified and notified:find("ribbon", 1, true), "and the ones there are named")
  has("component", "and the bar still draws")

  -- With every file closed one after another there is always a bar.
  for _, buf in ipairs(vim.list_extend({}, buffers.get_buffers())) do
    if vim.api.nvim_buf_is_valid(buf) then
      tabline.close_buffer(buf)
      drawn()
    end
  end
end

vim.fn.delete(root, "rf")
print("tabline_spec: ok")
