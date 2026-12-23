--- Fuzzy matching: does this candidate contain the query, and how well.
---
--- Every picker in this configuration currently shows a static list. The thing
--- that turns a list into a finder is a scoring function — and the difference
--- between a good one and a bad one is entirely in which of two matches it
--- ranks higher, not in whether it matches at all.
---
--- The score rewards the things that make a match feel intentional:
--- consecutive characters, matches at the start of a word or after a path
--- separator, and an early first match. It penalises distance, so `abc`
--- prefers `abc.lua` to `a/b/c.lua`. Ties break toward the shorter candidate,
--- because when two files both match equally the shorter name is almost always
--- the one being looked for.
local M = {}

--- What each signal is worth. Consecutive is the largest because a run of
--- adjacent characters is the strongest evidence that the query was typed
--- with this candidate in mind.
M.BONUS = {
  consecutive = 12,
  word_start = 10, -- after a separator: /, _, -, ., space
  -- A hit in the last path segment. What gets typed in a file finder is the
  -- name of the file, so `lua/ui/canvas.lua` has to win "canvas" against
  -- `lua/canvas_helpers/other.lua` — and every other signal disagrees, since
  -- the directory match is both earlier and in a shorter candidate.
  filename = 14,
  camel = 8, -- a capital following a lower-case letter
  -- Added to word_start rather than used instead of it: position one is the
  -- start of a word *and* the start of the candidate, so it must score at
  -- least as well as a word start anywhere else. Awarding only this made
  -- `my_test.lua` outrank `test_helper.lua` for "test".
  first_char = 6,
  exact_case = 2,
}

M.PENALTY = {
  gap = 2, -- per character skipped between matches
  leading = 1, -- per character before the first match
  max_gap = 20, -- a gap never costs more than this
}

--- The bytes that end a word, as a set indexed by byte rather than by
--- character. Every lookup in `score` is `SEPARATORS[string.byte(…)]`, and a
--- byte key means the lookup needs no one-character string to index with.
local SEPARATORS = {}
for _, character in ipairs({ "/", "\\", "_", "-", ".", " " }) do
  SEPARATORS[character:byte()] = true
end

local SLASH, BACKSLASH = ("/"):byte(), ("\\"):byte()
local UPPER_A, UPPER_Z = ("A"):byte(), ("Z"):byte()
local LOWER_A, LOWER_Z = ("a"):byte(), ("z"):byte()

local byte, min = string.byte, math.min

--- `byte` lowercased, for ASCII, and untouched for everything else.
---
--- `string.lower` would do this and is what this used to call — but it
--- returns a *new string*, and on a list the size of a manual that is the
--- whole cost of the search. Scoring 33,000 candidates against `mal` spent
--- 162 ms, and almost none of it was comparing anything: it was allocating
--- one lowercase copy of every candidate and then collecting it again. The
--- same scan over bytes costs 4 ms.
---
--- Only A-Z moves, which is the rule `string.lower` follows in the C locale
--- and the rule `core.manpath` already folds man page names by. A byte above
--- 127 is a fragment of a UTF-8 sequence and has no case to fold; leaving it
--- alone is what `%u` and `%l` did with it too.
local function fold(b)
  if b >= UPPER_A and b <= UPPER_Z then return b + 32 end
  return b
end

