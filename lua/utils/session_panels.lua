-- utils/session_panels.lua
--
-- A session (:restart, :mksession, auto-session) records the window of the
-- explorer and of the terminal panel, but not what fills it: that is the work
-- of a module the new Neovim has not loaded.  They came back as blank windows.
-- Once a session is loaded, take such windows away and open the real thing.

local api = vim.api
local M = {}

-- How a leftover is known: by its filetype, or by a name only it has.
local PANELS = {
  explorer = {
    name = "^explorer://",
    mod = "custom.explorer",
    live = function()
      return require("custom.explorer.state").buf
    end,
    open = function(mod)
      mod.open()
    end,
  },
  TermManagerSidebar = {
    mod = "custom.terminal_manager",
    live = function()
      return require("custom.terminal_manager.state").ui.sidebar_buf
    end,
    open = function(mod)
      mod.show()
      vim.cmd.stopinsert()
    end,
  },
}

---@param buf integer
---@return string|nil
local function panel_of(buf)
  if vim.bo[buf].buftype ~= "nofile" then
    return nil
  end
  local kind = vim.bo[buf].filetype
  if not PANELS[kind] then
    kind = api.nvim_buf_get_name(buf):match("explorer://") and "explorer" or nil
  end
  local panel = PANELS[kind]
  -- The panel itself, not a copy of its window.
  if not panel or (package.loaded[panel.mod] and panel.live() == buf) then
    return nil
  end
  return kind
end

---Replace what a session left of the panels.
function M.revive()
  local found = {} ---@type table<string, { tab: integer, current: boolean }>
  local current = api.nvim_get_current_win()
  for _, win in ipairs(api.nvim_list_wins()) do
    local buf = api.nvim_win_get_buf(win)
    local kind = panel_of(buf)
    if vim.bo[buf].buftype == "" then
      -- A panel's fixed width, saved with the window of a file.
      vim.wo[win].winfixwidth = false
    end
    if kind then
      found[kind] = found[kind] or { tab = api.nvim_win_get_tabpage(win), current = win == current }
      if not pcall(api.nvim_win_close, win, true) then
        -- The last window there is: leave an empty one.
        api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
        vim.wo[win].winfixwidth = false
      end
    end
  end
  -- Also those listed without a window: their names are taken otherwise.
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if panel_of(buf) then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
  end
  if not next(found) then
    return
  end

  local loader = require("custom.loader")
  local tab = api.nvim_get_current_tabpage()
  -- The terminal spans the width below, the explorer the height at the side.
  for _, kind in ipairs({ "TermManagerSidebar", "explorer" }) do
    local was = found[kind]
    if was and api.nvim_tabpage_is_valid(was.tab) then
      api.nvim_set_current_tabpage(was.tab)
      local back = api.nvim_get_current_win()
      if loader.load(PANELS[kind].mod, { trigger = "session" }) then
        PANELS[kind].open(require(PANELS[kind].mod))
      end
      if not was.current and api.nvim_win_is_valid(back) then
        api.nvim_set_current_win(back)
      end
    end
  end
  if api.nvim_tabpage_is_valid(tab) then
    api.nvim_set_current_tabpage(tab)
  end
end

function M.setup()
  local waiting = false
  api.nvim_create_autocmd("SessionLoadPost", {
    group = api.nvim_create_augroup("session_panels", { clear = true }),
    desc = "bring back the explorer and the terminal panel",
    callback = function()
      if waiting then
        return
      end
      waiting = true
      local function run()
        waiting = false
        M.revive()
      end
      -- After the session file is done with its windows, and start-up too.
      if vim.v.vim_did_enter == 1 then
        vim.schedule(run)
      else
        api.nvim_create_autocmd("VimEnter", { once = true, callback = vim.schedule_wrap(run) })
      end
    end,
  })
end

return M
