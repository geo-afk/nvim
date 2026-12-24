--- The quickfix or location list as a panel: its colours, a title that says
--- what the list is and where in it you are, a height that fits, and `<CR>`,
--- which goes to an entry and puts the list away.
---
---     ⟨icon⟩ Search: debounce  3 of 10 · 4 files      ⏎ open · o keep list · q close
---     ▌ codelens.lua  lua/custom    605  M.debounce_refresh(bufnr, 40)
---       │                           679  function M.debounce_refresh(...)
---
--- What is in the rows is `format.lua`'s.
local autocmd = require("ported.core.autocmd")
local text = require("ui.text")

local M = {}

local api = vim.api

M.MIN_HEIGHT, M.MAX_HEIGHT = 3, 12

local HINTS = "⏎ open  ·  o open, keep list  ·  q close"

-- ---------------------------------------------------------------------------
-- Colours
-- ---------------------------------------------------------------------------

local function colour(name, field)
  return api.nvim_get_hl(0, { name = name, link = false })[field]
end

local function mix(over, under, part)
  local out = 0
  for _, shift in ipairs({ 65536, 256, 1 }) do
    local a, b = math.floor(over / shift) % 256, math.floor(under / shift) % 256
    out = out + math.floor(a * part + b * (1 - part) + 0.5) * shift
  end
  return out
end

function M.colours()
  local normal = colour("Normal", "bg") or 0x1a1d23
  local back = colour("NormalFloat", "bg") or normal
  local front = colour("Normal", "fg") or 0xadb0bb
  local muted = colour("Comment", "fg") or 0x696c76
  local accent = colour("UiAccent", "fg") or colour("Function", "fg") or 0x5eb7ff
  local function set(name, value) api.nvim_set_hl(0, name, value) end
  set("QuickfixNormal", { fg = front, bg = back })
  set("QuickfixFile", { fg = front, bold = true })
  set("QuickfixFolder", { fg = muted })
  set("QuickfixGuide", { fg = mix(muted, back, 0.5) })
  -- Not "QuickfixLine": names know no case, and QuickFixLine is Neovim's.
  set("QuickfixNumber", { fg = mix(accent, muted, 0.5) })
  set("QuickfixOutput", { fg = muted, italic = true })
  set("QuickfixMatch", { fg = accent, bold = true })
  set("QuickfixCursor", { bg = mix(accent, back, 0.14) })
  set("QuickfixBar", { fg = accent, bg = mix(accent, back, 0.14) })
  set("QuickfixTitle", { fg = accent, bg = back, bold = true })
  set("QuickfixCount", { fg = muted, bg = back })
  -- The entry in the editor, while the cursor is in the list.
  set("QuickfixTarget", { bg = mix(accent, normal, 0.14) })
end

-- ---------------------------------------------------------------------------
-- The title
-- ---------------------------------------------------------------------------

--- The list shown in a window.
local function list(window, what)
  if vim.fn.getwininfo(window)[1].loclist == 1 then return vim.fn.getloclist(window, what), true end
  return vim.fn.getqflist(what), false
end

local files = {} ---@type table<integer, { tick: integer, files: integer, places: integer }>

--- How many places a list has, and in how many files. Counted once a change.
local function counted(window)
  local info = list(window, { id = 0, changedtick = 0 })
  local known = files[info.id]
  if known and known.tick == info.changedtick then return known end
  local seen, places, count = {}, 0, 0
  for _, entry in ipairs(list(window, { items = 0 }).items or {}) do
    if entry.valid == 1 then
      places = places + 1
      if not seen[entry.bufnr] then seen[entry.bufnr], count = true, count + 1 end
    end
  end
  files[info.id] = { tick = info.changedtick, files = count, places = places }
  return files[info.id]
end

local function escaped(value) return (value:gsub("%%", "%%%%")) end

--- A list's title as a person would say it: `:vimgrep /x/j **` is what was
--- typed, and `setqflist()` is nobody's name for anything.
function M.title(title, location)
  title = vim.trim((title or ""):gsub("^:%s*", ""))
  if title == "" or title:match("^set%a+list%(%)$") then return location and "Locations" or "Quickfix" end
  return title
end

