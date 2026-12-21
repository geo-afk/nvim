--- A proportion drawn as a length: the one progress bar in this
--- configuration.
---
--- There were three, and they disagreed about everything a bar can disagree
--- about. `dep_size/ui.lua` and `complexity/ui.lua` each held a private
--- `bar(ratio)` — the same three lines, block glyphs, twenty cells, rounded
--- to whole ones — and `ui/canvas.lua` held a third as a row of segments,
--- drawn with the rule glyphs instead. So a measurement meant one thing in a
--- panel and another in the panel beside it, and the two that were strings
--- could not be coloured at all: a bar with no highlight on it is the same
--- grey whether it is reporting 2% or 98%.
---
--- Two styles, because the two say different things and the vocabulary in
--- `ui.glyphs` already made that distinction:
---
---   `block`  a quantity. Eight cells of solid block read as "this much of
---            the total", which is what a row of them in a table of package
---            sizes or function complexities is for.
---   `gauge`  progress through something with an end. A thin rule, heavy for
---            what is done, reads as a measurement rather than as a bar
---            drawn across the panel — and in a statusline, where a slab of
---            block would be a slab of colour, it is the only one that fits.
---
--- The block style draws to an eighth of a cell, not to a cell, and that is
--- the difference between a bar that measures and a bar that bands. Twenty
--- cells rounded to whole ones is twenty-one readings, so one cell is five
--- per cent of the largest row and two rows five per cent apart draw the same
--- bar; at an eighth it is a hundred and sixty-one, and one step is
--- six-tenths of a per cent. In a list of dependency sizes the top row is
--- usually an order of magnitude above the rest, so most of the table lives
--- inside the first cell.
---
--- The gauge cannot: one cell of rule is one cell however it is drawn, so it
--- rounds to a cell and keeps the two end guarantees itself. The ascii tier
--- cannot subdivide a cell either, so it rounds too — a terminal that cannot
--- draw a partial block gets a coarser bar rather than a wrong one.
---
--- Pure: a fraction and a width in, segments out. Nothing here reads the
--- screen or a highlight.
local glyphs = require("ported.ui.glyphs")

local M = {}

--- How wide a bar is when nobody says.
---
--- A default rather than a width anything uses: the two summary tables ask
--- for twenty, the statusline for eight, and `ui.canvas`'s callers for
--- whatever their panel has room for. Eight is here so that a caller who
--- names no width gets a bar rather than nothing.
M.WIDTH = 8

--- The style a caller gets by asking for nothing.
---
--- `gauge`, not `block`: a bar asked for without a word about what it means
--- is far more likely to be progress through something than a column in a
--- chart, and a thin rule is the one of the two that is never in the way.
M.STYLE = "gauge"

--- How many eighths of a cell the glyphs can draw.
local EIGHTHS = 8

local function clamp(value)
  return math.max(0, math.min(1, tonumber(value) or 0))
end

--- The groups a style's two halves are painted in.
---
--- Named here rather than taken from each caller, so that every bar in the
--- editor is the same two colours unless somebody says otherwise — which is
--- the whole reason for one module. `UiAccent` on `UiSeparator` is what
--- `ui.canvas`'s gauge already used.
M.GROUP = {
  done = "UiAccent",
  todo = "UiSeparator",
}

-- ---------------------------------------------------------------------------
-- Pure core
-- ---------------------------------------------------------------------------

--- How much of `width` cells `fraction` fills, as whole cells and a remainder
--- in eighths.
---
--- Separate, and the first thing specified, because every reading of a bar
--- that was ever wrong was wrong here: a fraction of 1 that rounds to
--- `width - 1` full cells and an eighth left over draws a bar that is not
--- full at 100%, and a fraction just above 0 that rounds to nothing draws no
--- bar at all for work that has started.
---
--- So: `full + partial/8` is `fraction * width` to within an eighth, `full`
--- is `width` only at exactly 1, and a fraction above 0 is never nothing —
--- it is at least one eighth, because "started" and "not started" must not
--- look the same.
---
--- @param fraction number|nil  0..1, clamped
--- @param width number|nil  cells
--- @return integer full  whole cells
--- @return integer partial  eighths of the next cell, 0..7
function M.fill(fraction, width)
  local cells = math.max(0, math.floor(tonumber(width) or M.WIDTH))
  local share = clamp(fraction)
  if cells == 0 then return 0, 0 end
  if share >= 1 then return cells, 0 end

  local eighths = math.floor(share * cells * EIGHTHS + 0.5)
  -- Work that has begun is drawn as begun. Rounding it away is how a bar
  -- reports a job at 3% as a job that has not started.
  if eighths == 0 and share > 0 then eighths = 1 end
  -- And work that has not finished is not drawn as finished: the last eighth
  -- is held back, so only `share >= 1` above fills the bar.
  eighths = math.min(eighths, cells * EIGHTHS - 1)

  return math.floor(eighths / EIGHTHS), eighths % EIGHTHS
