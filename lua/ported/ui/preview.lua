--- A look at what the row under a picker's cursor points at.
---
--- Snacks' picker drew a file beside its list, scrolled to the line a match
--- is on; `ui.picker` drew the list alone, so finding the right one of eight
--- `init.lua`s meant opening each. This is that pane, for every picker here
--- that can say what an item is: a file and a line, or some lines of its own.
---
--- What it shows is decided by pure functions — where the line goes, what a
--- binary or a directory reads as — and the window is one float, painted
--- again as the cursor moves rather than opened again.
local glyphs = require("ported.ui.glyphs")
local window = require("ported.ui.window")

local M = {}

--- Read no more than this much of a file: the window shows forty lines, and
--- a minified bundle is one line of several megabytes.
M.MAX_BYTES = 512 * 1024
M.MAX_LINES = 4000
--- The widest line kept, in bytes; past it a line is cut. Wrapping is off,
--- so nothing past the window's width is drawn anyway.
M.MAX_LINE = 1000

--- The first line to show so that `lnum` sits a third of the way down —
--- the eye lands there, and the lines above it say what it is inside.
--- Pure. Lines are 1-based.
--- @param lnum integer|nil
--- @param height integer
--- @param total integer
--- @return integer
function M.topline(lnum, height, total)
  height = math.max(1, math.floor(tonumber(height) or 1))
  total = math.max(1, math.floor(tonumber(total) or 1))
  lnum = math.floor(tonumber(lnum) or 1)
  if lnum < 1 then lnum = 1 end
  if lnum > total then lnum = total end
  local top = lnum - math.floor(height / 3)
  top = math.min(top, total - height + 1)
  return math.max(1, top)
end

--- Whether some bytes are a binary file's: a NUL in the first kilobyte, as
--- git and grep decide it.
--- @param head string|nil
--- @return boolean
function M.is_binary(head)
  return type(head) == "string" and head:sub(1, 1024):find("\0", 1, true) ~= nil
end