--- Score a candidate against a query.
---
--- Returns the score and the byte positions that matched, or nil when the
--- query is not a subsequence of the candidate. An empty query matches
--- everything at zero, which is what makes an unfiltered list the same code
--- path as a filtered one.
---
--- Allocation-free apart from the position list: no lowercase copy of the
--- candidate, no one-character string per comparison, and no pattern match
--- to classify a character. That is not a micro-optimisation — it is the
--- difference between a finder that keeps up with typing over this machine's
--- 21,000 man pages and one that lags a tenth of a second behind every
--- keystroke. `test_scoring_matches_the_obvious_implementation` holds the
--- result to what the obvious spelling would have returned.
---
--- Left in one piece, and the comments inside it say which parts were
--- *taken out* of functions to get here: the boundary bonus used to be one,
--- and the last separator used to be found before the match loop rather than
--- after it. Both are reached once per matched byte over tens of thousands
--- of candidates per keystroke, so splitting them back out would undo a
--- measurement rather than clarify a procedure.
function M.score(candidate, query)
  candidate = tostring(candidate or "")
  query = tostring(query or "")
  if query == "" then return 0, {} end

  local length, wanted_length = #candidate, #query
  if wanted_length > length then return nil end

  local score, positions = 0, {}
  local cursor = 1
  local previous_index = nil

  for position = 1, wanted_length do
    local query_byte = byte(query, position)
    local target = fold(query_byte)

    local index = nil
    for at = cursor, length do
      if fold(byte(candidate, at)) == target then
        index = at
        break
      end
    end
    if not index then return nil end

    if previous_index and index == previous_index + 1 then
      score = score + M.BONUS.consecutive
    else
      local gap = previous_index and (index - previous_index - 1) or (index - 1)
      local penalty = previous_index and M.PENALTY.gap or M.PENALTY.leading
      score = score - min(gap, M.PENALTY.max_gap) * penalty
    end

    -- The boundary bonus, inlined. It was a function taking the candidate
    -- and an index and cutting two one-character strings out of it to ask
    -- `%u` and `%l` about them; here the byte is already in hand.
    local hit = byte(candidate, index)
    if index == 1 then
      score = score + M.BONUS.word_start + M.BONUS.first_char
    else
      local previous = byte(candidate, index - 1)
      if SEPARATORS[previous] then
        score = score + M.BONUS.word_start
      elseif hit >= UPPER_A and hit <= UPPER_Z and previous >= LOWER_A and previous <= LOWER_Z then
        score = score + M.BONUS.camel
      end
    end

    if hit == query_byte then score = score + M.BONUS.exact_case end

    positions[#positions + 1] = index
    previous_index = index
    cursor = index + 1
  end

  -- Where the match begins matters as much as how it matches: a hit inside the
  -- filename is what was almost certainly being looked for, and a hit inside a
  -- directory name almost certainly was not.
  --
  -- Found by walking back from the end rather than by `(".*()[/\\]")` over a
  -- lowercase copy, and found *here* rather than before the match loop,
  -- because most candidates never reach this line: on this machine's manual
  -- a three-letter query rejects sixteen of every twenty-one, and a reject
  -- has no first position for this to be compared with.
  local last_separator = nil
  for index = length, 1, -1 do
    local b = byte(candidate, index)
    if b == SLASH or b == BACKSLASH then
      last_separator = index
      break
    end
  end

  if not last_separator or positions[1] > last_separator then
    score = score + M.BONUS.filename
  end

  -- Of two candidates matching equally well, the shorter one is almost always
  -- the one being looked for: `init.lua` over `plugins/lsp/init.lua`.
  score = score - length * 0.01
  return score, positions
end

--- True when the query matches at all.
function M.matches(candidate, query)
  return M.score(candidate, query) ~= nil
end

--- Rank a list against a query, best first.
---
--- `key` reads the string to match from an item; without it the items are
--- taken to be strings. Each result carries the score and the matched
--- positions, so a caller can highlight exactly what the query hit.
function M.filter(items, query, key)
  key = key or function(item) return item end

  local scored = {}
  for index, item in ipairs(items or {}) do
    local score, positions = M.score(key(item), query)
    if score then
      scored[#scored + 1] = { item = item, score = score, positions = positions, index = index }
    end
  end

  table.sort(scored, function(left, right)
    if left.score ~= right.score then return left.score > right.score end
    -- Original order decides a genuine tie, so a list does not reshuffle
    -- itself between keystrokes that change nothing.
    return left.index < right.index
  end)
  return scored
end

--- Turn matched positions into canvas segments, so the part of a row the query
--- hit is visible rather than merely implied by its rank.
---
--- Walks the *runs* rather than the characters. A row is two or three runs —
--- some unmatched text, the hit, the rest — and the previous version
--- rebuilt it a character at a time, cutting a one-byte string out of the
--- candidate for each and concatenating them back at every boundary. Over a
--- narrowed list of eight thousand man pages that was 800,000 slices to
--- produce 54,000 segments. `sub` from one boundary to the next produces the
--- same strings in one call each.
function M.segments(candidate, positions, group, match_group)
  candidate = tostring(candidate or "")
  if not positions or #positions == 0 then
    return { { candidate, group } }
  end

  local length = #candidate
  local segments = {}
  local cursor = 1

  local index = 1
  while index <= #positions do
    local first = positions[index]
    -- Positions are byte offsets into `candidate` and strictly increasing,
    -- but they were measured against a label that may since have been
    -- truncated to fit a column. One past the end is therefore possible, and
    -- so is every position after it; this is where that stops rather than
    -- emitting an empty tail.
    if first > length then break end

    if first < cursor then
      -- Already inside the run just emitted. Strictly increasing positions
      -- never produce this; the character-walk this replaced collapsed a
      -- repeat because it asked a set, and that is kept.
      index = index + 1
    else
      -- How far the run of hits reaches. Consecutive positions are one
      -- segment, which is also why a consecutive match reads as a single
      -- highlight rather than as a row of lit characters.
      local last = first
      index = index + 1
      while index <= #positions do
        local at = positions[index]
        if at <= last then
          index = index + 1
        elseif at == last + 1 and at <= length then
          last = at
          index = index + 1
        else
          break
        end
      end

      if first > cursor then
        segments[#segments + 1] = { candidate:sub(cursor, first - 1), group }
      end
      segments[#segments + 1] = { candidate:sub(first, last), match_group }
      cursor = last + 1
    end
  end

  if cursor <= length then
    segments[#segments + 1] = { candidate:sub(cursor), group }
  end
  return segments
end

return M
