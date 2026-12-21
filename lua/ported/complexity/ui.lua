--- complexity/ui.lua
--- Pure rendering + Neovim floating-window display for function complexity.
--- `render_lines` is pure (no API calls); `open_window` is the only
--- function that touches the Neovim API.
local M = {}

local fn = require("ported.core.fn")

-- ---------------------------------------------------------------------------
-- Pure rendering
-- ---------------------------------------------------------------------------

local text = require("ported.ui.text")

local COL_SEP   = "  "
local BAR_WIDTH = 12
local INDENT    = "  "

--- The most of the screen this panel will take, however many functions a
--- file has. Content-sized below it — see `ui.window.panel`'s `max_height`.
local PANEL_HEIGHT = 0.7

--- Number of lines rendered before the first data row. Kept in sync with
--- the header block built below; exposed so the <CR> jump-to-function
--- keymap (wired in open_window) can map a cursor row back to a result.
M.HEADER_LINE_COUNT = 1

--- Sort results worst first: by the worse of each one's CC and cognitive
--- ratings (the colour its row is drawn in), then cognitive score, then CC.
--- By CC alone, a short function nested five deep sank below a flat one with
--- more branches, under a colour that said the opposite. Pure; shared by
--- render_lines and by callers that need the same row order to build a
--- jump-to-function mapping.
--- @param results {name:string, cc:number, cognitive?:number, rating?:string, cognitive_rating?:string}[]
--- @return table[]
function M.sort_by_complexity(results)
  local formula = require("ported.complexity.formula")
  local function severity(e)
    return formula.severity(formula.worse_rating(e.rating or "low", e.cognitive_rating or "low"))
  end
  local sorted = vim.list_extend({}, results)
  table.sort(sorted, function(a, b)
    local sa, sb = severity(a), severity(b)
    if sa ~= sb then return sa > sb end
    if (a.cognitive or 0) ~= (b.cognitive or 0) then return (a.cognitive or 0) > (b.cognitive or 0) end
    return a.cc > b.cc
  end)
  return sorted
end

--- a function's share of the most complex, as a length.
---
--- `ui.meter` rather than eight lines of its own. This file and
--- `complexity/ui.lua` held the same private copy, rounding to whole cells —
--- which gave a bar eight cells wide nine readings, so two packages an order
--- of magnitude apart in the long tail drew the same empty bar. The shared
--- one draws to an eighth of a cell, which is sixty-four.
---
--- The block style, not the gauge: this is a quantity beside other
--- quantities, not progress through something with an end.
--- @param ratio number
--- @return string
local function bar(ratio)
  return require("ported.ui.meter").text(ratio, BAR_WIDTH, { style = "block" })
end

--- The columns after the bar: a heading, how to read a value out of a row,
--- and which side it is aligned to. Numbers right, so their units line up;
--- words left, so they read. No Rating column: it gave CC's rating only,
--- while the row's colour gives the worse of CC's and cognitive's, and the
--- width went to Fix.
local COLUMNS = {
  { "CC", function(e) return tostring(e.cc) end, text.RIGHT },
  { "CoG", function(e) return e.cognitive and tostring(e.cognitive) or "-" end, text.RIGHT },
  { "MI", function(e)
    return e.maintainability and tostring(math.floor(e.maintainability + 0.5)) or "-"
  end, text.RIGHT },
  { "Time", function(e) return e.time_complexity or "-" end, text.LEFT },
  { "Space", function(e) return e.space_complexity or "-" end, text.LEFT },
  { "Lines", function(e) return tostring(e.lines or 0) end, text.RIGHT },
  -- The finding worth most (complexity.advice); `:ComplexityAdvice` puts
  -- every finding on its line as a diagnostic.
  { "Fix", function(e) return e.advice and e.advice[1] and e.advice[1].short or "-" end, text.LEFT },
}

--- What the abbreviations stand for, and the one that runs the other way.
local KEY = "  CC Cyclomatic · CoG Cognitive · MI Maintainability, higher is better"

