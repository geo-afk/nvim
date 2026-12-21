--- The environment a run's child process deserves.
---
--- The panel reads a job through a pipe rather than a pseudo-terminal, which
--- is what makes the output *data* — no cursor movement to undo, no wrapping
--- decided by a width the job guessed at, every line arriving whole. It has
--- one cost, and the cost is everything downstream of `isatty`: a tool that
--- cannot see a terminal turns its colours off and starts buffering its
--- output in blocks. Both are the same mistaken conclusion — that nobody is
--- watching — and both are told otherwise here.
---
--- Only tools that publish a variable for it are covered. `gcc` and `clang`
--- want `-fdiagnostics-color=always` on the command line and have no
--- environment switch, so their diagnostics still arrive plain and are
--- coloured by severity like any other output.
---
--- Pure: an environment in, the additions to it out. Nothing is ever
--- overridden — a person who exported `FORCE_COLOR=0` meant it, and
--- `NO_COLOR` is honoured as the convention says, by its presence alone.
local M = {}

--- Asking for colour, in each spelling a family of tools reads.
M.COLOUR = {
  -- Node, and everything built on it: npm, jest, vitest, eslint, prettier,
  -- tsc, bun, deno.
  FORCE_COLOR = '1',
  -- The BSD and macOS convention, which CMake, Ninja and clang-format read.
  CLICOLOR = '1',
  CLICOLOR_FORCE = '1',
  -- What the terminal would have said for itself.
  COLORTERM = 'truecolor',
  -- Tools with their own switch.
  CARGO_TERM_COLOR = 'always',
  RUST_LOG_STYLE = 'always',
  PY_COLORS = '1',
  GTEST_COLOR = 'yes',
  -- .NET writes its sequences only when it believes the console can show them.
  DOTNET_SYSTEM_CONSOLE_ALLOW_ANSI_COLOR_REDIRECTION = '1',
}

--- Asking to be told things as they happen rather than at the end.
M.STREAMING = {
  -- Python buffers stdout in blocks when it is not a terminal, so a test run
  -- that prints as it goes arrives all at once once it is over.
  PYTHONUNBUFFERED = '1',
  -- C's stdio does the same, and worse: a program that printed and then
  -- crashed took the lines still in its buffer with it, so the panel showed
  -- the crash and none of what led to it. macOS's libc reads this itself —
  -- it is all `stdbuf -o L` sets — so it reaches a program through any shell.
  -- Line-buffered is what a terminal would have given it.
  _STDBUF_O = 'L',
}

--- https://no-color.org — the variable being present at all is the request.
local function refused(environment)
  return environment['NO_COLOR'] ~= nil
end

--- The additions from `wanted` that `environment` has not already decided.
local function additions(wanted, environment)
  local out = {}
  for name, value in pairs(wanted) do
    if environment[name] == nil then out[name] = value end
  end
  return out
end

--- What to set so a program prints in colour.
--- @param environment table|nil  the environment the editor was started in
--- @return table<string, string>
function M.color(environment)
  environment = environment or {}
  if refused(environment) then return {} end
  return additions(M.COLOUR, environment)
end

--- What to set so a program's output arrives while it is still running.
--- @param environment table|nil
--- @return table<string, string>
function M.streaming(environment)
  return additions(M.STREAMING, environment or {})
end

--- Everything a run's child should be told. Buffering is not a colour, so
--- `NO_COLOR` does not turn the streaming off with it.
--- @param environment table|nil
--- @return table<string, string>
function M.job(environment)
  environment = environment or {}
  local out = M.color(environment)
  for name, value in pairs(M.streaming(environment)) do out[name] = value end
  return out
end

return M