--- `'winbar'` of a list's window.
function M.winbar()
  local window = api.nvim_get_current_win() -- the one being drawn
  if vim.fn.getwininfo(window)[1].quickfix ~= 1 then return "" end
  local info, location = list(window, { title = 0, size = 0 })
  local count = counted(window)
  local width = api.nvim_win_get_width(window)
  local at = api.nvim_win_get_cursor(window)[1]
  local size = info.size or 0
  local where = size == 0 and "empty"
    or ("%d of %d"):format(at, size) .. (count.files > 0 and (" · %d file%s"):format(count.files, count.files == 1 and "" or "s") or "")
  local title = text.truncate(M.title(info.title, location), math.max(10, width - text.width(where) - 8))
  local used = text.width(title) + text.width(where) + 8
  local hints = used + text.width(HINTS) + 2 <= width and HINTS .. " " or ""
  return (" %%#QuickfixTitle#%s %s  %%#QuickfixCount#%s%%=%s"):format(location and "󰆤" or "󰁨", escaped(title), where, hints)
end

--- The bar beside the row the cursor is on.
function M.bar()
  return vim.v.relnum == 0 and vim.v.virtnum == 0 and "%#QuickfixBar#▌" or " "
end

-- ---------------------------------------------------------------------------
-- Opening an entry
-- ---------------------------------------------------------------------------

--- Go to the entry under the cursor; unless `keep`, the list goes away.
--- @param keep boolean|nil
function M.open(keep)
  local window = api.nvim_get_current_win()
  local line = api.nvim_win_get_cursor(window)[1]
  local got, location = list(window, { items = 0 })
  local entry = (got.items or {})[line]
  if not entry then return end
  if entry.valid ~= 1 then
    return vim.notify("This line names no place to go to", vim.log.levels.INFO)
  end
  local ok, why = pcall(vim.cmd, (location and "ll %d" or "cc %d"):format(line))
  if not ok then
    return vim.notify((tostring(why):gsub("^.-(E%d+:)", "%1")), vim.log.levels.ERROR)
  end
  vim.cmd("normal! zvzz")
  if not keep and api.nvim_win_is_valid(window) and api.nvim_get_current_win() ~= window then
    pcall(api.nvim_win_close, window, false)
  end
end

-- ---------------------------------------------------------------------------
-- The window
-- ---------------------------------------------------------------------------

local function dress(window)
  local wo = vim.wo[window][0]
  wo.winbar = "%{%v:lua.require'ported.quickfix.panel'.winbar()%}"
  wo.statuscolumn = "%{%v:lua.require'ported.quickfix.panel'.bar()%}"
  wo.winhighlight = "Normal:QuickfixNormal,NormalNC:QuickfixNormal,EndOfBuffer:QuickfixNormal,"
    .. "CursorLine:QuickfixCursor,QuickFixLine:QuickfixCursor,WinBar:QuickfixNormal,WinBarNC:QuickfixNormal"
  wo.cursorline, wo.cursorlineopt = true, "line"
  wo.wrap, wo.number, wo.relativenumber, wo.list, wo.spell = false, false, false, false, false
  wo.signcolumn, wo.foldcolumn = "no", "0"
  wo.scrolloff = 1
  wo.winfixheight = true
end

--- As high as the list needs, when it lies across the bottom.
local function fit(window)
  if api.nvim_win_get_width(window) < vim.o.columns * 0.5 or vim.w[window].quickfix_fitted then return end
  vim.w[window].quickfix_fitted = true
  local rows = api.nvim_buf_line_count(api.nvim_win_get_buf(window)) + 1 -- and the title
  local height = math.max(M.MIN_HEIGHT, math.min(rows, M.MAX_HEIGHT, math.floor(vim.o.lines / 3)))
  require("ported.core.polyfill").resize(window, nil, height)
end

function M.setup()
  M.colours()
  autocmd.register(autocmd.group("QuickfixPanel"), {
    { event = "ColorScheme", desc = "Colours of the quickfix list", opts = { callback = M.colours } },
    { event = { "FileType", "BufWinEnter" }, desc = "Dress a quickfix or location list", opts = {
      callback = function(args)
        if vim.bo[args.buf].buftype ~= "quickfix" then return end
        local map = function(lhs, keep, desc)
          vim.keymap.set("n", lhs, function() M.open(keep) end, { buffer = args.buf, silent = true, nowait = true, desc = desc })
        end
        map("<CR>", false, "Go to the entry and close the list")
        map("<2-LeftMouse>", false, "Go to the entry and close the list")
        map("o", true, "Go to the entry, keep the list")
        -- After the other FileType handlers, which set options of their own.
        vim.schedule(function()
          for _, window in ipairs(vim.fn.win_findbuf(args.buf)) do
            dress(window)
            fit(window)
          end
        end)
      end,
    } },
  })
end

return M
