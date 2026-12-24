-- tests/quickfix_follow_spec.lua
-- Moving through a quickfix list shows each entry.  Real keys.

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local root = vim.fn.tempname():gsub("\\", "/")
vim.fn.mkdir(root, "p")
for _, name in ipairs({ "start", "a", "b" }) do
  local lines = {}
  for i = 1, 200 do lines[i] = ("%s line %d with some text"):format(name, i) end
  vim.fn.writefile(lines, root .. "/" .. name .. ".txt")
end

local child = vim.fn.jobstart({ vim.v.progpath, "--embed", "-u", "NONE", "-i", "NONE", "--cmd",
  "set noswapfile runtimepath^=" .. vim.fn.getcwd():gsub("\\", "/"):gsub(" ", "\\ ") }, { rpc = true })
local function lua(code, ...) return vim.rpcrequest(child, "nvim_exec_lua", code, { ... }) end
local function press(keys) vim.rpcrequest(child, "nvim_input", keys) vim.wait(200) end
vim.rpcrequest(child, "nvim_ui_attach", 120, 40, { rgb = true })
lua([[
  _G.root = ...
  require("ported.quickfix").setup()
  vim.cmd.edit(root .. "/start.txt")
  _G.editor = vim.api.nvim_get_current_win()
  _G.entries = {
    { filename = root .. "/a.txt", lnum = 50, col = 8, text = "one" },
    { filename = root .. "/a.txt", lnum = 120, col = 3, text = "two" },
    { text = "just a line of output" },
    { filename = root .. "/b.txt", lnum = 9000, col = 900, text = "past the end" },
    { filename = root .. "/gone.txt", lnum = 3, col = 1, text = "deleted since" },
    { filename = root .. "/b.txt", pattern = "line 77 ", text = "by pattern" },
  }
  vim.fn.setqflist({}, " ", { items = entries, title = "test" })
  vim.cmd("botright copen")
  _G.where = function()
    local at = vim.api.nvim_win_get_cursor(editor)
    return { vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(editor))), at[1], at[2] }
  end
  _G.listed = function()
    local out = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.bo[b].buflisted and vim.bo[b].buftype == '' then out[#out + 1] = vim.fs.basename(vim.api.nvim_buf_get_name(b)) end
    end
    return out
  end
]], root)
vim.wait(200)
eq(lua("return where()"), { "start.txt", 1, 0 }, "opening the list changes nothing")

