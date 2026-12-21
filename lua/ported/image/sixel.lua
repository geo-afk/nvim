--- A picture as sixel: the DEC graphics a terminal paints at the cursor, for
--- a terminal that draws sixel but no kitty placeholders (Windows Terminal,
--- foot, WezTerm, tmux built with sixel in front of one of them).
---
--- `encode` takes `width`×`height` RGBA bytes, already scaled to the pixels
--- of the cells the picture is given, and returns one DCS string:
---   ESC P 0;1;0 q          P2=1: a zero bit leaves the cell as it is
---   "1;1;W;H               square pixels, the picture's size
---   #n;2;r;g;b             each colour register, channels in percent
---   per band of six rows, per register in it:
---     #n <sixels> $        sixels are 63 + six bits (top row the low bit),
---                          `!count c` repeats c, `$` returns to column 0
---   -                      the next band
---   ESC \
---
--- Colours: every pixel is laid over `background` (sixel has no alpha) and
--- cut to 5 bits per channel; at most `colours` of those are kept, split by
--- median cut — the box holding the most pixels split at the median of its
--- widest channel — and each register is its pixels' average.
---
--- Pure. Unlike a picture made of characters, a sixel is pixels on top of
--- the grid: `image/init.lua` paints it after Neovim has drawn, and again
--- whenever Neovim may have drawn over it.
local bit = require("bit")
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift
local over = require("ported.image.blocks").over

local M = {}

--- Colour registers used: 256 is what every sixel terminal offers.
M.COLOURS = 256

local check = require("ported.image.blocks").check

--- The pixels as 15-bit keys (5 bits a channel) and, per key, how many
--- pixels have it and the sums of their channels.
local function histogram(data, width, height, background)
  local keys, hist = {}, {}
  for index = 0, width * height - 1 do
    local at = index * 4 + 1
    local r, g, b, a = data:byte(at, at + 3)
    if a ~= 255 then
      local rgb = over(r, g, b, a, background)
      r, g, b = band(rshift(rgb, 16), 0xFF), band(rshift(rgb, 8), 0xFF), band(rgb, 0xFF)
    end
    local key = bor(lshift(rshift(r, 3), 10), lshift(rshift(g, 3), 5), rshift(b, 3))
    keys[index] = key
    local entry = hist[key]
    if entry then
      entry[2], entry[3], entry[4], entry[5] = entry[2] + 1, entry[3] + r, entry[4] + g, entry[5] + b
    else
      hist[key] = { key, 1, r, g, b }
    end
  end
  return keys, hist
end

local function channel(key, which)
  return band(rshift(key, (2 - which) * 5), 0x1F)
end

