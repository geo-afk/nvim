--- Rectangles, the edges they have, and the distance between them.
---
--- Every panel, float and split in this configuration is a rectangle in cell
--- coordinates, and every decision about one — does it fit, where should it go,
--- which of these is nearest the cursor, how do I divide this space — is
--- arithmetic that belongs in one tested place rather than inline at each call
--- site with its own off-by-one.
---
--- Two ideas carry most of the weight. Edges are a bitmask, so "pad the sides
--- but not the top" is a value that can be passed around and combined rather
--- than four boolean parameters. And the distance between rectangles is a true
--- metric, so "put this next to the nearest one" has a defensible answer.
local bit = require('bit')

local M = {}

--- One bit per edge, so a set of edges is a single integer.
M.TOP = 0x1
M.RIGHT = 0x2
M.BOTTOM = 0x4
M.LEFT = 0x8

M.NONE = 0
M.HORIZONTAL = bit.bor(M.LEFT, M.RIGHT)
M.VERTICAL = bit.bor(M.TOP, M.BOTTOM)
M.ALL = bit.bor(M.HORIZONTAL, M.VERTICAL)

--- The golden section. Used for the default split because a pane divided this
--- way reads as deliberate in a way that half-and-half does not.
M.GOLDEN = 0.6180339887498949

local function round(value)
  return math.floor((tonumber(value) or 0) + 0.5)
end

local function has(mask, edge)
  return bit.band(mask, edge) ~= 0
end

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

--- A rectangle in cell coordinates. Extents are clamped at zero and everything
--- is rounded to whole cells: a terminal has no half columns, and rounding
--- once here beats rounding at forty call sites.
function M.rect(col, row, width, height)
  return {
    col = round(col),
    row = round(row),
    width = math.max(0, round(width)),
    height = math.max(0, round(height)),
  }
end

function M.right(r) return r.col + r.width end
function M.bottom(r) return r.row + r.height end
function M.area(r) return r.width * r.height end

function M.is_empty(r)
  return r == nil or r.width <= 0 or r.height <= 0
end

function M.equal(a, b)
  return a ~= nil and b ~= nil
    and a.col == b.col and a.row == b.row
    and a.width == b.width and a.height == b.height
end

function M.tostring(r)
  if not r then return 'nil' end
  return ('rect(%d, %d, %d, %d)'):format(r.col, r.row, r.width, r.height)
end

--- The centre of a rectangle, as fractional coordinates. Fractional on
--- purpose: rounding here would make the metric below lumpy.
function M.center(r)
  return r.col + r.width / 2, r.row + r.height / 2
end

-- ---------------------------------------------------------------------------
-- Growing and shrinking
-- ---------------------------------------------------------------------------

--- Shrink `r` by `amount` on the edges named in `edges` (default: all).
function M.inset(r, amount, edges)
  edges = edges or M.ALL
  amount = math.max(0, round(amount))
  local left = has(edges, M.LEFT) and amount or 0
  local right = has(edges, M.RIGHT) and amount or 0
  local top = has(edges, M.TOP) and amount or 0
  local bottom = has(edges, M.BOTTOM) and amount or 0
  return M.rect(r.col + left, r.row + top, r.width - left - right, r.height - top - bottom)
end

--- Grow `r` by `amount` on the edges named in `edges` (default: all).
function M.expand(r, amount, edges)
  edges = edges or M.ALL
  amount = math.max(0, round(amount))
  local left = has(edges, M.LEFT) and amount or 0
  local right = has(edges, M.RIGHT) and amount or 0
  local top = has(edges, M.TOP) and amount or 0
  local bottom = has(edges, M.BOTTOM) and amount or 0
  return M.rect(r.col - left, r.row - top, r.width + left + right, r.height + top + bottom)
end

-- ---------------------------------------------------------------------------
-- Relationships
-- ---------------------------------------------------------------------------

--- True when the cell at (col, row) is inside `r`. The range is half-open: a
--- rect at column 0 of width 5 covers columns 0 to 4, not 0 to 5.
function M.contains(r, col, row)
  return col >= r.col and col < M.right(r) and row >= r.row and row < M.bottom(r)
end

--- True when `inner` lies entirely within `outer`.
function M.contains_rect(outer, inner)
  return inner.col >= outer.col and inner.row >= outer.row
    and M.right(inner) <= M.right(outer) and M.bottom(inner) <= M.bottom(outer)
