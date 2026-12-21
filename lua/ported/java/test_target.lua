--- Which test a cursor is in, and the build command that runs it.
---
--- A JVM project's tests are run by its build — Maven's Surefire, Gradle's
--- `test` task — because that is where a Spring test's context, resources,
--- profiles and test classpath come from. This says what to ask the build
--- for: one method, one class, or all of them.
---
--- Pure: a path and the file's lines in, names and arguments out.
local dispatch = require("ported.runner.dispatch")

local M = {}

M.ANNOTATIONS = { "Test", "ParameterizedTest", "RepeatedTest", "TestFactory", "TestTemplate" }

local IS_TEST = {}
for _, name in ipairs(M.ANNOTATIONS) do IS_TEST[name] = true end

--- Keywords a Java statement may start with before a call, which a method
--- declaration's return type never is.
local NOT_A_TYPE = { ["return"] = true, ["new"] = true, ["else"] = true, ["throw"] = true, ["case"] = true }

--- The method a line declares, or nil: `void says_hello() {`, `fun breaks()`,
--- `` fun `adds two numbers`() ``.
local function declared(line)
  local kotlin = line:match("fun%s+`([^`]+)`%s*%(") or line:match("fun%s+([%a_][%w_]*)%s*%(")
  if kotlin then return kotlin end
  if line:match(";%s*$") then return nil end
  local type_name, name = line:match("([%w_<>%[%]%.]+)%s+([%a_][%w_]*)%s*%(")
  if type_name and not NOT_A_TYPE[type_name] and not line:match("^%s*//") then return name end
  return nil
end

--- The class a line declares, or nil: `class WhenShouting {`,
--- `inner class Deeper`, `interface Contract`.
local function class_declared(line)
  -- Its annotations are not part of it: `@Nested class WhenShouting {`.
  local bare = line:gsub("@[%w_.]+%s*%b()", ""):gsub("@[%w_.]+", "")
  return bare:match("^%s*[%w%s]*%f[%a]class%s+([%a_][%w_]*)") or bare:match("^%s*[%w%s]*%f[%a]interface%s+([%a_][%w_]*)")
end

