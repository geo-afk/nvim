--- Colour for the rows on screen.
---
--- The first painter coloured every line of a log once, with an extmark per
--- part, when the file was read. Three walls came with that, all measured
--- (plan/log-rendering.md): a million lines took 0.9 s and 650 MB of marks,
--- so it stopped at twenty thousand; a line written after the file was read
--- stayed grey; and a log that was not *named* like one was never coloured.
---
--- This paints from inside the redraw instead. One decoration provider,
--- asked by Neovim for the rows it is about to draw, answers with marks that
--- live for that one redraw. The cost is the window's height, not the
--- file's length (0.34 ms a full redraw at 100k lines and at 1M), and a line
--- written a moment ago is coloured the moment it is drawn, because there is
--- nothing stored to fall behind.
---
--- What it paints comes from `log.index`, kept in step with the buffer here.
--- A small log is read before `attach` returns. A large one is read in
--- slices of a few milliseconds, the rows painted as they arrive, so opening
--- a million-line log never holds the editor for the second its reading
--- takes. An append is read as an append; anything else is read again.
---
--- Shell: everything that decides anything is in `log.index`, `log.format`
--- and `log.level`.
local format = require("ported.log.format")
local index = require("ported.log.index")
local level = require("ported.log.level")
local tokens = require("ported.log.tokens")

local M = {}

M.namespace = vim.api.nvim_create_namespace("LogProvider")

--- Lines read before `attach` returns. Below this a log is coloured on the
--- first screen with no reading in the background at all.
M.FIRST = 5000

--- Lines read between looks at the clock while reading in slices.
M.STEP = 1000

--- How long one slice may hold the editor, in milliseconds. Two frames at
--- the slowest refresh anyone uses; well inside the stall watchdog's floor.
M.SLICE_MS = 8

--- How long the editor is left idle between slices, in milliseconds.
---
--- Not zero, and it was: Neovim draws the screen and reads the keyboard
--- only when its event queue runs dry, and a slice that queued the next at
--- once kept it from ever running dry. Measured in the full configuration
--- on a million-line log: thirteen redraws, all of them *after* the 1.35 s
--- of reading — the file being opened did not appear until it had been
--- read, which is the stall the slices were there to remove.
M.YIELD_MS = 2

--- buffer -> index state, for every buffer being coloured.
local attached = {}

--- buffer -> true while reading in slices is under way.
local reading = {}

local function buffer_of(buffer)
  -- 0 is "the current buffer" to every API, and a different key from the
  -- number a redraw asks about.
  if buffer == 0 then return vim.api.nvim_get_current_buf() end
  return buffer
end

-- ---------------------------------------------------------------------------
-- The colour of a line
-- ---------------------------------------------------------------------------

