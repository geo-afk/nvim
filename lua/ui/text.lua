--- Measuring and fitting text in terminal cells.
---
--- Every box, table and aligned column in this configuration rests on one
--- question: how many cells does this string occupy? `#s` answers a different
--- question — how many bytes — and the two diverge the moment anyone types an
--- accent, an arrow, a CJK character or an icon. A box drawn with byte counts
--- is a box with a crooked right edge.
---
--- So the unit here is the display cell, and every operation that fits text
--- into a field measures in cells: truncation stops on a character boundary,
--- padding counts what is actually visible, and a two-cell glyph is never cut
--- in half.
local bit = require('bit')

local M = {}

--- Alignment modes. Single bits so a component can carry an alignment
--- alongside other layout flags in one integer.
M.LEFT = 0x1
M.CENTER = 0x2
M.RIGHT = 0x4

-- ---------------------------------------------------------------------------
-- UTF-8 decoding
-- ---------------------------------------------------------------------------

--- Decode the codepoint starting at byte `index`, returning it and the index
--- just past it. Malformed bytes advance by one so this can never loop.
local function decode(s, index)
  local byte = s:byte(index)
  if not byte then return nil, index end

  local length, codepoint
  if byte < 0x80 then
    return byte, index + 1
  elseif byte >= 0xf0 then
    length, codepoint = 4, bit.band(byte, 0x07)
  elseif byte >= 0xe0 then
    length, codepoint = 3, bit.band(byte, 0x0f)
  elseif byte >= 0xc0 then
    length, codepoint = 2, bit.band(byte, 0x1f)
  else
    return byte, index + 1 -- stray continuation byte
  end

  for offset = 1, length - 1 do
    local continuation = s:byte(index + offset)
    if not continuation or bit.band(continuation, 0xc0) ~= 0x80 then
      return byte, index + 1 -- truncated sequence
    end
    codepoint = bit.bor(bit.lshift(codepoint, 6), bit.band(continuation, 0x3f))
  end
  return codepoint, index + length
end

-- ---------------------------------------------------------------------------
-- Cell width of a codepoint
-- ---------------------------------------------------------------------------

--- Ranges that occupy two cells: East Asian Wide and Fullwidth, plus the emoji
--- blocks a terminal renders double-width.
local WIDE = {
  { 0x1100, 0x115f }, -- Hangul Jamo
  -- Emoji that live in the BMP rather than the astral planes. These are easy
  -- to miss precisely because they look like ordinary symbols in a table of
  -- ranges, and they are exactly the ones a status line uses.
  { 0x231a, 0x231b }, { 0x23e9, 0x23ec }, { 0x23f0, 0x23f0 }, { 0x23f3, 0x23f3 },
  { 0x25fd, 0x25fe }, { 0x2614, 0x2615 }, { 0x2648, 0x2653 }, { 0x267f, 0x267f },
  { 0x2693, 0x2693 }, { 0x26a1, 0x26a1 }, { 0x26aa, 0x26ab }, { 0x26bd, 0x26be },
  { 0x26c4, 0x26c5 }, { 0x26ce, 0x26ce }, { 0x26d4, 0x26d4 }, { 0x26ea, 0x26ea },
  { 0x26f2, 0x26f3 }, { 0x26f5, 0x26f5 }, { 0x26fa, 0x26fa }, { 0x26fd, 0x26fd },
  { 0x2705, 0x2705 }, { 0x270a, 0x270b }, { 0x2728, 0x2728 }, { 0x274c, 0x274c },
  { 0x274e, 0x274e }, { 0x2753, 0x2755 }, { 0x2757, 0x2757 }, { 0x2795, 0x2797 },
  { 0x27b0, 0x27b0 }, { 0x27bf, 0x27bf }, { 0x2b1b, 0x2b1c }, { 0x2b50, 0x2b50 },
  { 0x2b55, 0x2b55 },
  { 0x2e80, 0x303e }, -- CJK radicals, Kangxi, CJK symbols
  { 0x3041, 0x33ff }, -- Hiragana through CJK compatibility
  { 0x3400, 0x4dbf }, -- CJK extension A
  { 0x4e00, 0x9fff }, -- CJK unified ideographs
  { 0xa000, 0xa4cf }, -- Yi
  { 0xac00, 0xd7a3 }, -- Hangul syllables
  { 0xf900, 0xfaff }, -- CJK compatibility ideographs
  { 0xfe10, 0xfe19 }, -- vertical forms
  { 0xfe30, 0xfe6b }, -- CJK compatibility forms
  { 0xff01, 0xff60 }, -- fullwidth forms
  { 0xffe0, 0xffe6 }, -- fullwidth signs
  { 0x1f004, 0x1f9ff }, -- emoji and pictographs
  { 0x20000, 0x3fffd }, -- CJK extensions B and beyond
}

