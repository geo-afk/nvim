--- How a quickfix list reads.
---
--- The editor draws an entry as `lua/ui/chrome.lua|59 col 17-22| text`: the
--- path, the position and the text run together with pipes between, so
--- nothing lines up and every row has to be read from the left to find where
--- its text starts. This lays the same entries out as columns — the path, the
--- position right-aligned so line numbers line up, a severity mark when the
--- list has severities, and the text in one column — and names a file once
--- for a run of entries in it, because the path is the part of the row the
--- reader already knew after the first one.
---
--- Pure: entries whose paths the boundary has already resolved go in,
--- strings and highlight spans come out. `quickfix/init.lua` is the
--- `'quickfixtextfunc'` that feeds it.
local format = require("ported.ui.format")
local glyphs = require("ported.ui.glyphs")
local text = require("ported.ui.text")

local M = {}

--- The most cells the path column takes. Past this a path is cut from the
--- front: its end says which file, its start which machine.
M.PATH_MAX = 40

--- The gap between columns.
local GAP = "  "

--- A type letter, as `setqflist` takes it, to a severity mark and its colour.
--- Either case: compilers' error formats disagree.
local SEVERITY = {
  e = { "error", "UiError" },
  w = { "warn", "UiWarning" },
  i = { "info", "UiInfo" },
  n = { "hint", "UiInfo" },
}

local function severity_of(entry)
  return SEVERITY[tostring(entry.type or ""):lower()]
end

--- An entry's text as one line: trimmed, newlines joined, control characters
--- made visible as something that takes the cell the editor will give them.
local function body(entry)
  local joined = tostring(entry.text or ""):gsub("%s*\n%s*", " ")
  return text.printable(vim.trim(joined))
end

--- `120:14`, or `120` for an entry with no column, or nothing for one with
--- no line.
local function position(entry)
  local lnum = tonumber(entry.lnum) or 0
  if lnum <= 0 then return "" end
  local col = tonumber(entry.col) or 0
  return col > 0 and ("%d:%d"):format(lnum, col) or tostring(lnum)
end

local function located(entry)
  return entry.valid ~= false and (entry.path or "") ~= ""
end

local function shown_path(entry, limit)
  return format.short_path(entry.path, nil, limit)
end

--- The widths every line of one list shares, so they are columns.
--- @param items table[]  { path, lnum, col, text, type, valid }
--- @param opts table|nil  { path_max }
--- @return table  { path, position, marks }
function M.layout(items, opts)
  local limit = (opts or {}).path_max or M.PATH_MAX
  local layout = { path = 0, position = 0, marks = false, limit = limit }
  for _, entry in ipairs(items or {}) do
    if located(entry) then
      layout.path = math.max(layout.path, text.width(shown_path(entry, limit)))
    end
    layout.position = math.max(layout.position, #position(entry))
    layout.marks = layout.marks or severity_of(entry) ~= nil
  end
  return layout
end

--- One entry as a line, and the spans that colour it.
---
--- `previous` is the entry above it: an entry in the same file as the one
--- above leaves the path column blank. Spans are byte ranges, `start`
--- zero-based and `stop` exclusive, the way extmarks take them.
--- @param entry table
--- @param layout table  from `M.layout`
--- @param previous table|nil
--- @return string line
--- @return table[] spans  { start, stop, group }
function M.line(entry, layout, previous)
  local parts, spans, at = {}, {}, 0
  local function put(piece, group)
    if group and piece ~= "" then spans[#spans + 1] = { start = at, stop = at + #piece, group = group } end
    parts[#parts + 1] = piece
    at = at + #piece
  end

  local here = located(entry)
  local repeated = here and previous ~= nil and located(previous) and previous.path == entry.path

  put(" ")
  if here and not repeated then
    local path = shown_path(entry, layout.limit)
    put(path, "UiPath")
    put((" "):rep(layout.path - text.width(path)))
  else
    put((" "):rep(layout.path))
  end
  put(GAP)

  local where = here and position(entry) or ""
  put((" "):rep(layout.position - #where))
  put(where, "UiMuted")
  put(GAP)

  if layout.marks then
    local severity = here and severity_of(entry)
    if severity then
      put(glyphs.set("severity")[severity[1]] or "", severity[2])
      put(" ")
    else
      put("  ")
    end
  end

  put(body(entry))
  return table.concat(parts), spans
end

--- What the statusline says over a list: which kind, what made it, how long.
--- @param kind string  "quickfix" or "location"
--- @param title string|nil  the list's own title, usually the command
--- @param size integer
--- @return string
function M.label(kind, title, size)
  local parts = { kind == "location" and "location list" or "quickfix" }
  if title and vim.trim(title) ~= "" then parts[#parts + 1] = vim.trim(title) end
  parts[#parts + 1] = (size or 0) == 0 and "empty" or format.plural(size, "item")
  return table.concat(parts, " " .. glyphs.get("mark.dot") .. " ")
end

return M
