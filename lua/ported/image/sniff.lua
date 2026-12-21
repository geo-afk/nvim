--- What an image file is, and how big, from its first bytes.
---
--- Pure: a string of header bytes in, `{ format, width, height, orientation }`
--- out, or nil and a reason. Nothing here opens a file — `image/init.lua`
--- reads the head and hands it over — so every format is specified by bytes
--- written into the spec, and the fixtures under `test/fixtures/image/` are
--- checked against `sips`, which is the oracle.
---
--- Width and height are the pixels *as stored*. A JPEG carrying an EXIF
--- orientation of 5–8 is stored on its side; `orientation` says so and
--- `image/orient.lua` knows what that means. HEIC/HEIF/AVIF report their
--- format only: their size is in an `ispe` box that a grid image has one of
--- per tile, and the size that matters is the one of the PNG they are
--- converted to, which is sniffed again.
local bit = require("bit")
local band, bor, lshift = bit.band, bit.bor, bit.lshift

local M = {}

--- How much of a file `dimensions` may need. A JPEG's frame header comes
--- after its EXIF block, and a phone's EXIF carries a thumbnail of tens of
--- kilobytes; 256 KiB has room for that and is still one read.
M.HEAD_BYTES = 256 * 1024

--- The formats `dimensions` knows, as the names `image/init.lua` shows.
M.FORMATS = { "png", "jpeg", "gif", "bmp", "webp", "tiff", "heic", "avif" }

local function u8(s, i) return s:byte(i) end

local function be16(s, i)
  local a, b = s:byte(i, i + 1)
  return bor(lshift(a, 8), b)
end

local function le16(s, i)
  local a, b = s:byte(i, i + 1)
  return bor(lshift(b, 8), a)
end

--- 32-bit reads return a Lua number, not a `bit` result: a width of 2³¹ or
--- more is a real (absurd) value to reject, not a negative one.
local function be32(s, i)
  local a, b, c, d = s:byte(i, i + 3)
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function le32(s, i)
  local a, b, c, d = s:byte(i, i + 3)
  return ((d * 256 + c) * 256 + b) * 256 + a
end

--- A signed little-endian 32-bit read, for BMP's height (negative means the
--- rows are stored top-down; the size is the same).
local function le32s(s, i)
  local v = le32(s, i)
  if v >= 2 ^ 31 then v = v - 2 ^ 32 end
  return v
end

--- The format named by the magic bytes, or nil. Needs at most 12 bytes.
--- @param head string|nil
--- @return string|nil
function M.identify(head)
  if type(head) ~= "string" then return nil end
  if head:sub(1, 8) == "\137PNG\r\n\26\n" then return "png" end
  if head:sub(1, 3) == "\255\216\255" then return "jpeg" end
  if head:sub(1, 6) == "GIF87a" or head:sub(1, 6) == "GIF89a" then return "gif" end
  if head:sub(1, 2) == "BM" and #head >= 14 then return "bmp" end
  if head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then return "webp" end
  if head:sub(1, 4) == "II*\0" or head:sub(1, 4) == "MM\0*" then return "tiff" end
  if head:sub(5, 8) == "ftyp" then
    local brand = head:sub(9, 12)
    if brand == "avif" or brand == "avis" then return "avif" end
    if brand == "heic" or brand == "heix" or brand == "hevc" or brand == "heim"
      or brand == "heis" or brand == "mif1" or brand == "msf1" then
      return "heic"
    end
  end
  return nil
end

--- Read the tags this module wants from a TIFF structure — a TIFF file, or
--- the EXIF block inside a JPEG, which is one. `base` is the 1-based index
--- of its "II"/"MM". Returns a table tag → number, holding only tags whose
--- value fits the entry (SHORT or LONG, count 1), which is every tag here.
local WANTED = { [256] = true, [257] = true, [274] = true }

local function tiff_tags(s, base)
  if #s < base + 7 then return nil end
  local order = s:sub(base, base + 1)
  local r16, r32
  if order == "II" then r16, r32 = le16, le32
  elseif order == "MM" then r16, r32 = be16, be32
  else return nil end
  if r16(s, base + 2) ~= 42 then return nil end
  local ifd = base + r32(s, base + 4)
  if ifd + 1 > #s then return nil end
  local count = r16(s, ifd)
  local tags = {}
  for index = 0, count - 1 do
    local entry = ifd + 2 + index * 12
    if entry + 11 > #s then break end
    local tag, kind = r16(s, entry), r16(s, entry + 2)
    if WANTED[tag] and r32(s, entry + 4) == 1 then
      if kind == 3 then tags[tag] = r16(s, entry + 8)
      elseif kind == 4 then tags[tag] = r32(s, entry + 8) end
    end
  end
  return tags
end

