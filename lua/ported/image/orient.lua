--- What an EXIF orientation asks to be done to the stored pixels.
---
--- A camera writes the sensor's rows as they came and records how it was
--- held; the eight values are the eight symmetries of a rectangle. The
--- terminal draws what it is sent, so the turn has to be made before the
--- picture is sent — by `sips`, as one rotation clockwise and at most one
--- flip, which is every one of the eight.
---
--- Pure: the steps are data, `image/convert.lua` runs them, and
--- `test/image_orient_spec.lua` holds them to the EXIF definition on a
--- model of the pixels and on real `sips` output.
local M = {}

--- orientation → steps, applied in order. A rotation is clockwise degrees.
local STEPS = {
  [1] = {},
  [2] = { { "flip", "horizontal" } },
  [3] = { { "rotate", 180 } },
  [4] = { { "flip", "vertical" } },
  [5] = { { "rotate", 90 }, { "flip", "horizontal" } }, -- transpose
  [6] = { { "rotate", 90 } },
  [7] = { { "rotate", 90 }, { "flip", "vertical" } },   -- transverse
  [8] = { { "rotate", 270 } },
}

--- The steps for `orientation`; none for 1 or anything not 1–8.
--- @param orientation integer|nil
--- @return table[]
function M.steps(orientation)
  return STEPS[orientation] or {}
end

--- Whether the picture is stored on its side (width and height trade).
function M.swaps(orientation)
  return type(orientation) == "number" and orientation >= 5 and orientation <= 8
end

--- The size the picture is seen at.
function M.displayed(width, height, orientation)
  if M.swaps(orientation) then return height, width end
  return width, height
end

--- One step as `sips` arguments.
--- @param step table
--- @return string[]
function M.sips_args(step)
  if step[1] == "rotate" then return { "-r", tostring(step[2]) } end
  return { "-f", step[2] }
end

return M