--- Split `entries` (histogram entries) into at most `count` boxes.
local function median_cut(entries, count)
  local boxes = { { entries = entries } }
  local function measure(box)
    local low, high, pixels = { 31, 31, 31 }, { 0, 0, 0 }, 0
    for _, entry in ipairs(box.entries) do
      pixels = pixels + entry[2]
      for which = 0, 2 do
        local value = channel(entry[1], which)
        if value < low[which + 1] then low[which + 1] = value end
        if value > high[which + 1] then high[which + 1] = value end
      end
    end
    local widest, range = 0, -1
    for which = 0, 2 do
      if high[which + 1] - low[which + 1] > range then widest, range = which, high[which + 1] - low[which + 1] end
    end
    box.pixels, box.widest, box.range = pixels, widest, range
  end
  measure(boxes[1])
  while #boxes < count do
    local pick
    for index, box in ipairs(boxes) do
      if #box.entries > 1 and box.range > 0 and (not pick or box.pixels > boxes[pick].pixels) then pick = index end
    end
    if not pick then break end
    local box = boxes[pick]
    local which = box.widest
    table.sort(box.entries, function(x, y)
      local cx, cy = channel(x[1], which), channel(y[1], which)
      if cx ~= cy then return cx < cy end
      return x[1] < y[1]
    end)
    -- Split where half the box's pixels are on each side, never leaving a
    -- side empty.
    local half, seen, cut = box.pixels / 2, 0, 1
    for index, entry in ipairs(box.entries) do
      seen = seen + entry[2]
      cut = index
      if seen >= half then break end
    end
    cut = math.min(math.max(cut, 1), #box.entries - 1)
    local left, right = {}, {}
    for index, entry in ipairs(box.entries) do
      if index <= cut then left[#left + 1] = entry else right[#right + 1] = entry end
    end
    boxes[pick] = { entries = left }
    boxes[#boxes + 1] = { entries = right }
    measure(boxes[pick])
    measure(boxes[#boxes])
  end
  return boxes
end

--- The registers: `{ colours = { 0xRRGGBB, ... }, register = key → index }`
--- (0-based indices, as sixel numbers them).
function M.palette(hist, count)
  local entries = {}
  for _, entry in pairs(hist) do entries[#entries + 1] = entry end
  table.sort(entries, function(x, y) return x[1] < y[1] end)
  local boxes
  if #entries <= count then
    boxes = {}
    for index, entry in ipairs(entries) do boxes[index] = { entries = { entry } } end
  else
    boxes = median_cut(entries, count)
  end
  local colours, register = {}, {}
  for index, box in ipairs(boxes) do
    local pixels, r, g, b = 0, 0, 0, 0
    for _, entry in ipairs(box.entries) do
      pixels, r, g, b = pixels + entry[2], r + entry[3], g + entry[4], b + entry[5]
      register[entry[1]] = index - 1
    end
    colours[index] = bor(lshift(math.floor(r / pixels + 0.5), 16), lshift(math.floor(g / pixels + 0.5), 8),
      math.floor(b / pixels + 0.5))
  end
  return { colours = colours, register = register }
end

local function percent(value) return math.floor(value * 100 / 255 + 0.5) end

--- `count` copies of sixel `char`, run-length coded.
local function run(out, char, count)
  if count > 3 then
    out[#out + 1] = "!" .. count .. char
  else
    out[#out + 1] = string.rep(char, count)
  end
end

--- @param data string  RGBA, `width`×`height`
--- @param opts? { background?: integer, colours?: integer }
--- @return string
function M.encode(data, width, height, opts)
  check(data, width, height)
  opts = opts or {}
  local keys, hist = histogram(data, width, height, opts.background or 0)
  local palette = M.palette(hist, opts.colours or M.COLOURS)
  local register = palette.register

  local out = { ("\27P0;1;0q\"1;1;%d;%d"):format(width, height) }
  for index, colour in ipairs(palette.colours) do
    out[#out + 1] = ("#%d;2;%d;%d;%d"):format(index - 1, percent(band(rshift(colour, 16), 0xFF)),
      percent(band(rshift(colour, 8), 0xFF)), percent(band(colour, 0xFF)))
  end

  for top = 0, height - 1, 6 do
    -- register → { [x] = bits }, and the first and last column it is in.
    local cells, first, last, order = {}, {}, {}, {}
    for row = 0, math.min(5, height - 1 - top) do
      local base, mask = (top + row) * width, lshift(1, row)
      for x = 0, width - 1 do
        local reg = register[keys[base + x]]
        local line = cells[reg]
        if not line then
          line = {}
          cells[reg], first[reg], last[reg] = line, x, x
          order[#order + 1] = reg
        end
        line[x] = bor(line[x] or 0, mask)
        if x < first[reg] then first[reg] = x end
        if x > last[reg] then last[reg] = x end
      end
    end
    table.sort(order)
    for position, reg in ipairs(order) do
      out[#out + 1] = "#" .. reg
      if first[reg] > 0 then run(out, "?", first[reg]) end
      local line, char, count = cells[reg], nil, 0
      for x = first[reg], last[reg] do
        local c = string.char(63 + (line[x] or 0))
        if c == char then
          count = count + 1
        else
          if char then run(out, char, count) end
          char, count = c, 1
        end
      end
      run(out, char, count)
      if position < #order then out[#out + 1] = "$" end
    end
    if top + 6 < height then out[#out + 1] = "-" end
  end
  out[#out + 1] = "\27\\"
  return table.concat(out)
end

return M
