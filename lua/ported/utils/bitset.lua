--- A set of small integers, held as bits in a row of words.
---
--- Written for one job: a dependency graph's adjacency matrix, where every
--- row is a set of node indices and the hot operation is "fold row k into
--- row i". As a table of booleans that is one Lua table index per element;
--- as bits it is one `bor` per thirty-two of them, which is what turns
--- Warshall's O(n³) transitive closure into O(n³/32).
---
--- Indices are one-based, matching the rest of Lua, and an index outside the
--- set is ignored rather than an error — a graph routine asking about a node
--- that is not there should get "no" and carry on.
---
--- The words live in a `uint32_t[]`
--- ───────────────────────────────
--- A set is `{ size, count, words }`: how many bits it holds, how many words
--- that takes, and the words themselves as one LuaJIT FFI array. They were a
--- Lua table, written one word at a time, and that is what `bitset.new`
--- cost: a four-thousand-rule Makefile builds four thousand rows of a
--- hundred and twenty-five words each, which is half a million table stores
--- per keystroke, and the profile put a quarter of the whole analysis in
--- those two lines. `ffi.new` of an array is one zeroed allocation.
---
--- `copy` is a `memcpy` for the same reason, and the fold in
--- `utils/digraph.lua` reads and writes the words directly rather than
--- through a table's array part.
---
--- One hazard comes with the change, and it is in `union`. The words are
--- *unsigned* and `bit.bor` returns a *signed* 32-bit result, so a word of
--- all ones reads back as 4294967295 where `bor` produced -1. Comparing
--- those two to answer "did this change" says yes forever, and Warshall
--- would never reach its fixed point. So the comparison is made after the
--- store, against what the array holds, and there is a test for a full word.
local bit = require("bit")
local ffi = require("ffi")

local band, bor, bnot, lshift, rshift = bit.band, bit.bor, bit.bnot, bit.lshift, bit.rshift

local M = {}

--- Bits per word. LuaJIT's bit library is 32-bit: `bor`, `band` and friends
--- take and return signed 32-bit integers, so a word holds exactly 32 bits
--- and bit 32 is the sign bit. Every operation here is bitwise for that
--- reason — a comparison against a word would get the sign wrong.
M.WORD = 32

--- Resolved once, so `ffi.new` does not parse a declaration per set.
local WORDS = ffi.typeof("uint32_t[?]")
local WORD_BYTES = ffi.sizeof("uint32_t")

-- ---------------------------------------------------------------------------
-- Which bit is this
-- ---------------------------------------------------------------------------

--- How many zeros below the lowest set bit of `single` — which must have
--- exactly one bit set, as `band(x, -x)` produces.
---
--- A binary search over the width: each test halves what is left, so it is
--- five tests whatever the answer, where this was shifting the bit down one
--- place at a time until it reached one — up to thirty-one turns of a loop
--- per member, and 15% of analysing a four-thousand-rule Makefile once the
--- rest of this module stopped being the cost.
---
--- **The trick this is not.** The usual answer is a de Bruijn sequence: one
--- multiply, one shift, one lookup, constant time. It cannot be done here.
--- Multiplying a 32-bit pattern by a 32-bit constant needs the low 32 bits
--- of a 64-bit product, and Lua's numbers are doubles — the product of 2^27
--- and the sequence is 1.7e16, past 2^53, so the bits the answer is made of
--- are the bits the double has already dropped. It was written, and
--- `test/bitset_spec.lua` failed at bit 24 with an answer of 25: two
--- exponents had rounded to the same five bits and one overwrote the other
--- in the table. The FFI could multiply this exactly in a `uint32_t`, at the
--- cost of boxing a cdata per member in the loop this exists to speed up.
---
--- `trailing_zeros_naive` is the shift loop, kept as what this is checked
--- against: the spec walks every bit of every word, every pair of bits in a
--- word, and a full word in order, because a count of trailing zeros that is
--- wrong for one position in thirty-two is worse than the loop.
--- @param single number  a power of two, as a 32-bit pattern
--- @return number  0..31
local function trailing_zeros(single)
  local offset = 0
  local probe = single
  -- Each test asks "is the bit in the top half of what is left"; a logical
  -- shift, so bit 32 — the sign bit — moves down like any other.
  if band(probe, 0x0000FFFF) == 0 then
    probe = rshift(probe, 16)
    offset = 16
  end
  if band(probe, 0x000000FF) == 0 then
    probe = rshift(probe, 8)
    offset = offset + 8
  end
  if band(probe, 0x0000000F) == 0 then
    probe = rshift(probe, 4)
    offset = offset + 4
  end
  if band(probe, 0x00000003) == 0 then
    probe = rshift(probe, 2)
    offset = offset + 2
  end
  if band(probe, 0x00000001) == 0 then offset = offset + 1 end
  return offset
