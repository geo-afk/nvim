--- Interface as data: components build rows, one pass turns rows into lines.
---
--- A component here is a pure function returning a list of rows, and a row is a
--- list of segments — a piece of text and the highlight group it wears. Nothing
--- touches a buffer, so a panel can be built, tested and diffed without an
--- editor anywhere near it.
---
--- The part worth being careful about is the seam between the two ways of
--- measuring a string. Layout is done in display cells, because that is what
--- the reader sees; highlights are emitted in bytes, because that is what
--- Neovim's extmark API takes. Getting that backwards puts every highlight in
--- the wrong place the moment a line contains an icon, and it is the single
--- most common way a hand-rolled panel goes wrong. Segments exist so the
--- conversion happens exactly once, here.
local geometry = require('ported.ui.geometry')
local glyphs = require('ported.ui.glyphs')
local text = require('ported.ui.text')

local M = {}

--- Default border glyphs: top-left, top, top-right, right, bottom-right,
--- bottom, bottom-left, left — `ui.glyphs`', so a terminal with no box
--- characters gets `+-|` instead of eight replacement boxes around every
--- panel. A function rather than a constant because the tier is a fact about
--- the terminal and this module is required long before the terminal has
--- been asked anything; `frame` calls it when it draws.
function M.border()
  return glyphs.border()
end

-- ---------------------------------------------------------------------------
-- Rows
-- ---------------------------------------------------------------------------