--- Build the complete list of display lines from a results list, sorted by
--- complexity descending.
---
--- A table: one heading row over the columns, then a row per function. It
--- was a row of labelled values — `CC 12  CoG 23  MI 42  T O(n)` — under a
--- heading that was a sentence and lined up with none of them, with the
--- panel's name, its count and its keys each said again in the body.
--- Every row ends in a space, so the widest is not drawn against the border.
--- @param results {name:string, lnum:number, cc:number, cognitive?:number, lines:number, rating:string}[]
--- @param ft string  filetype label
--- @return string[]
function M.render_lines(results, ft)
  if #results == 0 then
    return { "", "  No functions recognised for filetype: " .. ft }
  end

  local sorted = M.sort_by_complexity(results)
  local max_cc = sorted[1].cc

  local name_cells = fn.reduce(sorted, function(acc, r)
    return math.max(acc, text.width(r.name))
  end, text.width("Function"))

  local widths = {}
  for index, column in ipairs(COLUMNS) do
    widths[index] = fn.reduce(sorted, function(acc, r)
      return math.max(acc, text.width(column[2](r)))
    end, text.width(column[1]))
  end

  local function line(name, middle, cell)
    local parts = { INDENT, text.pad_right(name, name_cells), COL_SEP, middle }
    for index, column in ipairs(COLUMNS) do
      parts[#parts + 1] = COL_SEP
      parts[#parts + 1] = text.align(cell(column), widths[index], column[3])
    end
    parts[#parts + 1] = " "
    return table.concat(parts)
  end

  local lines = { line("Function", (" "):rep(BAR_WIDTH), function(column) return column[1] end) }
  assert(#lines == M.HEADER_LINE_COUNT, "HEADER_LINE_COUNT drifted out of sync with the header block")

  for _, entry in ipairs(sorted) do
    local ratio = max_cc > 0 and (entry.cc / max_cc) or 0
    lines[#lines + 1] = line(entry.name, bar(ratio), function(column) return column[2](entry) end)
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = KEY
  return lines
end

-- ---------------------------------------------------------------------------
-- :ComplexityLogic report (pure)
-- ---------------------------------------------------------------------------

--- The most atoms whose table is printed: 32 rows still fit a screen.
local TABLE_ATOMS = 5

--- One condition as `complexity.logic` reads it: what it is, what can be
--- said about it, and — while it fits — every row of its truth table, the
--- atoms numbered in a legend so a long `x.y ~= nil` does not widen every
--- column.
--- @param check complexity.LogicCheck
--- @param ft? string
--- @return string[]
function M.logic_lines(check, ft)
  local logic = require("ported.complexity.logic")
  local lines = { "", INDENT .. "condition  " .. logic.render(check.node, ft) }
  local function say(label, value) lines[#lines + 1] = INDENT .. text.pad_right(label, 9) .. "  " .. value end

  if check.constant ~= nil then
    say("verdict", check.constant and "always true: the test decides nothing"
      or "never true: the branch it guards never runs")
  elseif check.simpler then
    local saves = check.saves or 0
    say("simpler", check.simpler .. (saves > 0 and ("  (%d %s fewer)"):format(saves, saves == 1 and "term" or "terms") or ""))
  elseif check.atoms > logic.MAX_ATOMS then
    say("verdict", ("%d atoms: past %d nothing is claimed"):format(check.atoms, logic.MAX_ATOMS))
  else
    say("verdict", "already as short as it gets")
  end
  if check.precedence then
    say("careful", "`not` takes only its first operand here; meant " .. check.precedence .. "?")
  end

  local atoms = logic.atoms(check.node)
  lines[#lines + 1] = ""
  for i, a in ipairs(atoms) do lines[#lines + 1] = INDENT .. i .. "  " .. a.text end
  if #atoms > TABLE_ATOMS then
    lines[#lines + 1] = ""
    lines[#lines + 1] = INDENT .. ("%d atoms: %d rows, too many to list"):format(#atoms, 2 ^ #atoms)
    lines[#lines + 1] = ""
    return lines
  end

  local tt = logic.truth_table(check.node)
  if not tt then return lines end
  local head = {}
  for i = 1, #atoms do head[i] = tostring(i) end
  lines[#lines + 1] = ""
  lines[#lines + 1] = INDENT .. table.concat(head, " ") .. "  =" .. " "
  for _, row in ipairs(tt.rows) do
    local cells = {}
    for i, v in ipairs(row.values) do cells[i] = v and "T" or "F" end
    lines[#lines + 1] = INDENT .. table.concat(cells, " ") .. "  " .. (row.result and "T" or "F") .. " "
  end
  lines[#lines + 1] = ""
  return lines
end

-- ---------------------------------------------------------------------------
-- Window management
-- ---------------------------------------------------------------------------

local panel = require("ported.ui.results_panel").new({
  name = "Complexity",
  filetype = "complexity",
  title = "complexity",
  noun = "function",
  hint = "jump to function",
  namespace = "complexity_summary",
  header_lines = M.HEADER_LINE_COUNT,
  max_height = PANEL_HEIGHT,
  -- The worse of its CC / cognitive rating, in the inline extmarks' groups:
  -- the summary and the buffer annotations read as one colour language.
  highlight = function(entry) return require("ported.complexity.extmarks").hl_for_entry(entry) end,
})

--- Close any previously opened complexity window.
function M.close()
  panel.close()
end

--- Open (or refresh) the floating window with `lines` (ui.results_panel).
--- @param lines string[]
--- @param opts? { results?:table[], source_buf?:number }
---   `results` must be in the same order the rows were rendered in — required
---   for both row highlighting and the <CR> jump to resolve the right result.
function M.open_window(lines, opts)
  panel.open(lines, opts)
end

return M
