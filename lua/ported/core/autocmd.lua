--- Declarative autocmd registration with one error boundary per callback.
local safe = require("ported.core.safe")
local M = {}

--- Call `fill(buffer)` once the editor has finished what it is doing (opening
--- the file, usually), and only if `buffer` is still a file buffer that can be
--- changed. What a new C or Java file starts with is written this way.
--- @param buffer integer
--- @param fill fun(buffer: integer)
function M.when_editable(buffer, fill)
  vim.schedule(function()
    if vim.api.nvim_buf_is_valid(buffer) and vim.bo[buffer].buftype == "" and vim.bo[buffer].modifiable then
      fill(buffer)
    end
  end)
end

function M.group(name)
  return vim.api.nvim_create_augroup("User" .. name, { clear = true })
end

--- Register `definitions` under `group`, each callback inside its own error
--- boundary.
---
--- A definition is `{ event, desc, opts }`. `desc` names the thing for two
--- audiences at once: it is what `:autocmd` shows, and it is what an error
--- inside the callback is reported as — so it is copied into the options as
--- well as kept for the boundary. It used to be kept only for the boundary,
--- which left every autocmd registered this way with no description in
--- `:autocmd`, which is the one place a reader goes to find out what is
--- watching their buffer.
--- @param group integer  an augroup id, as `M.group` or `nvim_create_augroup` returns
--- @param definitions table[]
function M.register(group, definitions)
  for _, definition in ipairs(definitions) do
    local options = vim.tbl_extend("force", {}, definition.opts or {}, { group = group })
    options.desc = options.desc or definition.desc
    if options.callback then
      local callback = options.callback
      options.callback = function(args)
        safe.call(definition.desc or "Autocmd failed", callback, args)
      end
    end
    vim.api.nvim_create_autocmd(definition.event, options)
  end
end

return M