--- A row. Accepts a plain string (optionally with one highlight group for the
--- whole line) or a list of { text, group } segments.
function M.row(content, group)
  if type(content) == 'string' or type(content) == 'number' then
    return { { tostring(content), group } }
  end

  local segments = {}
  for _, segment in ipairs(content or {}) do
    segments[#segments + 1] = { tostring(segment[1] or segment.text or ''), segment[2] or segment.hl }
  end
  return segments
end

--- An empty row.
function M.blank()
  return {}
end

--- A horizontal rule of exactly `width` cells.
function M.rule(width, char, group)
  return { { text.repeat_to(char or glyphs.get('meter.rule'), width), group } }
end

--- A row of cells, each fitted to its own column width. Alignments and
--- highlight groups are optional and positional.
function M.columns(cells, widths, aligns, groups)
  local segments = {}
  for index, cell in ipairs(cells or {}) do
    local width = (widths or {})[index] or text.width(cell)
    segments[#segments + 1] = {
      text.align(tostring(cell), width, (aligns or {})[index] or text.LEFT),
      (groups or {})[index],
    }
  end
  return segments
end

-- ---------------------------------------------------------------------------
-- Composition
-- ---------------------------------------------------------------------------

--- Join several row lists into one, in order.
M.concat = require("ported.core.fn").concat

--- A label/value row, the unit most status panels are made of: the label
--- muted and padded to `width` cells (16), the value in `group` (UiText),
--- and no value as a dash.
--- @param label string
--- @param value any
--- @param group string|nil
--- @param width integer|nil
function M.field(label, value, group, width)
  return M.row({
    { text.pad_right(label, width or 16), "UiMuted" },
    { tostring(value == nil and "—" or value), group or "UiText" },
  })
end

--- Indent every row by `left` cells (and optionally pad the right). Highlight
--- offsets move with their text because the indent is a segment of its own.
function M.pad(rows, left, right)
  left = math.max(0, math.floor(tonumber(left) or 0))
  right = math.max(0, math.floor(tonumber(right) or 0))

  local out = {}
  for index, row in ipairs(rows) do
    local padded = {}
    if left > 0 then padded[1] = { (' '):rep(left) } end
    for _, segment in ipairs(row) do padded[#padded + 1] = segment end
    if right > 0 then padded[#padded + 1] = { (' '):rep(right) } end
    out[index] = padded
  end
  return out
end

--- The display width of a row.
local function row_width(row)
  local total = 0
  for _, segment in ipairs(row) do total = total + text.width(segment[1]) end
  return total
end

--- Fit a row to exactly `width` cells, truncating or padding as needed.
--- Exported because it is the cheapest way for a component to *guarantee* it
--- never overflows its panel, rather than arriving at that by arithmetic in
--- every section and getting one of them wrong.
function M.fit(row, width)
  local used, out = 0, {}
  for _, segment in ipairs(row) do
    local remaining = width - used
    if remaining <= 0 then break end
    local piece = segment[1]
    local piece_width = text.width(piece)
    if piece_width > remaining then
      -- The tier's own ellipsis: `…` is not ascii.
      piece = text.truncate(piece, remaining, glyphs.get('mark.ellipsis'))
      piece_width = remaining
    end
    out[#out + 1] = { piece, segment[2] }
    used = used + piece_width
  end
  if used < width then out[#out + 1] = { (' '):rep(width - used) } end
  return out
end

--- Fold a row that does not fit into as many rows of exactly `width` as it
--- takes, cutting on character boundaries and keeping every segment's group.
---
--- The counterpart to `fit`, and the choice between them is a judgement about
--- what the text *is*. A title, a path, a command line: `fit`, because the
--- beginning of it identifies it and the panel has one line to spend. A
--- response body or a log line: `fold`, because the part that falls off the
--- right is the part being read.
---
--- `indent` insets every row after the first, which is what `'showbreak'` does
--- in an editor and the only thing that makes a fold legible: a continuation
--- starting in column one reads as a line of its own. An indent that would
--- leave no room is ignored rather than honoured, because honouring it folds
--- forever.
---
--- `opts.words` breaks at the last space that fits rather than at the last
--- character, for prose: a log message folded mid-word reads as two words
--- that are not there. A word wider than a whole row — a qualified class, a
--- path — is broken after its last dot or slash that fits, and only cut
--- where it has none, because the alternative is losing it.
--- @param row table  a row of segments
--- @param width number
--- @param indent number|nil  cells to inset every row but the first
--- @param opts table|nil  { words: boolean }
--- @return table[] # rows, each exactly `width` cells
function M.fold(row, width, indent, opts)
  width = math.max(1, math.floor(tonumber(width) or 1))
  indent = math.max(0, math.floor(tonumber(indent) or 0))
  -- Half the width at most: an indent wider than the room it leaves makes no
  -- progress per row, and the fold would never reach the end of the text.
  if indent >= width then indent = math.floor(width / 2) end
  if opts and opts.words then return M.fold_words(row, width, indent) end

  local rows, current, used = {}, {}, 0

  local function flush()
    rows[#rows + 1] = M.fit(current, width)
    -- `used` counts the indent, so the indent is spent once per row rather
    -- than subtracted from the width in two places.
    current, used = { { (' '):rep(indent) } }, indent
  end

  for _, segment in ipairs(row or {}) do
    local piece, group = tostring(segment[1] or ''), segment[2]
    for _, char in ipairs(text.characters(piece)) do
      -- A wide character at the right-hand edge goes to the next row whole:
      -- split down the middle it is two halves of a byte sequence, which is
      -- not text and which `nvim_buf_set_lines` is right to refuse.
      --
      -- `used > indent` is the invariant that every row makes progress. It
      -- only bites where a single character is wider than the row itself —
      -- a one-cell panel — and without it that row would be emitted empty
      -- and the fold would be one row longer than it has text for.
      if used + char[3] > width and used > indent then flush() end
      -- One segment per run of one group rather than one per character: the
      -- marks are emitted from the segments, and a thousand marks on a line
      -- is a thousand extmarks for one colour.
      local last = current[#current]
      if last and last[2] == group then
        last[1] = last[1] .. piece:sub(char[1], char[2])
      else
        current[#current + 1] = { piece:sub(char[1], char[2]), group }
      end
      used = used + char[3]
    end
  end
  flush()
  return rows
end

--- `fold`, breaking at spaces. Called through `fold(…, { words = true })`,
--- which has already settled the width and the indent.
---
--- The row is read as characters, each with its group, so that a word carried
--- to the next row keeps its colour and a break can be taken back to the last
--- space after it has been passed.
--- What a name can be broken after when there is no space to break at: the
--- separators of a qualified class, a path, a URL, a list.
local BREAKS_AFTER = { ['.'] = true, ['/'] = true, ['\\'] = true, ['$'] = true,
  [','] = true, [';'] = true, [':'] = true, ['-'] = true }

function M.fold_words(row, width, indent)
  local chars = {}
  for _, segment in ipairs(row or {}) do
    local piece, group = tostring(segment[1] or ''), segment[2]
    for _, char in ipairs(text.characters(piece)) do
      chars[#chars + 1] = { piece:sub(char[1], char[2]), group, char[3] }
    end
  end

  local rows = {}
  local function emit(list)
    local segments = {}
    for _, char in ipairs(list) do
      local last = segments[#segments]
      if last and last[2] == char[2] then
        last[1] = last[1] .. char[1]
      else
        segments[#segments + 1] = { char[1], char[2] }
      end
    end
    rows[#rows + 1] = M.fit(segments, width)
  end

  local pad = { (' '):rep(indent), nil, indent }
  local current, used, first = {}, 0, true
  local function start_row()
    current, used = {}, 0
    if not first and indent > 0 then
      current[1], used = pad, indent
    end
  end
  start_row()

  -- A while loop rather than ipairs: what a break carries to the next row is
  -- read again from where it started, not placed there whole. Placed whole,
  -- a word that fitted on the first row could be wider than a continuation,
  -- which starts after the indent — and it was emitted that wide and cut.
  local at = 1
  while at <= #chars do
    local char = chars[at]
    local floor = first and 0 or indent
    if used + char[3] > width and used > floor then
      -- Back to the last space on this row with text before it — past the
      -- indent, and not the row's first character, which would leave a row
      -- of nothing. The row ends there and the word after it starts the next.
      local text_from = (not first and indent > 0) and 2 or 1
      local space
      for index = #current, text_from + 1, -1 do
        if current[index][1] == ' ' then space = index; break end
      end
      -- No space: one name wider than the row. After its last dot or slash
      -- that fits, so `…factory.` ends a row and `Unsatisfied…` starts one,
      -- rather than wherever the edge happened to fall.
      local after = space
      if not after then
        for index = #current, text_from + 1, -1 do
          if BREAKS_AFTER[current[index][1]] then after = index; break end
        end
      end
      -- The characters after the break are the last ones read, so carrying
      -- them is stepping back over them.
      local carried = 0
      if after then
        carried = #current - after
        for index = #current, after + 1, -1 do current[index] = nil end
      end
      emit(current)
      first = false
      start_row()
      at = at - carried
      char = chars[at]
    end
    -- A space at the very start of a continuation is the break itself.
    local is_break = not first and char[1] == ' ' and used == indent
    if not is_break then
      current[#current + 1] = char
      used = used + char[3]
    end
    at = at + 1
  end
  emit(current)
  return rows
end

--- Rows at `width`, folded where `fit` would cut: a row too long for the
--- panel goes on under the start of its last column.
---
--- For a reference panel — "label  value", "key  what it does" — built at its
--- natural width and shown at the screen's. Cut, a narrow screen or a zoomed
--- terminal lost the end of every description and the end of every path,
--- which is the part of a path that says which one it is. A continuation
--- starts under the value rather than under the label, so the label column
--- still reads as a column.
---
--- Not for a list whose rows are its items: folding one row into two moves
--- every row after it, and a panel that maps a cursor line to an item would
--- jump to the wrong one.
--- @param rows table[]
--- @param width number
--- @return table[] # rows, each exactly `width` cells
function M.reflow(rows, width)
  local out = {}
  for _, row in ipairs(rows or {}) do
    local cells, last = 0, nil
    for index, segment in ipairs(row) do
      cells = cells + text.width(segment[1] or '')
      if tostring(segment[1] or ''):find('%S') then last = index end
    end
    if cells <= width or not last then
      out[#out + 1] = M.fit(row, width)
    else
      -- Before the last column is the indent; after it, the inset the row
      -- keeps from the border, which every folded row keeps too.
      local indent, inset = 0, 0
      for index = 1, last - 1 do indent = indent + text.width(row[index][1] or '') end
      for index = last + 1, #row do inset = inset + text.width(row[index][1] or '') end
      local room = width - inset - indent
      local lead = vim.list_slice(row, 1, last - 1)
      if room >= math.max(12, math.floor(width / 3)) then
        -- The last column is folded on its own and the rest of the row put
        -- in front of its first line. Folded with the row, the break fell in
        -- the padding before the value, and the label stood alone on a line.
        for index, folded in ipairs(M.fold({ row[last] }, room, 0, { words = true })) do
          local line = index == 1 and vim.list_extend(vim.list_slice(lead), folded)
            or vim.list_extend({ { (' '):rep(indent) } }, folded)
          out[#out + 1] = M.fit(line, width)
        end
      else
        -- No room beside the label — a narrow screen, a wide label column —
        -- and beside it the value came out a column of fragments. It goes
        -- under the label instead, a step in from the row's own margin.
        local margin = 0
        for _, segment in ipairs(lead) do
          if tostring(segment[1] or ''):find('%S') then break end
          margin = margin + text.width(segment[1] or '')
        end
        local hang = margin + 2
        out[#out + 1] = M.fit(lead, width)
        for _, folded in ipairs(M.fold({ row[last] }, math.max(1, width - inset - hang), 0, { words = true })) do
          out[#out + 1] = M.fit(vim.list_extend({ { (' '):rep(hang) } }, folded), width)
        end
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Quiet composition
-- ---------------------------------------------------------------------------

--- One row with something at each end: `cargo test` on the left, `failed ·
--- 4.8s` on the right, the gap between them filled with space.
---
--- The right-hand side is what a reader's eye goes to a fixed place for — a
--- status, a count, a duration — so it is never the part that shrinks. The
--- left is a command line or a title and can be any length, so it is.
--- @param left table[]|nil  segments
--- @param right table[]|nil  segments
--- @param width number
--- @param gap number|nil  least space between the two, two cells by default
--- @return table  a row
function M.spread(left, right, width, gap)
  width = math.max(0, math.floor(tonumber(width) or 0))
  gap = math.max(0, math.floor(tonumber(gap) or 2))
  local tail = M.row(right or {})
  local tail_width = row_width(tail)
  -- The gap is taken from the left's allowance rather than added afterwards:
  -- a command line truncated right up against the status reads as one word.
  local room = math.max(0, width - tail_width - gap)
  -- `fit` pads as well as truncates, so the left arrives exactly `room` wide
  -- and the space between the two sides is the padding plus the gap.
  local head = M.fit(M.row(left or {}), room)

  local out = {}
  for _, segment in ipairs(head) do out[#out + 1] = segment end
  if gap > 0 and room > 0 then out[#out + 1] = { (' '):rep(gap) } end
  for _, segment in ipairs(tail) do out[#out + 1] = segment end
  -- Every width is known by now: measuring the row again to fit it was a
  -- third of what drawing a long list cost. Only a tail wider than the row
  -- needs the cut.
  local used = room + (gap > 0 and room > 0 and gap or 0) + tail_width
  if used > width then return M.fit(out, width) end
  if used < width then out[#out + 1] = { (' '):rep(width - used) } end
  return out
end

--- Compose groups of rows with blank rows between them.
---
--- This is the house separator. A full-width rule drawn between two sections
--- is a line the reader has to look past; a blank row is the same separation
--- made of nothing, and it is what every panel here already reached for by
--- hand. A group with no rows in it contributes no gap, so a panel with no
--- output does not open with a hole where the output would have been.
--- @param groups table[]  a list of row lists
--- @param gap number|nil  blank rows between groups, one by default
--- @return table[]
function M.stack(groups, gap)
  gap = math.max(0, math.floor(tonumber(gap) or 1))
  local out = {}
  for _, rows in ipairs(groups or {}) do
    if #rows > 0 then
      if #out > 0 then
        for _ = 1, gap do out[#out + 1] = M.blank() end
      end
      for _, row in ipairs(rows) do out[#out + 1] = row end
    end
  end
  return out
end

--- The cells every body row starts with: a mark, or the space where one
--- would be.
---
--- A build log reads by its left edge — the eye runs down the gutter looking
--- for the one line that matters — which only works if the marked and the
--- unmarked rows begin in the same column.
---
--- Two cells by default, a mark and the space after it, which is what a line
--- of output wants beside its text. `gap = 0` makes it one cell, for a panel
--- that is *already* inset by a cell and can spend that one instead: the mark
--- then costs no width at all, which is the difference between a sidebar that
--- can afford to say which file you are in and one that cannot.
--- @param row table  a row
--- @param glyph string|nil  the mark, or nothing
--- @param group string|nil  the mark's highlight group
--- @param gap number|nil  cells after the mark, one by default
--- @return table
function M.gutter(row, glyph, group, gap)
  gap = math.max(0, math.floor(tonumber(gap) or 1))
  local drawn = glyph and glyph ~= ''
  local out = { { drawn and glyph or ' ', drawn and group or nil } }
  if gap > 0 then out[#out + 1] = { (' '):rep(gap) } end
  for _, segment in ipairs(row or {}) do out[#out + 1] = segment end
  return out
end

--- A proportion, as a short run of cells. Heavy for what is done, a dotted
--- line for what is not — which reads as a measurement rather than as a bar
--- drawn across the panel.
---
--- `ui.meter` holds the arithmetic now, and holds it once: this was one of
--- three bars in the configuration that each rounded differently, and the one
--- it kept — a part-cell rounded up to a whole one — drew a full bar from
--- 94% on. A panel reporting a build at 95% as a build that had finished is
--- the kind of thing a progress bar exists to not do.
---
--- Still here, and still this signature, because a row of segments is what a
--- canvas takes and `ui.meter.row` is what it is now made of.
--- @param fraction number|nil  0..1, clamped
--- @param width number
--- @param filled string|nil  highlight group for the done part
--- @param empty string|nil  highlight group for the rest
--- @return table  a row
function M.meter(fraction, width, filled, empty)
  return require('ported.ui.meter').row(fraction, width, { style = 'gauge', done = filled, todo = empty })
end

-- ---------------------------------------------------------------------------
-- Framing
-- ---------------------------------------------------------------------------

--- Wrap rows in a border box of exactly `width` cells.
--- opts: { width, edges, title, border, group, title_group, padding }
---
--- `edges` is a bitmask from ui.geometry, so a panel can have sides but no top,
--- or a rule above but nothing below, without four separate options.
function M.frame(rows, opts)
  opts = opts or {}
  local width = math.max(2, math.floor(tonumber(opts.width) or 40))
  local edges = opts.edges or geometry.ALL
  local border = opts.border or M.border()
  local group = opts.group
  local padding = opts.padding == nil and 1 or math.max(0, math.floor(opts.padding))

  local function drawn(edge) return require('bit').band(edges, edge) ~= 0 end
  local left = drawn(geometry.LEFT) and 1 or 0
  local right = drawn(geometry.RIGHT) and 1 or 0
  local inner = math.max(0, width - left - right - padding * 2)

  local out = {}

  if drawn(geometry.TOP) then
    local span = width - left - right
    local segments = {}
    if left == 1 then segments[#segments + 1] = { border[1], group } end
    if opts.title and opts.title ~= '' then
      -- The title sits in the top border, so the border either side of it has
      -- to shrink by exactly what the title takes — including its spaces.
      local label = ' ' .. text.truncate(opts.title, math.max(0, span - 4)) .. ' '
      local label_width = text.width(label)
      local lead = math.min(2, math.max(0, span - label_width))
      segments[#segments + 1] = { text.repeat_to(border[2], lead), group }
      segments[#segments + 1] = { label, opts.title_group or group }
      segments[#segments + 1] = { text.repeat_to(border[2], span - lead - label_width), group }
    else
      segments[#segments + 1] = { text.repeat_to(border[2], span), group }
    end
    if right == 1 then segments[#segments + 1] = { border[3], group } end
    out[#out + 1] = segments
  end

  for _, row in ipairs(rows) do
    local segments = {}
    if left == 1 then segments[#segments + 1] = { border[8], group } end
    if padding > 0 then segments[#segments + 1] = { (' '):rep(padding) } end
    for _, segment in ipairs(M.fit(row, inner)) do segments[#segments + 1] = segment end
    if padding > 0 then segments[#segments + 1] = { (' '):rep(padding) } end
    if right == 1 then segments[#segments + 1] = { border[4], group } end
    out[#out + 1] = segments
  end

  if drawn(geometry.BOTTOM) then
    local segments = {}
    if left == 1 then segments[#segments + 1] = { border[7], group } end
    segments[#segments + 1] = { text.repeat_to(border[6], width - left - right), group }
    if right == 1 then segments[#segments + 1] = { border[5], group } end
    out[#out + 1] = segments
  end

  return out
end

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

--- Fold rows into buffer lines plus extmark-ready highlight marks.
---
--- Marks carry byte columns, zero-based rows, and an end column exclusive of
--- the last byte — exactly the shape nvim_buf_set_extmark expects, so the
--- adapter that paints this has nothing left to calculate.
function M.render(rows)
  local lines, marks, widest = {}, {}, 0
  -- The ascii tier's punctuation (`ui.glyphs.plain`): per segment and before
  -- the marks are measured, so each mark covers the bytes actually drawn.
  local plain = glyphs.tier() == 'ascii'

  for index, row in ipairs(rows) do
    local pieces, offset = {}, 0
    for _, segment in ipairs(row) do
      local piece = segment[1] or ''
      if plain then piece = glyphs.plain(piece) end
      if segment[2] and #piece > 0 then
        marks[#marks + 1] = {
          row = index - 1,
          start_col = offset,
          end_col = offset + #piece,
          group = segment[2],
        }
      end
      pieces[#pieces + 1] = piece
      offset = offset + #piece
    end
    -- The floor under a drawing that holds a string from outside.
    -- `nvim_buf_set_lines` refuses a newline, and this is the last place
    -- before it: a filename holding one used to take a whole panel down
    -- rather than spoil one row. `ui.text.printable` is where a name is dealt
    -- with properly; one byte for one byte here, so the marks measured above
    -- are still the right byte offsets either way.
    local line = table.concat(pieces)
    if line:find('\n', 1, true) then line = line:gsub('\n', text.UNPRINTABLE) end
    lines[index] = line
    widest = math.max(widest, text.width(line))
  end

  return { lines = lines, marks = marks, width = widest, height = #lines }
end

--- The whole of a rendering, as one string, for a panel that repaints only
--- when what it would draw has changed.
---
--- The marks and not only the lines, which is the entire reason this is a
--- function rather than a `table.concat` at the point of use. A drawing is
--- the text *and* the colours over it, and the two change independently: the
--- command line comparing lines alone meant a keystroke that moved the
--- cursor without changing a character — `<Left>`, `<Home>`, a space typed
--- at the end of a line that `fit` pads to the same width anyway — produced
--- a byte-identical line, skipped the repaint, and left the drawn cursor
--- where it had been. Which looked like the editor ignoring the keystroke.
---
--- Not a hash: a collision here is a panel that stops repainting, and the
--- strings are a few hundred bytes compared once per keystroke.
---
--- @param rendered table  as `M.render` returns
--- @return string
function M.signature(rendered)
  rendered = rendered or {}
  local parts = { table.concat(rendered.lines or {}, '\n') }
  for _, mark in ipairs(rendered.marks or {}) do
    parts[#parts + 1] = table.concat({
      mark.row, mark.start_col, mark.end_col, mark.group or '',
    }, ':')
  end
  -- A separator no group name and no line can hold, so two different
  -- drawings cannot concatenate to one string.
  return table.concat(parts, '\30')
end

--- The display width of the widest row, without rendering.
function M.measure(rows)
  local widest = 0
  for _, row in ipairs(rows) do widest = math.max(widest, row_width(row)) end
  return widest, #rows
end

return M