end

--- The same answer, shifted down one place at a time. Kept as the reference.
--- @param single number
--- @return number
function M.trailing_zeros_naive(single)
  local offset = 0
  local probe = single
  while probe ~= 1 do
    probe = rshift(probe, 1)
    offset = offset + 1
    if offset >= 31 then break end
  end
  return offset
end

M.trailing_zeros = trailing_zeros

--- How many words a set of `size` bits needs.
--- @param size number
--- @return number
function M.words(size)
  size = math.max(0, math.floor(tonumber(size) or 0))
  return math.ceil(size / M.WORD)
end

--- An empty set with room for `size` members.
---
--- `ffi.new` of an array is zero-filled, which is the empty set, so there is
--- no loop here at all.
--- @param size number
--- @return table  { size, count, words }
function M.new(size)
  size = math.max(0, math.floor(tonumber(size) or 0))
  local count = M.words(size)
  return { size = size, count = count, words = ffi.new(WORDS, count) }
end

--- Where a one-based index lives: which word, and which bit of it. Both
--- halves are returned together, or neither is. The word is zero-based,
--- because the array is.
--- @return integer|nil word
--- @return integer|nil mask
local function locate(set, index)
  if type(index) ~= "number" or index < 1 or index > set.size then return nil, nil end
  local zero_based = index - 1
  -- Division and modulo by a power of two are a shift and a mask.
  return rshift(zero_based, 5), lshift(1, band(zero_based, 31))
end

--- Add `index` to the set.
function M.set(target, index)
  local word, mask = locate(target, index)
  if not word or not mask then return end
  target.words[word] = bor(target.words[word], mask)
end

--- Remove `index` from the set.
function M.clear(target, index)
  local word, mask = locate(target, index)
  if not word or not mask then return end
  target.words[word] = band(target.words[word], bnot(mask))
end

--- True when `index` is in the set.
--- @return boolean
function M.test(target, index)
  local word, mask = locate(target, index)
  if not word or not mask then return false end
  return band(target.words[word], mask) ~= 0
end

--- Fold `other` into `target`, returning whether anything changed.
---
--- The return value is what lets Warshall stop early: a pass that adds no
--- edges has reached the fixed point, and every later pass would too.
---
--- Only the words both sets have are read. A word `other` does not have
--- contributes nothing, which is what a routine folding a row of one matrix
--- into a row of a wider one relies on — and with the words in a C array it
--- is also the difference between that and a read past the end of it.
--- @return boolean  true when target gained a member
function M.union(target, other)
  local changed = false
  local words, source = target.words, other.words
  local shared = (target.count < other.count and target.count or other.count) - 1

  for word = 0, shared do
    local before = words[word]
    words[word] = bor(before, source[word])
    -- Compared after the store, against what the array holds: `bor` answers
    -- in the signed domain and the array keeps the unsigned one, so a full
    -- word would otherwise read as having changed every time.
    if words[word] ~= before then changed = true end
  end
  return changed
end

--- A separate set with the same members.
function M.copy(source)
  local set = M.new(source.size)
  ffi.copy(set.words, source.words, source.count * WORD_BYTES)
  return set
end

--- How many bits of one 32-bit word are set, signed or unsigned.
---
--- Kernighan's population count: `n & (n - 1)` clears the lowest set bit, so
--- the loop turns once per set bit rather than once per bit. A sparse word —
--- which a dependency graph's rows and a flag mask mostly are — costs almost
--- nothing. The one copy: the logic minimiser, the task matcher, the theme
--- and task flags and `count` all ask it.
--- @param word number
--- @return number
local function popcount(word)
  local total = 0
  while word ~= 0 do
    word = band(word, word - 1)
    total = total + 1
  end
  return total
end
M.popcount = popcount

--- How many members the set has.
--- @return number
function M.count(target)
  local total = 0
  local words = target.words
  for word = 0, target.count - 1 do
    total = total + popcount(words[word])
  end
  return total
end

--- Iterate the members in ascending order.
---
--- Walks word by word and, within a word, clears the lowest set bit each
--- time rather than testing all thirty-two, for the same reason `count`
--- does: the rows are sparse.
--- @return function
function M.each(target)
  local words = target.words
  local last = target.count - 1
  local word = 0
  local remaining = last >= 0 and words[0] or 0

  return function()
    while true do
      if remaining ~= 0 then
        -- The lowest set bit, and how far up it is.
        local lowest = band(remaining, -remaining)
        remaining = band(remaining, remaining - 1)

        return word * M.WORD + trailing_zeros(lowest) + 1
      end

      word = word + 1
      if word > last then return nil end
      remaining = words[word]
    end
  end
end

return M
