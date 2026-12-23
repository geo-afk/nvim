-- Lightweight error/notification adapter wired to target config's vim.notify (ui/messages.lua).
local M = {}

local function format_msg(source, message)
  local text = tostring(message or "")
  if source and source ~= "" then
    return text
  end
  return text
end

---@param source string
---@param message any
---@param level? integer
---@param opts? table
function M.report(source, message, level, opts)
  level = level or vim.log.levels.INFO
  local notify_opts = vim.tbl_extend("force", { title = source ~= "" and source or nil }, opts or {})
  local text = format_msg(source, message)
  if vim.in_fast_event() then
    vim.schedule(function()
      vim.notify(text, level, notify_opts)
    end)
  else
    vim.notify(text, level, notify_opts)
  end
end

---@param source string
---@return fun(message: any, level?: integer, opts?: table)
function M.notifier(source)
  return function(message, level, opts)
    M.report(source, message, level, opts)
  end
end

function M.error(source, message, opts)
  M.report(source, message, vim.log.levels.ERROR, opts)
end

function M.warn(source, message, opts)
  M.report(source, message, vim.log.levels.WARN, opts)
end

function M.info(source, message, opts)
  M.report(source, message, vim.log.levels.INFO, opts)
end

return M
