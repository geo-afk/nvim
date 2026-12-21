--- What a run looks like.
---
--- Pure: a run result goes in, canvas rows come out. Nothing here opens a
--- window, so the whole visual design can be tested by reading it — including
--- the part that is easiest to get wrong and hardest to notice, which is
--- whether every line actually fits the panel it will be painted into.
local ansi = require('ported.ui.ansi')
local canvas = require('ported.ui.canvas')
local format = require('ported.ui.format')
local glyphs = require('ported.ui.glyphs')
local logline = require('ported.runner.logline')
local parse = require('ported.runner.parse')
local text = require('ported.ui.text')

local M = {}

M.STATUS = {
  RUNNING = 'running',
  PASSED = 'passed',
  FAILED = 'failed',
  STOPPED = 'stopped',
}

--- The most output a panel will hold. Past this the earliest lines are dropped
--- rather than the latest: a build that printed five thousand lines is being
--- read for how it ended.
M.MAX_LINES = 500

--- How a status reads: a mark, the word for it, and the colour both wear.
---
--- It used to be a badge — the word in capitals, in reverse video, at the top
--- left. A badge is right when a status has to carry across a page of other
--- things; in a panel that exists for one run it was the loudest thing on
--- screen, saying what the colour of the mark already said. The mark is what
--- the eye reads, the word is there for anyone who wants it spelled out, and
--- both are the one colour.
---
--- The mark is named from `ui.glyphs`' status family rather than spelled, so
--- the runner, the test icons and the task board draw one glyph for one
--- outcome — and a terminal with an unpatched font draws a tick rather than a
--- replacement box.
local BADGES = {
  [M.STATUS.RUNNING] = { label = 'running', group = 'UiRunning', glyph = 'status.running' },
  [M.STATUS.PASSED] = { label = 'passed', group = 'UiSuccess', glyph = 'status.passed' },
  [M.STATUS.FAILED] = { label = 'failed', group = 'UiError', glyph = 'status.failed' },
  [M.STATUS.STOPPED] = { label = 'stopped', group = 'UiWarning', glyph = 'status.stopped' },
}

--- The mark a line of output wears in the gutter. Errors and warnings only:
--- a gutter that marks every line is a column of noise, and what it is for is
--- finding the two lines that matter in two hundred that do not.
local LEVEL_MARK = {
  [parse.LEVEL.ERROR] = 'mark.edge',
  [parse.LEVEL.WARN] = 'mark.edge',
}

local LEVEL_GROUP = {
  [parse.LEVEL.ERROR] = 'UiError',
  [parse.LEVEL.WARN] = 'UiWarning',
  [parse.LEVEL.SUCCESS] = 'UiSuccess',
  [parse.LEVEL.INFO] = 'UiInfo',
  [parse.LEVEL.PLAIN] = 'UiText',
}

--- Frames for the spinner shown while a job runs. `ui.glyphs`', which is
--- braille where braille can be drawn and `|/-\\` where it cannot.
function M.frames()
  return glyphs.frames()
end

