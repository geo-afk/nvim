--- Reading program output: what happened, and where.
---
--- A terminal shows you a wall of text. An IDE shows you the same text with
--- the errors marked and every file reference turned into somewhere you can
--- jump to. The difference is entirely this file, and none of it needs an
--- editor, so all of it is testable.
---
--- Severity is a bitmask rather than a name: a view that wants "errors and
--- warnings only" passes one integer instead of a predicate, and levels
--- compare by magnitude, which is what "the worst thing on this line" means.
local ansi = require('ported.ui.ansi')
local bit = require('bit')
local logline = require('ported.runner.logline')
local text = require('ported.ui.text')
local native_frame = require('ported.core.native_frame')

--- The shells that report on what they ran as `sh: line N: …`.
local SHELLS = { sh = true, bash = true, zsh = true, dash = true, ksh = true, env = true }

--- Where a shell's binary is installed; a `bash` anywhere else is a script.
local SHELL_DIRS = { [""] = true, ["/bin"] = true, ["/usr/bin"] = true, ["/usr/local/bin"] = true, ["/opt/homebrew/bin"] = true }

--- Whether `path` is a shell's binary (`/bin/sh`, `bash`) and not a script.
--- @param path string
--- @return boolean
local function is_shell(path)
  local dir, name = path:match("^(.-)/?([^/]+)$")
  return SHELLS[name] == true and SHELL_DIRS[dir] == true
end

local M = {}

--- Severity, ordered by magnitude so the worst level on a line is the largest.
M.LEVEL = {
  PLAIN = 0,
  INFO = 1,
  SUCCESS = 2,
  WARN = 4,
  ERROR = 8,
}

--- Patterns that mean something went wrong. Anchored on word boundaries
--- because "tokenizer" contains "ok" and "terror" contains "error" — matching
--- bare substrings paints half of ordinary build output red.
---
--- Each pattern comes with its needle: a word, in lower case, that is in every
--- line the pattern matches. A line is lowered once and a pattern is only run
--- where its needle is — a plain substring search, against a pattern scan
--- that cannot skip ahead. Thirty scans a line made reading the output the
--- slowest thing about a long build: 2.5 s of every 200,000 lines. Most
--- lines hold none of the needles and are now done in one pass each.
--- `test/runner_parse_spec.lua` checks every needle against what its pattern
--- matches, so a new pattern with a wrong one fails there.
M.SIGNALS = {
  { M.LEVEL.ERROR, {
    { '%f[%w][Ee][Rr][Rr][Oo][Rr]%f[%W]', 'error' },
    { '%f[%w]FAILED%f[%W]', 'failed' },
    { '%f[%w]FAIL%f[%W]', 'fail' },
    { '%f[%w][Ff]ailure%f[%W]', 'failure' },
    { '%f[%w][Ff]atal%f[%W]', 'fatal' },
    { '%f[%w][Ee]xception%f[%W]', 'exception' },
    { '%f[%w]panic:', 'panic:' },
    { '%f[%w][Tt]raceback%f[%W]', 'traceback' },
    { '✗', '✗' }, { '✘', '✘' }, { '❌', '❌' },
    -- Vim's and Neovim's own: `E492: Not an editor command`. Opening the
    -- line and ending in a colon, so a linter's `E501 line too long` in the
    -- middle of one is not mistaken for it.
    { '^%s*E%d+: ', ': ' },
    -- How a program says it crashed, where "error" is glued to a name or not
    -- there at all. An exception class: a capital, more of the name, and
    -- `Error` ending the word — `ValueError`, `TypeError`, `NoMethodError` —
    -- which `Errors` and `errorHandler` are not.
    { '%f[%w]%u%w*Error%f[^%w]', 'error' },
    -- An uncaught Lua error, as the stand-alone interpreters print it:
    -- `lua: x.lua:1: boom`, `luajit: …`, `lua5.4: …`.
    { '^%s*lua[%w%.]*: .-:%d+: ', 'lua' },
    { '%f[%w]panicked at%f[%W]', 'panicked at' },
    { '%f[%w][Ss]egmentation fault%f[%W]', 'segmentation fault' },
    { '^%s*Abort trap%f[%W]', 'abort trap' },
    { ': command not found%s*$', ': command not found' },
  } },
  { M.LEVEL.WARN, {
    { '%f[%w][Ww][Aa][Rr][Nn]%f[%W]', 'warn' },
    -- Spelled out, in any case. Lua patterns have no case-insensitive flag,
    -- and "WARN" with a word boundary after it does not match "WARNING".
    { '%f[%w][Ww][Aa][Rr][Nn][Ii][Nn][Gg]%f[%W]', 'warning' },
    { '%f[%w][Dd]eprecated%f[%W]', 'deprecated' },
    { '^%s*W%d+: ', ': ' },
    -- A warning class, as Python names them: `DeprecationWarning`.
    { '%f[%w]%u%w*Warning%f[^%w]', 'warning' },
  } },
  { M.LEVEL.SUCCESS, {
    { '%f[%w]SUCCESSFUL%f[%W]', 'successful' },
    { '%f[%w]SUCCESS%f[%W]', 'success' },
    { '%f[%w]PASS%f[%W]', 'pass' },
    { '%f[%w]passed%f[%W]', 'passed' },
    { '%f[%w]ok%f[%W]', 'ok' },
    { '%f[%w]OK%f[%W]', 'ok' },
    { '✓', '✓' }, { '✔', '✔' }, { '✅', '✅' },
  } },
}