end

--- The bar as text: the done part, the part-cell between them, and the rest.
---
--- Three strings rather than one, because the first and the last want
--- different colours and a caller that joins them has thrown that away. A
--- caller that only wants the text joins them itself — see `M.text`.
---
--- @param fraction number|nil  0..1
--- @param width number|nil  cells
--- @param opts? {style?: string, tier?: string}
--- @return string done
--- @return string edge  the partial cell, or "" when the fill lands on one
--- @return string todo
function M.parts(fraction, width, opts)
  opts = opts or {}
  local cells = math.max(0, math.floor(tonumber(width) or M.WIDTH))
  local style = opts.style == "block" and "block" or "gauge"
  local full, partial = M.fill(fraction, cells)

  local marks = glyphs.set("meter", opts.tier)

  if style == "block" then
    local blocks = glyphs.blocks(opts.tier)
    -- The part-cell is the fill's remainder drawn from the left, which is
    -- what `M.BLOCKS` is: at the ascii tier the eighths repeat in pairs, so
    -- this is a coarser bar rather than a missing one.
    local edge = partial > 0 and blocks[partial] or ""
    local rest = cells - full - (partial > 0 and 1 or 0)
    return blocks[EIGHTHS]:rep(full), edge, marks.bar_empty:rep(math.max(0, rest))
  end

  -- A rule has no eighths: one cell of line is one cell however it is drawn,
  -- so a part-cell past the halfway point is a whole cell of it and anything
  -- less is none. Which means the gauge has to keep `M.fill`'s two
  -- guarantees itself, in cells: a job that has started is never drawn as
  -- not started, and a job that has not finished is never drawn as finished.
  -- Without the second, every reading from 94% up was a full bar.
  local share = clamp(fraction)
  local lit = full + (partial >= EIGHTHS / 2 and 1 or 0)
  if lit == 0 and share > 0 then lit = 1 end
  if share < 1 then lit = math.min(lit, cells - 1) end
  lit = math.max(0, lit)
  return marks.gauge_done:rep(lit), "", marks.gauge_todo:rep(math.max(0, cells - lit))
end

--- The bar as one string, for a caller painting into plain text.
--- @param fraction number|nil
--- @param width number|nil
--- @param opts? {style?: string, tier?: string}
--- @return string
function M.text(fraction, width, opts)
  local done, edge, todo = M.parts(fraction, width, opts)
  return done .. edge .. todo
end

--- The bar as segments, for `ui.canvas` and for a statusline.
---
--- The part-cell goes with the done half rather than the todo half: it is
--- ink that has been earned, and painting it in the track's colour makes the
--- leading edge of the bar read as a gap.
---
--- @param fraction number|nil
--- @param width number|nil
--- @param opts? {style?: string, tier?: string, done?: string, todo?: string}
--- @return table[]  { text, group } pairs, as a canvas row
function M.row(fraction, width, opts)
  opts = opts or {}
  local done, edge, todo = M.parts(fraction, width, opts)
  local out = {}
  local lit = done .. edge
  if lit ~= "" then out[#out + 1] = { lit, opts.done or M.GROUP.done } end
  if todo ~= "" then out[#out + 1] = { todo, opts.todo or M.GROUP.todo } end
  return out
end

--- The bar as a `'statusline'` expression: the same two halves, in `%#Group#`
--- markers rather than in segments.
---
--- Here rather than in `statusline/render.lua` because it is the same bar,
--- and a second spelling of it is how there came to be three.
---
--- @param fraction number|nil
--- @param width number|nil
--- @param opts? {style?: string, tier?: string, done?: string, todo?: string}
--- @return string
function M.statusline(fraction, width, opts)
  local out = {}
  for _, segment in ipairs(M.row(fraction, width, opts)) do
    out[#out + 1] = ("%%#%s#%s"):format(segment[2], segment[1])
  end
  return table.concat(out)
end

return M