--- The spinner frame for a tick count.
function M.spinner(tick)
  local frames = M.frames()
  return frames[(math.floor(tonumber(tick) or 0) % #frames) + 1]
end

--- The badge for a status: its mark, the word for it, and the colour both
--- wear. The mark is resolved here, where it is asked for, rather than held
--- as a string — the badge table names a glyph, and the terminal decides.
function M.badge(status)
  local badge = BADGES[status] or BADGES[M.STATUS.STOPPED]
  return { label = badge.label, group = badge.group, mark = glyphs.get(badge.glyph) }
end

--- What an exit code means. No code yet means the job is still going.
function M.status_of(exit_code)
  if exit_code == nil then return M.STATUS.RUNNING end
  return exit_code == 0 and M.STATUS.PASSED or M.STATUS.FAILED
end

--- The signals a crashing program is ended by, in words. By name rather than
--- number, because the numbers are the platform's: SIGBUS is 10 here and 7
--- on Linux.
local SIGNAL_WORDS = {
  SIGSEGV = 'segfault',
  SIGABRT = 'aborted',
  SIGBUS = 'bus error',
  SIGFPE = 'arithmetic error',
  SIGILL = 'illegal instruction',
  SIGTRAP = 'trap',
  SIGKILL = 'killed',
  SIGTERM = 'terminated',
  SIGINT = 'interrupted',
  SIGPIPE = 'broken pipe',
  SIGHUP = 'hung up',
  SIGQUIT = 'quit',
}

--- An exit code as the header says it: the number, and what ended the
--- program when a signal did.
---
--- A program a signal ended exits 128 plus the signal's number, and the shell
--- running it prints nothing about it: a C program that dereferenced a null
--- pointer said `exit 139` and nothing else.
--- @param code integer
--- @param signals table|nil  name → number; the platform's by default
--- @return string
function M.exit_label(code, signals)
  signals = signals or vim.uv.constants
  local label = 'exit ' .. tostring(code)
  local number = (tonumber(code) or 0) - 128
  for name, word in pairs(SIGNAL_WORDS) do
    if signals[name] == number then return label .. ' (' .. word .. ')' end
  end
  return label
end

--- A duration a person can read at a glance: milliseconds while it is quick,
--- seconds once it matters, minutes once it is worth complaining about.
function M.duration(milliseconds)
  local ms = math.max(0, math.floor(tonumber(milliseconds) or 0))
  if ms < 1000 then return ms .. 'ms' end
  if ms < 60000 then return ('%.1fs'):format(ms / 1000) end
  return ('%dm %02ds'):format(math.floor(ms / 60000), math.floor(ms % 60000 / 1000))
end

-- ---------------------------------------------------------------------------
-- Sections
-- ---------------------------------------------------------------------------

--- The most cells the run directory may take in the title. Cut from the
--- front past this: the end of a path says where, the start says which disk.
M.TITLE_PATH = 40

--- The panel's name, and where the run happened.
---
--- Where it ran is chrome rather than content: it qualifies the panel the way
--- a title does, and it used to spend a whole row of output saying so.
--- @param run table
--- @return string  for ui.window's title
function M.title(run)
  return require('ported.ui.title')('runner', format.short_path((run or {}).cwd, nil, M.TITLE_PATH))
end

-- ---------------------------------------------------------------------------
-- The command as a reader sees it
-- ---------------------------------------------------------------------------

--- A word that reads the same quoted or not.
local function plain(word)
  return word ~= '' and word:match('^[%w%._/%-+=:,@%%~]+$') ~= nil
end

--- POSIX single quotes, in the `'\''` form the runner itself writes.
local function quoted(word)
  if plain(word) then return word end
  return require("ported.utils.shell").single(word)
end

--- The single-quoted shell words in `command`: where each starts and stops,
--- what it says, and whether it is the program a pipeline segment runs.
---
--- Only whole words: `'a'b` is left alone, because what it means depends on
--- the unquoted half and a display form is no place to be clever about it.
local function quoted_words(command)
  local words, at = {}, 1
  while true do
    local start = command:find("'", at, true)
    if not start then break end
    local before = command:sub(1, start - 1)
    local value, cursor, ok = {}, start, true
    while true do
      local close = command:find("'", cursor + 1, true)
      if not close then ok = false; break end
      value[#value + 1] = command:sub(cursor + 1, close - 1)
      cursor = close
      -- `'it'\''s'` is three pieces and one word.
      if command:sub(close + 1, close + 3) == [[\'']] then
        value[#value + 1] = "'"
        cursor = close + 3
      else
        break
      end
    end
    if not ok then break end
    local after = command:sub(cursor + 1, cursor + 1)
    local bounded = (before == '' or before:match('[%s;&|(<>=]$')) and (after == '' or after:match('[%s;&|)<>]'))
    if bounded then
      words[#words + 1] = {
        start = start, stop = cursor, value = table.concat(value),
        program = before:match('^%s*$') ~= nil or before:match('[;&|(]%s*$') ~= nil,
      }
    end
    at = cursor + 1
  end
  return words
end

--- `command` as a person standing in `cwd` would have typed it.
---
--- The runner substitutes absolute, quoted paths so that what it runs is
--- exact, and that is the right thing to *run*. Shown, it was the panel's
--- whole width spent repeating the directory the title already names. So a
--- quoted path inside `cwd` is made relative to it, one under the home
--- directory is tilded, and a quote that no longer protects anything is
--- dropped. A program that ends up with no slash in it gets `./`, or it would
--- read as something on `$PATH`. Display only: the command that runs is
--- never touched.
--- @param command string|nil
--- @param cwd string|nil
--- @return string
function M.display_command(command, cwd)
  command = command or ''
  local home = vim.env and vim.env.HOME
  local out, at = {}, 1
  for _, word in ipairs(quoted_words(command)) do
    local value, shown = word.value, nil
    if cwd and cwd ~= '' and value == cwd then
      shown = '.'
    elseif cwd and cwd ~= '' and value:sub(1, #cwd + 1) == cwd .. '/' then
      local relative = value:sub(#cwd + 2)
      if word.program and not relative:find('/', 1, true) then relative = './' .. relative end
      shown = quoted(relative)
    elseif home and home ~= '' and value:sub(1, #home + 1) == home .. '/' then
      shown = '~/' .. quoted(value:sub(#home + 2))
    end
    if shown then
      out[#out + 1] = command:sub(at, word.start - 1)
      out[#out + 1] = shown
      at = word.stop + 1
    end
  end
  out[#out + 1] = command:sub(at)
  return table.concat(out)
end

--- What is running, and how it is going: the mark and the command on the left,
--- the status and the clock on the right.
---
--- A running job shows the spinner in place of its mark and counts up as it
--- goes. A build with no elapsed time on it looks stuck, and the one question
--- anybody has about a long build is how long it has been.
local function header(run, width)
  local badge = M.badge(run.status)
  local running = run.status == M.STATUS.RUNNING
  -- While it runs the live clock is the truth; once it is over the measured
  -- duration is, and a stale clock left on the run cannot contradict it.
  local elapsed = running and (run.elapsed_ms or run.duration_ms)
    or (run.duration_ms or run.elapsed_ms)

  local right = {}
  right[#right + 1] = { badge.label, badge.group }
  -- `failed` alone does not tell 1 from 2 from 139, and those are three
  -- different stories: an assertion, a usage error, a segfault. A stop is
  -- this editor's doing and its signal says nothing the word does not.
  if run.status == M.STATUS.FAILED and (tonumber(run.exit_code) or 0) > 0 then
    right[#right + 1] = { ' · ', 'UiSeparator' }
    right[#right + 1] = { M.exit_label(run.exit_code), 'UiMuted' }
  end
  if elapsed then
    right[#right + 1] = { ' · ', 'UiSeparator' }
    right[#right + 1] = { M.duration(elapsed), 'UiDuration' }
  end

  -- The mark is not part of this row: it belongs in the gutter, in the same
  -- column as the marks on the output below, so the panel has one left edge
  -- rather than a header that starts two cells in from its own body.
  return canvas.spread({ { M.display_command(run.command, run.cwd), 'UiHeader' } }, right, width),
    running and M.spinner(run.tick) or badge.mark,
    badge.group
end

--- The tab stop output is expanded to. Four, like the panels next door, rather
--- than eight: a build log is mostly indented continuation lines, and eight
--- spends half a narrow panel on the indent.
local TAB_STOP = 4

--- The cells every row gives to the gutter: the mark and the space after it.
local GUTTER = 2

--- A line the program dressed itself: each piece in the colour it was printed
--- in, and everything it said nothing about in its severity's colour.
---
--- The path overlay below is deliberately not applied here. A program that
--- coloured its own output has already said how it wants reading — `rustc`
--- underlines the path itself — and a second opinion painted over the first
--- would only disagree with it. The line is still jumpable: `build` records
--- the location by row, not by highlight.
local function dressed_row(line, group)
  local segments, column = {}, 0
  for _, segment in ipairs(ansi.segments(line.text, line.spans, group)) do
    local piece
    piece, column = text.expand_tabs(segment[1], TAB_STOP, column)
    segments[#segments + 1] = { piece, segment[2] }
  end
  -- Fitting the row to the panel is `build`'s last step, for every row alike.
  return canvas.row(segments)
end

--- An output line as it reads, unfitted: its text in its severity's colour,
--- with any file reference marked so it reads as somewhere to go rather than
--- as more text. A frame from a jar or the JDK steps back.
local function plain_row(line, group)
  local body = text.expand_tabs(line.text, TAB_STOP)
  if line.location then
    local path = line.location.path
    local start = body:find(path, 1, true)
    if start then
      return canvas.row({
        { body:sub(1, start - 1), group },
        { path, 'UiPath' },
        { body:sub(start + #path), group },
      })
    end
  end
  return canvas.row({ { body, group } })
end

--- A path as it reads from where the run happened: from its directory, from
--- home, or whole. The title already says where; a message that says it
--- again spends a row of a narrow panel on `/Users/me/projects/demo/`. The
--- directory itself is not `.`: "started by me in ." says nothing.
local function shown_path(path, cwd)
  if cwd and cwd ~= '' and path:sub(1, #cwd + 1) == cwd .. '/' then return path:sub(#cwd + 2) end
  local home = vim.env and vim.env.HOME
  if home and home ~= '' and path:sub(1, #home + 1) == home .. '/' then return '~/' .. path:sub(#home + 2) end
  return path
end

--- How the facts inside a message read. A path and an address are places,
--- in the colour of one but not underlined: a record is not somewhere to go.
local PIECE_GROUP = { number = 'UiNumber', quoted = 'UiAccent', url = 'UiInfo', path = 'UiInfo' }

--- A message as segments: its words in `group`, and the facts in it — a
--- number, a quoted name, a place — each in its own colour, so the eye
--- finds the port and the bean without reading the sentence for them.
---
--- A qualified class is shortened the way a frame's is, `o.s.b.f.` and its
--- name, and a path is said from where the run happened. A `quiet` message,
--- DEBUG's, is shortened alike but stays in its one colour: it is there to
--- be skipped, and colour is what stops the eye.
local function message_segments(message, group, cwd, quiet)
  local segments = {}
  for _, piece in ipairs(logline.pieces(message)) do
    local body, kind = piece[1], piece[2]
    if kind == 'class' then
      local short = logline.abbreviate(body, 1)
      local _, rest = logline.qualified(body, 1)
      segments[#segments + 1] = { short:sub(1, #short - #rest), quiet and group or 'UiFaint' }
      segments[#segments + 1] = { rest, group }
    elseif kind == 'path' then
      segments[#segments + 1] = { shown_path(body, cwd), quiet and group or PIECE_GROUP.path }
    else
      segments[#segments + 1] = { body, not quiet and PIECE_GROUP[kind] or group }
    end
  end
  return segments
end

--- How a log record's level reads. INFO is the ordinary run of things and
--- says so quietly; DEBUG and TRACE are quieter still, message and all.
local LOG_LEVEL_GROUP = {
  FATAL = 'UiError', ERROR = 'UiError', WARN = 'UiWarning',
  INFO = 'UiMuted', DEBUG = 'UiFaint', TRACE = 'UiFaint',
}
local LOG_MESSAGE_GROUP = { DEBUG = 'UiMuted', TRACE = 'UiMuted' }

--- The widest the logger's column gets: a class name, cut where it must be.
--- A quarter of the panel at most, so that a narrow one is left a message.
local LOGGER_WIDTH = 24

--- `ERROR`, the widest level, and `HH:MM:SS`, each with the space after it.
local LEVEL_WIDTH = 6
local TIME_WIDTH = 9

--- The least a record's message is given before the time gives up its
--- column to it. Below this a sentence is a word or two a row, and *when* is
--- the column a reader beside a program can most easily do without.
M.MIN_MESSAGE = 40

--- How every record in view is laid out, decided once so that every message
--- starts in one column.
---
--- The logger's column is as wide as the widest logger in view, capped: a
--- log whose classes are all `Main` and `Shop` does not pad them out to
--- twenty-four. The time is drawn when the message would still have
--- `MIN_MESSAGE` beside it.
--- @return table  { time: boolean, logger: number, indent: number }
local function log_layout(lines, first, room)
  local widest = 0
  for index = first, #lines do
    local log = lines[index].log
    if log then widest = math.max(widest, text.width(log.logger or '')) end
  end
  local logger = math.min(widest, math.max(8, math.min(LOGGER_WIDTH, math.floor(room / 4))))
  local without_time = LEVEL_WIDTH + logger + 2
  local time = room - without_time - TIME_WIDTH >= M.MIN_MESSAGE
  return { time = time, logger = logger, indent = without_time + (time and TIME_WIDTH or 0) }
end

--- A log record, drawn as one: when, how bad, which class, what.
---
--- The date, the pid, the `---`, the application's name and a thread padded
--- to fifteen cells are what Spring Boot spends seventy-odd characters on
--- before the message starts, and at the width of a panel beside a program
--- that was the whole line. The logger has a column of its own, padded, so
--- that every message starts where the one above it did.
---
--- The time and the logger are said when they change. A burst of thirty
--- records in one second from one class said `10:15:31 DemoApplication`
--- thirty times, a column the eye had to read past to reach the messages;
--- blank where nothing changed, a burst reads as one, and a pause in the log
--- is a time standing on its own. `previous` is the record on the line
--- before, when that line was one: after a stack trace both are said again.
--- @return table row
local function log_row(line, layout, previous, cwd)
  local log = line.log
  local segments = {}
  if layout.time then
    local time = (previous and previous.time == log.time) and (' '):rep(text.width(log.time)) or log.time
    segments[#segments + 1] = { time .. ' ', 'UiFaint' }
  end
  segments[#segments + 1] = {
    log.level .. (' '):rep(math.max(1, LEVEL_WIDTH - #log.level)), LOG_LEVEL_GROUP[log.level] or 'UiMuted',
  }
  local logger = (previous and previous.logger == log.logger) and '' or text.truncate(log.logger or '', layout.logger)
  segments[#segments + 1] = { logger .. (' '):rep(layout.logger - text.width(logger) + 2), 'UiMuted' }
  local quiet = LOG_MESSAGE_GROUP[log.level]
  local group = quiet or LEVEL_GROUP[line.level] or 'UiText'
  for _, segment in ipairs(message_segments(text.expand_tabs(log.message or '', TAB_STOP), group, cwd, quiet)) do
    segments[#segments + 1] = segment
  end
  return canvas.row(segments)
end

--- A stack frame, as the call it is: `at`, the class and method, where.
---
--- The jar it came from (`~[spring-beans-6.1.13.jar:6.1.13]`) is left off:
--- it is what made the frame a framework's, which its colour already says,
--- and it was a fifth of the row. A framework's frame is shortened the way
--- Logback shortens a logger, `o.s.b.SpringApplication.run`, so that the
--- class and the method fit; it is all faint, there to be skipped. The
--- application's is whole, its package stepping back and its file marked as
--- somewhere to go, so the eye finds the two frames that are its own in a
--- trace of sixty. Where it does not fit whole, its package is shortened
--- too: of the parts of a frame, that is the one a reader can do without.
local function frame_row(line, room)
  local frame = line.frame
  local indent = text.expand_tabs(frame.indent or '', TAB_STOP)
  if line.faint or not line.location then
    return canvas.row({
      { indent .. 'at ' .. logline.abbreviate(frame.call, 2) .. '(' .. (frame.where or '') .. ')', 'UiFaint' },
    })
  end
  local package, call = logline.qualified(frame.call, 2)
  local file = frame.file or ''
  local where = frame.where or ''
  if text.width(indent) + #'at ' + text.width(frame.call) + #where + 2 > room then
    local short = logline.abbreviate(frame.call, 2)
    package = short:sub(1, #short - #call)
  end
  local segments = {
    { indent .. 'at ', 'UiFaint' },
    { package, 'UiFaint' },
    { call .. '(', 'UiText' },
  }
  if where:sub(1, #file) == file and file ~= '' then
    segments[#segments + 1] = { file, 'UiPath' }
    segments[#segments + 1] = { where:sub(#file + 1) .. ')', 'UiText' }
  else
    segments[#segments + 1] = { where .. ')', 'UiText' }
  end
  return canvas.row(segments)
end

--- A throwable's own line, leading with what went wrong.
---
--- `Caused by: org.springframework.beans.factory.NoSuchBeanDefinitionException`
--- spends the panel's width on which jar before it says what: the package is
--- shortened to initials and steps back, the lead says quietly what kind of
--- line this is, and the class and its message are the error.
local function throwable_row(line, group, cwd)
  local throwable = line.throwable
  local segments = { { text.expand_tabs(throwable.indent or '', TAB_STOP) } }
  if throwable.lead ~= '' then segments[#segments + 1] = { throwable.lead, 'UiMuted' } end
  if throwable.name then
    local _, class = logline.qualified(throwable.name, 1)
    local short = logline.abbreviate(throwable.name, 1)
    segments[#segments + 1] = { short:sub(1, #short - #class), 'UiFaint' }
    segments[#segments + 1] = { class, group }
  end
  local quiet = group ~= 'UiError' and group or nil
  for _, segment in ipairs(message_segments(text.expand_tabs(throwable.rest or '', TAB_STOP), group, cwd, quiet)) do
    segments[#segments + 1] = segment
  end
  return canvas.row(segments)
end

--- The most rows one line folds onto. A stack trace's exception can carry a
--- message the length of a paragraph, and one line taking the panel over is
--- the problem folding exists to solve, the other way round.
M.MAX_FOLD = 8

--- And for a line of context in an application's log: enough for a sentence.
M.MAX_CONTEXT_FOLD = 3

--- A row folded to `width`, under `cap`, the last row saying there was more.
local function folded(row, width, indent, cap)
  cap = cap or M.MAX_FOLD
  local rows = canvas.fold(row, width, indent, { words = true })
  if #rows <= cap then return rows end
  local kept = {}
  for index = 1, cap do kept[index] = rows[index] end
  local last = canvas.fit(kept[cap], width - 1)
  last[#last + 1] = { '…', 'UiFaint' }
  kept[cap] = last
  return kept
end

--- One output line, as the rows it takes.
---
--- Folded for the lines that are read to the end — a log record, an error, a
--- warning — because the part that falls off the right is the part being
--- read: what the bean could not find, which type, what the compiler wanted
--- instead. A fold hangs two cells in from the line's own indent, not from
--- the panel's edge: an indented line's continuation used to start to the
--- left of the line it continued.
---
--- A line of context depends on what it is context *in*. In a build's
--- output it is one compiler command line in two hundred, and the beginning
--- of it identifies it: one row, cut. In an application's log (a `layout`
--- for its records) it is likely to be a sentence — Spring's failure
--- analysis says what went wrong in plain words, with no error word in them
--- — and folds, to a few rows. Spring's failure report (`analysis`) is read
--- to the end, like an error: cut at three rows, "required a bean of type
--- OrderService that could not …" lost the part that says what is wrong.
--- A stack frame is one row either way: it is a call, and the beginning of
--- it is the class and the method. Spring Boot's banner is one row too, its
--- version: the picture above it is none.
--- @return table[] rows
local function output_rows(line, room, layout, previous, cwd)
  if line.banner == 'art' then return {} end
  if line.banner == 'version' then
    return { canvas.fit(canvas.row({ { 'Spring Boot ' .. logline.boot_version(line.text), 'UiFaint' } }), room) }
  end
  if line.log then return folded(log_row(line, layout, previous, cwd), room, layout.indent) end
  if line.frame then return { canvas.fit(frame_row(line, room), room) } end

  local group = line.faint and 'UiFaint' or LEVEL_GROUP[line.level] or 'UiText'
  -- A failure report's `Description:` and `Action:` head its two halves.
  if line.analysis == 'heading' then group = 'UiSubtitle' end
  local row
  if line.throwable then
    row = throwable_row(line, group, cwd)
  elseif line.spans and #line.spans > 0 then
    row = dressed_row(line, group)
  else
    row = plain_row(line, group)
  end
  local hang = text.width(text.expand_tabs(line.text:match('^%s*'), TAB_STOP)) + 2
  if line.level == parse.LEVEL.ERROR or line.level == parse.LEVEL.WARN or line.analysis then
    return folded(row, room, hang)
  end
  if layout and not line.faint then return folded(row, room, hang, M.MAX_CONTEXT_FOLD) end
  return { canvas.fit(row, room) }
end

--- What the run amounts to: test totals when the output had them, error and
--- warning counts when it did not. Not the keys — the panel's border lists
--- those, generated from the keys themselves, and a second copy in the body
--- was both noise and something to drift.
---
--- Nothing at all while a job is still going and nothing has gone wrong yet:
--- `0 errors · 0 warnings` half way through a build is a verdict on output
--- that has not arrived.
--- @return table|nil  a row
local function footer(run, showing)
  local counts = run.parsed and run.parsed.counts or { errors = 0, warnings = 0 }
  local summary = run.parsed and parse.summary(run.parsed)
  if run.status == M.STATUS.RUNNING and not summary and not showing
    and (counts.errors or 0) == 0 and (counts.warnings or 0) == 0 then
    return nil
  end

  local left = {}
  local function part(label, group)
    if #left > 0 then left[#left + 1] = { ' · ', 'UiSeparator' } end
    left[#left + 1] = { label, group }
  end

  if summary then
    part(summary.passed .. ' passed', summary.passed > 0 and 'UiSuccess' or 'UiMuted')
    part(summary.failed .. ' failed', summary.failed > 0 and 'UiError' or 'UiMuted')
  else
    part(format.plural(counts.errors, 'error'), counts.errors > 0 and 'UiError' or 'UiMuted')
    part(format.plural(counts.warnings, 'warning'), counts.warnings > 0 and 'UiWarning' or 'UiMuted')
  end
  -- A panel showing less than was printed says so, beside the count of what
  -- was: three lines on screen under "0 errors" must not read as the run.
  if showing then part('only ' .. showing, 'UiKey') end
  return canvas.row(left)
end

-- ---------------------------------------------------------------------------
-- The whole panel
-- ---------------------------------------------------------------------------

--- The panel's width as given, made usable, and the room a row's text has
--- in it: less the inset each side and the gutter.
local function measures(width)
  width = math.max(8, math.floor(tonumber(width) or 60))
  -- One cell of inset each side, then the gutter.
  local inner = math.max(4, width - 2)
  return width, math.max(2, inner - GUTTER)
end

--- Where the header is among the rows `build` returns, counted from zero.
M.HEADER_ROW = 1

--- The header row alone, exactly as `build` would have made it.
---
--- The header is the one row that changes while nothing is being printed —
--- the spinner turns and the clock counts — and a panel holding a long build's
--- output should not have to be built again to say so.
--- @param run table
--- @param width number
--- @return table row
function M.header_row(run, width)
  local room
  width, room = measures(width)
  return canvas.fit(canvas.pad({ canvas.gutter(header(run, room)) }, 1)[1], width)
end

--- Build the rows for a run, fitted to `width`.
---
--- The shape is space, not lines: a blank row under the border, the header,
--- a blank row, the output, a blank row, the counts. Two full-width rules
--- used to do that separating, and a rule is a line the reader has to look
--- past to reach the thing they opened the panel for.
---
--- Every row is inset by one cell and starts with the two-cell gutter, so the
--- marked lines and the unmarked ones begin in the same column and the eye can
--- run down the left edge looking for the one error in two hundred lines.
---
--- `opts.bare` is the output alone, for a reader that has its own frame.
--- `opts.lines` is the lines to draw when that is not all of them — a filter
--- — and `opts.showing` its name, which the tally then says; the header and
--- the counts stay the whole run's.
---
--- Returns the rows, which row leads to which place in the source, and the
--- rows where a warning or an error starts.
function M.build(run, width, opts)
  opts = opts or {}
  local room
  width, room = measures(width)

  -- `owners` is which line each row of the body came from: a folded line is
  -- several rows, and a jump is to the line whichever of them is pressed.
  local body, owners = {}, {}
  local lines = opts.lines or (run.parsed and run.parsed.lines) or {}
  local first = math.max(1, #lines - M.MAX_LINES + 1)
  -- An application's log, rather than a build's output: it has records in
  -- it, and they are laid out together.
  local reading = false
  for index = first, #lines do
    if lines[index].log then reading = true; break end
  end
  local layout = reading and log_layout(lines, first, room) or nil
  -- The record on the line before, while the lines are records: what a
  -- record need not say again.
  local previous = nil
  for index = first, #lines do
    local line = lines[index]
    local level = line.level or parse.LEVEL.PLAIN
    local rows = output_rows(line, room, layout, previous, run.cwd)
    previous = line.log
    for position, row in ipairs(rows) do
      -- The mark once, beside the line's first row: on every row of a fold
      -- it would count one error several times over.
      local glyph = position == 1 and glyphs.get(LEVEL_MARK[level]) or nil
      local glyph_group = LEVEL_GROUP[level]
      -- A failure report is the error, said in sentences with no error word
      -- in them: every row of it carries the error's mark, so it reads as
      -- one block down the gutter rather than as text after the error.
      if line.analysis then glyph, glyph_group = glyphs.get(LEVEL_MARK[parse.LEVEL.ERROR]), LEVEL_GROUP[parse.LEVEL.ERROR] end
      body[#body + 1] = canvas.gutter(row, glyph, glyph_group)
      owners[#body] = line
    end
  end
  if #body == 0 then
    body[1] = canvas.gutter(canvas.row({ { opts.showing and ('no ' .. opts.showing) or 'no output', 'UiFaint' } }))
  end

  -- `M.HEADER_ROW` is where the header is in this. A bare report is the
  -- output and nothing round it: a log that never ends has no verdict to
  -- head it and no tally to close it.
  local head = opts.bare and {} or { canvas.blank(), canvas.gutter(header(run, room)), canvas.blank() }
  local tally = not opts.bare and footer(run, opts.showing) or nil
  local rows = canvas.concat(
    head,
    body,
    tally and { canvas.blank(), canvas.gutter(tally) } or {}
  )
  rows = canvas.pad(rows, 1)

  -- Every row is fitted to the panel as the last step. Each section above
  -- budgets its own space, but a badge and a duration alone can exceed a very
  -- narrow panel, and one overflowing line wraps and shifts everything below
  -- it. Fitting here makes "nothing overflows" true by construction instead of
  -- true as long as every section's arithmetic is right.
  local fitted = {}
  for index, row in ipairs(rows) do fitted[index] = canvas.fit(row, width) end

  -- Which rendered row holds which file reference, so pressing enter can jump
  -- without a second, drifting copy of the layout arithmetic. Rows are
  -- zero-based to match the buffer.
  local jumps, problems = {}, {}
  local body_start = #head -- the blank, the header, the blank; or nothing
  for offset = 1, #body do
    local line = owners[offset]
    if line and line.location then jumps[body_start + offset - 1] = line.location end
    -- Where each warning and error starts: its first row, since a folded
    -- line is several.
    if line and line ~= owners[offset - 1] and (line.level == parse.LEVEL.ERROR or line.level == parse.LEVEL.WARN) then
      problems[#problems + 1] = body_start + offset - 1
    end
  end

  return fitted, jumps, problems
end

--- The row of the problem after `row`, or before it, going round at the
--- ends: what `]e` and `[e` land on in anything this module drew.
--- @param problems number[]  rows, ascending, as `build` returns them
--- @param row number  where the cursor is, counted from zero
--- @param step number  1 for the next, -1 for the one before
--- @return number|nil row  nil when there are no problems at all
function M.problem_from(problems, row, step)
  if not problems or #problems == 0 then return nil end
  if step >= 0 then
    for _, candidate in ipairs(problems) do
      if candidate > row then return candidate end
    end
    return problems[1]
  end
  for index = #problems, 1, -1 do
    if problems[index] < row then return problems[index] end
  end
  return problems[#problems]
end

return M