end

--- The area common to both rectangles, empty when they do not meet.
function M.intersect(a, b)
  local col = math.max(a.col, b.col)
  local row = math.max(a.row, b.row)
  return M.rect(col, row,
    math.min(M.right(a), M.right(b)) - col,
    math.min(M.bottom(a), M.bottom(b)) - row)
end

--- True when the two rectangles share at least one cell. Rectangles that only
--- touch along an edge do not overlap.
function M.overlaps(a, b)
  return not M.is_empty(M.intersect(a, b))
end

--- The smallest rectangle containing both.
function M.union(a, b)
  local col = math.min(a.col, b.col)
  local row = math.min(a.row, b.row)
  return M.rect(col, row,
    math.max(M.right(a), M.right(b)) - col,
    math.max(M.bottom(a), M.bottom(b)) - row)
end

-- ---------------------------------------------------------------------------
-- The metric
-- ---------------------------------------------------------------------------

--- Euclidean distance between centres — a true metric, so "nearest" is
--- well defined and comparisons between candidates are consistent.
function M.distance(a, b)
  local ax, ay = M.center(a)
  local bx, by = M.center(b)
  local dx, dy = ax - bx, ay - by
  return math.sqrt(dx * dx + dy * dy)
end

--- Manhattan distance between centres. Cheaper, and the better fit when
--- movement is along rows and columns rather than straight lines.
function M.manhattan(a, b)
  local ax, ay = M.center(a)
  local bx, by = M.center(b)
  return math.abs(ax - bx) + math.abs(ay - by)
end

--- How much `b` differs from `a`, in cells: the largest change in any one of
--- the four numbers.
---
--- Not `distance` or `manhattan`, which measure between *centres* and so
--- report nothing at all for a rectangle that kept its centre and changed
--- size — which is half of what happens to a panel. The largest single
--- change is the right measure for the question this is asked: is the
--- difference between these two placements big enough to be worth animating,
--- or is it a cell of rounding?
--- @param a table|nil
--- @param b table|nil
--- @return number
function M.shift(a, b)
  if not (a and b) then return math.huge end
  return math.max(
    math.abs((b.col or 0) - (a.col or 0)),
    math.abs((b.row or 0) - (a.row or 0)),
    math.abs((b.width or 0) - (a.width or 0)),
    math.abs((b.height or 0) - (a.height or 0)))
end

--- The rectangle `t` of the way from `a` to `b`. `t = 0` is `a`, `t = 1` is
--- exactly `b`.
---
--- All four numbers at once rather than the position alone, so a panel that
--- is both moving and changing size does one thing instead of two. Rounded
--- to whole cells by `M.rect`, as every rectangle here is: a terminal has no
--- half columns, so a frame of an animation is a rectangle like any other.
--- @param a table|nil
--- @param b table|nil
--- @param t number|nil  0 to 1
--- @return table
function M.between(a, b, t)
  if not a then return b and M.rect(b.col, b.row, b.width, b.height) or M.rect(0, 0, 0, 0) end
  if not b then return M.rect(a.col, a.row, a.width, a.height) end
  local along = math.max(0, math.min(1, tonumber(t) or 0))
  local function step(from, to)
    return (from or 0) + ((to or 0) - (from or 0)) * along
  end
  return M.rect(
    step(a.col, b.col),
    step(a.row, b.row),
    step(a.width, b.width),
    step(a.height, b.height))
end

--- The candidate closest to `origin`, and its index.
function M.nearest(origin, candidates)
  local best, best_index, best_distance = nil, nil, math.huge
  for index, candidate in ipairs(candidates or {}) do
    local distance = M.distance(origin, candidate)
    if distance < best_distance then
      best, best_index, best_distance = candidate, index, distance
    end
  end
  return best, best_index
end

-- ---------------------------------------------------------------------------
-- Placement
-- ---------------------------------------------------------------------------

--- Place `box` at the centre of `bounds`, never at a negative origin.
function M.center_in(box, bounds)
  return M.rect(
    math.max(bounds.col, bounds.col + (bounds.width - box.width) / 2),
    math.max(bounds.row, bounds.row + (bounds.height - box.height) / 2),
    box.width, box.height)
end