--- The JPEG frame header's size and the EXIF orientation, walking segments
--- from the start of image. Stops at the first SOFn (C0–CF except the DHT,
--- JPG and DAC markers C4, C8, CC); reaching scan data (DA) first means the
--- file has no frame header where one must be.
local function jpeg(s)
  local i, orientation = 3, 1
  while i + 3 <= #s do
    if u8(s, i) ~= 0xFF then return nil, "corrupt JPEG segment" end
    local marker = u8(s, i + 1)
    if marker == 0xFF then
      i = i + 1 -- fill byte
    elseif marker == 0x01 or (marker >= 0xD0 and marker <= 0xD7) then
      i = i + 2 -- standalone marker, no length
    else
      local length = be16(s, i + 2)
      if length < 2 then return nil, "corrupt JPEG segment" end
      if marker >= 0xC0 and marker <= 0xCF and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
        if i + 8 > #s then return nil, "truncated" end
        return { height = be16(s, i + 5), width = be16(s, i + 7), orientation = orientation }
      end
      if marker == 0xDA then return nil, "no frame header before the scan" end
      if marker == 0xE1 and s:sub(i + 4, i + 9) == "Exif\0\0" then
        local tags = tiff_tags(s, i + 10)
        local o = tags and tags[274]
        if o and o >= 1 and o <= 8 then orientation = o end
      end
      i = i + 2 + length
    end
  end
  return nil, "truncated"
end

local function webp(s)
  local chunk = s:sub(13, 16)
  -- Each chunk kind needs a different number of bytes: VP8L's sizes end at
  -- byte 25, the other two at byte 30.
  if #s < (chunk == "VP8L" and 25 or 30) then return nil, "truncated" end
  if chunk == "VP8 " then
    if s:sub(24, 26) ~= "\157\1\42" then return nil, "corrupt VP8 frame" end
    return { width = band(le16(s, 27), 0x3FFF), height = band(le16(s, 29), 0x3FFF) }
  elseif chunk == "VP8L" then
    if u8(s, 21) ~= 0x2F then return nil, "corrupt VP8L header" end
    local bits = le32(s, 22)
    -- 14 bits of width-1, then 14 of height-1, least significant first.
    local w = bits % 0x4000
    local h = math.floor(bits / 0x4000) % 0x4000
    return { width = w + 1, height = h + 1 }
  elseif chunk == "VP8X" then
    local w = bor(u8(s, 25), lshift(u8(s, 26), 8), lshift(u8(s, 27), 16))
    local h = bor(u8(s, 28), lshift(u8(s, 29), 8), lshift(u8(s, 30), 16))
    return { width = w + 1, height = h + 1 }
  end
  return nil, "unknown WebP chunk"
end

local READERS = {
  png = function(s)
    if #s < 24 then return nil, "truncated" end
    if s:sub(13, 16) ~= "IHDR" then return nil, "PNG without IHDR" end
    return { width = be32(s, 17), height = be32(s, 21) }
  end,
  gif = function(s)
    if #s < 10 then return nil, "truncated" end
    return { width = le16(s, 7), height = le16(s, 9) }
  end,
  bmp = function(s)
    if #s < 26 then return nil, "truncated" end
    if le32(s, 15) == 12 then -- OS/2 BITMAPCOREHEADER: 16-bit sizes
      return { width = le16(s, 19), height = le16(s, 21) }
    end
    return { width = math.abs(le32s(s, 19)), height = math.abs(le32s(s, 23)) }
  end,
  jpeg = jpeg,
  webp = webp,
  tiff = function(s)
    local tags = tiff_tags(s, 1)
    if not tags then return nil, "truncated" end
    if not (tags[256] and tags[257]) then return nil, "TIFF without a size" end
    local o = tags[274]
    return { width = tags[256], height = tags[257], orientation = (o and o >= 1 and o <= 8) and o or 1 }
  end,
}

--- The largest side accepted. Kitty's own limit is far below this; past it
--- the number is a corrupt header, not a picture.
M.MAX_SIDE = 2 ^ 31 - 1

--- `{ format, width, height, orientation }` for `head`, or nil and why.
--- `width`/`height` are nil for the formats whose size comes from their
--- conversion (HEIC, AVIF); `orientation` is 1 unless EXIF says otherwise.
--- @param head string
--- @return table|nil, string|nil
function M.dimensions(head)
  local format = M.identify(head)
  if not format then return nil, "not an image this viewer knows" end
  local reader = READERS[format]
  if not reader then return { format = format, orientation = 1 } end
  local found, reason = reader(head)
  if not found then return nil, reason end
  if found.width == 0 or found.height == 0 then return nil, "empty image (0 pixels)" end
  if found.width > M.MAX_SIDE or found.height > M.MAX_SIDE then return nil, "corrupt size" end
  found.format = format
  found.orientation = found.orientation or 1
  return found
end

return M
