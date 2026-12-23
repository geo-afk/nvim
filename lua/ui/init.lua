--- The one door to the interface: `require("ui")`.
---
--- Everything the editor draws lives under `lua/ui/`. A feature opens windows,
--- asks questions and offers lists through here, so they all look and behave
--- alike. Submodules load on first use.
---
---   ui.input(opts, cb)      a line of text        (`vim.ui.input`'s signature)
---   ui.select(items, o, cb) one of several        (`vim.ui.select`'s signature)
---   ui.picker(items, opts)  a list with actions, `/` search, `filter`, `preview`
---   ui.panel(rows, opts)    a float of canvas rows
---   ui.terminal(cmd, opts)  a command in a floating terminal
---   ui.window, ui.buffer …  any submodule, by name
local M = {}

function M.input(opts, on_confirm)
  return require("ui.prompt").input(opts, on_confirm)
end

function M.select(items, opts, on_choice)
  return require("ui.prompt").select(items, opts, on_choice)
end

function M.panel(rows, opts)
  return require("ui.window").panel(rows, opts)
end

--- These two names are also submodules, so they are reached with
--- `require("ui.picker")` / `require("ui.terminal")` when the rest is needed.
function M.picker(items, opts)
  return require("ui.picker").open(items, opts)
end

function M.terminal(cmd, opts)
  return require("ui.terminal").create_terminal(cmd, opts)
end

--- Take over `vim.ui.input` and `vim.ui.select`.
function M.setup()
  require("ui.prompt").setup()
end

return setmetatable(M, {
  __index = function(_, name)
    return require("ui." .. name)
  end,
})