--- The worst thing a line with no escape sequences in it says about itself.
local function level_of(line)
  local lower = line:lower()
  for _, signal in ipairs(M.SIGNALS) do
    for _, entry in ipairs(signal[2]) do
      if lower:find(entry[2], 1, true) and line:find(entry[1]) then return signal[1] end
    end
  end
  return M.LEVEL.PLAIN
end

--- The worst thing a line says about itself.
function M.classify(line)
  return level_of(text.strip_ansi(line or ''))
end

-- ---------------------------------------------------------------------------
-- Locations
-- ---------------------------------------------------------------------------

--- A path has to contain something path-shaped. Without this, "finished in
--- 12:30" parses as file "finished in 12" at line 30.
---
--- The files builds are described in have neither a slash nor an extension,
--- and are named often enough to be worth knowing by name: `make: ***
--- [Makefile:7: test] Error 1` is the recipe that failed.
local BUILD_FILES = {
  Makefile = true, makefile = true, GNUmakefile = true,
  Dockerfile = true, Containerfile = true,
  justfile = true, Justfile = true,
  Rakefile = true, Gemfile = true, Jenkinsfile = true, Vagrantfile = true, Brewfile = true, Podfile = true,
}

local function plausible_path(candidate)
  if not candidate or candidate == '' then return false end
  if candidate:match('^%d+$') then return false end
  if BUILD_FILES[candidate] then return true end
  return candidate:find('[/\\]') ~= nil or candidate:find('%.%a+$') ~= nil
end

--- The bytes of a path class, as a set indexed by byte.
local function byte_set(class)
  local set = {}
  for byte = 0, 255 do
    if string.char(byte):find('^' .. class .. '$') then set[byte] = true end
  end
  return set
end

local UNIX_PATH = byte_set('[%w_%-%./\\~]')
local MSBUILD_PATH = byte_set('[%w_%-%./\\]')

--- The first `anchor` on `line` with a path right before it: the path — the
--- run of `set` bytes that ends where the anchor starts — and the anchor's
--- two captures.
---
--- The same answer as `line:match('([class]+)' .. anchor)`, and the reason
--- it is not written that way. A pattern opening with a greedy class and no
--- anchor is retried from every position in a run of that class, each retry
--- running to the end of the run: quadratic, so a line of twenty thousand
--- word characters took four seconds and a minified bundle's line took
--- minutes, with the editor frozen. The anchor opens with a literal, which
--- fails at once almost everywhere, and the path is then walked once,
--- backwards. The class holds no byte the anchor opens with, so the run
--- before an anchor is exactly the path the pattern would have matched.
--- `test/runner_parse_spec.lua` holds the two to the same answers.
local function path_before(line, anchor, set)
  local init = 1
  while true do
    local from, _, first, second = line:find(anchor, init)
    if not from then return nil end
    local start = from
    while start > 1 and set[line:byte(start - 1)] do start = start - 1 end
    if start < from then return line:sub(start, from - 1), first, second end
    init = from + 1
  end
end

