--- The tools mason installed, findable by the editor that installed them.
---
--- Problem
--- ───────
--- mason.nvim keeps every binary it installs in one directory,
--- `stdpath("data")/mason/bin`, and prepends that directory to `$PATH` — in
--- its own `setup`. But mason is loaded lazily (LazyVim declares it
--- `cmd = "Mason"`), so until something pulls it in, that directory is not on
--- the editor's `$PATH` and `vim.fn.executable` says no about tools that are
--- sitting on disk. Measured on this machine, before mason had loaded:
---
---   stylua          installed, executable=false
---   shellcheck      installed, executable=false
---   golangci-lint   installed, executable=false
---   sqlfluff        installed, executable=false
---
--- Anything that resolves a command name in that window — a formatter, a
--- linter, a language server's `cmd` — does not find it, and the failure looks
--- like "the tool is not installed" rather than "the editor has not been told
--- where it is".
---
--- The directory does not need mason to be known: it is a fixed path under
--- `stdpath("data")`. So this says it at startup, costing one string join, and
--- mason's own prepend later becomes a no-op rather than the first time
--- anything could work.
---
--- Pure core: `split` and `prepended` are string arithmetic over a `$PATH`,
--- with the delimiter passed in. `apply` is the one line that touches the
--- environment.
local M = {}

--- A `$PATH` as its entries, with the empties dropped.
---
--- A doubled or trailing delimiter means "the current directory" to some
--- shells and nothing to others, and neither reading is worth carrying into a
--- list this will rebuild.
---
--- @param path string|nil
--- @param delimiter string
--- @return string[]
function M.split(path, delimiter)
  local entries = {}
  for entry in tostring(path or ""):gmatch("([^" .. delimiter .. "]+)") do
    entries[#entries + 1] = entry
  end
  return entries
end

--- `dir` at the front of `path`, exactly once.
---
--- Any copy already in the list is removed rather than left behind, for two
--- reasons. Applying this twice — a reload, a second `setup` — must not grow
--- the variable; and a directory already present but further back is not
--- doing the job, because an older copy of the same tool earlier in the list
--- is the one that would be found. mason's own `PATH = "prepend"` puts it
--- first, and this agrees with it.
---
--- @param path string|nil  the `$PATH` to rewrite
--- @param dir string|nil  the directory to put first; nil or "" changes nothing
--- @param delimiter string
--- @return string
function M.prepended(path, dir, delimiter)
  if type(dir) ~= "string" or dir == "" then
    return table.concat(M.split(path, delimiter), delimiter)
  end
  local kept = { dir }
  for _, entry in ipairs(M.split(path, delimiter)) do
    if entry ~= dir then kept[#kept + 1] = entry end
  end
  return table.concat(kept, delimiter)
end

--- Where mason installs everything: what it sets `$MASON` to, once loaded.
---
--- Spelled out rather than asked of `mason-registry`, which is the whole
--- point: asking would load the plugin this exists to not have to wait for.
--- @return string
function M.mason_root()
  return vim.fs.joinpath(vim.fn.stdpath("data"), "mason")
end

--- Where mason puts the binaries it installs.
--- @return string
function M.bin_dir()
  return vim.fs.joinpath(M.mason_root(), "bin")
end

--- Put that directory on this editor's `$PATH`, first, and say where mason
--- is in `$MASON` as its setup will — unless something already has.
---
--- `$MASON` because plugins read it before mason is loaded: LazyVim's java
--- extra writes lombok's agent as `vim.fn.expand("$MASON/…")` when the Java
--- filetype first loads, and a Java file opened as the editor starts got
--- `$MASON/…` or `/share/…`, a jar that is nowhere, so the agent was dropped.
function M.apply()
  local delimiter = require("ported.utils.platform").path_delimiter()
  vim.env.PATH = M.prepended(vim.env.PATH, M.bin_dir(), delimiter)
  if vim.env.MASON == nil or vim.env.MASON == "" then vim.env.MASON = M.mason_root() end
end

return M
