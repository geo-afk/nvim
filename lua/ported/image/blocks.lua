--- A picture drawn in text: two pixels per cell, for a terminal that cannot
--- draw images at all.
---
--- Each cell is U+2580 UPPER HALF BLOCK, its foreground the upper pixel and
--- its background the lower one, both 24-bit colours ('termguicolors').
--- Like kitty's placeholders (`image/placeholder.lua`) it is only coloured
--- characters to Neovim's grid and to tmux, so it survives splits, floats,
--- scrolling and pane switches with nothing tracking pixels; unlike them it
--- needs nothing of the terminal beyond 24-bit colour. Windows Terminal, and
--- tmux in front of any terminal, draw it.
---
--- The pixels are `width`×`height` RGBA bytes, the picture already scaled to
--- exactly two pixels per cell (`command`). Colours are cut to `bits` per
--- channel so a picture asks for a bounded number of highlight groups, and a
--- transparent pixel is laid over `background` (the window's own).
---
--- Pure: `image/init.lua` runs `command` and turns the rows into a
--- `virt_lines` mark, one highlight group per colour and role (`group`).
local bit = require("bit")
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

local M = {}

M.UPPER = "\226\150\128" -- U+2580

--- Bits kept per channel: 32 levels, 32768 colours at most. Fewer bands a
--- gradient visibly; the groups a photo asks for stay in the thousands.
M.BITS = 5

local levels = {}

--- The 256-entry table that rounds a channel to the nearest of 2^bits
--- levels spread over 0–255. Rounding to a level and back is idempotent, so
--- a quantized colour quantizes to itself.
local function table_for(bits)
  if levels[bits] then return levels[bits] end
  local top, map = lshift(1, bits) - 1, {}
  for value = 0, 255 do
    local level = math.floor(value * top / 255 + 0.5)
    map[value] = math.floor(level * 255 / top + 0.5)
  end
  levels[bits] = map
  return map
end

--- `0xRRGGBB` with each channel cut to `bits`.
--- @param colour integer
--- @param bits integer|nil
--- @return integer
function M.quantize(colour, bits)
  local map = table_for(bits or M.BITS)
  return bor(lshift(map[band(rshift(colour, 16), 0xFF)], 16), lshift(map[band(rshift(colour, 8), 0xFF)], 8),
    map[band(colour, 0xFF)])
end

--- `r, g, b` at opacity `a` (0–255) over `background` (0xRRGGBB), as one
--- 0xRRGGBB. Rounded, so 255 is the pixel and 0 is the background exactly.
function M.over(r, g, b, a, background)
  if a == 255 then return bor(lshift(r, 16), lshift(g, 8), b) end
  local br, bg, bb = band(rshift(background, 16), 0xFF), band(rshift(background, 8), 0xFF), band(background, 0xFF)
  local function mix(fore, back) return math.floor((fore * a + back * (255 - a)) / 255 + 0.5) end
  return bor(lshift(mix(r, br), 16), lshift(mix(g, bg), 8), mix(b, bb))
end

--- The colour of pixel (`x`, `y`), 0-based, or `background` below the last
--- row (a picture with an odd number of rows leaves its last cells' lower
--- halves empty).
local function pixel(data, width, height, x, y, background)
  if y >= height then return background end
  local at = (y * width + x) * 4 + 1
  local r, g, b, a = data:byte(at, at + 3)
  return M.over(r, g, b, a, background)
end

--- One cell: `{ text, fg, bg }`. A cell whose halves are one colour is a
--- space on that background — no foreground, one group fewer.
local function cell(top, bottom)
  if top == bottom then return { " ", nil, bottom } end
  return { M.UPPER, top, bottom }
end

--- Refuse a picture that is not `width`×`height` RGBA: an error, not a
--- smeared image. image.sixel checks its input with this too.
function M.check(data, width, height)
  assert(width >= 1 and height >= 1, "a picture needs pixels")
  assert(#data == width * height * 4, ("expected %d RGBA bytes, got %d"):format(width * height * 4, #data))
end

local check = M.check

--- The picture as rows of cells, each cell on its own: the reference
--- `rows` is checked against (`test/image_blocks_spec.lua`).
--- @param data string  RGBA, `width`×`height`
--- @param opts? { background?: integer, bits?: integer }
--- @return { [1]: string, [2]: integer|nil, [3]: integer }[][]
function M.naive(data, width, height, opts)
  check(data, width, height)
  opts = opts or {}
  local background = M.quantize(opts.background or 0, opts.bits)
  local out = {}
  for y = 0, height - 1, 2 do
    local row = {}
    for x = 0, width - 1 do
      local top = M.quantize(pixel(data, width, height, x, y, background), opts.bits)
      local bottom = M.quantize(pixel(data, width, height, x, y + 1, background), opts.bits)
      row[#row + 1] = cell(top, bottom)
    end
    out[#out + 1] = row
  end
  return out
end

--- The picture as rows of runs: neighbouring cells with the same colours
--- are one `{ text, fg, bg }`, so a row of sky is one chunk, not eighty.
--- `ceil(height / 2)` rows of `width` cells.
--- @param data string  RGBA, `width`×`height`
--- @param opts? { background?: integer, bits?: integer }
--- @return { [1]: string, [2]: integer|nil, [3]: integer }[][]
function M.rows(data, width, height, opts)
  local out = {}
  for index, cells in ipairs(M.naive(data, width, height, opts)) do
    local runs, last, count = {}, nil, 0
    local function flush()
      if last then runs[#runs + 1] = { string.rep(last[1], count), last[2], last[3] } end
    end
    for _, c in ipairs(cells) do
      if last and last[1] == c[1] and last[2] == c[2] and last[3] == c[3] then
        count = count + 1
      else
        flush()
        last, count = c, 1
      end
    end
    flush()
    out[index] = runs
  end
  return out
end

--- The highlight group for `colour` as a foreground ("fg") or background
--- ("bg"). One per colour and role, never per pair: a chunk stacks the two.
function M.group(colour, role)
  return ("ImagePx%s%06x"):format(role == "fg" and "F" or "B", colour)
end

--- The command that writes `png` to stdout as `width`×`height` RGBA bytes:
--- the picture stretched to the cells' rectangle, which `image/fit.lua`
--- chose to match its shape to within one cell. `area` averages what a
--- smaller picture drops rather than picking one pixel of each block.
--- @return string[]
function M.command(png, width, height)
  return {
    "ffmpeg", "-nostdin", "-loglevel", "error", "-i", png, "-frames:v", "1",
    "-vf", ("scale=%d:%d:flags=area"):format(width, height),
    "-f", "rawvideo", "-pix_fmt", "rgba", "-",
  }
end

return M
