--- The slice of ASN.1 DER an X.509 certificate is made of: tag, length,
--- content. Not a general decoder — indefinite lengths (BER), tag numbers
--- above 30 and lengths wider than four bytes do not occur in a certificate,
--- and are refused rather than guessed at.
---
--- Positions are one-based string indices. Every function returns an error as
--- a second value instead of raising, so a truncated or hostile file is a
--- message and not a stack trace.
local bit = require("bit")

local M = {}

local CLASSES = { [0] = "universal", "application", "context", "private" }

--- Read the element starting at `pos`.
--- @param data string
--- @param pos integer
--- @return table|nil node  { tag, class, number, constructed, header, start, stop, next }
--- @return string|nil error
function M.read(data, pos)
  local tag = data:byte(pos)
  if not tag then return nil, "unexpected end of data" end
  if bit.band(tag, 0x1f) == 0x1f then return nil, "high tag numbers are not supported" end

  local first = data:byte(pos + 1)
  if not first then return nil, "missing length" end

  local length, start = first, pos + 2
  if first >= 0x80 then
    local width = first - 0x80
    if width == 0 then return nil, "indefinite length (BER, not DER)" end
    if width > 4 then return nil, "length wider than four bytes" end
    length = 0
    for offset = 1, width do
      local byte = data:byte(pos + 1 + offset)
      if not byte then return nil, "truncated length" end
      length = length * 256 + byte
    end
    start = pos + 2 + width
  end

  local stop = start + length - 1
  if stop > #data then return nil, "content runs past the end of the data" end

  return {
    tag = tag,
    class = CLASSES[bit.rshift(tag, 6)],
    number = bit.band(tag, 0x1f),
    constructed = bit.band(tag, 0x20) ~= 0,
    header = pos,
    start = start,
    stop = stop,
    next = stop + 1,
  }
end

--- The elements directly inside a constructed one.
--- @return table[]|nil children, string|nil error
function M.children(data, node)
  local out, pos = {}, node.start
  while pos <= node.stop do
    local child, err = M.read(data, pos)
    if not child then return nil, err end
    if child.stop > node.stop then return nil, "element overruns its parent" end
    out[#out + 1] = child
    pos = child.next
  end
  return out
end

--- The content bytes of an element.
function M.content(data, node) return data:sub(node.start, node.stop) end

--- The whole element, tag and length included — what a name is compared by.
function M.raw(data, node) return data:sub(node.header, node.stop) end

--- An OBJECT IDENTIFIER's content as dotted decimal.
--- @param content string
--- @return string
function M.oid(content)
  local arcs, value = {}, 0
  for index = 1, #content do
    local byte = content:byte(index)
    value = value * 128 + bit.band(byte, 0x7f)
    if byte < 0x80 then
      if #arcs == 0 then
        -- The first sub-identifier packs two arcs: 40 * first + second.
        local first = math.min(math.floor(value / 40), 2)
        arcs[1], arcs[2] = first, value - 40 * first
      else
        arcs[#arcs + 1] = value
      end
      value = 0
    end
  end
  return table.concat(arcs, ".")
end

--- A non-negative INTEGER's content as a number. Fine for a path length; not
--- for a serial number, which can exceed what a double holds.
--- @param content string
--- @return number
function M.integer(content)
  local value = 0
  for index = 1, #content do value = value * 256 + content:byte(index) end
  return value
end

--- A BIT STRING's content as its bytes and how many bits at the end are padding.
--- @param content string
--- @return string bits, integer unused
function M.bit_string(content) return content:sub(2), content:byte(1) or 0 end

return M