--- Pin `box` to the edges named in `edges`; unnamed axes are centred. Naming
--- opposite edges on one axis centres that axis, which is what "stretch it
--- across" would mean if this returned a size rather than a position.
function M.anchor(box, bounds, edges)
  edges = edges or M.NONE
  local placed = M.center_in(box, bounds)
  local col, row = placed.col, placed.row

  local left, right = has(edges, M.LEFT), has(edges, M.RIGHT)
  if left ~= right then
    col = left and bounds.col or (M.right(bounds) - box.width)
  end

  local top, bottom = has(edges, M.TOP), has(edges, M.BOTTOM)
  if top ~= bottom then
    row = top and bounds.row or (M.bottom(bounds) - box.height)
  end

  return M.rect(col, row, box.width, box.height)
end

--- Bring `box` inside `bounds`: shrink it if it is too big, then slide it back
--- in if it hangs over an edge. Idempotent, so it is safe to apply on every
--- redraw without the result creeping.
function M.clamp(box, bounds)
  local width = math.min(box.width, bounds.width)
  local height = math.min(box.height, bounds.height)
  local col = math.min(math.max(box.col, bounds.col), M.right(bounds) - width)
  local row = math.min(math.max(box.row, bounds.row), M.bottom(bounds) - height)
  return M.rect(col, row, width, height)
end

-- ---------------------------------------------------------------------------
-- Division
-- ---------------------------------------------------------------------------

--- Split `r` left and right at `ratio`, optionally leaving a gap between.
--- The two parts plus the gap always account for every cell of the original:
--- the second part takes the remainder rather than being computed separately,
--- which is where rounding usually loses a column.
function M.split_h(r, ratio, gap)
  gap = math.max(0, round(gap))
  local usable = math.max(0, r.width - gap)
  local first = math.max(0, math.min(round(usable * (tonumber(ratio) or 0.5)), usable))
  return M.rect(r.col, r.row, first, r.height),
    M.rect(r.col + first + gap, r.row, usable - first, r.height)
end

--- Split `r` top and bottom at `ratio`, optionally leaving a gap between.
function M.split_v(r, ratio, gap)
  gap = math.max(0, round(gap))
  local usable = math.max(0, r.height - gap)
  local first = math.max(0, math.min(round(usable * (tonumber(ratio) or 0.5)), usable))
  return M.rect(r.col, r.row, r.width, first),
    M.rect(r.col, r.row + first + gap, r.width, usable - first)
end

--- Split at the golden section rather than in half.
function M.golden(r, vertical, gap)
  if vertical then return M.split_v(r, M.GOLDEN, gap) end
  return M.split_h(r, M.GOLDEN, gap)
end

--- Tile `r` into `rows` x `columns` cells, in reading order. With no gap the
--- cells exactly cover `r`: each one ends where the next begins, so rounding
--- cannot open a seam.
function M.grid(r, rows, columns, gap)
  rows = math.max(1, math.floor(tonumber(rows) or 1))
  columns = math.max(1, math.floor(tonumber(columns) or 1))
  gap = math.max(0, round(gap))

  local cells = {}
  for row_index = 0, rows - 1 do
    -- Boundaries are computed from the whole extent and differenced, rather
    -- than accumulated per cell, so the last row still ends exactly on the edge.
    local top = r.row + round((r.height + gap) * row_index / rows)
    local bottom = r.row + round((r.height + gap) * (row_index + 1) / rows) - gap
    for column_index = 0, columns - 1 do
      local left = r.col + round((r.width + gap) * column_index / columns)
      local right = r.col + round((r.width + gap) * (column_index + 1) / columns) - gap
      cells[#cells + 1] = M.rect(left, top, right - left, bottom - top)
    end
  end
  return cells
end

--- Size a rectangle relative to `bounds`. A value at or below 1 is a fraction
--- of the bounds; above 1 it is a cell count. Either way the result never
--- exceeds the bounds, so a caller cannot ask for a window wider than the
--- screen by mistake.
function M.scale(bounds, width, height)
  local function resolve(value, extent)
    value = tonumber(value) or 1
    local size = value <= 1 and value * extent or value
    return math.max(0, math.min(round(size), extent))
  end
  return M.rect(bounds.col, bounds.row, resolve(width, bounds.width), resolve(height, bounds.height))
end

--- The whole editor area, as a rectangle. The one impure function here, and
--- the usual starting point for placing anything.
function M.screen()
  return M.rect(0, 0, vim.o.columns, vim.o.lines - vim.o.cmdheight - 1)
end

return M
