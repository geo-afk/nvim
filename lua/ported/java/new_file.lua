--- A new Java file starts as a type: the kind is asked, the rest is written.
---
--- `:e src/main/java/com/acme/Cart.java` on a file that is not there, or a
--- `Cart.java` made empty in the file tree (`a` in the explorer writes an
--- empty file and opens it), asks which kind of type it is — class,
--- interface, enum, record, abstract class, annotation, exception, a class
--- with a main method, a JUnit 5 test — the likeliest first, so `<CR>` takes
--- it. The package comes from the path, else from a Java file beside it
--- (`java.skeleton`). The cursor is left where the typing starts, in insert
--- mode. Escape leaves the file empty.
---
--- `:JavaNewType` asks again for the current buffer, when it is empty.
local M = {}

local L = vim.log.levels
local notify = require("ported.core.safe").notifier("Java")

local empty = require("ported.utils.buffers").empty
local head_lines = require("ported.utils.file").head_lines

--- The package of a file whose path does not say: the one a Java file in
--- the same directory declares.
local function neighbour_package(path)
  local skeleton = require("ported.java.skeleton")
  for _, other in ipairs(vim.fn.glob(vim.fs.joinpath(vim.fs.dirname(path), "*.java"), false, true)) do
    if other ~= path then
      local package = skeleton.package_in(head_lines(other, 60))
      if package then return package end
    end
  end
  return nil
end

--- The indent the buffer will be typed in: `java.style` has set it from the
--- project by the time this asks.
local function indent_of(buffer)
  if not vim.bo[buffer].expandtab then return "\t" end
  local width = vim.bo[buffer].shiftwidth
  if width == 0 then width = vim.bo[buffer].tabstop end
  return (" "):rep(width > 0 and width or 4)
end

--- Put lines in an empty buffer and the cursor where typing starts.
local function write(buffer, lines, cursor)
  if not vim.api.nvim_buf_is_valid(buffer) or not empty(buffer) then return end
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  local window = vim.fn.bufwinid(buffer)
  if window ~= -1 and cursor then
    vim.api.nvim_win_set_cursor(window, cursor)
    if window == vim.api.nvim_get_current_win() then
      -- At the cursor's column, which may be the end of the line.
      vim.cmd(cursor[2] >= #lines[cursor[1]] and "startinsert!" or "startinsert")
    end
  end
end

--- Ask which kind the file is and write it.
--- @param buffer integer
--- @param opts {loud: boolean|nil}|nil  say why nothing was written
function M.fill(buffer, opts)
  opts = opts or {}
  local function why(message)
    if opts.loud then notify(message, L.WARN) end
  end
  if not vim.api.nvim_buf_is_valid(buffer) then return end
  if not empty(buffer) then return why("The buffer is not empty") end
  local path = vim.api.nvim_buf_get_name(buffer)
  local skeleton = require("ported.java.skeleton")
  local package, bad = skeleton.package_of(path)
  if package == nil then package = neighbour_package(path) end
  if bad then
    -- Written as the path says, since that is the package the compiler
    -- expects; what it cannot be is said here, once, rather than left to
    -- a syntax error on the first line.
    local reason = skeleton.not_a_name(bad)
    local instead = reason == "is a Java keyword" and (" (%ss, say)"):format(bad) or ""
    notify(('%s will not compile: "%s" %s. Rename the directory%s.'):format(package, bad, reason, instead), L.WARN)
  end
  local lines, cursor = skeleton.special(path, package)
  if lines then return write(buffer, lines, cursor) end
  local name = skeleton.type_name(path)
  if not name then return why(vim.fs.basename(path) .. " is not a Java type name") end
  vim.ui.select(skeleton.kinds(name, path), {
    prompt = ("New %s%s"):format(name, package and package ~= "" and (" in " .. package) or ""),
    format_item = function(kind) return skeleton.LABELS[kind] end,
  }, function(kind)
    if not kind then return end
    local rendered, at = skeleton.render(kind, { name = name, package = package, indent = indent_of(buffer) })
    write(buffer, rendered, at)
  end)
end

--- A Java buffer opened: when it is new or empty, ask after the editor has
--- finished opening it, so the question is over the file's own window.
local function opened(buffer)
  require("ported.core.autocmd").when_editable(buffer, M.fill)
end

function M.setup()
  local group = vim.api.nvim_create_augroup("java_new_file", { clear = true })
  vim.api.nvim_create_autocmd("BufNewFile", {
    group = group,
    pattern = "*.java",
    callback = function(args) opened(args.buf) end,
    desc = "A new Java file starts as a type",
  })
  vim.api.nvim_create_autocmd("BufReadPost", {
    group = group,
    pattern = "*.java",
    callback = function(args) opened(args.buf) end,
    desc = "An empty Java file starts as a type",
  })
  require("ported.core.command").register({
    { name = "JavaNewType", callback = function() M.fill(vim.api.nvim_get_current_buf(), { loud = true }) end,
      opts = { nargs = 0, desc = "Write a class, interface, enum, record… into this empty Java file" } },
  })
end

return M