--- Ranges that occupy no cell of their own: combining marks and variation
--- selectors attach to the character before them.
local ZERO = {
  { 0x0300, 0x036f }, -- combining diacritical marks
  { 0x0483, 0x0489 },
  { 0x0591, 0x05bd },
  { 0x0610, 0x061a },
  { 0x064b, 0x065f },
  { 0x0670, 0x0670 },
  { 0x06d6, 0x06dc },
  { 0x0e31, 0x0e31 },
  { 0x0e34, 0x0e3a },
  { 0x1ab0, 0x1aff },
  { 0x1dc0, 0x1dff },
  { 0x200b, 0x200f }, -- zero-width space through directional marks
  { 0x20d0, 0x20f0 }, -- combining marks for symbols
  { 0xfe00, 0xfe0f }, -- variation selectors
  { 0xfe20, 0xfe2f },
  { 0xfeff, 0xfeff }, -- byte order mark
}

local function in_ranges(codepoint, ranges)
  -- Binary search: the tables are sorted and this runs per character on every
  -- rendered line.
  local low, high = 1, #ranges
  while low <= high do
    local middle = bit.rshift(low + high, 1)
    local range = ranges[middle]
    if codepoint < range[1] then
      high = middle - 1
    elseif codepoint > range[2] then
      low = middle + 1
    else
      return true
    end
  end
  return false
end

--- Cells occupied by one codepoint: 0, 1 or 2.
function M.char_width(codepoint)
  if codepoint < 32 or (codepoint >= 0x7f and codepoint < 0xa0) then return 0 end
  if codepoint < 0x300 then return 1 end -- the common case, decided early
  if in_ranges(codepoint, ZERO) then return 0 end
  if in_ranges(codepoint, WIDE) then return 2 end
  return 1
end

--- What a character the editor cannot draw in its own cell becomes.
M.UNPRINTABLE = '?'

-- ---------------------------------------------------------------------------
-- Measurement
-- ---------------------------------------------------------------------------

--- Cells occupied by a string.
---
--- No short cut for plain ASCII: a `find` with a byte class is one LuaJIT
--- does not compile, and measured 2026-11-26 it made drawing the Docker
--- panel's 1,000 containers 3.7 ms slower, where this loop compiles.
function M.width(value)
  if value == nil then return 0 end
  local s = tostring(value)
  local total, index = 0, 1
  while index <= #s do
    local codepoint, next_index = decode(s, index)
    if not codepoint then break end
    total = total + M.char_width(codepoint)
    index = next_index
  end
  return total
end

