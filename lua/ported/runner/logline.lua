--- Reading a JVM application's output as what it is.
---
--- A Spring Boot console line is a record: when, how bad, which process,
--- which thread, which class, and then — seventy-odd characters in — what
--- happened. Read as a line of words it is mostly a timestamp, and its
--- severity is whatever its message happens to mention: a DEBUG line about
--- `ErrorMvcAutoConfiguration` is an "error". Read as a record, the level is
--- the level and the message is the part worth the width.
---
--- A stack trace is the same problem twice over. Most of its frames are the
--- framework's, in jars nobody is going to open, and the few that are the
--- application's name a file — `OrderController.java` — that is not where
--- the file is: its package says it is under `com/example/demo/`, below a
--- source root.
---
--- Pure: text in, tables out. Which of the candidate files exists is the
--- runner's question, asked at the boundary.
local M = {}

-- ---------------------------------------------------------------------------
-- Spring Boot's console line
-- ---------------------------------------------------------------------------

--- The levels Logback and Log4j print, and nothing else: a date followed by a
--- word is not a log line unless the word is one of these.
M.LEVELS = { TRACE = true, DEBUG = true, INFO = true, WARN = true, ERROR = true, FATAL = true }

local trim = vim.trim

--- A logger by its class: `o.s.b.w.embedded.tomcat.TomcatWebServer` is
--- `TomcatWebServer`, and an inner class is its own name. The package was
--- abbreviated to fit a column already; what is left of it says nothing.
local function short_logger(logger)
  local last = logger:match("([^.]+)%.?$") or logger
  return last:match("%$([^$]+)$") or last
end

--- A bracket that holds a trace and span id, or nothing — not the thread.
local function correlation(inner)
  local s = trim(inner)
  return s == "" or s:match("^%x+%-%x+$") ~= nil
end

