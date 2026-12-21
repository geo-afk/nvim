--- The seam between the editor and the pure modules: what each window
--- showing an image should have on screen, and what has to change.
---
--- `image/init.lua` gathers facts (window sizes, the image, the protocol)
--- and applies what comes back; every decision is made here, without the
--- editor, so `test/image_view_spec.lua` can make them all.
local fit = require("ported.image.fit")
local placeholder = require("ported.image.placeholder")

local M = {}

--- Lines of the window the picture may not use: the title above it, and one
--- line under it so the key hint is in sight.
M.RESERVED_ROWS = 2

--- The cells a window offers a picture, or nil when it offers none.
--- @param width integer   window width in cells
--- @param height integer  window height in lines
--- @param textoff integer columns taken by the number/sign/fold columns
--- @return { cols: integer, rows: integer }|nil
function M.box(width, height, textoff)
  local cols = width - (textoff or 0)
  local rows = height - M.RESERVED_ROWS
  if cols < 1 or rows < 1 then return nil end
  return { cols = cols, rows = rows }
end

--- What a window shows: `{ cols, rows, pad, lines }` — the placement's
--- size, the spaces that centre it, and the placeholder text per row (none
--- without an `id`: a picture drawn in text has no placement) — or nil when
--- it shows nothing.
--- @param id integer|nil
--- @param image { width: integer, height: integer }
--- @param cell table|nil
--- @param box table|nil
--- @param zoom table|nil
function M.layout(id, image, cell, box, zoom)
  if not box then return nil end
  local cells = fit.cells(image, cell, box, zoom)
  if not cells then return nil end
  return {
    cols = cells.cols,
    rows = cells.rows,
    pad = math.floor((box.cols - cells.cols) / 2),
    lines = id and placeholder.rows(id, cells.cols, cells.rows) or nil,
    zoom = fit.describe(zoom, image, cell, box),
  }
end

--- Where a sixel picture's top-left cell is on the screen, 1-based, or nil
--- when the picture is not wholly inside its window: a sixel is painted at
--- a cursor position, and one that ran past the window would paint over
--- whatever is below it — or, at the bottom of the screen, scroll it.
--- @param line_row integer  screen row of the buffer's first line (0 when it is not shown)
--- @param info { winrow: integer, wincol: integer, height: integer, textoff: integer }
--- @param layout { rows: integer, pad: integer }|nil
--- @return { row: integer, col: integer }|nil
function M.sixel_origin(line_row, info, layout)
  if not layout or not line_row or line_row < 1 then return nil end
  -- The picture is the virtual lines under the first line.
  local top = line_row + 1
  if top + layout.rows - 1 > info.winrow + info.height - 1 then return nil end
  return { row = top, col = info.wincol + info.textoff + layout.pad }
end

--- What has to change between the views on screen and the windows that
--- now show an image.
---   views  window → { buf, ... } as drawn
---   shown  window → buf, for every window showing a ready image
--- Returns `{ remove = {win...}, create = {win...}, keep = {win...} }`,
--- each sorted. A window that changed buffer is removed *and* created: its
--- old image must be deleted and the new one sent.
function M.reconcile(views, shown)
  local plan = { remove = {}, create = {}, keep = {} }
  for win, view in pairs(views) do
    if shown[win] ~= view.buf then plan.remove[#plan.remove + 1] = win end
  end
  for win, buf in pairs(shown) do
    local view = views[win]
    if not view or view.buf ~= buf then
      plan.create[#plan.create + 1] = win
    else
      plan.keep[#plan.keep + 1] = win
    end
  end
  table.sort(plan.remove)
  table.sort(plan.create)
  table.sort(plan.keep)
  return plan
end

--- Whether a drawn view must be placed again for a new layout.
function M.changed(view, layout)
  return not view.layout or not layout
    or view.layout.cols ~= layout.cols or view.layout.rows ~= layout.rows or view.layout.pad ~= layout.pad
    or view.layout.zoom ~= layout.zoom
end

return M
