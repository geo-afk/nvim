--- How many terminal cells an image takes in a window, at a zoom.
---
--- Pure geometry. An image is `{ width, height }` in pixels, a cell is
--- `{ width, height }` in pixels, a box is `{ cols, rows }` in cells, and the
--- answer is the `{ cols, rows }` of cells the picture is given. The terminal
--- draws the picture into that rectangle keeping its aspect ratio, so the job
--- here is only to choose a rectangle the picture's shape fills to within one
--- cell — the cell is the unit nothing smaller than which can be asked for.
---
--- Zoom is one of three things:
---   { mode = "shrink" }            the default: actual size, made smaller to fit
---   { mode = "fill" }              as large as the box allows, small images too
---   { mode = "scale", factor = f } f image pixels per screen pixel, capped at fill
--- There is no panning, so nothing is ever larger than the box; `zoom_in`
--- stops at fill.
local M = {}

--- What a cell measures when nobody could ask the terminal. The ratio is
--- what matters (the picture keeps its own); 10×22 is near what macOS
--- terminals use at their default font sizes, at 1× and 2× alike.
M.DEFAULT_CELL = { width = 10, height = 22 }

--- The most cells in either direction. A placeholder cell names its row and
--- column with one combining mark each, and there are 297 of them
--- (`image/placeholder.lua`).
M.MAX_CELLS = 297

--- Each zoom step.
M.STEP = 1.25

--- The smallest factor `zoom_out` goes to.
M.MIN_FACTOR = 1 / 64

local EPSILON = 1e-9

--- The scale at which the image exactly fills the box in one direction.
local function fill_scale(image, cell, box)
  local cols = math.min(box.cols, M.MAX_CELLS)
  local rows = math.min(box.rows, M.MAX_CELLS)
  return math.min(cols * cell.width / image.width, rows * cell.height / image.height)
end

--- Screen pixels per image pixel for `zoom`.
--- @return number
function M.scale(image, cell, box, zoom)
  local fill = fill_scale(image, cell, box)
  local mode = zoom and zoom.mode or "shrink"
  if mode == "fill" then return fill end
  if mode == "scale" then return math.min(math.max(zoom.factor or 1, M.MIN_FACTOR), fill) end
  return math.min(1, fill)
end

local function clamp(value, low, high) return math.max(low, math.min(high, value)) end

--- `{ cols, rows, scale }`, or nil when there is no room at all (a box of
--- zero cells, or an image with no pixels).
--- @param image { width: number, height: number }
--- @param cell { width: number, height: number }|nil
--- @param box { cols: integer, rows: integer }
--- @param zoom table|nil
--- @return table|nil
function M.cells(image, cell, box, zoom)
  if not (image and image.width and image.height) or image.width <= 0 or image.height <= 0 then return nil end
  if not box or box.cols < 1 or box.rows < 1 then return nil end
  if not cell or not cell.width or not cell.height or cell.width <= 0 or cell.height <= 0 then
    cell = M.DEFAULT_CELL
  end
  local scale = M.scale(image, cell, box, zoom)
  local high_cols = math.min(box.cols, M.MAX_CELLS)
  local high_rows = math.min(box.rows, M.MAX_CELLS)
  -- The epsilon keeps an exact fit from rounding up past the box: 10 cells'
  -- worth computed as 10.000000000000002 is ten cells, not eleven.
  local cols = clamp(math.ceil(image.width * scale / cell.width - EPSILON), 1, high_cols)
  local rows = clamp(math.ceil(image.height * scale / cell.height - EPSILON), 1, high_rows)
  return { cols = cols, rows = rows, scale = scale }
end

--- The zoom one step larger, as a factor; never past fill.
function M.zoom_in(zoom, image, cell, box)
  cell = cell or M.DEFAULT_CELL
  local fill = fill_scale(image, cell, box)
  return { mode = "scale", factor = math.min(M.scale(image, cell, box, zoom) * M.STEP, fill) }
end

--- The zoom one step smaller, as a factor; never below MIN_FACTOR.
function M.zoom_out(zoom, image, cell, box)
  cell = cell or M.DEFAULT_CELL
  return { mode = "scale", factor = math.max(M.scale(image, cell, box, zoom) / M.STEP, M.MIN_FACTOR) }
end

--- The zoom as a person reads it: "fit", "fill" or a percentage.
--- @return string
function M.describe(zoom, image, cell, box)
  local mode = zoom and zoom.mode or "shrink"
  local scale = M.scale(image, cell or M.DEFAULT_CELL, box, zoom)
  local percent = ("%d%%"):format(math.floor(scale * 100 + 0.5))
  if mode == "fill" then return "fill " .. percent end
  if mode == "shrink" then return (scale < 1 and "fit " or "") .. percent end
  return percent
end

return M