--- Split what was read into lines for a buffer: no newline in any of them,
--- carriage returns gone, each cut to `MAX_LINE`, and at most `MAX_LINES`.
--- Pure.
--- @param content string
--- @return string[] lines
--- @return boolean cut  whether anything was left off
function M.lines_of(content)
  local out, cut = {}, false
  for line in (tostring(content or "") .. "\n"):gmatch("(.-)\n") do
    if #out >= M.MAX_LINES then
      cut = true
      break
    end
    line = line:gsub("\r$", "")
    if #line > M.MAX_LINE then
      line = line:sub(1, M.MAX_LINE)
      cut = true
    end
    out[#out + 1] = line
  end
  -- The split leaves one empty line after a final newline, which is not a
  -- line of the file.
  if #out > 1 and out[#out] == "" and tostring(content):sub(-1) == "\n" then out[#out] = nil end
  return out, cut
end

--- What a path reads as in the pane: its lines, or a sentence when it has
--- none worth showing. Impure: it reads the disk.
--- @param file string
--- @return {lines: string[], filetype?: string, note?: string}
function M.read(file)
  local stat = vim.uv.fs_stat(file)
  if not stat then return { lines = {}, note = "not on disk" } end
  if stat.type == "directory" then
    local names = {}
    for name, kind in vim.fs.dir(file) do
      names[#names + 1] = name .. (kind == "directory" and "/" or "")
      if #names >= M.MAX_LINES then break end
    end
    table.sort(names)
    return { lines = names, note = #names == 0 and "an empty directory" or nil }
  end
  local handle = io.open(file, "rb")
  if not handle then return { lines = {}, note = "not readable" } end
  local content = handle:read(M.MAX_BYTES) or ""
  handle:close()
  if M.is_binary(content) then return { lines = {}, note = "a binary file" } end
  local lines = M.lines_of(content)
  local filetype = vim.filetype.match({ filename = file, contents = vim.list_slice(lines, 1, 50) })
  return { lines = lines, filetype = filetype }
end

local namespace = vim.api.nvim_create_namespace("ui_preview")

--- Colour a scratch buffer in its language without making it look like a
--- file to anything else: no `'filetype'`, so no FileType autocommands, no
--- language server attaching to a preview, no ftplugin mappings.
local function colour(buffer, filetype)
  if not filetype or filetype == "" then return end
  local lang = vim.treesitter.language.get_lang(filetype) or filetype
  local ok = pcall(vim.treesitter.start, buffer, lang)
  if not ok then pcall(function() vim.bo[buffer].syntax = filetype end) end
end

--- Open the pane over `rect`, empty. Not focusable: the cursor stays in the
--- list, where the typing goes.
--- @param rect table
--- @param opts table|nil  { title, layer }
--- @return table handle  { window, buffer, shown }
function M.open(rect, opts)
  opts = opts or {}
  local buffer = window.scratch(nil, nil)
  local win = window.float(buffer, rect, {
    title = opts.title or "preview",
    focusable = false,
    enter = false,
    layer = opts.layer,
  })
  window.options(win, { number = true, cursorline = false, wrap = false, scrolloff = 0 })
  return { window = win, buffer = buffer, shown = nil }
end

--- The pane's one buffer, emptied of the last file's language. One buffer
--- for every preview, rather than a new one each time: a window given a new
--- buffer takes that buffer's window options (memory: per-buffer window
--- options), so the line numbers and the float's colours went with the
--- first file — the second was drawn without them.
local function fresh_buffer(handle)
  local buffer = handle.buffer
  pcall(vim.treesitter.stop, buffer)
  pcall(function() vim.bo[buffer].syntax = "" end)
  vim.bo[buffer].modifiable = true
  return buffer
end

--- Show what `spec` points at.
---
--- spec: `{ path, lnum?, col?, end_col? }` for a file, `{ lines, filetype?,
--- lnum?, key? }` for text the caller already has, or nil for nothing. A
--- file — or text with the same `key` — shown last time is not read or set
--- again; only where the line is moves.
--- @param handle table|nil
--- @param spec table|nil
function M.show(handle, spec)
  if not handle or not vim.api.nvim_win_is_valid(handle.window) then return end
  local key = spec and (spec.path or spec.key) or nil
  local lines, filetype, note
  if not spec then
    lines, note = {}, "nothing to preview"
  elseif key and handle.shown == key then
    -- The same file, or the same text by the same key: only where the line
    -- is moves.
    lines = nil
  elseif spec.path then
    local read = M.read(spec.path)
    lines, filetype, note = read.lines, read.filetype, read.note
  else
    lines, filetype = spec.lines or {}, spec.filetype
  end

  local buffer = handle.buffer
  if lines then
    buffer = fresh_buffer(handle)
    if note then lines = { glyphs.get("mark.dot") .. " " .. note } end
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
    vim.bo[buffer].modifiable = false
    if not note then colour(buffer, filetype) end
    handle.shown = key
  end

  vim.api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
  local total = vim.api.nvim_buf_line_count(buffer)
  local lnum = spec and tonumber(spec.lnum) or nil
  if lnum and lnum >= 1 and lnum <= total then
    -- `CursorLine`, not `UiSelected`: this is code in its own colours, and
    -- those are solved against the editor's cursor line (theme_palette_spec
    -- holds comments to AA on it). On a panel's selection fill the
    -- punctuation of every preset came out at 3.6:1 (ui_screen_audit). The
    -- line number says it too, so the line is not marked by a fill alone.
    pcall(vim.api.nvim_buf_set_extmark, buffer, namespace, lnum - 1, 0, {
      line_hl_group = "CursorLine",
      number_hl_group = "CursorLineNr",
      priority = 200,
    })
    local col = spec and tonumber(spec.col)
    local end_col = spec and tonumber(spec.end_col)
    if col and end_col and end_col > col then
      pcall(vim.api.nvim_buf_set_extmark, buffer, namespace, lnum - 1, col - 1, {
        end_col = end_col - 1, hl_group = "UiAccent", priority = 201,
      })
    end
  end
  local height = vim.api.nvim_win_get_height(handle.window)
  local top = M.topline(lnum or 1, height, total)
  vim.api.nvim_win_call(handle.window, function()
    vim.fn.winrestview({ topline = top, lnum = lnum or top, col = 0 })
  end)
end

--- Move the view by `lines`, for <C-f>/<C-b> while the cursor is in the list.
function M.scroll(handle, lines)
  if not handle or not vim.api.nvim_win_is_valid(handle.window) then return end
  vim.api.nvim_win_call(handle.window, function()
    local view = vim.fn.winsaveview()
    local total = vim.api.nvim_buf_line_count(0)
    local height = vim.api.nvim_win_get_height(0)
    local top = math.max(1, math.min(view.topline + lines, math.max(1, total - height + 1)))
    vim.fn.winrestview({ topline = top, lnum = math.max(top, math.min(view.lnum, top + height - 1)) })
  end)
end

function M.close(handle)
  if not handle then return end
  if handle.window and vim.api.nvim_win_is_valid(handle.window) then
    pcall(vim.api.nvim_win_close, handle.window, true)
  end
  if handle.buffer and vim.api.nvim_buf_is_valid(handle.buffer) then
    pcall(vim.api.nvim_buf_delete, handle.buffer, { force = true })
  end
end

return M