--- A string as a buffer can actually draw it.
---
--- `width` measures a control character as nought cells, because that is what
--- it occupies; the *editor* draws it as `^[`, `<85>` or a tab stop — two to
--- eight cells. The two answers only have to agree about strings that come
--- from outside, and in this configuration exactly one does: a filename. A
--- filename on Unix may hold any byte but `/` and NUL, so a file called
--- `a<tab>b.lua` made the file tree's rows six cells wider than the panel
--- they were fitted to, and one called `a<newline>b.lua` could not be put in
--- a buffer at all — `nvim_buf_set_lines` refuses a newline, which took the
--- whole sidebar down rather than one row of it.
---
--- So each of them becomes one cell that says "not a character you can see".
--- `?` rather than a glyph, because this is the bottom of the interface and
--- has no tier to pick from — and because a name is being reported, not
--- decorated.
---
--- What is replaced is the C0 controls, DEL, the C1 controls, and the
--- zero-width *format* characters. What is not is a **combining mark**, which
--- `char_width` also measures as nought and which the editor draws as part of
--- the character before it: `e` followed by U+0301 is one cell and correct,
--- where U+200B is six cells of `<200b>`. They are the same number here and
--- very different things on screen.
---
--- Four substitutions rather than a decode loop, because this runs per row of
--- every drawing of a directory: the C0 set is one byte each, and the other
--- three are the UTF-8 spellings of their ranges.
--- @param value string|number|nil
--- @return string
function M._printable_naive(value)
  local s = tostring(value or '')
  -- C0 and DEL: one byte each, so the substitution cannot move a byte offset.
  s = s:gsub('[%z\1-\31\127]', M.UNPRINTABLE)
  -- C1 (U+0080–U+009F), U+200B–U+200F, U+FEFF.
  s = s:gsub('\194[\128-\159]', M.UNPRINTABLE)
  s = s:gsub('\226\128[\139-\143]', M.UNPRINTABLE)
  s = s:gsub('\239\187\191', M.UNPRINTABLE)
  return s
end

--- A string as a buffer can actually draw it (see `_printable_naive`, the
--- reference). One scan for any byte that could start a replacement — a
--- control, DEL, or the lead byte of C1 (\194), U+200B–F (\226) or U+FEFF
--- (\239) — and a string with none is returned as it is, which is nearly
--- every name drawn. Profiled 2026-11-26: the Docker panel's 1,000
--- containers spent 15% of their drawing in the four substitutions.
--- @param value string|number|nil
--- @return string
function M.printable(value)
  local s = tostring(value or '')
  if not s:find('[%z\1-\31\127\194\226\239]') then return s end
  return M._printable_naive(s)
end