--- Each matcher returns path, line, column from one of the shapes a compiler,
--- runtime or test framework prints.
local MATCHERS = {
  -- node: at fn (/path/file.js:9:15)
  function(line)
    return line:match('%(([^():]+):(%d+):(%d+)%)')
  end,
  -- java: at com.example.Main.run(Main.java:27)
  function(line)
    local path, lnum = line:match('%(([%w_%-%.]+%.%a+):(%d+)%)')
    return path, lnum, nil
  end,
  -- python: File "app/main.py", line 42
  function(line)
    local path, lnum = line:match('File "([^"]+)", line (%d+)')
    return path, lnum, nil
  end,
  -- msbuild / c#: Program.cs(15,20): error
  function(line)
    return path_before(line, '%((%d+),(%d+)%)', MSBUILD_PATH)
  end,
  -- rust: --> src/lib.rs:10:13
  function(line)
    return line:match('%-%->%s+([^%s:]+):(%d+):(%d+)')
  end,
  -- gcc / clang / lua / typescript: path:12:5: message
  function(line)
    return path_before(line, ':(%d+):(%d+)', UNIX_PATH)
  end,
  -- path:12: message
  function(line)
    local path, lnum = path_before(line, ':(%d+)', UNIX_PATH)
    return path, lnum, nil
  end,
  -- bash, dash: /path/x.sh: line 3: foo: command not found
  function(line)
    local path, lnum = path_before(line, ': line (%d+):', UNIX_PATH)
    return path, lnum, nil
  end,
  -- perl: died at /path/x.pl line 2.
  function(line)
    local path, lnum = path_before(line, ' line (%d+)', UNIX_PATH)
    return path, lnum, nil
  end,
}

--- The real part of a path Lua cut short, or nil for a whole one.
---
--- Lua names a chunk by its path, cut to its last sixty characters with
--- `...` in front, so a script deep in a tree errors as
--- `...53aaf2ef3f88/scratchpad/proj/err.lua:1:`. What follows the dots is a
--- suffix of the path, starting wherever the cut fell — inside a directory's
--- name, as often as not. `../` is a directory and not a cut.
local function elided(path)
  return path:match('^%.%.%.([^%.].*)$')
end

--- Every file reference on a line with no escape sequences in it.
---
--- Each shape needs a colon, a parenthesis, Python's `File "` or Perl's
--- ` line `, and most output has none of them: four substring searches send
--- it home before nine pattern scans.
local function locations_of(line)
  local found = {}
  if not (line:find(':', 1, true) or line:find('(', 1, true) or line:find('File "', 1, true)
      or line:find(' line ', 1, true)) then
    return found
  end
  for _, matcher in ipairs(MATCHERS) do
    local path, lnum, col = matcher(line)
    if plausible_path(path) and lnum then
      found[#found + 1] = {
        path = path,
        lnum = tonumber(lnum),
        col = tonumber(col) or 1,
        elided = elided(path),
      }
      break -- the first shape that matches is the most specific one
    end
  end
  return found
end

--- Every file reference on a line, as { path, lnum, col, elided? }.
function M.locations(line)
  return locations_of(text.strip_ansi(line or ''))
end

--- The file a cut-short path was, out of the ones that might be.
---
--- A plain string suffix, not a match on whole components: the cut falls
--- inside a name, so `acc3/proj/err.lua` is the end of `…/e8caacc3/proj/err.lua`.
--- The first in `known` that ends with it and is there wins, so the caller's
--- order is its preference.
--- @param suffix string  `location.elided`
--- @param known string[]  paths that might be it, best first
--- @param exists fun(path: string): boolean
--- @return string|nil
function M.unelide(suffix, known, exists)
  for _, path in ipairs(known) do
    if #path > #suffix and path:sub(-#suffix) == suffix and exists(path) then return path end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Whole-output parsing
-- ---------------------------------------------------------------------------

