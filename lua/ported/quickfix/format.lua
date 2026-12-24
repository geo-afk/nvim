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
local format = require("ui.format")
local glyphs = require("ui.glyphs")
local text = require("ui.text")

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

--- The line number, or nothing for an entry with none. Its column is where
--- the entry goes, not something to read.
local function position(entry)
  local lnum = tonumber(entry.lnum) or 0
  return lnum > 0 and tostring(lnum) or ""
end

local function located(entry)
  return entry.valid ~= false and (entry.path or "") ~= ""
end

--- A path as its file's name and, less loud, its folder. The name is what a
--- file is looked for by; the folder gives way when there is no room.
--- @return string name
--- @return string folder
local function shown_path(entry, limit)
  local folder, name = entry.path:gsub("\\", "/"):match("^(.*)/([^/]+)$")
  name = text.truncate(name or entry.path, limit)
  local room = limit - text.width(name) - #GAP
  if not folder or room < 6 then return name, "" end
  return name, format.short_path(folder, nil, room)
end

local function path_width(entry, limit)
  local name, folder = shown_path(entry, limit)
  local icon = entry.icon and text.width(entry.icon) + 1 or 0
  return icon + text.width(name) + (folder ~= "" and #GAP + text.width(folder) or 0)
end

--- The widths every line of one list shares, so they are columns.
--- @param items table[]  { path, icon, icon_group, lnum, col, end_col, text, type, valid }
--- @param opts table|nil  { path_max }
--- @return table  { path, position, marks }
function M.layout(items, opts)
  local limit = (opts or {}).path_max or M.PATH_MAX
  local layout = { path = 0, position = 0, marks = false, limit = limit }
  for _, entry in ipairs(items or {}) do
    if located(entry) then
      layout.path = math.max(layout.path, path_width(entry, limit))
    end
    layout.position = math.max(layout.position, #position(entry))
    layout.marks = layout.marks or severity_of(entry) ~= nil
  end
  return layout
end

--- Where in an entry's shown text the match is: byte offsets, or nil when
--- the entry does not say or its text is not the line it was found on.
local function match_in(entry, shown)
  local raw = tostring(entry.text or "")
  local first, last = tonumber(entry.col) or 0, tonumber(entry.end_col) or 0
  if last <= first or first < 1 or (entry.end_lnum or 0) > (entry.lnum or 0) then return nil end
  if vim.trim(raw) ~= shown then return nil end
  local cut = #raw:match("^%s*")
  local start, stop = first - 1 - cut, last - 1 - cut
  if start < 0 or stop > #shown then return nil end
  return start, stop
end

--- One entry as a line, and the spans that colour it.
---
--- `previous` is the entry above it: an entry in the same file as the one
--- above has a line down from it in place of the path. Spans are byte ranges,
--- `start` zero-based and `stop` exclusive, the way extmarks take them.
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
  if not here then
    -- A tool's own words, between the places it names.
    put(body(entry), "QuickfixOutput")
    return table.concat(parts), spans
  end
  if repeated then
    local guide = glyphs.tier and glyphs.tier() == "ascii" and "|" or "│"
    put(guide, "QuickfixGuide")
    put((" "):rep(layout.path - 1))
  else
    local name, folder = shown_path(entry, layout.limit)
    if entry.icon then
      put(entry.icon, entry.icon_group)
      put(" ")
    end
    put(name, "QuickfixFile")
    if folder ~= "" then
      put(GAP)
      put(folder, "QuickfixFolder")
    end
    put((" "):rep(layout.path - path_width(entry, layout.limit)))
  end
  put(GAP)

  local where = position(entry)
  put((" "):rep(layout.position - #where))
  put(where, "QuickfixNumber")
  put(GAP)

  if layout.marks then
    local severity = severity_of(entry)
    if severity then
      put(glyphs.set("severity")[severity[1]] or "", severity[2])
      put(" ")
    else
      put("  ")
    end
  end

  local shown = body(entry)
  local start, stop = match_in(entry, shown)
  if start then spans[#spans + 1] = { start = at + start, stop = at + stop, group = "QuickfixMatch" } end
  put(shown)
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