--- The levels whose lines are drawn quiet: the normal running of a program.
--- Only their level word keeps its colour; the line recedes, so that what
--- is *not* normal — a warning, an error — is the only bright thing on the
--- screen. (Airbus's "dark cockpit": a light that is on means act.)
local QUIET = {
  [level.INFO] = true,
  [level.NOTICE] = true,
}

--- The group a whole line wears.
--- @param one number  the line's level
--- @param tail boolean  the line continues the record above
--- @return string
function M.line_group(one, tail)
  if tail then return "LogContinuation" end
  if QUIET[one] then return "LogQuiet" end
  return require("ported.log").GROUPS[one]
end

--- The group each `log.tokens` kind is painted in.
M.TOKEN_GROUPS = {
  number = "LogNumber",
  duration = "LogDuration",
  size = "LogSize",
  id = "LogId",
  url = "LogUrl",
  path = "LogPath",
  string = "LogString",
  key = "LogKey",
  ip = "LogIp",
  constant = "LogConstant",
  method = "LogMethod",
  status_ok = "LogStatusOk",
  status_redirect = "LogStatusRedirect",
  status_client = "LogStatusClient",
  status_server = "LogStatusServer",
}
local TOKEN_GROUPS = M.TOKEN_GROUPS

--- Levels painted one colour from end to end.
local PROBLEM = { [level.WARN] = true, [level.ERROR] = true, [level.FATAL] = true }

local EMPTY = {}

local parts_of

--- Does `span` overlap any of `spans`? A token never paints over the frame
--- of a line — the timestamp's digits are a timestamp, not numbers.
local function overlaps(spans, span)
  for _, other in ipairs(spans) do
    if span.from < other.to and other.from < span.to then return true end
  end
  return false
end

-- ---------------------------------------------------------------------------
-- Painting
-- ---------------------------------------------------------------------------

--- How many lines' parts are remembered per buffer before starting over.
--- A few screens: a redraw asks again for rows it drew a moment ago (the
--- cursor moved, the window scrolled one line), and those are what this is
--- for. Bounded, because the lines of a million-line log are not.
M.PARTS_KEPT = 1024

--- The frame (`format.spans`) and the facts (`log.tokens`) of a line, read
--- once per line text and format. Keyed by the text rather than the row, so
--- an edit above a row — which moves rows, not text — cannot serve a stale
--- answer, and a log that repeats itself is read once.
parts_of = function(state, line, tail)
  local cache = state.parts
  if not cache or state.parts_format ~= state.format or state.parts_count >= M.PARTS_KEPT then
    cache = { [true] = {}, [false] = {} }
    state.parts, state.parts_format, state.parts_count = cache, state.format, 0
  end
  local kept = cache[tail][line]
  if kept then return kept end
  kept = {
    -- The index keeps a number per row, not the row's parts.
    frame = tail and EMPTY or format.spans(format.parse_line(line, state.format)),
    tokens = tokens.spans(line),
  }
  cache[tail][line] = kept
  state.parts_count = state.parts_count + 1
  return kept
end

--- Paint rows `top` to `bottom` (0-based, end-exclusive) of `buffer`, read
--- through `state`.
---
--- `ephemeral` marks are what a redraw wants, and only a redraw accepts
--- them; outside one (a spec, a benchmark) the same marks are made to last.
--- @param buffer number
--- @param namespace number
--- @param state table   a `log.index`
--- @param top number
--- @param bottom number
--- @param ephemeral boolean|nil
function M.paint_rows(buffer, namespace, state, top, bottom, ephemeral)
  bottom = math.min(bottom, index.count(state))
  if bottom <= top then return end
  local groups = require("ported.log").GROUPS
  local lines = vim.api.nvim_buf_get_lines(buffer, top, bottom, false)
  local set = vim.api.nvim_buf_set_extmark

  for offset, line in ipairs(lines) do
    local row = top + offset - 1
    local number = row + 1
    if line ~= "" then
      local one = index.level(state, number) or level.UNKNOWN
      local tail = format.has(index.flags(state, number), format.CONTINUATION)
      set(buffer, namespace, row, 0, {
        end_row = row, end_col = #line, hl_group = M.line_group(one, tail),
        ephemeral = ephemeral, strict = false,
      })
      local parts = parts_of(state, line, tail)
      local frame = parts.frame
      -- What the message says, painted as what it is — except on a warning
      -- or an error, which is one colour from end to end: the alarm is the
      -- line, and a red line with blue numbers in it is a quieter alarm.
      if tail or not PROBLEM[one] then
        for _, span in ipairs(parts.tokens) do
          if not overlaps(frame, span) then
            set(buffer, namespace, row, span.from, {
              end_row = row, end_col = span.to, hl_group = TOKEN_GROUPS[span.kind] or "LogMessage",
              ephemeral = ephemeral, strict = false,
            })
          end
        end
      end
      for _, span in ipairs(frame) do
        local group = span.kind == "timestamp" and "LogTimestamp"
          or span.kind == "source" and "LogSource"
          or groups[one]
        set(buffer, namespace, row, span.from, {
          end_row = row, end_col = span.to, hl_group = group, ephemeral = ephemeral, strict = false,
        })
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- The mark beside a problem
-- ---------------------------------------------------------------------------

--- Levels that earn a mark beside the line: colour alone is never the only
--- thing saying a line is a problem.
---
--- Not a sign on the extmark. Measured in a real terminal (G2 spike): a
--- `sign_text` on a mark made during the redraw is never drawn, with
--- 'signcolumn' at `auto` *or* `yes` — the column is laid out before the
--- rows are. The editor's own status column asks `M.signs_over` for the rows
--- it draws instead, which costs the window's height, as the colour does.
local SIGNS = {
  [level.WARN] = "severity.warn",
  [level.ERROR] = "severity.error",
  [level.FATAL] = "severity.error",
}

--- Above a diagnostic's sign (10): in a log the level is the fact.
M.SIGN_PRIORITY = 12

local sign_text = {}
local function glyph_of(one)
  local name = SIGNS[one]
  if not name then return nil end
  if sign_text[name] == nil then
    local glyph = require("ported.ui.glyphs").get(name)
    sign_text[name] = glyph ~= "" and glyph or (one == level.WARN and "!" or "x")
  end
  return sign_text[name]
end

--- The mark beside row `number` (1-based) of a coloured buffer, if it is a
--- problem: the glyph and the group to draw it in.
--- @param buffer number
--- @param number number
--- @return string|nil glyph, string|nil group
function M.sign(buffer, number)
  local state = attached[buffer_of(buffer)]
  local one = state and index.level(state, number)
  if not one or format.has(index.flags(state, number), format.CONTINUATION) then return nil end
  local glyph = glyph_of(one)
  if not glyph then return nil end
  return glyph, require("ported.log").GROUPS[one]
end

--- The marks between two rows, the way the status column gathers signs:
--- zero-based rows, `bottom` included, bucketed by row. Nil when the buffer
--- is not coloured, so the column pays one table lookup for every other.
--- @param buffer number
--- @param top number
--- @param bottom number
--- @return table<number, {text:string, group:string, priority:number}[]>|nil
function M.signs_over(buffer, top, bottom)
  local state = attached[buffer_of(buffer)]
  if not state then return nil end
  local by_row = {}
  for _, number in ipairs(index.problems_between(state, top + 1, bottom + 1)) do
    local glyph, group = M.sign(buffer, number)
    if glyph then by_row[number - 1] = { { text = glyph, group = group, priority = M.SIGN_PRIORITY } } end
  end
  return by_row
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

local function redraw(buffer)
  -- Rows painted from what has been read so far: the windows showing them
  -- draw again with what has been read now.
  if #vim.fn.win_findbuf(buffer) > 0 then
    pcall(vim.api.nvim__redraw, { buf = buffer, valid = false })
  end
end

--- Redraw only the windows whose screen holds a row from `first` to `last`
--- (1-based). `nvim__redraw` draws there and then, and a slice that asked
--- for it every time paid for a whole screen per slice — 138 of them for a
--- million lines, while the reader looked at the first screenful the whole
--- time, which was read before `attach` returned.
local function redraw_rows(buffer, first, last)
  for _, window in ipairs(vim.fn.win_findbuf(buffer)) do
    local info = vim.fn.getwininfo(window)[1]
    if info and info.topline <= last and info.botline >= first then
      pcall(vim.api.nvim__redraw, { win = window, valid = false })
    end
  end
end

--- Read up to `limit` more lines of `buffer` into `state`, or until the
--- clock says the slice is over. True when the index has caught up.
local function read_some(buffer, state, limit, deadline)
  local total = vim.api.nvim_buf_line_count(buffer)
  local stop = math.min(total, index.count(state) + limit)
  while index.count(state) < stop do
    local from = index.count(state)
    index.append(state, vim.api.nvim_buf_get_lines(buffer, from, math.min(stop, from + M.STEP), false))
    if deadline and vim.uv.hrtime() > deadline then break end
  end
  return index.count(state) >= total
end

--- Read the rest of `buffer` in slices, painting as it goes.
local function read_on(buffer)
  if reading[buffer] then return end
  reading[buffer] = true
  local function slice()
    local state = attached[buffer]
    if not state or not vim.api.nvim_buf_is_valid(buffer) then
      reading[buffer] = nil
      return
    end
    local deadline = vim.uv.hrtime() + M.SLICE_MS * 1e6
    local first = index.count(state) + 1
    local caught_up = read_some(buffer, state, math.huge, deadline)
    redraw_rows(buffer, first, index.count(state))
    if caught_up then
      reading[buffer] = nil
    else
      -- A timer with a gap rather than `vim.schedule`: the typeahead and
      -- the screen get their turn between slices (see `M.YIELD_MS`).
      vim.defer_fn(slice, M.YIELD_MS)
    end
  end
  vim.defer_fn(slice, 0)
end

--- Read `buffer` from the top again: an edit, a delete, a reload.
local function reread(buffer, state)
  index.reset(state)
  if read_some(buffer, state, M.FIRST) then
    redraw(buffer)
  else
    read_on(buffer)
  end
end

--- One listener per attach, bound to that attach's index: a buffer detached
--- and attached again before it next changes would otherwise have two
--- listeners, and every line appended would be read twice.
local function on_lines_for(mine)
  return function(_, buffer, _, first, last, new_last)
    local state = attached[buffer]
    if state ~= mine then return true end -- detached or replaced: stop listening
    return M._on_lines(state, buffer, first, last, new_last)
  end
end

function M._on_lines(state, buffer, first, last, new_last)
  local read = index.count(state)
  if reading[buffer] and first >= read then
    -- Past what has been read: the reading gets there on its own.
    return
  end
  -- An append: nothing replaced, and it starts where the index ends.
  if first == last and first == read and new_last > first then
    if new_last - first > M.FIRST then
      read_on(buffer) -- a paste of a whole log is read like opening one
    else
      index.append(state, vim.api.nvim_buf_get_lines(buffer, first, new_last, false))
    end
    return
  end
  -- Not inside `on_lines`: the buffer is still being changed.
  vim.schedule(function()
    if attached[buffer] == state and vim.api.nvim_buf_is_valid(buffer) then reread(buffer, state) end
  end)
end

-- ---------------------------------------------------------------------------
-- The provider
-- ---------------------------------------------------------------------------

local enabled = false

--- Register the one decoration provider. Idempotent.
function M.enable()
  if enabled then return end
  enabled = true
  vim.api.nvim_set_decoration_provider(M.namespace, {
    on_win = function(_, _, buffer)
      return attached[buffer] ~= nil
    end,
    on_range = function(_, _, buffer, begin_row, begin_col, end_row, end_col)
      local state = attached[buffer]
      if not state then return false end
      -- A range that starts inside a row is the rest of a row whose start
      -- was already painted in this redraw.
      local top = begin_col > 0 and begin_row + 1 or begin_row
      local bottom = end_col > 0 and end_row + 1 or end_row
      M.paint_rows(buffer, M.namespace, state, top, bottom, true)
    end,
  })
end

--- Start colouring `buffer`. Reads up to `M.FIRST` lines now and the rest
--- in slices; follows it from here on.
--- @param buffer number
--- @param opts table|nil  { format = name }
--- @return table  the buffer's index
function M.attach(buffer, opts)
  buffer = buffer_of(buffer)
  if attached[buffer] then return attached[buffer] end
  local state = index.new(opts)
  attached[buffer] = state
  vim.api.nvim_buf_attach(buffer, false, {
    on_lines = on_lines_for(state),
    on_reload = function()
      if attached[buffer] == state then reread(buffer, state) end
    end,
    on_detach = function()
      if attached[buffer] == state then attached[buffer], reading[buffer] = nil, nil end
    end,
  })
  if not read_some(buffer, state, M.FIRST) then read_on(buffer) end
  M.enable()
  return state
end

--- Stop colouring `buffer`.
--- @param buffer number
function M.detach(buffer)
  buffer = buffer_of(buffer)
  attached[buffer] = nil
  reading[buffer] = nil
  redraw(buffer)
end

--- @param buffer number
--- @return table|nil
function M.state(buffer)
  return attached[buffer_of(buffer)]
end

--- Is `buffer` still being read in slices?
--- @param buffer number
--- @return boolean
function M.reading(buffer)
  return reading[buffer_of(buffer)] == true
end

return M
