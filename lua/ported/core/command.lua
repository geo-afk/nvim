--- Small command helpers. Commands are defined as data at their call sites.
local safe = require("ported.core.safe")
local M = {}

function M.register(definitions)
  for _, definition in ipairs(definitions) do
    vim.api.nvim_create_user_command(definition.name, function(args)
      safe.call("Command :" .. definition.name .. " failed", definition.callback, args)
    end, definition.opts or {})
  end
end

return M
