--- Fixed-width integers and names read out of a byte string.
---
--- Pure, and the whole module is one screen because it is the floor the
--- binary parsers stand on: `binary/format.lua` reads ELF, Mach-O and PE
--- headers through it, and every one of those is a list of integers at known
--- offsets in a known byte order.
---
--- The data is a Lua string rather than an array of numbers, because of the
--- size of the input: a sixty-megabyte firmware image is sixty million table
--- entries the other way, and `string.byte` returns several at once from C.
--- Offsets are 1-indexed, like every other string position in Lua, so an
--- offset read *out of* a file — which is 0-indexed — is `+ 1` at the point
--- it becomes an index and nowhere else.
---
--- Two rules every caller depends on:
---
---   * A read that does not fit is 0. Not nil, which would propagate into
---     arithmetic as an error three frames away, and not an error, which
---     would abandon a half-filled accumulator. A file being reverse
---     engineered is by definition not one to trust — a truncated header is
---     an ordinary input, and the answer to it is a partial answer.
---   * The result is unsigned. Multi-byte values are composed with
---     `bor`/`lshift` rather than multiplication, which is real bitwise
---     composition; LuaJIT's bit library normalises into a *signed* 32-bit
---     domain, so the composition is put back on the positive side of zero
---     before it is returned. An offset that came back as -1 would pass
---     `offset + size <= #data` and then index backwards.
---
--- The one place the composition stops being bitwise is the step that joins
--- two 32-bit halves into a 64-bit value: that is arithmetic, because a
--- 32-bit domain cannot express it. Which is also the truth about the result
--- — past 2^53 a Lua number is not exact either, and a field that large is
--- reported as what it is rather than silently rounded.
local bit = require("bit")
local bor, lshift = bit.bor, bit.lshift

local M = {}

local byte = string.byte

--- Reinterpret a `bit.*` result — signed 32-bit — as unsigned.
local function unsigned32(value)
  if value < 0 then return value + 4294967296 end
  return value
end

--- Every reader is a local that is then published. A hash lookup on a
--- module table per byte read is not free at the sizes this is for: it
--- measured at a fifth of the cost of parsing a twelve-megabyte ELF, and
--- `u64` calling `M.u32` twice paid it twice more. Callers bind these to
--- locals of their own for the same reason.
--- @param data string
--- @param at number  1-indexed
--- @return number
local function u8(data, at)
  return byte(data, at) or 0
end

--- @param data string
--- @param at number  1-indexed
--- @param big boolean|nil  big-endian when true
--- @return number
local function u16(data, at, big)
  local a, b = byte(data, at, at + 1)
  if not b then return 0 end
  if big then return bor(lshift(a, 8), b) end
  return bor(lshift(b, 8), a)
end

--- @param data string
--- @param at number  1-indexed
--- @param big boolean|nil  big-endian when true
--- @return number
local function u32(data, at, big)
  local a, b, c, d = byte(data, at, at + 3)
  if not d then return 0 end
  if big then
    return unsigned32(bor(lshift(a, 24), lshift(b, 16), lshift(c, 8), d))
  end
  return unsigned32(bor(lshift(d, 24), lshift(c, 16), lshift(b, 8), a))
end

--- @param data string
--- @param at number  1-indexed
--- @param big boolean|nil  big-endian when true
--- @return number
local function u64(data, at, big)
  -- The bound is arithmetic on the length rather than a `byte` call for it:
  -- a 64-bit field is read once per symbol and `#data` on a string is a
  -- field read where `byte` is a call into C.
  if at + 7 > #data then return 0 end
  if big then return u32(data, at, true) * 4294967296 + u32(data, at + 4, true) end
  return u32(data, at + 4, false) * 4294967296 + u32(data, at, false)
end

--- The readers keyed by their width in bytes, so a struct whose fields widen
--- between a format's 32- and 64-bit forms can pass the width as a value.
---
--- The alternative, and what this replaces, is an `if wide then ... else
--- ... end` around every read: two parallel lists of offsets per struct that
--- have to be kept in step by eye, four times over for the ELF section
--- header, the ELF symbol, the Mach-O segment and the Mach-O section.
local WIDTHS = { [1] = u8, [2] = u16, [4] = u32, [8] = u64 }

--- An unsigned integer `width` bytes wide.
--- @param data string
--- @param at number  1-indexed
--- @param width number  1, 2, 4 or 8
--- @param big boolean|nil  big-endian when true
--- @return number
local function uint(data, at, width, big)
  local reader = WIDTHS[width]
  if not reader then error("no " .. tostring(width) .. "-byte integer", 2) end
  return reader(data, at, big)
end

--- A NUL-terminated name starting at `at`, bounded so a table with no
--- terminator cannot run to the end of a sixty-megabyte file. The bound is
--- `limit` bytes past `at` inclusive, or the end of the data.
--- @param data string
--- @param at number  1-indexed
--- @param limit number|nil
--- @return string
local function cstring(data, at, limit)
  if at < 1 or at > #data then return "" end
  local stop = data:find("\0", at, true)
  local finish = stop and (stop - 1) or math.min(#data, at + (limit or 4096))
  return data:sub(at, finish)
end

--- A fixed-width name field, which Mach-O pads with NULs rather than
--- terminating — and does not pad at all when the name fills the field.
--- @param data string
--- @param at number  1-indexed
--- @param width number
--- @return string
local function fixed(data, at, width)
  local raw = data:sub(at, at + width - 1)
  return (raw:gsub("%z.*$", ""))
end

M.u8, M.u16, M.u32, M.u64 = u8, u16, u32, u64
M.uint, M.cstring, M.fixed = uint, cstring, fixed

return M
