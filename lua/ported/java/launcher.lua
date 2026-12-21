--- The program the language server is actually started with.
---
--- Problem
--- ───────
--- LazyVim's java extra builds jdtls's command once, in the plugin's `opts`
--- function:
---
---     local cmd = { vim.fn.exepath("jdtls") }
---
--- `opts` runs when the Java filetype first loads, and lazy.nvim keeps what
--- it returns for the rest of the session. `exepath` answers the empty
--- string for a program it cannot find, so on a machine where mason has not
--- finished installing jdtls — a fresh checkout of this configuration, which
--- is exactly when a Java file is opened to see whether it works — the
--- command is:
---
---     { "", "--jvm-arg=-javaagent:…/mason/share/jdtls/lombok.jar", … }
---
--- and the editor says the language server "is either not installed, missing
--- from PATH, or not executable" about a program that is the empty string.
--- The sentence is true and it names nothing, so the reader looks at the JVM
--- arguments, which are the only thing in the message that reads like a
--- cause. Mason finishing the download a second later does not help: the
--- re-triggered `FileType` runs the same cached command.
---
--- So the command is resolved again on every attach, which is where this is
--- called from — `full_cmd` in `lua/plugins/java.lua`. Three things come out
--- of that:
---
---   * a jdtls that arrived after the filetype loaded is used, with no
---     restart, because mason re-triggers `FileType` when an install lands;
---   * a command that still cannot run names `jdtls` rather than nothing;
---   * a `-javaagent:` whose jar is not on this machine is dropped, because
---     the JVM refuses to start over one and a language server that does not
---     start costs more than lombok's accessors do.
---
--- Pure: a command and a description of the machine go in, a command and a
--- list of problems come out. `executable` and `readable` are injected, so
--- what is installed where the specs run never decides what they assert.
local M = {}

--- What a command that cannot be resolved carries as its program.
---
--- Not the empty string: this ends up in the editor's own "not installed,
--- missing from PATH, or not executable" message, and that message is only
--- useful if it names the program it is about. It is also the name a `PATH`
--- that changes later would find on its own.
M.NAME = "jdtls"

--- The jar an argument of this shape names, or nil for anything else.
---
--- Only `-javaagent:` is a path. Every other `--jvm-arg=` here is a flag —
--- `-XX:+UseParallelGC`, `-Xlog:disable` — with nothing on the filesystem to
--- look for. A javaagent may carry options after an `=`, which are not part
--- of the jar's name.
---
---@param argument string
---@return string|nil
local function javaagent_jar(argument)
  local jar = argument:match("^%-%-jvm%-arg=%-javaagent:(.+)$") or argument:match("^%-javaagent:(.+)$")
  return jar and (jar:match("^([^=]+)=") or jar) or nil
end

--- Where to look for a program, and how to ask about the ones found.
---
--- A class rather than an inline table type: the inline form held two
--- function types, and luadoc stopped reading it at the first of them — so
--- `probe.readable`, the third field, was an undefined field at every use.
---
--- @class java.launcher.Probe
--- @field candidates string[] where to look, in order of preference
--- @field executable fun(path: string): boolean
--- @field readable fun(path: string): boolean
--- @field variable? fun(name: string): string|nil the value of an environment variable a jar's path names

--- `text` with each `$NAME` and `${NAME}` that `variable` knows put in; one
--- it does not know is left as it was written.
---
--- The extra writes lombok's path as `vim.fn.expand("$MASON/…")` when the
--- Java filetype first loads, and a Java file opened as the editor starts
--- gets there before mason has set `$MASON`: `expand` leaves a variable it
--- does not know alone. The JVM does not expand it either, so the path is
--- put together here, at the attach, where the variable can be answered.
---@param text string
---@param variable? fun(name: string): string|nil
---@return string
local function expanded(text, variable)
  if not variable then return text end
  local out = text:gsub("%${([%a_][%w_]*)}", variable)
  out = out:gsub("%$([%a_][%w_]*)", variable)
  return out
end

--- The command `cmd` with a program that runs on this machine.
---
--- `probe.candidates` is where to look, in the caller's order of preference;
--- the command's own first entry is tried before any of them, since a
--- command that already names a working jdtls should keep naming it. Empty
--- strings among the candidates are skipped rather than treated as a
--- program — `exepath` answers with one, and so does an unexpanded
--- environment variable.
---
---@param cmd string[]|nil The launcher and its arguments; not modified.
---@param probe java.launcher.Probe
---@return string[] cmd, string[] problems
function M.resolve(cmd, probe)
  cmd = cmd or {}
  local arguments = {}
  for i = 2, #cmd do arguments[#arguments + 1] = cmd[i] end

  local problems = {}

  local program
  local candidates = { cmd[1] }
  vim.list_extend(candidates, probe.candidates or {})
  for _, candidate in ipairs(candidates) do
    if type(candidate) == "string" and candidate ~= "" and probe.executable(candidate) then
      program = candidate
      break
    end
  end

  if not program then
    program = M.NAME
    problems[#problems + 1] = ("%s is not on this machine yet: mason may still be "):format(M.NAME)
      .. "fetching it (:Mason), or install it with :MasonInstall jdtls."
  end

  local out = { program }
  for _, argument in ipairs(arguments) do
    local jar = javaagent_jar(argument)
    if jar then argument = expanded(argument, probe.variable) end
    if jar and not probe.readable(expanded(jar, probe.variable)) then
      -- Said out loud rather than dropped quietly: without lombok's agent
      -- every generated accessor in a `@Data` class comes up unresolved,
      -- which looks like a broken project rather than a missing jar.
      problems[#problems + 1] =
        ("%s is not here, so the Java agent that needs it was left off the command."):format(jar)
    else
      out[#out + 1] = argument
    end
  end

  return out, problems
end

return M
