--- ui/float.lua
--- Floating Window Factory

local M = {}

local floats = {}
local id_seq = 0

local function new_id()
  id_seq = id_seq + 1
  return id_seq
end

-- ─── Geometry ────────────────────────────────────────────────────────────────

local geometry = require("ui.geometry")

--- The size `opts` asks for: a fraction of the screen below 1, cells above.
local function size_of(opts)
  local screen = geometry.screen()
  local box = geometry.scale(screen, opts.width, opts.height)
  return geometry.rect(0, 0,
    math.max(10, math.min(box.width, screen.width - 4)),
    math.max(3, math.min(box.height, screen.height - 4)))
end

-- ─── Win config ──────────────────────────────────────────────────────────────

local DEFAULTS = {
  position = "center",
  width = 0.70,
  height = 0.60,
  border = nil,
  title = nil,
  title_pos = "center",
  focusable = true,
  enter = true,
  modifiable = false,
  style = "minimal",
  zindex = 50,
}

local function build_win_config(opts)
  local screen, box = geometry.screen(), size_of(opts)
  local pos = opts.position or "center"
  local placed = geometry.center_in(box, screen)

  if pos == "top" then
    placed.row = 2
  elseif pos == "bottom" then
    placed.row = screen.height - box.height - 2
  elseif pos == "cursor" then
    local cpos = vim.api.nvim_win_get_cursor(0)
    local winpos = vim.api.nvim_win_get_position(0)
    placed.row = winpos[1] + cpos[1] - vim.fn.line("w0")
    placed.col = winpos[2] + cpos[2]
    if placed.row + box.height > screen.height then
      placed.row = placed.row - box.height - 1
    end
  elseif type(pos) == "table" then
    placed.row, placed.col = pos.row or 0, pos.col or 0
  end
  placed = geometry.clamp(placed, screen)

  local wc = {
    relative = "editor",
    row = placed.row,
    col = placed.col,
    width = placed.width,
    height = placed.height,
    border = opts.border,
    style = opts.style or "minimal",
    focusable = opts.focusable ~= false,
    zindex = opts.zindex or 50,
  }

  if opts.title then
    wc.title = " " .. opts.title .. " "
    wc.title_pos = opts.title_pos or "center"
  end
  if opts.footer then
    wc.footer = " " .. opts.footer .. " "
    wc.footer_pos = opts.footer_pos or "center"
  end

  return wc
end

-- ─── Public API ───────────────────────────────────────────────────────────────

--- Open a floating window.
--- @param opts table
--- @return integer id, integer buf, integer win
function M.open(opts)
  opts = vim.tbl_deep_extend("keep", opts or {}, DEFAULTS)

  local buf = opts.buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    buf = require("ui.buffer").create_raw(false, true)
  end

  if opts.filetype then
    vim.bo[buf].filetype = opts.filetype
  end

  if opts.lines then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, opts.lines)
    vim.bo[buf].modifiable = opts.modifiable or false
  else
    vim.bo[buf].modifiable = opts.modifiable or false
  end

  local wc = build_win_config(opts)
  local win = require("ui.window").open_raw(buf, opts.enter ~= false, wc)

  vim.wo[win].wrap = false
  vim.wo[win].cursorline = true
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"

  local id = new_id()
  floats[id] = { buf = buf, win = win, opts = opts }

  -- Only auto-close on BufLeave for non-focusable (popup-style) windows.
  -- Focusable windows (terminals, pickers) must be closed explicitly.
  if not opts.focusable then
    vim.api.nvim_create_autocmd("BufLeave", {
      group = vim.api.nvim_create_augroup("FloatTerm_" .. buf, { clear = false }),
      buffer = buf,
      once = true,
      callback = function()
        M.close(id)
      end,
    })
  end

  -- Default close keymaps — callers (e.g. term.lua) should override these.
  vim.keymap.set("n", "q", function()
    M.close(id)
  end, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set("n", "<Esc>", function()
    M.close(id)
  end, { buffer = buf, silent = true })

  return id, buf, win
end

--- Close a float by id.
function M.close(id)
  local f = floats[id]
  if not f then
    return
  end

  if vim.api.nvim_win_is_valid(f.win) then
    vim.api.nvim_win_close(f.win, true)
  end
  if vim.api.nvim_buf_is_valid(f.buf) and vim.bo[f.buf].bufhidden ~= "wipe" then
    pcall(vim.api.nvim_buf_delete, f.buf, { force = true })
  end

  if f.opts.on_close then
    pcall(f.opts.on_close)
  end
  floats[id] = nil
end

function M.close_all()
  for id in pairs(floats) do
    M.close(id)
  end
end

function M.set_lines(id, lines)
  local f = floats[id]
  if not f or not vim.api.nvim_buf_is_valid(f.buf) then
    return
  end
  vim.bo[f.buf].modifiable = true
  vim.api.nvim_buf_set_lines(f.buf, 0, -1, false, lines)
  vim.bo[f.buf].modifiable = false
end

function M.resize(id, width, height)
  local f = floats[id]
  if not f or not vim.api.nvim_win_is_valid(f.win) then
    return
  end
  vim.api.nvim_win_set_config(f.win, { width = width, height = height })
end

function M.is_open(id)
  local f = floats[id]
  return f ~= nil and vim.api.nvim_win_is_valid(f.win)
end

function M.get(id)
  return floats[id]
end

function M.find_by_win(win)
  for id, f in pairs(floats) do
    if f.win == win then
      return id
    end
  end
  return nil
end

function M.hide(id)
  local f = floats[id]
  if not f then
    return false
  end
  if vim.api.nvim_win_is_valid(f.win) then
    vim.api.nvim_win_close(f.win, true)
  end
  return true
end

function M.restore(id)
  local f = floats[id]
  if not f then
    return false
  end
  if not vim.api.nvim_buf_is_valid(f.buf) then
    return false
  end
  local wc = build_win_config(f.opts)
  f.win = require("ui.window").open_raw(f.buf, f.opts.enter ~= false, wc)
  return f.win
end

-- ─── Named Presets ───────────────────────────────────────────────────────────

function M.dialog(title, lines, opts)
  return M.open(vim.tbl_extend("force", {
    title = title,
    lines = lines,
    width = 0.70,
    height = 0.60,
    position = "center",
  }, opts or {}))
end

function M.popup(lines, opts)
  return M.open(vim.tbl_extend("force", {
    lines = lines,
    width = math.min(60, vim.o.columns - 4),
    height = #lines + 2,
    position = "cursor",
    focusable = false,
  }, opts or {}))
end

function M.fullscreen(title, lines, opts)
  local screen = geometry.screen()
  return M.open(vim.tbl_extend("force", {
    title = title,
    lines = lines,
    width = screen.width - 4,
    height = screen.height - 4,
    position = "center",
    zindex = 100,
  }, opts or {}))
end

return M
