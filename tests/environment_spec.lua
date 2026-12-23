-- tests/environment_spec.lua
-- What processes started from the editor are given, and what plugins are asked
-- to install: things that only go wrong on one system, or on a fresh one.

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

-- ── The project's JDK on PATH ───────────────────────────────────────────────
do
  local environment = require("ported.java.toolchain.choose").environment
  local candidates = { { home = "C:/jdk-17" }, { home = "C:/jdk-21" } }
  local windows = environment({ home = "C:/jdk-21" }, "C:/jdk-17/bin;C:/Git/cmd", candidates, nil, ";")
  eq(windows.PATH, "C:/jdk-21/bin;C:/Git/cmd", "drive letters survive, and the other JDK is taken off")

  local unix = environment({ home = "/jdk-21" }, "/jdk-17/bin:/usr/bin", { { home = "/jdk-17" } }, nil, ":")
  eq(unix.PATH, "/jdk-21/bin:/usr/bin", "and the same with a colon")
end

-- ── A virtualenv in front of PATH ───────────────────────────────────────────
do
  local dir = vim.fn.tempname()
  local bin = vim.fn.has("win32") == 1 and "Scripts" or "bin"
  vim.fn.mkdir(dir .. "/.venv/" .. bin, "p")
  vim.fn.writefile({}, dir .. "/.venv/pyvenv.cfg")
  local source = table.concat(vim.fn.readfile("lua/custom/terminal_manager/venv.lua"), "\n")
  assert(not source:find('.. ":" ..', 1, true), "PATH is joined with this system's delimiter")
  local venv = require("custom.terminal_manager.venv")
  local info = (venv.detect or venv.detect_for or venv.find)(dir)
  local delimiter = vim.fn.has("win32") == 1 and ";" or ":"
  eq(vim.split(info.env.PATH, delimiter, { plain = true })[1], dir .. "/.venv/" .. bin, "its bin is an entry of its own")
  vim.fn.delete(dir, "rf")
end

-- ── Parsers ─────────────────────────────────────────────────────────────────
do
  local source = table.concat(vim.fn.readfile("lua/plugins/treesitter.lua"), "\n")
  assert(source:find("ts.install(", 1, true), "the listed parsers are installed by something")
end

print("environment_spec: ok")