--- Split output into lines, escape sequences and all.
---
--- Cleaning happens per line, in `ui.ansi`, which keeps the colours as it
--- goes. Stripping here instead would mean the panel could never show them:
--- by the time a line arrived it would already have forgotten what it said
--- about itself.
local function to_lines(output)
  if output == nil then return {} end
  if type(output) == 'table' then return output end

  -- No output at all is no lines. Splitting "" would otherwise yield one
  -- empty line and report a run that printed nothing as having printed
  -- something — and so would a run that printed nothing but a reset sequence.
  if text.strip_ansi(output) == '' then return {} end

  -- A return that pairs with a newline terminates a line; one on its own is a
  -- rewrite of it, which `ui.ansi` resolves per line.
  local body = output:gsub('\r\n', '\n')
  local lines = {}
  for line in (body .. '\n'):gmatch('([^\n]*)\n') do
    lines[#lines + 1] = line
  end
  -- A trailing newline terminates the last line rather than starting a new one.
  if #lines > 0 and lines[#lines] == '' and body:sub(-1) == '\n' then
    lines[#lines] = nil
  end
  return lines
end

--- How bad a log record is, by its own level. INFO, DEBUG and TRACE are the
--- ordinary run of things: plain, whatever their messages mention.
local LOG_LEVEL = {
  FATAL = M.LEVEL.ERROR,
  ERROR = M.LEVEL.ERROR,
  WARN = M.LEVEL.WARN,
}

--- One line, read: what it says, how bad, where it points.
---
--- A JVM application's lines are asked about first, because they say more
--- precisely what the words test can only guess. A log record's level is its
--- level — a DEBUG line naming `ErrorMvcAutoConfiguration` is not an error.
--- A frame from a jar is somewhere nobody is going, so it steps back and has
--- no location; one from the application points at where its package says the
--- source is. And a throwable's own line is an error even when its name hides
--- the word: `NoSuchBeanDefinitionException` has a letter either side of it.
---
--- A frame and a throwable's line keep their parts, for the panel to draw
--- from rather than read the text a second time.
--- @return table  { level, location, log, faint, frame, throwable }
local function read(clean)
  local log = logline.spring(clean)
  if log then return { level = LOG_LEVEL[log.level] or M.LEVEL.PLAIN, log = log } end

  -- A sanitizer's frame. Apple clang names the file by its basename, which
  -- is somewhere under the run: `search` asks the runner to look for it.
  local native = native_frame.parse(clean)
  if native then
    if not (native.file and native.line) then return { level = M.LEVEL.PLAIN, faint = true } end
    return {
      level = M.LEVEL.PLAIN,
      location = {
        path = native.file, lnum = native.line, col = native.col or 1,
        search = not native.file:find("/", 1, true) or nil,
      },
    }
  end

  -- A sanitizer's one-line summary is the error, and its place is the bad
  -- access: `SUMMARY: AddressSanitizer: global-buffer-overflow over_spec.c:3
  -- in main`, the file by its basename on Apple clang, as in its frames.
  if clean:find('^SUMMARY: %a+Sanitizer: ') then
    local location = locations_of(clean)[1]
    if location then location.search = not location.path:find('/', 1, true) or nil end
    return { level = M.LEVEL.ERROR, location = location }
  end

  local frame = logline.frame(clean)
  if frame then
    if frame.library or not frame.source then return { level = M.LEVEL.PLAIN, faint = true, frame = frame } end
    return {
      level = M.LEVEL.PLAIN,
      frame = frame,
      location = {
        path = frame.file,
        lnum = frame.lnum,
        col = 1,
        candidates = logline.candidates(frame.source),
      },
    }
  end
  if logline.omitted(clean) then return { level = M.LEVEL.PLAIN, faint = true } end
  local throwable = logline.throwable(clean)
  if throwable then
    return { level = M.LEVEL.ERROR, location = locations_of(clean)[1], throwable = throwable }
  end
  -- Node's own frames are in Node: `at Module._compile
  -- (node:internal/modules/cjs/loader:1873:14)` read as a file
  -- `internal/modules/cjs/loader` that nothing can open.
  if clean:find('node:', 1, true) and clean:find('^%s*at .-node:%a') then
    return { level = M.LEVEL.PLAIN, faint = true }
  end

  local level, location = level_of(clean), locations_of(clean)[1]
  -- `/bin/sh: line 1: 4242 Abort trap: 6  $t` is the shell reporting on a
  -- command it ran: line 1 of the command string, not of the shell's binary.
  if location and is_shell(location.path) then location = nil end
  -- Go has no warnings, and its compiler and vet say so by not saying
  -- `error`: `./main.go:6:14: undefined: x`. The column tells them from what
  -- a test logs, `main_test.go:12: …`, which has none.
  if level == M.LEVEL.PLAIN and location and location.path:find('%.go$')
      and clean:find('^%s*%S+%.go:%d+:%d+: ') then
    level = M.LEVEL.ERROR
  end
  return { level = level, location = location }
end

--- Where a class Spring's report names may be: its source under every
--- root, in every language, for the runner to look for — and the class, so
--- that the file it finds is opened where the class is declared.
local function class_location(name)
  local candidates = {}
  for _, source in ipairs(logline.class_sources(name)) do
    for _, candidate in ipairs(logline.candidates(source)) do candidates[#candidates + 1] = candidate end
  end
  local _, class = logline.qualified(name, 1)
  return { path = name, lnum = 1, col = 1, candidates = candidates, class = class:match('^[^$]+') }
end

--- Mark Spring's failure report in place: which lines are its headings and
--- its text, and, for a sentence that names a class and points nowhere else,
--- the class as where it goes. "Parameter 0 of constructor in
--- com.example.demo.OrderController required a bean" is about a file.
local function mark_analysis(lines)
  local texts = {}
  for index, line in ipairs(lines) do texts[index] = line.text end
  for index, role in pairs(logline.analysis(texts)) do
    local line = lines[index]
    line.analysis = role
    if role == 'text' and not line.location then
      local name = logline.class_name(line.text)
      if name then line.location = class_location(name) end
    end
  end
end

--- Mark Spring Boot's banner in place: its picture as art, its version line
--- as the one that says which Spring Boot.
local function mark_banner(lines)
  local texts = {}
  for index, line in ipairs(lines) do texts[index] = line.text end
  for index, role in pairs(logline.banner(texts)) do lines[index].banner = role end
end

--- How far a message is looked for from its place: past a frame's quoted
--- source and the carets under it.
local NEAR = 8

local function indented(text) return text:find('^%s') ~= nil end

--- Python's frame, which is where its exception was when it is the last one.
local function python_frame(line)
  return line.location ~= nil and line.text:find('^%s+File ".-", line %d+') ~= nil
end

--- Whether a line is how Python names an exception: `KeyError: 'x'`, or a
--- class alone, `KeyboardInterrupt`.
local function python_exception(text)
  if text:find('^[%a_][%w_%.]*: .') then return true end
  local name = text:match('^[%a_][%w_%.]*$')
  return name ~= nil and name:find('%f[%w]%u[%w_]*$') ~= nil
end

--- The function a goroutine's frame is in, from the line above it:
--- `main.(*Store).put(0x1400010e000)`, `created by main.main in goroutine 1`.
local function go_function(text)
  if #text > 400 then return nil end
  return text:match('^created by (%S+)') or text:match('^(%S+)%(.-%)$')
end

--- Mark, in place, the places whose message is on another line: the place
--- gets `message`, and `message_level` when the message says how bad it is.
---
--- Read line by line, these lists were places with nothing to say. rustc
--- writes `error[E0382]: …` and then ` --> src/main.rs:4:20` under it; Python
--- names its exception under the last frame; Node quotes the source under
--- `file.js:1` and then says what it threw; a goroutine's frame is a path
--- under the function it is in. A message, once found, is kept: a later read
--- whose window starts below it does not take it back.
local function mark_messages(lines)
  local panic, told = nil, false
  for index, line in ipairs(lines) do
    local text, location = line.text, line.location

    -- rustc: the line above ` --> ` is what it is about.
    if location and text:find('^%s*%-%->%s') then
      for back = index - 1, math.max(1, index - 3), -1 do
        local above = lines[back]
        if not indented(above.text) then
          if above.text:find('^%a+%[?%w*%]?: ') then line.message, line.message_level = above.text, above.level end
          break
        end
      end
    end

    -- Python: the first line out of the frames is the exception, and it is
    -- the innermost frame's — the last one above it. `KeyError: 'x'`, or a
    -- class alone: `KeyboardInterrupt`.
    if index > 1 and indented(lines[index - 1].text) and python_exception(text) then
      for back = index - 1, math.max(1, index - NEAR), -1 do
        local above = lines[back]
        if not indented(above.text) then break end
        if python_frame(above) then
          above.message, above.message_level = text, M.LEVEL.ERROR
          break
        end
      end
    end

    -- Node: `/w/x.js:1`, the source, a caret, and then what was thrown.
    if location and text:find('^%S+:%d+$') then
      for ahead = index + 1, math.min(#lines, index + 3) do
        if lines[ahead].text:find('^%s*%^+%s*$') then
          for after = ahead + 1, math.min(#lines, ahead + 2) do
            local said = lines[after]
            if said.text:find('%S') then
              if not indented(said.text) then line.message, line.message_level = said.text, M.LEVEL.ERROR end
              break
            end
          end
          break
        end
      end
    end

    -- Go: a panic is said once, and is the first frame's below it that is
    -- not the runtime's own; every frame is the function above it.
    if text:find('^panic: ') or text:find('^fatal error: ') then panic, told = line, false end
    if location and text:find('^\t') and location.path:find('%.go$') and index > 1 then
      local fn = go_function(lines[index - 1].text)
      if fn then
        if panic and not told and not fn:find('^runtime%.') then
          line.message, line.message_level, told = panic.text, M.LEVEL.ERROR, true
        elseif not line.message then
          line.message = 'in ' .. fn
        end
      end
    end
  end
end

--- Structure a whole run's output: text, severity and location per line, plus
--- the counts a header wants to show.
function M.parse(output)
  local raw = to_lines(output)
  local lines = { }
  local errors, warnings = 0, 0

  for index, line in ipairs(raw) do
    -- One read of the line answers both questions: `text` is what it says,
    -- which is what severity and locations are decided from, and `spans` is
    -- what it looked like, which is what the panel paints. Taking the text
    -- from anywhere else is how the two come to disagree about the same bytes.
    local marked = ansi.spans(line)
    local clean = marked.text
    local facts = read(clean)
    local level = facts.level
    if level == M.LEVEL.ERROR then errors = errors + 1 end
    if level == M.LEVEL.WARN then warnings = warnings + 1 end
    lines[index] = {
      text = clean,
      level = level,
      location = facts.location,
      spans = marked.spans,
      log = facts.log,
      faint = facts.faint,
      frame = facts.frame,
      throwable = facts.throwable,
    }
  end

  mark_analysis(lines)
  mark_banner(lines)
  mark_messages(lines)

  return {
    lines = lines,
    counts = { lines = #lines, errors = errors, warnings = warnings },
  }
end

--- The lines whose level is in `mask`. No mask means everything.
function M.filter(parsed, mask)
  if not mask then return parsed.lines end
  local kept = {}
  for _, line in ipairs(parsed.lines) do
    -- PLAIN is zero, so it only survives a mask that names it explicitly.
    if bit.band(line.level, mask) ~= 0 then kept[#kept + 1] = line end
  end
  return kept
end

-- ---------------------------------------------------------------------------
-- Quickfix
-- ---------------------------------------------------------------------------

--- How far back from new lines the multi-line shapes are looked for again.
--- The longest of them — a failure report with a long description — is a
--- couple of dozen lines.
M.CONTEXT = 100

--- Add output to what has been parsed, as it arrives.
---
--- Output comes in pieces cut wherever the pipe happened to be read, and a
--- piece parsed by itself knows nothing of the one before: Spring's banner
--- arriving in two halves kept two rows of its art, and a failure report whose
--- `APPLICATION FAILED TO START` came in one piece and its `Description:` in
--- the next was not a report at all — the most useful words of the run, drawn
--- as plain text. The shapes that span lines are looked for again across the
--- join, so what is read does not depend on where the reads fell.
--- @param parsed table  as `parse` returns; added to in place
--- @param output string|string[]
--- @return table chunk  the new lines alone, as `parse` returns them
function M.extend(parsed, output)
  local chunk = M.parse(output)
  local lines = parsed.lines
  local first = #lines + 1
  for _, line in ipairs(chunk.lines) do lines[#lines + 1] = line end

  if first > 1 and #chunk.lines > 0 then
    local window = {}
    for index = math.max(1, first - M.CONTEXT), #lines do window[#window + 1] = lines[index] end
    mark_analysis(window)
    mark_banner(window)
    mark_messages(window)
  end

  parsed.counts.errors = parsed.counts.errors + chunk.counts.errors
  parsed.counts.warnings = parsed.counts.warnings + chunk.counts.warnings
  parsed.counts.lines = #lines
  return chunk
end

--- What Spring's failure report says went wrong: the words under its
--- `Description:`, as one sentence, or nil when the output has no report.
--- @param parsed table
--- @return string|nil
function M.failure(parsed)
  local words, inside = {}, false
  for _, line in ipairs(parsed.lines) do
    if line.analysis == "heading" then
      if inside then break end
      inside = line.text:find("Description:", 1, true) ~= nil
    elseif inside and line.analysis == "text" then
      words[#words + 1] = vim.trim(line.text)
    elseif inside and line.text:find("%S") then
      break
    end
  end
  return #words > 0 and table.concat(words, " ") or nil
end

--- The lines at the levels in `mask`, each with what it brought with it.
---
--- `filter` keeps a line by its own level, which is right for counting and
--- loses the point of an error: the exception under it and the frames under
--- that are plain lines. Here a kept line keeps the lines after it up to the
--- next one that has a level or is a log record of its own — the stack trace
--- stays with the record that threw it.
--- @param parsed table
--- @param mask number|nil  LEVEL bits; nil keeps everything
--- @return table lines
function M.with_context(parsed, mask)
  if not mask then return parsed.lines end
  local kept, keeping = {}, false
  for _, line in ipairs(parsed.lines) do
    if bit.band(line.level, mask) ~= 0 then
      keeping = true
    elseif line.log or line.level ~= M.LEVEL.PLAIN then
      keeping = false
    end
    if keeping then kept[#kept + 1] = line end
  end
  return kept
end

--- What may follow a path, to be cut out of the message with it: bash's
--- `: line 3: `, Perl's ` line 2.`, and the compilers' `:12:5: ` or `(7,3)`.
local AFTER_PATH = { ': line %d+:%s*', ' line %d+[%.,]?%s*', '[:(][%d,:%)]*%s*' }

local TYPE_OF = {
  [M.LEVEL.ERROR] = 'E',
  [M.LEVEL.WARN] = 'W',
  [M.LEVEL.INFO] = 'I',
}

--- A path as the run saw it, made one the editor can open.
---
--- Quickfix reads a relative name against the editor's own directory, and a
--- run may have been somewhere else — a project task runs at the project's
--- root — so from `src/deep` the compiler's `src/a.c` was a new, empty buffer
--- beside the editor. Absolute paths, and runs with no directory, are left
--- as they are.
local function rooted(path, cwd)
  if not cwd or cwd == '' or path:sub(1, 1) == '/' then return path end
  return (cwd:gsub('/+$', '')) .. '/' .. (path:gsub('^%./', ''))
end

--- Navigable entries, in quickfix's own shape. Only lines carrying a location
--- make it: a list full of unjumpable rows is worse than a short one.
---
--- A location that only knows where its file *may* be — a stack frame, which
--- names `OrderController.java` and whose package says which directory, or
--- a path Lua cut short to its last sixty characters — is given to `resolve`, which answers with the path or with nothing, and
--- nothing leaves it out: an entry that opens an empty buffer is worse than
--- none. Without a `resolve` it is listed under the name it gave.
--- @param parsed table
--- @param cwd string|nil  where the run ran, for its relative paths
--- @param resolve? fun(location: table): string|nil, integer|nil  where a frame's file is, and its line
---   when only the file can say (a class's declaration)
function M.to_quickfix(parsed, cwd, resolve)
  local items = {}
  for _, line in ipairs(parsed.lines) do
    if line.location then
      -- The path already lives in `filename`; repeating it in the text wastes
      -- the width quickfix has for the message itself. Wherever it starts,
      -- not only at the front: a pipeline's step puts `[make:build] ` there.
      local text = line.text:gsub('^%s*', '')
      local message = text
      -- A frame keeps its whole line: `at …OrderController.<init>` is what it
      -- says, and the file it names is only half of where it is.
      if not line.location.candidates then
        local path, from, to = vim.pesc(line.location.path), nil, nil
        for _, after_path in ipairs(AFTER_PATH) do
          from, to = text:find(path .. after_path)
          if from then break end
        end
        if from then
          local before, after = text:sub(1, from - 1), text:sub(to + 1)
          -- The word that introduced the place goes with it when the place
          -- ended the sentence: "unused variable 'x' at" says nothing, and
          -- neither does Node's "at a (".
          if after:match('^%s*$') then
            before = before:gsub('%s*%($', '')
            before = before:gsub('%s+[Aa][Tt]%s*$', ''):gsub('%s+[Ii][Nn]%s*$', ''):gsub('%s+[Ff][Rr][Oo][Mm]%s*$', '')
            before = before:gsub('%s+$', '')
          else
            -- And when it was all that came before: Ruby's `from x.rb:4:in
            -- `<main>'` is a caller, and where in it is the news.
            before = before:gsub('^[Ff]rom%s+$', '')
          end
          message = before .. after
        end
        -- Python's frame: `File "x.py", line 4, in <module>` is the place and
        -- then the function, and only the function is news to the list.
        local scope = text:match('^File ".-", line %d+, (in .+)$')
        if scope then message = scope end
      end
      local filename, lnum = rooted(line.location.path, cwd), nil
      if resolve and (line.location.candidates or line.location.elided or line.location.search) then filename, lnum = resolve(line.location) end
      if filename then
        items[#items + 1] = {
          filename = filename,
          lnum = lnum or line.location.lnum,
          col = line.location.col,
          text = line.message or message,
          type = TYPE_OF[line.message_level or line.level] or '',
        }
      end
    end
  end
  return items
end

-- ---------------------------------------------------------------------------
-- Test totals
-- ---------------------------------------------------------------------------

--- The shapes the common test runners print their totals in.
local TOTALS = {
  -- cargo: test result: ok. 12 passed; 3 failed
  function(line)
    local passed, failed = line:match('(%d+) passed[;,]%s*(%d+) failed')
    return passed, failed
  end,
  -- jest: Tests: 2 failed, 8 passed, 10 total
  function(line)
    local failed, passed = line:match('(%d+) failed,%s*(%d+) passed')
    return passed, failed
  end,
  -- maven/surefire: Tests run: 15, Failures: 2
  function(line)
    local run, failures = line:match('Tests run:%s*(%d+),%s*Failures:%s*(%d+)')
    return run, failures
  end,
  -- pytest, vitest, go test: `9 passed in 18.34s`, with the zero left unsaid.
  -- Last of the matchers on purpose: a line that names both counts is read by
  -- one of the shapes above rather than half-read by this one.
  function(line)
    local passed = line:match('(%d+) passed%f[%W]')
    if passed and not line:find('failed') then return passed, '0' end
    return nil, nil
  end,
}

--- Pass and fail counts, when the output states them. Nil when it does not —
--- inventing a summary from nothing would be worse than showing none.
function M.summary(parsed)
  for _, line in ipairs(parsed.lines) do
    for _, matcher in ipairs(TOTALS) do
      local passed, failed = matcher(line.text)
      if passed and failed then
        return { passed = tonumber(passed), failed = tonumber(failed) }
      end
    end
  end
  return nil
end

--- Lines that are an error only because something before them was: make's
--- own "*** … Error 1" and clang's tally of what it already said.
local function echo_of_an_error(line)
  return line:match("^%S-make%S-: %*%*%*") or line:match("^%d+ errors? generated")
end

--- Whether `path` is a header nobody working on the project edits
--- (core.system_headers).
M.system_header = require("ported.core.system_headers").is

--- For the error on line `at`, which is in a system header: the project's own
--- place in it. A note after it in the project first — "previous definition
--- is here", the line that clashed — then the project file whose include led
--- there, nearest first. nil when the project is in neither.
local function project_place(lines, at)
  for j = at + 1, #lines do
    local plain = vim.trim(text.strip_ansi(lines[j].text or ""))
    if lines[j].level == M.LEVEL.ERROR and not echo_of_an_error(plain) then break end
    if plain:find(": note:", 1, true) then
      local place = M.locations(plain)[1]
      if place and place.lnum and not M.system_header(place.path) then return place end
    end
  end
  for j = at - 1, 1, -1 do
    local plain = vim.trim(text.strip_ansi(lines[j].text or ""))
    local path, lnum = plain:match("^In file included from (.-):(%d+)")
    if not path then path, lnum = plain:match("^from (.-):(%d+)") end
    if not path then break end
    if not M.system_header(path) then return { path = path, lnum = tonumber(lnum) } end
  end
  return nil
end

--- The first thing a failed run said was wrong, the line the panel paints
--- first: a compiler error with its place (`src/x.c:12`, and what follows
--- `error:`); else Apple ld's "Undefined symbols …" with its first symbol,
--- which is left plain here; else the first other error line (clang's "linker
--- command failed"). nil when nothing was. make's echo and clang's tally are
--- never the reason.
--- @param parsed table  as M.parse returns it
--- @return {where: string?, reason: string}|nil
function M.first_error(parsed)
  local loose, undefined
  local lines = parsed.lines
  for i, line in ipairs(lines) do
    local plain = vim.trim(text.strip_ansi(line.text or ""))
    if not undefined and plain:match("^Undefined symbols for architecture") then
      local symbol = lines[i + 1] and text.strip_ansi(lines[i + 1].text or ""):match('^%s*"(.-)"')
      undefined = plain:gsub(":$", "") .. (symbol and (": " .. symbol) or "")
    elseif line.level == M.LEVEL.ERROR and not echo_of_an_error(plain) then
      local place = M.locations(plain)[1]
      if place and place.lnum then
        if M.system_header(place.path) then place = project_place(lines, i) or place end
        return {
          where = ("%s:%d"):format(place.path, place.lnum),
          reason = vim.trim(plain:match(":%s*fatal error:%s*(.*)$") or plain:match(":%s*error:%s*(.*)$") or plain),
        }
      end
      loose = loose or plain
    end
  end
  local reason = undefined or loose
  return reason and { reason = reason } or nil
end

return M
