--- The quickfix and location lists, laid out in columns.
---
--- The boundary for `quickfix/format.lua`: it is the `'quickfixtextfunc'`,
--- which the editor calls with a range of a list's entries whenever it draws
--- them, and it colours what it returned once the editor has put it in the
--- list's buffer. `panel.lua` has the window around it and what `<CR>` does.
---
--- The editor's own drawing is `path|lnum col c| text`, and its syntax file
--- colours everything up to the first `|` as a file name. With no `|` on a
--- line that is all of it, so the stock syntax is switched off in a list this
--- module drew, and its colour comes from extmarks instead.
---
--- One limitation, stated: the column widths are measured over the whole
--- list each time, but the editor only asks again for the entries it is
--- adding. Appending to a list (`setqflist(..., "a")`) with a longer path
--- than any before leaves the earlier rows one column narrower until the list
--- is drawn again.
local autocmd = require("ported.core.autocmd")
local format = require("ported.quickfix.format")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("quickfix_columns")

--- The list an editor callback is about.
local function list(info, what)
  what = vim.tbl_extend("force", { id = info.id }, what)
  if info.quickfix == 1 then return vim.fn.getqflist(what) end
  return vim.fn.getloclist(info.winid, what)
end

--- An entry as `format` takes it: the buffer turned into a path the reader
--- recognises, relative to the working directory where it can be.
local function resolved(raw, icons)
  local name = (raw.bufnr or 0) > 0 and vim.api.nvim_buf_get_name(raw.bufnr) or (raw.filename or "")
  if name ~= "" and not icons[name] then
    local ok, mini = pcall(require, "mini.icons")
    local icon, group
    if ok and mini.get then icon, group = mini.get("file", name) end
    icons[name] = { icon, group }
  end
  return {
    icon = name ~= "" and icons[name][1] or nil,
    icon_group = name ~= "" and icons[name][2] or nil,
    path = name ~= "" and vim.fn.fnamemodify(name, ":~:.") or "",
    lnum = raw.lnum,
    col = raw.col,
    end_lnum = raw.end_lnum,
    end_col = raw.end_col,
    text = raw.text,
    type = raw.type,
    valid = raw.valid == 1,
  }
end

--- Colour lines `first`.. of a list's buffer with the spans `format` gave.
local function paint(buffer, first, spans)
  if not (buffer and buffer > 0 and vim.api.nvim_buf_is_valid(buffer)) then return end
  local top = first - 1
  vim.api.nvim_buf_clear_namespace(buffer, M.NAMESPACE, top, top + #spans)
  local count = vim.api.nvim_buf_line_count(buffer)
  for offset, line_spans in ipairs(spans) do
    local row = top + offset - 1
    if row >= count then break end
    for _, span in ipairs(line_spans) do
      pcall(vim.api.nvim_buf_set_extmark, buffer, M.NAMESPACE, row, span.start, {
        end_col = span.stop,
        hl_group = span.group,
      })
    end
  end
end

--- `'quickfixtextfunc'`: the lines for entries `start_idx`..`end_idx`.
--- @param info { quickfix:integer, winid:integer, id:integer, start_idx:integer, end_idx:integer }
--- @return string[]
function M.text(info)
  local got = list(info, { items = 1, qfbufnr = 1 })
  local icons = {}
  local items = vim.tbl_map(function(raw) return resolved(raw, icons) end, got.items or {})
  local layout = format.layout(items)

  local lines, spans = {}, {}
  for index = info.start_idx, info.end_idx do
    local line, line_spans = format.line(items[index], layout, items[index - 1])
    lines[#lines + 1] = line
    spans[#spans + 1] = line_spans
  end

  -- The editor writes these lines into the buffer after this returns, so the
  -- colour goes on once it has.
  local buffer, first = got.qfbufnr, info.start_idx
  vim.schedule(function() paint(buffer, first, spans) end)
  return lines
end

function M.setup()
  vim.o.quickfixtextfunc = "v:lua.require'ported.quickfix'.text"
  -- `ftplugin/qf.vim` sets a statusline of its own on every list; without
  -- this the configuration's statusline, which names the list, never shows.
  vim.g.qf_disable_statusline = 1

  autocmd.register(autocmd.group("QuickfixColumns"), {
    { event = "FileType", desc = "Switch off the stock syntax in a list drawn in columns", opts = {
      pattern = "qf",
      callback = function(args)
        if vim.o.quickfixtextfunc == "v:lua.require'ported.quickfix'.text" then
          vim.bo[args.buf].syntax = "OFF"
        end
      end,
    } },
  })
  require("ported.quickfix.panel").setup()
  require("ported.quickfix.follow").setup()
end

return M
