--- A Java file keeps the indentation it has.
---
--- google-java-format writes Google Java Style — two spaces — and this
--- configuration formats Java with it on every save, a window left being a
--- save. Most Java is four spaces: Maven's, Spring's and IntelliJ's
--- defaults. So in somebody else's project every save rewrote the whole file,
--- and the buffer, two wide, typed two-space lines into a four-space file.
---
--- What a file is decides, as `indent.file` says: an `.editorconfig`, the
--- file as it was read, the Java files beside a new one, and Google Java
--- Style when there is nothing to go by. The same tool writes four spaces
--- as its AOSP style; tabs it cannot write, so a tab-indented file goes to
--- jdtls, which formats with the buffer's own tab settings.
---
--- `formatter_args` and `indent.file.decide` are pure; `of_buffer` reads
--- the editor and the disk.
local file = require("ported.indent.file")
local rules = require("ported.indent.rules")
local head_lines = require("ported.utils.file").head_lines

local M = {}

--- Which indentation a file is written in, from what is known.
M.decide = file.decide

--- What google-java-format is told for a file indented `indent`, or nil
--- when it writes no style that file is in.
--- @param indent {tabs: boolean}|{width: integer}|nil
--- @return string[]|nil
function M.formatter_args(indent)
  if not indent or indent.width == 2 then return {} end
  if indent.width == 4 then return { "--aosp" } end
  return nil
end

local function java(name) return name:match("%.java$") ~= nil end

local function read(path) return head_lines(path, 400) end

--- What a buffer is written in: as it was read, not as it has been typed
--- since.
--- @param buffer integer
--- @return {tabs: boolean}|{width: integer}|nil
function M.of_buffer(buffer)
  return file.of_buffer(buffer, java)
end

--- The command the runner's `fmt` verb runs on `path`, read from the disk —
--- `-i` formats the file there — or nil and why not.
--- @param path string
--- @return string|nil command
--- @return string|nil why not
function M.fmt_command(path)
  local indent = M.decide({ own = rules.detect(read(path)), siblings = file.siblings(path, java) })
  local args = M.formatter_args(indent)
  if not args then
    return nil, "google-java-format writes spaces only, and this file is indented with "
      .. (indent and indent.tabs and "tabs" or ("%d spaces"):format(indent and indent.width or 0))
  end
  return table.concat(vim.list_extend({ "google-java-format" }, vim.list_extend(args, { "-i", "%" })), " ")
end

--- The runner's `fmt` for Java: the same formatter `lua/plugins/formatting.lua`
--- gives conform, and the same choice of style, so `;rf` and `<leader>cf` do
--- not disagree about what formatted Java looks like. Registered from here
--- rather than listed in the runner's catalog, which would make the runner
--- depend on Java. `-i` edits the file in place, which is what the runner's
--- `fmt` verb means everywhere else.
--- @return table[]
function M.tasks()
  return {
    {
      name = "google-java-format",
      when = { filetype = "java", exe = "google-java-format" },
      fmt = function(path) return M.fmt_command(path) end,
    },
  }
end

--- conform's google-java-format, told the file's style: AOSP for four
--- spaces, and not at all for tabs, where conform falls back to jdtls.
--- @return table
function M.conform_formatter()
  return {
    prepend_args = function(_, ctx) return M.formatter_args(M.of_buffer(ctx.buf)) or {} end,
    condition = function(_, ctx) return M.formatter_args(M.of_buffer(ctx.buf)) ~= nil end,
  }
end

--- Indent a Java buffer the way its file is: four spaces for a four-space
--- file, tabs for a tab one. An `.editorconfig` that says otherwise is
--- applied after this, and wins.
local function apply(buffer)
  file.apply(buffer, M.of_buffer(buffer))
end

function M.setup()
  require("ported.runner").register(M.tasks())
  local group = vim.api.nvim_create_augroup("java_style", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "java",
    callback = function(args) apply(args.buf) end,
    desc = "Indent a Java buffer the way its file is",
  })
  -- Deferred to VimEnter, so the files opened with the editor are here first.
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buffer) and vim.bo[buffer].filetype == "java" then apply(buffer) end
  end
end

return M
