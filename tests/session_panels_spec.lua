-- tests/session_panels_spec.lua
-- The explorer and the terminal panel after a restart: a session brings back
-- their windows, and the panels themselves must follow.

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local data = vim.fn.tempname():gsub("\\", "/")
vim.fn.mkdir(data, "p")
local session = data .. "/session.vim"

local function start()
  local chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "-u", "NONE", "-i", "NONE", "--cmd",
    "set noswapfile runtimepath^=" .. vim.fn.getcwd():gsub("\\", "/"):gsub(" ", "\\ ") },
    { rpc = true, env = { XDG_DATA_HOME = data, XDG_STATE_HOME = data } })
  local function lua(code, ...) return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... }) end
  vim.rpcrequest(chan, "nvim_ui_attach", 140, 45, { rgb = true })
  lua([[
    vim.g.mapleader = " "
    vim.o.sessionoptions = "blank,buffers,curdir,folds,help,tabpages,winsize,localoptions,skiprtp"
    vim.o.shell = ...
    require("utils.session_panels").setup()
    require("custom.loader").register({
      { mod = "custom.explorer", config = function(m) m.setup() end },
      { mod = "custom.terminal_manager", config = function(m) m.config.restore = false end },
    })
    -- Every ordinary window: its kind, width and number of lines.
    function _G.windows()
      local out = {}
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.api.nvim_win_get_config(win).relative == "" then
          local buf = vim.api.nvim_win_get_buf(win)
          local kind = vim.bo[buf].buftype == "terminal" and "terminal" or vim.bo[buf].filetype
          kind = kind ~= "" and kind or vim.fs.basename(vim.api.nvim_buf_get_name(buf))
          out[kind] = { n = (out[kind] and out[kind].n or 0) + 1, width = vim.api.nvim_win_get_width(win), lines = vim.api.nvim_buf_line_count(buf) }
        end
      end
      return out
    end
  ]], vim.fn.has("win32") == 1 and "cmd.exe" or "sh")
  return chan, lua
end

local function check(lua, when)
  vim.wait(8000, function()
    return lua("local w = windows(); return w.explorer ~= nil and w.explorer.lines > 3 and w.TermManagerSidebar ~= nil and w.TermManagerSidebar.lines > 3")
  end, 50)
  local seen = lua("return windows()")
  local shown = {}
  for kind, win in pairs(seen) do
    shown[kind] = win.n
  end
  eq(shown, { explorer = 1, TermManagerSidebar = 1, terminal = 1, ["README.md"] = 1 }, when .. ": each once, and nothing blank")
  assert(seen.explorer.width > 30, when .. ": the explorer has its width: " .. seen.explorer.width)
  assert(seen.explorer.lines > 3, when .. ": the explorer lists files")
  assert(seen.TermManagerSidebar.lines > 3, when .. ": and the panel its terminals")
  assert(seen.TermManagerSidebar.width > 20, when .. ": wide enough to read: " .. seen.TermManagerSidebar.width)
  eq(lua("return vim.fs.basename(vim.api.nvim_buf_get_name(0))"), "README.md", when .. ": the cursor is in the file")
end

local chan, lua = start()
lua([[
  vim.cmd("noautocmd edit README.md")
  _G.edit = vim.api.nvim_get_current_win()
  local loader = require("custom.loader")
  loader.load("custom.terminal_manager"); require("custom.terminal_manager").open(); vim.cmd.stopinsert()
  vim.api.nvim_set_current_win(edit)
  loader.load("custom.explorer"); require("custom.explorer").open()
  vim.api.nvim_set_current_win(edit)
]])
check(lua, "before")
lua("require('custom.explorer').close()")
eq(lua("return windows().TermManagerSidebar.width"), 26, "closing the explorer gives its room to the editor, not to the panel")
lua("require('custom.explorer').open(); vim.api.nvim_set_current_win(edit)")
lua("vim.wo[edit].winfixwidth = true")
lua("vim.cmd('mksession! ' .. vim.fn.fnameescape(...))", session)
vim.fn.jobstop(chan)

chan, lua = start()
lua("vim.cmd('silent source ' .. vim.fn.fnameescape(...))", session)
check(lua, "after a restart")
-- auto-session may load its own on top of the one :restart brought back.
lua("vim.cmd('silent source ' .. vim.fn.fnameescape(...))", session)
check(lua, "with the session loaded twice")
vim.fn.jobstop(chan)

vim.fn.delete(data, "rf")
print("session_panels_spec: ok")
