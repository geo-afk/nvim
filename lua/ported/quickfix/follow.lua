--- The editor follows the cursor in a quickfix or location list: stop on an
--- entry and its file is shown at its line and column, with the cursor still
--- in the list. `<CR>` goes there, as ever.
---
---   • Nothing happens until the cursor moves to another entry, so opening a
---     list, or passing through its window, changes nothing.
---   • Only the entry stopped on is opened, not each one passed.
---   • A file that was only looked at stays out of the buffer list until it is
---     gone to.
---   • `:cnext` and `:cprev` go on from the entry being looked at.
---
--- `:QuickfixFollow` turns it on and off (`vim.g.quickfix_follow`).
local autocmd = require("ported.core.autocmd")

local M = {}

local api = vim.api
local NAMESPACE = api.nvim_create_namespace("quickfix_follow")
local PAUSE = 60 -- ms on an entry before it is shown

local seen = {} ---@type table<integer, integer> list window → the line last shown
local marked = nil ---@type integer|nil buffer with the entry marked in it

--- Windows a file may be shown in.
local function is_editor(window)
  if not (window and window ~= 0 and api.nvim_win_is_valid(window)) then return false end
  return api.nvim_win_get_config(window).relative == ""
    and vim.bo[api.nvim_win_get_buf(window)].buftype == ""
    and not vim.wo[window].winfixbuf
    and not vim.wo[window].previewwindow
end

--- Where to show entries of the list in `window`: a location list's own
--- window, else the window the cursor came from, else the first that will do.
local function target_of(window, location)
  if location then
    local own = vim.fn.getloclist(window, { filewinid = 0 }).filewinid
    if is_editor(own) then return own end
  end
  local previous = vim.fn.win_getid(vim.fn.winnr("#"))
  if is_editor(previous) then return previous end
  for _, other in ipairs(api.nvim_tabpage_list_wins(0)) do
    if is_editor(other) then return other end
  end
  return nil
end

local function unmark()
  if marked and api.nvim_buf_is_valid(marked) then api.nvim_buf_clear_namespace(marked, NAMESPACE, 0, -1) end
  marked = nil
end

--- The buffer of an entry, loaded, or nil when there is no such file.
local function buffer_of(entry)
  local buffer = entry.bufnr or 0
  if buffer == 0 or not api.nvim_buf_is_valid(buffer) then return nil end
  if api.nvim_buf_is_loaded(buffer) then return buffer end
  if not vim.uv.fs_stat(api.nvim_buf_get_name(buffer)) then return nil end
  -- Another Neovim may have it open: looking needs no answer to that.
  local messages = vim.o.shortmess
  vim.o.shortmess = messages .. "A"
  local ok = pcall(vim.fn.bufload, buffer)
  vim.o.shortmess = messages
  return ok and buffer or nil
end

--- Line and byte column (from 0) of an entry in its buffer; nil for an entry
--- that names a file and no place in it.
local function place_of(entry, buffer, window)
  local lnum = entry.lnum or 0
  if lnum == 0 and (entry.pattern or "") ~= "" then
    lnum = api.nvim_win_call(window, function() return vim.fn.search(entry.pattern, "ncw") end)
  end
  if lnum == 0 then return nil end
  lnum = math.min(lnum, api.nvim_buf_line_count(buffer))
  local col = math.max(entry.col or 0, 1)
  if entry.vcol == 1 then col = math.max(vim.fn.virtcol2col(window, lnum, col), 1) end
  local text = api.nvim_buf_get_lines(buffer, lnum - 1, lnum, false)[1] or ""
  return lnum, math.min(col - 1, #text)
end

--- Show the entry under the cursor of the list in `window`.
--- @param window integer
function M.show(window)
  if not api.nvim_win_is_valid(window) or api.nvim_get_current_win() ~= window then return end
  local info = vim.fn.getwininfo(window)[1]
  if not info or info.quickfix ~= 1 then return end
  local location = info.loclist == 1
  local line = api.nvim_win_get_cursor(window)[1]
  local list = location and vim.fn.getloclist(window, { items = 0 }) or vim.fn.getqflist({ items = 0 })
  local entry = (list.items or {})[line]
  if not entry or entry.valid ~= 1 then return end
  local target = target_of(window, location)
  local buffer = target and buffer_of(entry)
  if not target or not buffer then return end

  unmark()
  if api.nvim_win_get_buf(target) ~= buffer then
    if not vim.bo[buffer].buflisted then vim.b[buffer].quickfix_looked_at = true end
    if not pcall(api.nvim_win_set_buf, target, buffer) then return end
  end
  local lnum, col = place_of(entry, buffer, target)
  if lnum then
    api.nvim_win_call(target, function()
      api.nvim_win_set_cursor(target, { lnum, col })
      vim.cmd("normal! zvzz")
    end)
    -- The cursor is in the list: say where the entry is.
    api.nvim_buf_set_extmark(buffer, NAMESPACE, lnum - 1, 0, { line_hl_group = "QuickfixTarget", number_hl_group = "QuickfixMatch", priority = 50 })
    marked = buffer
  end

  local current = { idx = line }
  if location then
    vim.fn.setloclist(window, {}, "a", current)
  else
    vim.fn.setqflist({}, "a", current)
  end
end

function M.setup()
  local show = require("ui.debounce")(PAUSE, function(window) M.show(window) end)

  autocmd.register(autocmd.group("QuickfixFollow"), {
    { event = { "CursorMoved", "WinEnter", "BufWinEnter" }, desc = "Show the quickfix entry the cursor is on", opts = {
      callback = function(args)
        if vim.bo[args.buf].buftype ~= "quickfix" then return end
        local window = api.nvim_get_current_win()
        if api.nvim_win_get_buf(window) ~= args.buf then return end
        local line = api.nvim_win_get_cursor(window)[1]
        local moved = args.event == "CursorMoved" and seen[window] ~= nil and seen[window] ~= line
        seen[window] = line
        if moved and vim.g.quickfix_follow ~= false then show(window) end
      end,
    } },
    { event = "WinLeave", desc = "Take the mark of the quickfix entry away", opts = {
      callback = function(args)
        if vim.bo[args.buf].buftype == "quickfix" then unmark() end
      end,
    } },
    { event = "WinClosed", desc = "Forget a closed quickfix window", opts = {
      callback = function(args) seen[tonumber(args.match)] = nil end,
    } },
    { event = "BufEnter", desc = "List a file that was looked at, once it is gone to", opts = {
      callback = function(args)
        if not vim.b[args.buf].quickfix_looked_at then return end
        -- Showing it enters it too, for a moment.
        vim.schedule(function()
          if api.nvim_get_current_buf() ~= args.buf then return end
          vim.b[args.buf].quickfix_looked_at = nil
          vim.bo[args.buf].buflisted = true
        end)
      end,
    } },
  })

  api.nvim_create_user_command("QuickfixFollow", function()
    vim.g.quickfix_follow = vim.g.quickfix_follow == false
    vim.notify("The editor " .. (vim.g.quickfix_follow and "follows" or "no longer follows") .. " the quickfix list")
  end, { desc = "Show quickfix entries while moving through the list, or stop" })
end

return M
