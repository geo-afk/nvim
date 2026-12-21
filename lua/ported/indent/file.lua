--- What indentation a file is written in, for a language whose formatter has
--- to be told.
---
--- A formatter with one default style rewrites every file that is in
--- another: google-java-format made every four-space Java file two, and
--- clangd, with no `.clang-format`, did the same to C. The buffer was wrong
--- too, typing two-space lines into a four-space file. So the file decides,
--- in this order: an `.editorconfig` that says, the formatter's own
--- configuration (what the next save will write), the file as it was read,
--- and the files of its kind beside a new one. Nothing to go by is nil, and
--- the language's default.
---
--- `decide` is pure; `siblings` and `of_buffer` read the disk and the
--- editor; `apply` sets a buffer's options. `java.style` and `clangd.style`
--- use them.
local rules = require("ported.indent.rules")
local head_lines = require("ported.utils.file").head_lines

local M = {}

--- @alias indent.file.Indent {tabs: boolean}|{width: integer}

--- Which indentation, from what is known.
--- @param facts {editorconfig: table|nil, config: indent.file.Indent|nil, own: indent.file.Indent|nil, siblings: (indent.file.Indent|false)[]|nil}
---   `own` and each sibling as `indent.rules.detect` says, false for a
---   sibling that says nothing
--- @return indent.file.Indent|nil  nil for the default
function M.decide(facts)
  local editorconfig = facts.editorconfig or {}
  if editorconfig.indent_style == "tab" then return { tabs = true } end
  local size = tonumber(editorconfig.indent_size)
  if size then return { width = size } end
  if facts.config then return facts.config end
  if facts.own then return facts.own end
  for _, sibling in pairs(facts.siblings or {}) do
    if sibling then return sibling end
  end
  return nil
end

--- How many files beside a new one are read for their indentation.
local SIBLINGS = 3

local function read(path) return head_lines(path, 400) end

--- The indentation of up to three files of the same kind in `path`'s
--- directory, false for one that says nothing.
--- @param path string
--- @param same_kind fun(name: string): boolean  whether a file name is one
--- @return (indent.file.Indent|false)[]
function M.siblings(path, same_kind)
  local found = {}
  local dir = vim.fs.dirname(path)
  for name, kind in vim.fs.dir(dir) do
    if kind == "file" and same_kind(name) and dir .. "/" .. name ~= path then
      found[#found + 1] = rules.detect(read(dir .. "/" .. name)) or false
      if #found >= SIBLINGS then break end
    end
  end
  return found
end

--- The indentation of the file a buffer holds, as it was read, not as it
--- has been typed since: two spaces typed into a four-space file before the
--- first save would otherwise make it a two-space file at that save.
--- @param buffer integer
--- @param same_kind fun(name: string): boolean  its neighbours, for a new file
--- @param config indent.file.Indent|nil  what the formatter's configuration says
--- @return indent.file.Indent|nil
function M.of_buffer(buffer, same_kind, config)
  if buffer == 0 then buffer = vim.api.nvim_get_current_buf() end
  local own = vim.b[buffer].file_indent
  if own == nil then
    own = rules.detect(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)) or false
    vim.b[buffer].file_indent = own
  end
  local facts = { editorconfig = vim.b[buffer].editorconfig, config = config, own = own or nil }
  if not facts.own and not config then
    local name = vim.api.nvim_buf_get_name(buffer)
    if name ~= "" then facts.siblings = M.siblings(name, same_kind) end
  end
  return M.decide(facts)
end

--- Set a buffer to type `indent`: four spaces for a four-space file, tabs
--- for a tab one. An `.editorconfig` applied after this still wins.
--- @param buffer integer
--- @param indent indent.file.Indent|nil  nil leaves the buffer as it is
function M.apply(buffer, indent)
  if not indent then return end
  local bo = vim.bo[buffer]
  if indent.tabs then
    bo.expandtab, bo.tabstop, bo.shiftwidth, bo.softtabstop = false, 4, 0, 0
  else
    bo.expandtab, bo.shiftwidth, bo.tabstop, bo.softtabstop = true, indent.width, indent.width, -1
  end
end

return M