press("j")
eq(lua("return where()"), { "a.txt", 120, 2 }, "the next entry's file, line and column")
eq(lua("return vim.bo.buftype"), "quickfix", "with the cursor still in the list")
press("k")
eq(lua("return where()"), { "a.txt", 50, 7 }, "and back")
eq(lua("return vim.fn.getqflist({ idx = 0 }).idx"), 1, ":cnext goes on from there")
press("jj")
eq(lua("return where()"), { "a.txt", 50, 7 }, "a line that is no place leaves the file where it is")
press("j")
eq(lua("return where()"), { "b.txt", 200, #"b line 200 with some text" - 1 }, "a place past the end is the end")
press("j")
eq(lua("return where()")[1], "b.txt", "a file that is gone is passed over")
press("j")
eq(lua("return where()")[2], 77, "a pattern is looked for")
eq(lua("return listed()"), { "start.txt" }, "files only looked at are not in the buffer list")

local loads = lua([[
  _G.loads = 0
  vim.api.nvim_create_autocmd("BufReadPost", { callback = function() loads = loads + 1 end })
  for i = 1, 30 do vim.fn.writefile({ "x" }, root .. "/n" .. i .. ".txt") entries[#entries + 1] = { filename = root .. "/n" .. i .. ".txt", lnum = 1, text = "n" } end
  vim.fn.setqflist({}, "r", { items = entries })
  return loads
]])
vim.rpcrequest(child, "nvim_input", ("j"):rep(25)) vim.wait(300)
assert(lua("return loads") - loads <= 2, "files passed on the way are not opened: " .. lua("return loads"))

press("gg") press("<C-w>k")
eq(lua("return listed()"), { "start.txt", "a.txt" }, "until they are gone to")
eq(lua("return #vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace('quickfix_follow'), 0, -1, {})"), 0, "and the entry's mark is gone")

-- ── The panel ───────────────────────────────────────────────────────────────
do
  local format = require("ported.quickfix.format")
  local items = {
    { path = "lua/custom/a.lua", icon = "I", icon_group = "X", lnum = 7, col = 5, end_lnum = 7, end_col = 8, text = "  a foo b" },
    { path = "lua/custom/a.lua", lnum = 120, col = 1, text = "again" },
    { path = "", valid = false, text = "a tool says" },
    { path = "b.lua", lnum = 3, text = "x", type = "E" },
  }
  local layout = format.layout(items)
  local function drawn(i)
    local line, spans = format.line(items[i], layout, items[i - 1])
    local out = {}
    for _, span in ipairs(spans) do out[span.group] = line:sub(span.start + 1, span.stop) end
    return line, out
  end
  local line, parts = drawn(1)
  eq({ parts.X, parts.QuickfixFile, parts.QuickfixFolder, parts.QuickfixNumber, parts.QuickfixMatch }, { "I", "a.lua", "lua/custom", "7", "foo" }, "a row's parts, and what was found")
  local second, more = drawn(2)
  eq({ more.QuickfixFile, more.QuickfixGuide }, { nil, "│" }, "the same file again is a line down from it")
  eq(vim.fn.strdisplaywidth(second:sub(1, second:find("again") - 1)), vim.fn.strdisplaywidth(line:sub(1, line:find("a foo") - 1)), "with the text in one column")
  eq((drawn(3)), " a tool says", "a line that is no place is only its words")

  local bar = lua("return vim.api.nvim_eval_statusline(vim.wo[vim.fn.getqflist({ winid = 0 }).winid].winbar, { winid = vim.fn.getqflist({ winid = 0 }).winid, use_winbar = true }).str")
  assert(bar:find("test", 1, true) and bar:find(" of 36", 1, true) and bar:find("files", 1, true) and bar:find("open", 1, true), "the title says what and where: " .. bar)
  assert(lua("return vim.api.nvim_win_get_height(vim.fn.getqflist({ winid = 0 }).winid)") <= 13, "and the list takes no more room than it needs")
end

-- Off, a location list, and <CR>.
press(":QuickfixFollow<CR>") press("<C-w>j") press("j")
eq(lua("return where()")[2], 50, "it can be turned off")
press(":QuickfixFollow<CR>") press("o")
eq(lua("return { vim.api.nvim_get_current_win() == editor, vim.fn.getqflist({ winid = 0 }).winid ~= 0 }"), { true, true }, "o goes to the entry and keeps the list")
press("<C-w>j") press("j") press("<CR>")
eq(lua("return { vim.bo.buftype, vim.fn.getqflist({ winid = 0 }).winid ~= 0 }"), { "quickfix", true }, "<CR> on a line that is no place does nothing")
press("k") press("<CR>")
eq(lua("return vim.fn.getqflist({ winid = 0 }).winid"), 0, "<CR> puts the list away")
eq({ lua("return where()"), lua("return vim.api.nvim_get_current_win() == editor") }, { { "a.txt", 120, 2 }, true }, "<CR> goes to the entry as before")
lua([[
  vim.cmd("cclose | vsplit | wincmd p")
  _G.other = vim.fn.win_getid(vim.fn.winnr("#"))
  _G.editor = vim.api.nvim_get_current_win()
  vim.fn.setloclist(0, { entries[1], entries[4] })
  vim.cmd("lopen")
]])
press("j")
eq(lua("return where()")[1], "b.txt", "a location list moves its own window")
eq(lua("return vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(other)))"), "a.txt", "and no other")

vim.fn.jobstop(child)
vim.fn.delete(root, "rf")
print("quickfix_follow_spec: ok")
