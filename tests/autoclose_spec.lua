-- tests/autoclose_spec.lua
-- Autoclose behaviour, typed through the real buffer-local mappings.

vim.opt.shadafile = "NONE"
vim.opt.swapfile = false
dofile(vim.fn.stdpath("config") .. "/init.lua")

local function assert_eq(actual, expected, message)
  if actual ~= expected then
    error((message or "values differ") .. "\nexpected: " .. vim.inspect(expected) .. "\nactual:   " .. vim.inspect(actual))
  end
end

local function typ(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "tx", false)
end

local function text()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

---Fresh scratch file buffer with `ft`, autoclose attached.
local function buffer(ft)
  vim.cmd("enew!")
  vim.bo.buftype = ""
  vim.bo.filetype = ft
  vim.bo.expandtab = true
  vim.bo.shiftwidth = 2
  vim.api.nvim_exec_autocmds("InsertEnter", {}) -- lets the loader load autoclose
  require("custom.autoclose").attach(0)
end

local function run()
  -- Generics never get closing tags
  buffer("cpp")
  typ("istd::vector<int> v;<Esc>")
  assert_eq(text(), "std::vector<int> v;", "generics must not get closing tags")

  -- A pair is one undo step and . repeats it
  buffer("text")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "", "" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  typ("ifoo(bar<Esc>")
  assert_eq(text(), "foo(bar)\n", "pair inserted")
  typ("u")
  assert_eq(text(), "\n", "one undo removes the whole insert")
  typ("<C-r>")
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  typ(".")
  assert_eq(text(), "foo(bar)\nfoo(bar)", "dot repeats the whole insert")

  -- <CR> between brackets stays in Insert mode and indents
  buffer("text")
  local leaves = 0
  local id = vim.api.nvim_create_autocmd("InsertLeave", {
    callback = function()
      leaves = leaves + 1
    end,
  })
  typ("ix = {<CR>a<Esc>")
  vim.api.nvim_del_autocmd(id)
  assert_eq(text(), "x = {\n  a\n}", "brace expansion")
  assert_eq(leaves, 1, "only the final <Esc> leaves Insert mode")

  -- Missing opener before an existing closer is not doubled
  buffer("text")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "foo)" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  typ("i(<Esc>")
  assert_eq(text(), "(foo)", "no extra closer")

  -- Per-filetype rules
  buffer("rust")
  typ("ifn f<'a>(x: &'a str) {}<Esc>")
  assert_eq(text(), "fn f<'a>(x: &'a str) {}", "no ' pairing in Rust")
  buffer("python")
  typ([[i"""<CR>doc<Esc>]])
  assert_eq(text(), '"""\ndoc\n"""', "python triple-quote block")

  -- Prompt-like buffers get no pairing maps
  vim.cmd("enew!")
  vim.bo.buftype = "nofile"
  vim.bo.filetype = "explorer_picker_prompt"
  require("custom.autoclose").attach(0)
  local has = false
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, "i")) do
    has = has or m.lhs == "("
  end
  assert_eq(has, false, "no maps in prompt buffers")

  -- Operator surround with dot repeat
  buffer("text")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "alpha beta gamma" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  typ([[ asiw"]])
  vim.api.nvim_win_set_cursor(0, { 1, 8 })
  typ(".")
  assert_eq(text(), [["alpha" "beta" gamma]], "operator surround + dot repeat")

  -- Fast wrap (no parser: next word)
  buffer("text")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "say ()hello world" })
  vim.api.nvim_win_set_cursor(0, { 1, 5 })
  typ("i<M-e><Esc>")
  assert_eq(text(), "say (hello) world", "fast wrap")
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
  error(err)
end
print("autoclose spec ok")
vim.cmd("qall!")
