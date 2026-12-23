-- custom/explorer/preview.lua
--
-- Preview float beside the sidebar (toggle with keymaps.preview, "p").
-- While open it follows the cursor in the tree:
--   file    first lines, highlighted with treesitter (or legacy syntax)
--   folder  its entries
--   binary / large files show a short note instead of content.
-- It closes when the explorer closes or focus leaves the explorer.
--
-- The preview buffer gets no 'filetype', so no FileType autocmds, LSP
-- clients or ftplugins run for it.

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")

local api = vim.api
local M = {}

local MAX_LINES = 300
local MAX_BYTES = 1024 * 1024

local P = { win = nil, buf = nil, path = nil, title = nil, timer = nil, group = nil }

local function valid_win(w)
  return w and api.nvim_win_is_valid(w)
end

function M.is_open()
  return valid_win(P.win)
end

local function geometry()
  local sw = api.nvim_win_get_width(S.win)
  local sh = api.nvim_win_get_height(S.win)
  local pos = api.nvim_win_get_position(S.win)
  local right_side = cfg.get().side == "right"
  local room = right_side and pos[2] or (vim.o.columns - pos[2] - sw)
  local width = math.max(20, math.min(90, room - 4))
  return {
    relative = "win",
    win = S.win,
    row = 0,
    col = right_side and -(width + 2) or sw,
    width = width,
    height = math.max(5, sh - 2),
    style = "minimal",
    border = "rounded",
    focusable = false,
    zindex = 45,
  }
end

---@return string[] lines, string? lang, string? syntax
local function read_file(path)
  local stat = vim.uv.fs_stat(path)
  if not stat then
    return { "  (missing)" }
  end
  if stat.size > MAX_BYTES then
    return { ("  (large file: %.1f MiB, not previewed)"):format(stat.size / 1024 / 1024) }
  end
  local ok, lines = pcall(vim.fn.readfile, path, "", MAX_LINES)
  if not ok then
    return { "  (unreadable)" }
  end
  for _, l in ipairs(lines) do
    if l:find("\0", 1, true) then
      return { "  (binary file)" }
    end
  end
  if #lines == 0 then
    return { "  (empty file)" }
  end
  local ft = vim.filetype.match({ filename = path, contents = lines })
  local lang = ft and vim.treesitter.language.get_lang(ft) or nil
  return lines, lang, ft
end

local function read_dir(path)
  local out = {}
  local handle = vim.uv.fs_scandir(path)
  local show_hidden = cfg.get().show_hidden
  while handle do
    local name, t = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if show_hidden or name:sub(1, 1) ~= "." then
      out[#out + 1] = { name = name, dir = t == "directory" }
    end
  end
  table.sort(out, function(a, b)
    if a.dir ~= b.dir then
      return a.dir
    end
    return a.name:lower() < b.name:lower()
  end)
  local lines = {}
  for _, e in ipairs(out) do
    lines[#lines + 1] = (e.dir and " 󰉋 " or "   ") .. e.name .. (e.dir and "/" or "")
  end
  return #lines > 0 and lines or { "  (empty folder)" }
end

local function show(item)
  if not (item and valid_win(P.win)) then
    return
  end
  if P.path == item.path then
    return
  end
  P.path = item.path

  -- A fresh buffer per item so treesitter/syntax state never leaks.
  local old = P.buf
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local lines, lang, syntax
  if item.is_dir then
    lines = read_dir(item.path)
  else
    lines, lang, syntax = read_file(item.path)
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  if lang and not pcall(vim.treesitter.start, buf, lang) then
    lang = nil
  end
  if not lang and syntax then
    vim.bo[buf].syntax = syntax
  end

  api.nvim_win_set_buf(P.win, buf)
  P.buf = buf
  P.title = " " .. vim.fs.basename(item.path) .. (item.is_dir and "/" or "") .. " "
  api.nvim_win_set_config(P.win, { title = P.title, title_pos = "left" })
  if old and api.nvim_buf_is_valid(old) then
    pcall(api.nvim_buf_delete, old, { force = true })
  end
end

local function current_item()
  return require("custom.explorer.actions").current_item()
end

function M.close()
  if P.timer then
    P.timer:stop()
    P.timer = nil
  end
  if P.group then
    pcall(api.nvim_del_augroup_by_id, P.group)
    P.group = nil
  end
  if valid_win(P.win) then
    pcall(api.nvim_win_close, P.win, true)
  end
  P.win, P.buf, P.path, P.title = nil, nil, nil, nil
end

function M.open()
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  P.buf = buf
  P.win = api.nvim_open_win(buf, false, geometry())
  vim.wo[P.win].winhighlight = "Normal:ExplorerPopupNormal,FloatBorder:ExplorerPopupBorder,FloatTitle:ExplorerPopupTitle"
  vim.wo[P.win].wrap = false
  vim.wo[P.win].number = true
  vim.wo[P.win].cursorline = false

  P.group = api.nvim_create_augroup("ExplorerPreview", { clear = true })
  api.nvim_create_autocmd("CursorMoved", {
    group = P.group,
    buffer = S.buf,
    callback = function()
      -- Debounce fast j/k so only the row you stop on is read.
      if P.timer then
        P.timer:stop()
      end
      P.timer = vim.defer_fn(function()
        P.timer = nil
        show(current_item())
      end, 60)
    end,
  })
  api.nvim_create_autocmd("WinLeave", {
    group = P.group,
    buffer = S.buf,
    callback = function()
      vim.schedule(function()
        if api.nvim_get_current_win() ~= S.win then
          M.close()
        end
      end)
    end,
  })
  api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = P.group,
    callback = function()
      if valid_win(P.win) and S.win and api.nvim_win_is_valid(S.win) then
        local g = geometry()
        if P.title then
          g.title, g.title_pos = P.title, "left"
        end
        api.nvim_win_set_config(P.win, g)
      end
    end,
  })
  show(current_item())
end

---Half a page down (1) or up (-1).  With no preview open the keys page the
---tree as they do anywhere.
---@param direction 1|-1
function M.scroll(direction)
  local key = vim.keycode(direction > 0 and (M.is_open() and "<C-d>" or "<C-f>") or (M.is_open() and "<C-u>" or "<C-b>"))
  if not M.is_open() then
    vim.cmd("normal! " .. key)
    return
  end
  api.nvim_win_call(P.win, function()
    vim.cmd("normal! " .. key)
  end)
end

function M.toggle()
  if M.is_open() then
    M.close()
  else
    M.open()
  end
end

return M