--- Spring Boot's default console line, as its parts, or nil.
---
---   3.x  2026-11-02T10:15:31.412-05:00  INFO 48211 --- [demo] [  main] o.s.b.w.e.t.TomcatWebServer : …
---   2.x  2024-01-15 10:15:30.123 ERROR 12345 --- [nio-8080-exec-1] o.a.c.c.C.[.[.[/] : …
---
--- The application name (3.2 on) and a correlation id (with tracing) are
--- brackets of their own beside the thread's, and are told from it by
--- position and by shape.
--- @param line string|nil
--- @return table|nil  { time, level, pid, thread, app, logger, message }
function M.spring(line)
  if type(line) ~= "string" then return nil end
  local time, rest = line:match("^%d%d%d%d%-%d%d%-%d%d[T ](%d%d:%d%d:%d%d)[%.,]?%d*(.*)$")
  if not time then return nil end
  rest = rest:gsub("^Z", "", 1):gsub("^[%+%-]%d%d:?%d%d", "", 1)

  local level, pid, after = rest:match("^%s+(%u+)%s+(%d+)%s+%-%-%-%s+(.*)$")
  if not (level and M.LEVELS[level]) then return nil end

  local brackets = {}
  while true do
    local inner, tail = after:match("^%[([^%]]*)%]%s*(.*)$")
    if not inner then break end
    if not correlation(inner) then brackets[#brackets + 1] = trim(inner) end
    after = tail
  end

  local logger, message = after:match("^(%S+)%s+:%s?(.*)$")
  if not logger then return nil end

  local app, thread
  if #brackets >= 2 then app, thread = brackets[1], brackets[2] else thread = brackets[1] end

  return {
    time = time,
    level = level,
    pid = pid,
    thread = thread,
    app = app,
    logger = short_logger(logger),
    message = message,
  }
end

-- ---------------------------------------------------------------------------
-- Stack traces
-- ---------------------------------------------------------------------------

--- Where a class's source may be, below a project, in the order to look.
--- The globs are a module one level down — Gradle's `app/`, a multi-module
--- Maven build — which the runner expands; the empty root is `javac` run in
--- the directory the sources are in.
M.SOURCE_ROOTS = {
  "src/main/java", "src/test/java",
  "src/main/kotlin", "src/test/kotlin",
  "src/main/groovy", "src/test/groovy",
  "src/main/scala", "src/test/scala",
  "src", "",
  "*/src/main/java", "*/src/test/java",
  "*/src/main/kotlin", "*/src/test/kotlin",
}

--- Every path, relative to a project, that `source` could be at.
--- @param source string  `com/example/demo/OrderController.java`
--- @return string[]
function M.candidates(source)
  local out = {}
  for _, root in ipairs(M.SOURCE_ROOTS) do
    out[#out + 1] = root == "" and source or (root .. "/" .. source)
  end
  return out
end

--- One frame of a stack trace, or nil.
---
--- `library` is a frame nobody is going to open: from a jar (Spring Boot
--- prints which), from one of the JDK's own modules (`java.base/`), marked as
--- nobody's (`~[na:na]`), or with no line to go to (`Native Method`). The
--- rest are the application's, and `source` is where the package says the
--- file is: the class's package as directories, and the file the frame names
--- — not the class, which for a Kotlin file or an inner class is not it.
---
--- And for drawing: the `indent` it came with, the `call` without its module,
--- and `where` — what is in the parentheses — without the jar after them.
--- @param line string|nil
--- @return table|nil  { library, file, lnum, source, indent, call, where }
function M.frame(line)
  if type(line) ~= "string" then return nil end
  local indent, call, inside, tail = line:match("^(%s*)at%s+([^%s(]+)%(([^)]*)%)(.*)$")
  if not call then return nil end

  -- `java.base/java.lang.Thread.run`, `app//com.example.Main.main`.
  local module, qualified = call:match("^([^/]*)/+(.*)$")
  if not module then qualified = call end
  local library = module ~= nil and module ~= "" and module ~= "app"

  local file, lnum = inside:match("^(.+%.%w+):(%d+)$")
  if not lnum then library = true end
  if tail:find("%.jar[:%]]") or tail:find("%[na:") or tail:find("%[%?:") then library = true end

  -- The method goes, then the class: what is left is the package.
  local class = qualified:match("^(.*)%.[^.]+$") or ""
  local package = class:match("^(.*)%.[^.]+$") or ""
  local source = file and ((package ~= "" and (package:gsub("%.", "/") .. "/") or "") .. file) or nil

  return {
    library = library, file = file, lnum = tonumber(lnum), source = source,
    indent = indent, call = qualified, where = inside,
  }
end

--- The words a throwable's line can start with, before its name.
local THROWABLE_LEADS = { "Caused by: ", "Suppressed: " }

--- A throwable's own line, as its parts, or nil: the cause, a suppressed
--- one, the thread it killed, or a qualified class whose name ends in what
--- throwables end in.
---
--- `lead` is what came before the name (`Caused by: `), `name` the class,
--- `rest` the message with its colon. After a lead the name may be anything,
--- or nothing that reads as one: a cause is a cause.
--- @param line string|nil
--- @return table|nil  { indent, lead, name, rest }
function M.throwable(line)
  if type(line) ~= "string" then return nil end
  local indent, s = line:match("^(%s*)(.*)$")

  local lead
  for _, word in ipairs(THROWABLE_LEADS) do
    if s:sub(1, #word) == word then lead = word end
  end
  lead = lead or s:match('^Exception in thread "[^"]*" ')

  local after = lead and s:sub(#lead + 1) or s
  local name, rest = after:match("^([%a_$][%w_$.]*[%w_$])(:.*)$")
  if not name then name, rest = after:match("^([%a_$][%w_$.]*[%w_$])(%s*)$") end
  rest = rest and rest:gsub("^%s+$", "") or nil

  if lead then
    if not name then return { indent = indent, lead = lead, rest = after } end
    return { indent = indent, lead = lead, name = name, rest = rest }
  end
  -- With nothing before it, only a qualified throwable's name: prose that
  -- names an `ExceptionHandler` is prose.
  if not (name and name:find(".", 1, true)) then return nil end
  if not (name:find("Exception$") or name:find("Error$") or name:find("Throwable$")) then return nil end
  return { indent = indent, lead = "", name = name, rest = rest }
end

--- Whether a line is a throwable's own.
---
--- Asked separately from the words test because that cannot see these:
--- `Exception` inside `NoSuchBeanDefinitionException` has a letter on both
--- sides, so the one line that says what went wrong was the one line not
--- marked.
--- @param line string|nil
--- @return boolean
function M.exception(line)
  return M.throwable(line) ~= nil
end

-- ---------------------------------------------------------------------------
-- Qualified names
-- ---------------------------------------------------------------------------

--- A qualified name as its package and the rest: `com.example.demo.` and
--- `DemoApplication.main`.
---
--- The package is the lower-case parts at the front, up to the first capital
--- — where the class starts — and never the last `keep` parts, which are the
--- class (1) or the class and its method (2) whatever their case.
--- @param name string|nil
--- @param keep number  parts at the end that are never the package
--- @return string package  with its trailing dot, or ""
--- @return string rest
function M.qualified(name, keep)
  if type(name) ~= "string" or name == "" then return "", "" end
  local parts = {}
  for part in (name .. "."):gmatch("([^.]*)%.") do parts[#parts + 1] = part end
  local count = 0
  for index = 1, #parts - keep do
    if not parts[index]:find("^%l") then break end
    count = index
  end
  if count == 0 then return "", name end
  return table.concat(parts, ".", 1, count) .. ".", table.concat(parts, ".", count + 1)
end

--- A qualified name with its package cut to initials, the way Logback cuts a
--- logger to fit its column: `o.s.b.SpringApplication.run`. The class and
--- the method are what a reader is looking for; the package is which jar.
--- @param name string|nil
--- @param keep number  as `qualified`'s
--- @return string
function M.abbreviate(name, keep)
  local package, rest = M.qualified(name, keep)
  return (package:gsub("([^.])[^.]*%.", "%1.")) .. rest
end

--- `... 19 common frames omitted`, and Java's own `... 5 more`.
--- @param line string|nil
--- @return boolean
function M.omitted(line)
  if type(line) ~= "string" then return false end
  return line:find("^%s*%.%.%. %d+ common frames omitted%s*$") ~= nil
    or line:find("^%s*%.%.%. %d+ more%s*$") ~= nil
end

-- ---------------------------------------------------------------------------
-- Spring's failure analysis
-- ---------------------------------------------------------------------------

--- What a build tool says for itself, which is where an application's own
--- words stop: Gradle's verdict, tasks and failure report, Maven's log.
local function build_says(line)
  return line:find("^BUILD %u") or line:find("^> Task ") or line:find("^FAILURE: ")
    or line:find("^%* %u") or line:find("^%[%u+%] ") or line:find("^%d+ actionable task")
end

--- Which lines are Spring's report of why the application did not start.
---
--- After `APPLICATION FAILED TO START` Spring says what went wrong in plain
--- sentences, under `Description:` and `Action:` — the most useful words in
--- the whole run, with no error word in them. The report ends where the log
--- goes on: at the next record, frame or throwable, or where the build that
--- ran the application takes over — Gradle's `BUILD SUCCESSFUL` after a
--- failed start is not part of why it failed.
--- @param lines string[]  the run's lines, without their escapes
--- @return table<integer, "heading"|"text">  by line index; the rest are not the report's
function M.analysis(lines)
  local roles, inside = {}, false
  for index, line in ipairs(lines or {}) do
    if line:find("^%s*APPLICATION FAILED TO START%s*$") then
      inside = true
    elseif inside then
      if M.spring(line) or M.frame(line) or M.throwable(line) or build_says(line) then
        inside = false
      elseif line:find("^%s*Description:%s*$") or line:find("^%s*Action:%s*$") then
        roles[index] = "heading"
      elseif line:find("%S") and not line:find("^%s*%*+%s*$") then
        roles[index] = "text"
      end
    end
  end
  return roles
end

--- The first qualified class a sentence names, as written, or nil:
--- `com.example.demo.OrderController` in "Parameter 0 of constructor in
--- com.example.demo.OrderController required a bean".
---
--- A package of lower-case parts and then a capital: a version (`v3.3.4`), a
--- host (`www.example.com`) and the end of a sentence (`start. Port`) are
--- not one. Anything after the class — a nested class, a method — is left
--- off, because the class is the file.
--- @param line string|nil
--- @return string|nil
function M.class_name(line)
  if type(line) ~= "string" then return nil end
  for token in line:gmatch("[%w_$.]+") do
    local package = {}
    for part in (token:gsub("%.+$", "") .. "."):gmatch("([^.]*)%.") do
      if part:find("^%l[%w_]*$") then
        package[#package + 1] = part
      else
        if #package > 0 and part:find("^%u[%w_$]*$") then return table.concat(package, ".") .. "." .. part end
        break
      end
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- A record's message
-- ---------------------------------------------------------------------------

--- The words after a number that are its unit: `2 ms`, `2.345 seconds`.
local UNITS = {
  ns = true, us = true, ms = true, s = true, sec = true, secs = true, second = true, seconds = true,
  m = true, min = true, mins = true, minute = true, minutes = true, h = true, hours = true,
  B = true, KB = true, MB = true, GB = true, KiB = true, MiB = true, GiB = true,
}

--- A number at `at`, with its unit, or nil: not one inside a name
--- (`nio-8080`, `UTF-8`, `Pool2`), a version (`v3.3.4`) or a word (`8080abc`).
local function number_at(s, at, before)
  if before:find("[%w_$.%-]") then return nil end
  local digits = s:match("^%d[%d.,_]*", at)
  if not digits then return nil end
  digits = digits:gsub("[.,_]+$", "")
  local stop = at + #digits
  local unit = s:match("^%%", stop) or s:match("^ ?(%a+)", stop)
  if unit == "%" then
    stop = stop + 1
  elseif unit and UNITS[unit] then
    stop = s:find(unit, stop, true) + #unit
  end
  if s:find("^[%w_]", stop) then return nil end
  return s:sub(at, stop - 1)
end

--- A quoted name at `at`, or nil: `'orderController'`, `"default"`. An
--- apostrophe has a letter before it, and is not one.
local function quoted_at(s, at, before)
  local quote = s:sub(at, at)
  if (quote ~= "'" and quote ~= '"') or before:find("[%w_]") then return nil end
  local close = s:find(quote, at + 1, true)
  if not close or close == at + 1 or s:find("^[%w_]", close + 1) then return nil end
  return s:sub(at, close)
end

--- An address at `at`, or nil, without the punctuation that ends a sentence.
local function url_at(s, at, before)
  if before:find("[%w_]") then return nil end
  local url = s:match("^%a[%w+.%-]*://[^%s'\"<>%[%]()]+", at)
  return url and (url:gsub("[.,;:]+$", "")) or nil
end

--- An absolute path at `at`, or nil: at least two parts, so that a route
--- (`/error`) is a word. Up to whatever bracket or quote holds it.
local function path_at(s, at, before)
  if before ~= "" and not before:find("[%s%[(=:,'\"]") then return nil end
  local path = s:match("^~?/[^%s/'\"<>%[%]()]+/[^%s'\"<>%[%](),;]*", at)
  return path and (path:gsub("[.:]+$", "")) or nil
end

--- A qualified class at `at`, or nil: a package then a capital, as
--- `class_name` reads one, with whatever follows it in the name — a method.
local function class_at(s, at, before)
  if before:find("[%w_$.]") then return nil end
  local name = s:match("^[%a_$][%w_$]*%.[%w_$.]*[%w_$]", at)
  if not name then return nil end
  local package, rest = M.qualified(name, 1)
  if package == "" or not rest:find("^%u") then return nil end
  return name
end

--- The pieces a message is read for, in the order to try them: an address
--- before a path inside it, a quoted name before a class inside that.
local PIECES = {
  { url_at, "url" }, { path_at, "path" }, { quoted_at, "quoted" }, { class_at, "class" }, { number_at, "number" },
}

--- What a message is made of, in order: `{ text, kind }`, where kind is
--- `number`, `quoted`, `url`, `path` or `class`, or nil for words. Joined,
--- the texts are the message.
---
--- A message is a sentence with its facts inside it: the port, how long it
--- took, which bean, which file. Drawn in one colour, the eye reads the
--- sentence to find them.
--- @param message string|nil
--- @return table[]
function M.pieces(message)
  if type(message) ~= "string" then return {} end
  local out, words, at = {}, {}, 1
  local function flush()
    if #words > 0 then out[#out + 1] = { table.concat(words) }; words = {} end
  end
  while at <= #message do
    local before = at == 1 and "" or message:sub(at - 1, at - 1)
    local hit, kind
    for _, try in ipairs(PIECES) do
      hit = try[1](message, at, before)
      if hit then kind = try[2]; break end
    end
    if hit then
      flush()
      out[#out + 1] = { hit, kind }
      at = at + #hit
    else
      -- On to the next place one could start: a letter, digit, quote or
      -- slash after something that is not part of a name. Every piece
      -- starts at one, and a message is mostly the letters between them.
      local next_start = message:find("[^%w_$.][%w'\"/~]", at)
      local stop = next_start and next_start + 1 or #message + 1
      words[#words + 1] = message:sub(at, stop - 1)
      at = stop
    end
  end
  flush()
  return out
end

-- ---------------------------------------------------------------------------
-- Spring Boot's banner
-- ---------------------------------------------------------------------------

--- The version Spring Boot's banner names, from its last line, or nil.
--- @param line string|nil  ` :: Spring Boot ::                (v3.3.4)`
--- @return string|nil
function M.boot_version(line)
  if type(line) ~= "string" then return nil end
  return line:match("^%s*:: Spring Boot ::%s+%((v?[%w.%-]+)%)%s*$")
end

--- The most lines the banner's picture is above its version.
local BANNER_ART = 8

--- Which lines are Spring Boot's banner: the version line, and the picture
--- above it and the blank below it as art — seven rows of a narrow panel
--- that say which framework, which the version line says in one.
--- @param lines string[]  the run's lines, without their escapes
--- @return table<integer, "art"|"version">
function M.banner(lines)
  local roles = {}
  lines = lines or {}
  for index, line in ipairs(lines) do
    if M.boot_version(line) then
      roles[index] = "version"
      local top = index
      for above = index - 1, math.max(1, index - BANNER_ART - 1), -1 do
        if not lines[above]:find("^[%s%p]*$") then break end
        top = above
      end
      -- A blank above the picture is whatever came before it, not the banner.
      while top < index and not lines[top]:find("%S") do top = top + 1 end
      for above = top, index - 1 do roles[above] = "art" end
      if lines[index + 1] and not lines[index + 1]:find("%S") then roles[index + 1] = "art" end
    end
  end
  return roles
end

--- The extensions a JVM class's source may have, in the order to look.
M.SOURCE_EXTENSIONS = { "java", "kt", "groovy", "scala" }

--- Where, below a source root, a class's file may be: its package as
--- directories and its outermost class as the name, in each language.
--- @param name string  `com.example.demo.OrderController`
--- @return string[]
function M.class_sources(name)
  local package, class = M.qualified(name, 1)
  local base = package:gsub("%.", "/") .. (class:match("^[^$]+") or class)
  local out = {}
  for _, extension in ipairs(M.SOURCE_EXTENSIONS) do out[#out + 1] = base .. "." .. extension end
  return out
end

--- What declares a type, in the JVM's languages.
local DECLARES = { "class", "interface", "enum", "record", "object", "trait" }

--- The line a class is declared on, or nil: `public class OrderController {`,
--- `data class OrderService(`, `interface OrderService`. Not a comment that
--- names it, and not a class whose name only starts with it.
--- @param lines string[]  the source's lines
--- @param class string  its simple name
--- @return integer|nil
function M.declaration(lines, class)
  local name = class:gsub("%W", "%%%0")
  for index, line in ipairs(lines or {}) do
    if not line:find("^%s*//") and not line:find("^%s*/?%*") then
      for _, word in ipairs(DECLARES) do
        if line:find("%f[%w_]" .. word .. "%s+" .. name .. "%f[^%w_$]") then return index end
      end
    end
  end
  return nil
end

return M
