--- The shell a viewer of a file as pictures is built on: the image viewer
--- (`lua/image/`) and the PDF viewer (`lua/pdf/`) each wrote it for
--- themselves, line for line. What is drawn, and how, stays theirs.
local M = {}

--- A namespace of `kind`'s that shows in window `win` only: two windows of
--- different sizes show the same buffer at two sizes.
--- @param kind string
--- @param win integer
--- @return integer
function M.ns(kind, win)
  local ns = vim.api.nvim_create_namespace(kind .. ".view." .. win)
  pcall(vim.api.nvim__ns_set, ns, { wins = { win } })
  return ns
end

--- Set `options` on `win` when it starts showing `buf`, remembered in the
--- window variable `var`. Window options are the buffer's in that window,
--- and a window that switches buffer takes another set: dress it each time
--- it starts showing one, not once.
--- @param win integer
--- @param buf integer
--- @param var string
--- @param options table
function M.dress(win, buf, var, options)
  if vim.w[win][var] == buf then return end
  require("ported.ui.window").options(win, options)
  vim.w[win][var] = buf
end

--- `fn` run once on the next tick however often the result is called before
--- it: a resize fires a burst of window events. A failure is reported under
--- `label`.
--- @param label string
--- @param fn function
--- @return fun()
function M.coalesce(label, fn)
  local pending = false
  return function()
    if pending then return end
    pending = true
    vim.schedule(function()
      pending = false
      require("ported.core.safe").call(label, fn)
    end)
  end
end

--- `:w` in `buf` says `message` under `title` and writes nothing; the
--- buffer's group is `group .. buf`, which `M.forget` deletes.
--- @param buf integer
--- @param group string
--- @param title string
--- @param message string
function M.read_only(buf, group, title, message)
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    group = vim.api.nvim_create_augroup(group .. buf, { clear = true }),
    callback = function()
      vim.bo[buf].modified = false
      require("ported.errors").report(title, message, vim.log.levels.INFO)
    end,
  })
end

--- Close a viewer's buffer the way the tab bar closes one, or with
--- `:bdelete` when there is no tab bar.
--- @param buf integer
function M.close(buf)
  local ok = pcall(function() require("ported.window_manager.bar_ui").delete_buffers("this") end)
  if not ok then pcall(vim.api.nvim_command, "bdelete " .. buf) end
end

--- The keys every viewer has, through the viewer's own `map(lhs, fn, desc)`:
--- `o` opens the file outside, `y` copies its path, `<C-l>` clears the
--- screen and `redraw()`s, `q` `close(buf)`s.
--- @param map fun(lhs: string, fn: function, desc: string)
--- @param buf integer
--- @param path fun(): string
--- @param redraw fun()
--- @param close fun(buf: integer)|nil  `M.close` when nil
function M.keys(map, buf, path, redraw, close)
  map("o", function() vim.ui.open(path()) end, "open outside")
  map("y", function()
    vim.fn.setreg("+", path())
    vim.fn.setreg('"', path())
  end, "copy path")
  -- The screen first, cleared (`redraw!` rewrites only what changed): a
  -- sixel painted before it would be wiped by it.
  map("<C-l>", function() vim.cmd("mode") redraw() end, "redraw")
  map("q", function() (close or M.close)(buf) end, "close")
end

--- Let go of closed buffer `buf`: its entry in `store`, the views of it
--- (`remove(win)` for each window in `views` showing it), and its group.
--- @param store table<integer, any>
--- @param views table<integer, { buf: integer }>
--- @param remove fun(win: integer)
--- @param buf integer
--- @param group string  as given to `M.read_only`
function M.forget(store, views, remove, buf, group)
  if not store[buf] then return end
  store[buf] = nil
  for win, view in pairs(views) do
    if view.buf == buf then remove(win) end
  end
  pcall(vim.api.nvim_del_augroup_by_name, group .. buf)
end

return M
