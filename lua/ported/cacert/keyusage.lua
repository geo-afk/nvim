--- X.509 KeyUsage as an integer bitmask. Bit n is the n-th flag of
--- RFC 5280 §4.2.1.3, so a mask is the same number whichever side reads it.
local bit = require("bit")

local M = {}

M.DIGITAL_SIGNATURE = 1
M.NON_REPUDIATION = 2
M.KEY_ENCIPHERMENT = 4
M.DATA_ENCIPHERMENT = 8
M.KEY_AGREEMENT = 16
M.KEY_CERT_SIGN = 32
M.CRL_SIGN = 64
M.ENCIPHER_ONLY = 128
M.DECIPHER_ONLY = 256
--- No extension means no restriction.
M.ALL = 511

local NAMES = {
  "digitalSignature", "nonRepudiation", "keyEncipherment", "dataEncipherment", "keyAgreement",
  "keyCertSign", "cRLSign", "encipherOnly", "decipherOnly",
}

function M.has(mask, flag) return bit.band(mask, flag) ~= 0 end

function M.has_all(mask, flags) return bit.band(mask, flags) == flags end

--- The names of the flags set in `mask`, in RFC order.
--- @return string[]
function M.names(mask)
  local out = {}
  for index, name in ipairs(NAMES) do
    if bit.band(mask, bit.lshift(1, index - 1)) ~= 0 then out[#out + 1] = name end
  end
  return out
end

--- A DER BIT STRING numbers its bits from the *top* of the first byte, so
--- flag i is bit (7 - i % 8) of byte i // 8; bits past the end are padding.
--- @param bits string
--- @param unused integer
--- @return integer
function M.from_bit_string(bits, unused)
  local total = #bits * 8 - unused
  local mask = 0
  for flag = 0, math.min(total, #NAMES) - 1 do
    local byte = bits:byte(math.floor(flag / 8) + 1)
    if bit.band(byte, bit.rshift(0x80, flag % 8)) ~= 0 then mask = bit.bor(mask, bit.lshift(1, flag)) end
  end
  return mask
end

return M