--- Every character of `s` as { byte_start, byte_stop, width }. The basis for
--- any operation that has to cut on a character boundary.
---
--- Exported because that is not only this file's business: `ui.prompt` moves
--- a cursor over a line being typed, and a cursor that moves by bytes walks
--- into the middle of an accent.
function M.characters(s)
  local list, index = {}, 1
  while index <= #s do
    local codepoint, next_index = decode(s, index)
    if not codepoint then break end
    list[#list + 1] = { index, next_index - 1, M.char_width(codepoint) }
    index = next_index
  end
  return list
end

-- ---------------------------------------------------------------------------
-- Fitting
-- ---------------------------------------------------------------------------

--- The longest prefix of `s` that fits in `cells`, and its actual width. Stops
--- before a wide character rather than splitting it, so the result can measure
--- one cell short of the limit.
local function take(s, cells)
  local used, stop = 0, 0
  for _, char in ipairs(M.characters(s)) do
    if used + char[3] > cells then break end
    used = used + char[3]
    stop = char[2]
  end
  return s:sub(1, stop), used
end

--- Cut `s` to at most `cells`, marking the cut with an ellipsis. The result
--- always measures exactly `cells` when truncation happened, padded if a wide
--- character left a gap.
function M.truncate(s, cells, ellipsis)
  s = tostring(s or '')
  cells = math.floor(tonumber(cells) or 0)
  if cells <= 0 then return '' end
  if M.width(s) <= cells then return s end

  ellipsis = ellipsis == nil and '…' or tostring(ellipsis)
  local marker_width = M.width(ellipsis)
  if marker_width >= cells then return M.pad_right(take(s, cells), cells) end

  local kept, used = take(s, cells - marker_width)
  return M.pad_right(kept .. ellipsis, cells, ' ', used + marker_width)
end

--- An ellipsis with text right after it. The blank is part of it: some fonts
--- (Zed Mono) draw the three dots two cells wide, over whatever is in the
--- second. `truncate` needs none, what follows its result being a gap.
local ELLIPSIS = '… '

--- Cut `s` to at most `cells` by taking out its middle: `penpot-… frontend-1`.
---
--- For names that share a start and differ at the end — containers of one
--- project, files of one series — where `truncate` would leave every row
--- reading the same. The end gets the larger share, being the part that
--- tells them apart. Never wider than `cells`; not padded.
--- @param s string
--- @param cells integer
--- @return string
function M.elide_middle(s, cells)
  s = tostring(s or '')
  cells = math.floor(tonumber(cells) or 0)
  if M.width(s) <= cells then return s end
  local marker = M.width(ELLIPSIS)
  if cells <= marker + 1 then return (take(s, math.max(0, cells))) end
  local room = cells - marker
  local tail_cells = math.ceil(room * 0.6)
  local head = take(s, room - tail_cells)
  local chars, used, start = M.characters(s), 0, #s + 1
  for index = #chars, 1, -1 do
    if used + chars[index][3] > room - M.width(head) then break end
    used = used + chars[index][3]
    start = chars[index][1]
  end
  return head .. ELLIPSIS .. s:sub(start)
end

--- A path cut to at most `cells` from its *start*, at a directory, marked
--- with `… /`: `… /lua/vim/lsp/protocol.lua`.
---
--- `truncate` cuts at the end, and the end of a path is the file — the part
--- that says where. A path whose last part alone does not fit is returned
--- whole, for the caller's own `truncate` to cut: there is no directory to
--- cut at that keeps the name.
--- @param path string
--- @param cells integer
--- @return string
function M.elide_path(path, cells)
  path = tostring(path or '')
  if M.width(path) <= cells then return path end
  local marker = ELLIPSIS .. '/'
  local room = cells - M.width(marker)
  local from = 1
  while true do
    local slash = path:find('/', from, true)
    if not slash then return path end
    local tail = path:sub(slash + 1)
    if tail ~= '' and M.width(tail) <= room then return marker .. tail end
    from = slash + 1
  end
end

--- Extend `s` on the right until it measures `cells`.
--- `known_width` skips a re-measure when the caller already has it.
function M.pad_right(s, cells, fill, known_width)
  s = tostring(s or '')
  local missing = (math.floor(tonumber(cells) or 0)) - (known_width or M.width(s))
  if missing <= 0 then return s end
  return s .. M.repeat_to(fill or ' ', missing)
end

--- Extend `s` on the left until it measures `cells`.
function M.pad_left(s, cells, fill, known_width)
  s = tostring(s or '')
  local missing = (math.floor(tonumber(cells) or 0)) - (known_width or M.width(s))
  if missing <= 0 then return s end
  return M.repeat_to(fill or ' ', missing) .. s
end

--- Place `s` in a field of `cells`, truncating if it does not fit. An odd
--- remainder when centring goes to the right, so a column of centred labels
--- stays visually anchored.
function M.align(s, cells, mode, fill)
  s = tostring(s or '')
  cells = math.floor(tonumber(cells) or 0)
  local width = M.width(s)
  if width > cells then return M.truncate(s, cells) end

  local slack = cells - width
  if mode == M.RIGHT then
    return M.pad_left(s, cells, fill, width)
  elseif mode == M.CENTER then
    local left = math.floor(slack / 2)
    return M.repeat_to(fill or ' ', left) .. s .. M.repeat_to(fill or ' ', slack - left)
  end
  return M.pad_right(s, cells, fill, width)
end

--- Repeat `pattern` until it measures exactly `cells`, cutting mid-pattern if
--- it does not divide evenly. An empty pattern falls back to spaces.
function M.repeat_to(pattern, cells)
  cells = math.floor(tonumber(cells) or 0)
  -- `cells >= 1` rather than `cells > 0`, and written this way round on
  -- purpose: it is false for NaN too, where `cells <= 0` was true for
  -- neither and let it through. An infinite width is the one that mattered —
  -- a rule asked to fill a window whose width came back as `math.huge` filled
  -- it for ever, a `:rep` the editor never came back from.
  if not (cells >= 1) or cells == math.huge then return '' end
  pattern = tostring(pattern or '')
  if pattern == '' then return (' '):rep(cells) end

  local unit = M.width(pattern)
  if unit == 0 then return (' '):rep(cells) end
  if unit == 1 and #pattern == 1 then return pattern:rep(cells) end

  local built, width = {}, 0
  while width + unit <= cells do
    built[#built + 1] = pattern
    width = width + unit
  end
  local remainder = cells - width
  if remainder > 0 then
    local partial, partial_width = take(pattern, remainder)
    built[#built + 1] = partial
    width = width + partial_width
    if width < cells then built[#built + 1] = (' '):rep(cells - width) end
  end
  return table.concat(built)
end

-- ---------------------------------------------------------------------------
-- Wrapping
-- ---------------------------------------------------------------------------

--- Split a single paragraph to `cells`, breaking between words where possible
--- and inside a word only when it cannot fit on a line of its own.
local function wrap_paragraph(paragraph, cells, out)
  if paragraph == '' then
    out[#out + 1] = ''
    return
  end

  local line, line_width = {}, 0
  local function flush()
    if #line > 0 then
      out[#out + 1] = table.concat(line, ' ')
      line, line_width = {}, 0
    end
  end

  for word in paragraph:gmatch('%S+') do
    local word_width = M.width(word)
    if word_width > cells then
      flush()
      -- Longer than a whole line: break it across as many lines as it needs.
      local rest = word
      while M.width(rest) > cells do
        local piece = take(rest, cells)
        out[#out + 1] = piece
        rest = rest:sub(#piece + 1)
      end
      if rest ~= '' then
        line, line_width = { rest }, M.width(rest)
      end
    else
      local separator = line_width > 0 and 1 or 0
      if line_width + separator + word_width > cells then flush() end
      line[#line + 1] = word
      line_width = line_width + (#line > 1 and 1 or 0) + word_width
    end
  end
  flush()
end

--- Wrap text to `cells`, honouring the line breaks already in it.
function M.wrap(s, cells)
  s = tostring(s or '')
  cells = math.max(math.floor(tonumber(cells) or 0), 1)
  local out = {}
  local start = 1
  while true do
    local newline = s:find('\n', start, true)
    wrap_paragraph(s:sub(start, newline and newline - 1 or nil), cells, out)
    if not newline then break end
    start = newline + 1
  end
  if #out == 0 then out[1] = '' end
  return out
end

-- ---------------------------------------------------------------------------
-- Cleaning program output
-- ---------------------------------------------------------------------------

--- Remove ANSI escape sequences and resolve carriage-return rewrites.
---
--- Build tools animate progress by printing a line, a carriage return, then a
--- new line over the top. Rendered into a buffer verbatim that becomes dozens
--- of overlapping lines, so only the final state of each line is kept.
function M.strip_ansi(s)
  if s == nil then return '' end
  s = tostring(s)
  -- Most lines of most output hold no escape, return or backspace, and the
  -- six substitutions below cost the same whether or not there is anything to
  -- substitute. One search for either byte decides it: over the lines of a
  -- long build this is the difference between 17 ms and 0.2 ms.
  if not s:find('[\027\r\b]') then return s end
  -- CSI sequences (colour, cursor movement, erase) and the shorter two-byte
  -- escapes that some tools emit. Colons belong in the parameter class as well
  -- as semicolons: `38:5:196` is the ITU spelling of `38;5;196`, and a pattern
  -- that knows only one of them leaves the other on screen as text.
  -- Operating system commands first, because one ends where the next
  -- sequence's escape begins and that escape has to be left for it. The
  -- string terminator is two bytes, ESC and a backslash; a bell is one.
  s = s:gsub('\027%][^\007\027]*\027\\', '')
  s = s:gsub('\027%][^\007\027]*\007?', '')
  s = s:gsub('\027%[[%d;:?]*[a-zA-Z]', '')
  s = s:gsub('\027[()][A-Za-z0-9]', '')
  s = s:gsub('\027[=><]', '')
  -- Returns before a newline, or at the very end, end the line rather than
  -- rewriting it: a line of `\r\n` output split on its newline ends in one.
  s = s:gsub('\r+\n', '\n')
  s = s:gsub('\r+$', '')
  -- Everything before the last carriage return on a line has been overwritten.
  s = s:gsub('[^\n]*\r', '')
  return M.overstrike(s)
end

--- How many bytes the UTF-8 character led by `byte` takes. A stray
--- continuation byte is a character of its own, as Neovim shows it.
local function char_length(byte)
  if byte >= 0xF0 then return 4 end
  if byte >= 0xE0 then return 3 end
  if byte >= 0xC0 then return 2 end
  return 1
end

--- Where each character a terminal would show came from in `s`, once its
--- backspaces have been played: a list of `{ first, last }` byte ranges, in
--- the order they are shown.
---
--- A backspace moves the cursor back one character, never past the start of
--- its line, and the next character is written over whatever is there. One
--- cell per character, so a wide character is stepped over whole. `ui.ansi`
--- reads the ranges to keep each character's colour; `M.overstrike` joins
--- them.
--- @param s string
--- @return { [1]: integer, [2]: integer }[]
function M.overstrike_cells(s)
  local cells, line_start, cursor = {}, 1, 1
  local index = 1
  while index <= #s do
    local byte = s:byte(index)
    if byte == 8 then
      if cursor > line_start then cursor = cursor - 1 end
      index = index + 1
    elseif byte == 10 then
      -- The rest of the line stays as it was, wherever the cursor stopped.
      cells[#cells + 1] = { index, index }
      line_start = #cells + 1
      cursor = line_start
      index = index + 1
    else
      local last = math.min(#s, index + char_length(byte) - 1)
      cells[cursor] = { index, last }
      cursor = cursor + 1
      index = last + 1
    end
  end
  return cells
end

--- `s` with its backspaces played, as a terminal would have shown it:
--- `abc\b\bX` is `aXc`, nroff's bold `N\bN` is `N`, a spinner drawn with
--- backspaces is its last frame.
--- @param s string
--- @return string
function M.overstrike(s)
  if not s:find('\b', 1, true) then return s end
  local out = {}
  for index, cell in ipairs(M.overstrike_cells(s)) do out[index] = s:sub(cell[1], cell[2]) end
  return table.concat(out)
end

--- Replace tabs with spaces up to the next tab stop.
---
--- `from` is the display column the string starts in, and the column it ends
--- in comes back beside it. A line that arrives in pieces — one per colour a
--- program printed it in — is expanded a piece at a time, and a piece that
--- assumed it started at column zero would put every tab after the first
--- colour change on the wrong stop.
--- @param s string|nil
--- @param stop number|nil
--- @param from number|nil
--- @return string, number
function M.expand_tabs(s, stop, from)
  s = tostring(s or '')
  stop = math.max(math.floor(tonumber(stop) or 8), 1)
  local column = math.max(math.floor(tonumber(from) or 0), 0)
  if not s:find('\t', 1, true) then return s, column + M.width(s) end

  local out = {}
  for _, char in ipairs(M.characters(s)) do
    local piece = s:sub(char[1], char[2])
    if piece == '\t' then
      local gap = stop - (column % stop)
      out[#out + 1] = (' '):rep(gap)
      column = column + gap
    else
      out[#out + 1] = piece
      column = column + char[3]
    end
  end
  return table.concat(out), column
end

return M
