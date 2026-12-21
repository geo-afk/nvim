--- SHA-256, from the bit library.
---
--- A certificate is identified by the SHA-256 of its DER bytes. Neovim's own
--- `sha256()` takes a Vimscript string, which cannot carry a NUL byte, and DER
--- is made of them — so the digest is computed here. LuaJIT's `bit` is 32-bit
--- and signed, which is exactly SHA-256's word; every operation below is a
--- bitwise one for that reason, and `tobit` is what keeps an addition inside
--- the word instead of drifting into a float.
local bit = require("bit")

local band, bxor, bnot, bor = bit.band, bit.bxor, bit.bnot, bit.bor
local lshift, rshift, ror, tobit = bit.lshift, bit.rshift, bit.ror, bit.tobit

local M = {}

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
for index = 1, #K do K[index] = tobit(K[index]) end

local H0 = {
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
}

--- Fold one 64-byte block starting at `offset` into the running state `h`.
local function compress(h, data, offset, w)
  for i = 0, 15 do
    local a, b, c, d = data:byte(offset + 4 * i, offset + 4 * i + 3)
    w[i + 1] = bor(lshift(a, 24), lshift(b, 16), lshift(c, 8), d)
  end
  for i = 17, 64 do
    local x, y = w[i - 15], w[i - 2]
    local s0 = bxor(ror(x, 7), ror(x, 18), rshift(x, 3))
    local s1 = bxor(ror(y, 17), ror(y, 19), rshift(y, 10))
    w[i] = tobit(w[i - 16] + s0 + w[i - 7] + s1)
  end

  local a, b, c, d, e, f, g, hh = h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
  for i = 1, 64 do
    local s1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
    local ch = bxor(band(e, f), band(bnot(e), g))
    local t1 = tobit(hh + s1 + ch + K[i] + w[i])
    local s0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
    local maj = bxor(band(a, b), band(a, c), band(b, c))
    local t2 = tobit(s0 + maj)
    hh, g, f, e, d, c, b, a = g, f, e, tobit(d + t1), c, b, a, tobit(t1 + t2)
  end
  h[1], h[2], h[3], h[4] = tobit(h[1] + a), tobit(h[2] + b), tobit(h[3] + c), tobit(h[4] + d)
  h[5], h[6], h[7], h[8] = tobit(h[5] + e), tobit(h[6] + f), tobit(h[7] + g), tobit(h[8] + hh)
end

--- The tail of the message: what is left after the whole blocks, the 0x80
--- marker, zeros up to eight short of a block, and the length in bits.
local function tail(data, whole)
  local rest = data:sub(whole + 1)
  local bits = #data * 8
  local zeros = (55 - #rest) % 64
  return rest .. "\128" .. ("\0"):rep(zeros)
    .. string.char(0, 0, 0, 0, band(rshift(bits, 24), 255), band(rshift(bits, 16), 255),
      band(rshift(bits, 8), 255), band(bits, 255))
end

--- The 32 raw bytes of the digest.
--- @param data string  any bytes, NUL included
--- @return string
function M.digest(data)
  local h, w = { unpack(H0) }, {}
  for index = 1, 8 do h[index] = tobit(h[index]) end

  local whole = #data - #data % 64
  for offset = 1, whole, 64 do compress(h, data, offset, w) end
  local last = tail(data, whole)
  for offset = 1, #last, 64 do compress(h, last, offset, w) end

  local out = {}
  for index = 1, 8 do
    local word = h[index]
    out[index] = string.char(band(rshift(word, 24), 255), band(rshift(word, 16), 255),
      band(rshift(word, 8), 255), band(word, 255))
  end
  return table.concat(out)
end

--- The digest as 64 lowercase hex digits.
--- @param data string
--- @return string
function M.hex(data)
  return (M.digest(data):gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end

return M
