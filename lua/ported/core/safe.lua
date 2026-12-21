-- Error-boundary helper delegating reports to errors.report (target vim.notify).
local M = {}

---@param label string
---@param fn function
---@param ... any
---@return boolean ok
---@return any result
function M.call(label, fn, ...)
  local ok, result = xpcall(fn, debug.traceback, ...)
  if not ok then
    local msg = tostring(result or "error"):gsub("\n.*", "")
    pcall(function()
      require("ported.errors").report("Config", (label and label ~= "" and (label .. ": ") or "") .. msg, vim.log.levels.ERROR)
    end)
    return false, result
  end
  return true, result
end

---@param module_name string
---@return any|nil
function M.optional_require(module_name)
  local ok, mod = pcall(require, module_name)
  if ok then
    return mod
  end
  return nil
end

---@param source string
---@return fun(message: any, level?: integer, opts?: table)
function M.notifier(source)
  return require("ported.errors").notifier(source)
end

---@param command string
---@param label? string
---@return boolean ok
---@return any result
function M.cmd(command, label)
  return M.call(label or ("Command :" .. tostring(command) .. " failed"), function()
    vim.cmd(command)
  end)
end

---@param label string
---@param fn function
---@return function
function M.wrap(label, fn)
  return function(...)
    local ok, result = M.call(label, fn, ...)
    if ok then
      return result
    end
  end
end

return M