--- A line's code: its comments gone and its strings emptied, so a brace or a
--- bracket in either is not one. `state` carries a block comment or a text
--- block from one line to the next.
local function code_of(line, state)
  local out, at, length = {}, 1, #line
  while at <= length do
    if state.block or state.text then
      local closer = state.block and "*/" or '"""'
      local close = line:find(closer, at, true)
      if not close then break end
      state.block, state.text = nil, nil
      at = close + #closer
    else
      local char = line:sub(at, at)
      if line:sub(at, at + 1) == "//" then break end
      if line:sub(at, at + 1) == "/*" then
        state.block, at = true, at + 2
      elseif line:sub(at, at + 2) == '"""' then
        state.text, at = true, at + 3
        out[#out + 1] = '""'
      elseif char == '"' or char == "'" then
        local close = at + 1
        while close <= length and line:sub(close, close) ~= char do
          close = close + (line:sub(close, close) == "\\" and 2 or 1)
        end
        out[#out + 1] = char .. char
        at = close + 1
      elseif char == "`" then
        -- A Kotlin name: `adds (two) numbers` is a name, brackets and all.
        local close = line:find("`", at + 1, true) or length
        out[#out + 1] = line:sub(at, close)
        at = close + 1
      else
        out[#out + 1] = char
        at = at + 1
      end
    end
  end
  return table.concat(out)
end

--- A test file's classes and methods, and the lines each spans.
---
--- A class nested in another is `Outer$Inner`, which is what both builds
--- call it: a `@Nested` class's tests are that class's, and two classes may
--- each have a `greets`. Braces are counted outside brackets only — an
--- annotation's `{ "a", "b" }` and a lambda's body are inside them — and a
--- declaration is one at the depth of a class's body.
--- @param lines string[]|nil
--- @return {classes: table[], methods: table[]}
---   classes: { name, binary, line, first, last }
---   methods: { name, class, line, first, last, test }
function M.outline(lines)
  local classes, methods = {}, {}
  local state, stack = {}, {}
  local depth, brackets = 0, 0
  local pending, open
  local annotations, first = {}, nil

  local function close_method(last)
    if open then open.last, open = last, nil end
  end

  for index, raw in ipairs(lines or {}) do
    local line = code_of(raw, state)
    local body = #stack > 0 and stack[#stack].depth + 1 or 0
    if depth == body and brackets == 0 and not pending and line:match("%S") then
      local found = {}
      for name in line:gmatch("@([%a_][%w_]*)") do found[#found + 1] = name end
      local class = class_declared(line)
      local method = not class and #stack > 0 and declared(line) or nil
      if class or method then
        vim.list_extend(annotations, found)
        close_method((first or index) - 1)
        if class then
          pending = { name = class, line = index, first = first or index }
        else
          local is_test = false
          for _, annotation in ipairs(annotations) do is_test = is_test or IS_TEST[annotation] == true end
          open = { name = method, class = stack[#stack].binary, line = index, first = first or index, last = index, test = is_test, depth = depth }
          methods[#methods + 1] = open
        end
        annotations, first = {}, nil
      elseif #found > 0 and line:match("^%s*@") then
        vim.list_extend(annotations, found)
        first = first or index
      else
        -- A field, an initialiser: what was annotated was not a method.
        annotations, first = {}, nil
      end
    end
    for char in line:gmatch("[%(%){}]") do
      if char == "(" then
        brackets = brackets + 1
      elseif char == ")" then
        brackets = math.max(0, brackets - 1)
      elseif brackets == 0 and char == "{" then
        if pending then
          local outer = stack[#stack]
          local class = {
            name = pending.name, binary = (outer and outer.binary .. "$" or "") .. pending.name,
            line = pending.line, first = pending.first, last = #lines, depth = depth,
          }
          classes[#classes + 1] = class
          stack[#stack + 1] = class
          pending = nil
        end
        depth = depth + 1
      elseif brackets == 0 and char == "}" then
        depth = math.max(0, depth - 1)
        if open and depth == open.depth then close_method(index) end
        if #stack > 0 and stack[#stack].depth == depth then
          close_method(index)
          stack[#stack].last = index
          stack[#stack] = nil
        end
      end
    end
  end
  close_method(#(lines or {}))
  return { classes = classes, methods = methods }
end

--- The class a test file holds: its package and its file name.
--- @param path string
--- @param lines string[]
--- @return string
function M.class(path, lines)
  local name = path:match("([^/\\]+)%.%w+$") or path
  local package = M.package(lines)
  return package and (package .. "." .. name) or name
end

--- The package a file says it is in, or nil.
--- @param lines string[]|nil
--- @return string|nil
function M.package(lines)
  for _, line in ipairs(lines or {}) do
    local package = line:match("^%s*package%s+([%w_.]+)")
    if package then return package end
  end
  return nil
end

--- What the cursor (1-based line) is in: the test method it is in, on, or on
--- an annotation of, and the class that is in — `Outer$Inner` for a nested
--- one. In a class and no test, the class alone; outside every class,
--- neither.
--- @param lines string[]
--- @param cursor integer
--- @return {class: string|nil, method: string|nil}
function M.at(lines, cursor)
  local outline = M.outline(lines)
  local found = {}
  for _, class in ipairs(outline.classes) do
    -- Classes are in the order they open, so the last that holds the cursor
    -- is the innermost.
    if class.first <= cursor and cursor <= class.last then found.class = class.binary end
  end
  for _, method in ipairs(outline.methods) do
    if method.test and method.first <= cursor and cursor <= method.last then
      found.class, found.method = method.class, method.name
    end
  end
  return found
end

--- The test method the cursor is in, or nil when it is in no test.
--- @param lines string[]
--- @param cursor integer
--- @return string|nil
function M.method(lines, cursor)
  return M.at(lines, cursor).method
end

--- The 1-based line a method is declared on, or nil. `class` (`Outer$Inner`,
--- with or without its package) says whose, where two classes in a file each
--- have one of the name.
--- @param lines string[]|table  the file's lines, or their `outline`
--- @param method string
--- @param class string|nil
--- @return integer|nil
function M.line_of(lines, method, class)
  local outline = lines and lines.methods and lines or M.outline(lines)
  local binary = class and class:match("([^.]+)$") or nil
  local fallback
  for _, entry in ipairs(outline.methods) do
    if entry.name == method then
      if not binary or entry.class == binary then return entry.line end
      fallback = fallback or entry.line
    end
  end
  -- A class the file does not declare by that name (a Kotlin file's class
  -- need not be the file's): the first method of the name.
  return fallback
end

--- The 1-based line a class is declared on, or nil.
--- @param lines string[]|table  the file's lines, or their `outline`
--- @param class string  `Outer$Inner`, with or without its package
--- @return integer|nil
function M.class_line(lines, class)
  local outline = lines and lines.classes and lines or M.outline(lines)
  local binary = class:match("([^.]+)$")
  for _, entry in ipairs(outline.classes) do
    if entry.binary == binary then return entry.line end
  end
  return nil
end

--- Whether a file is a test: in a test source set, or named as one.
--- @param path string
--- @return boolean
function M.is_test(path)
  if path:find("/src/test/", 1, true) or path:match("/src/[%w]*[Tt]est[%w]*/") then return true end
  local name = path:match("([^/\\]+)%.%w+$") or ""
  return name:match("Tests?$") ~= nil or name:match("IT$") ~= nil
end

--- The JVM argument that makes a test's JVM wait for a debugger on `port`,
--- on this machine only.
--- @param port integer
--- @return string
function M.jdwp(port)
  return ("-agentlib:jdwp=transport=dt_socket,server=y,suspend=y,address=localhost:%d"):format(port)
end

--- The build tool's arguments for a test run: `target.class` and
--- `target.method` narrow it; neither is every test. Gradle is told to run
--- them even when it thinks them up to date — the same filter twice is
--- otherwise UP-TO-DATE, and runs nothing.
---
--- `opts.module` is a Maven module's path from the top of its reactor, where
--- the command is then run: `-pl module -am` builds the modules it depends
--- on with it, which a module run from its own directory looks for in the
--- local repository and does not find. `opts.debug_port` makes Surefire's
--- JVM wait for a debugger. `opts.init_script` is a Gradle init script — the
--- listener that writes the results down, and the debugger's port.
--- @param tool "maven"|"gradle"
--- @param target {class: string|nil, method: string|nil}
--- @param opts {module: string|nil, debug_port: integer|nil, init_script: string|nil}|nil
--- @return string
function M.command(tool, target, opts)
  opts = opts or {}
  local class, method = target.class, target.method
  if tool == "maven" then
    local task = (opts.module and ("-pl " .. dispatch.quote(opts.module) .. " -am ") or "") .. "test"
    if class then
      local filter = method and (class .. "#" .. method) or class
      task = task .. " -Dtest=" .. dispatch.quote(filter) .. " -Dsurefire.failIfNoSpecifiedTests=false"
    elseif opts.module then
      -- The modules built with it may have no tests at all.
      task = task .. " -Dsurefire.failIfNoSpecifiedTests=false"
    end
    if opts.debug_port then task = task .. " -Dmaven.surefire.debug=" .. dispatch.quote(M.jdwp(opts.debug_port)) end
    return task
  end
  local task = "test --rerun"
  if class then task = task .. " --tests " .. dispatch.quote(method and (class .. "." .. method) or class) end
  if opts.init_script then task = task .. " -I " .. dispatch.quote(opts.init_script) end
  return task
end

--- The Gradle init script that writes every test's result down as the
--- build knows it, a line of JSON each, in `results`.
---
--- Gradle's XML report names a test by its display name — `@DisplayName`'s
--- text, `[3] name = ""` for a parameterised test's third run — and so does
--- not say which method ran. The build's own listener does: the method, the
--- class (a nested one as itself), the project it is in, and what the test
--- printed. `opts.debug_port` makes the test JVM wait for a debugger.
--- @param results string
--- @param opts {debug_port: integer|nil}|nil
--- @return string
function M.gradle_listener(results, opts)
  opts = opts or {}
  local path = "'" .. results:gsub("\\", "\\\\"):gsub("'", "\\'") .. "'"
  local lines = {
    "// Written by Neovim's java.tests: each test's result, by the names the build knows.",
    "import groovy.json.JsonOutput",
    "",
    "allprojects {",
    "  tasks.withType(Test).configureEach { task ->",
    "    def results = new File(" .. path .. ")",
    "    def dir = task.project.projectDir.path",
    "    def said = new java.util.concurrent.ConcurrentHashMap()",
  }
  if opts.debug_port then
    vim.list_extend(lines, {
      "    task.debugOptions {",
      "      enabled.set(true)",
      "      port.set(" .. opts.debug_port .. ")",
      "      server.set(true)",
      "      suspend.set(true)",
      "    }",
    })
  end
  vim.list_extend(lines, {
    "    task.onOutput { desc, event ->",
    "      def text = said.computeIfAbsent(desc.className + '#' + desc.name) { new StringBuffer() }",
    "      if (text.length() < 65536) text.append(event.message)",
    "    }",
    "    task.afterTest { desc, result ->",
    "      def trace = null",
    "      if (result.exception != null) {",
    "        def writer = new StringWriter()",
    "        result.exception.printStackTrace(new PrintWriter(writer))",
    "        trace = writer.toString()",
    "      }",
    "      def output = said.remove(desc.className + '#' + desc.name)",
    "      def line = JsonOutput.toJson([",
    "        dir: dir, 'class': desc.className, name: desc.name, display: desc.displayName,",
    "        status: result.resultType.toString(), time: (result.endTime - result.startTime) / 1000,",
    "        message: result.exception?.message, trace: trace, output: output?.toString(),",
    "      ])",
    "      synchronized (results.path.intern()) { results.append(line + '\\n', 'UTF-8') }",
    "    }",
    "  }",
    "}",
    "",
  })
  return table.concat(lines, "\n")
end

--- Where a build tool writes its JUnit reports, from the module's root.
--- @param tool "maven"|"gradle"
--- @return string
function M.reports(tool)
  return tool == "maven" and "target/surefire-reports" or "build/test-results/test"
end

return M
