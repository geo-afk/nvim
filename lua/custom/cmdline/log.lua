-- nvim-cmdline/log.lua
-- A place for swallowed errors to go.
--
-- ui.lua wrapped 33 calls in bare pcall(), so when something broke it broke
-- invisibly.  The hint row (F4) is the proof: it never rendered on a 1-row
-- window, the extmark call was pcall'd, and nothing ever said so.
--
-- try() keeps the non-fatal behaviour -- a decoration that fails must not take
-- the cmdline down with it -- but records what happened, so :NvimCmdlineErrors
-- can show it.

local M = {}

local MAX = 50

---@class CmdlineLogEntry
---@field when  string
---@field where string
---@field err   string

---@type CmdlineLogEntry[]
local entries = {}

---Run `fn` and record any error instead of discarding it.
---@generic T
---@param where string      short label, e.g. "render_hint"
---@param fn    fun():T     the call to protect
---@return boolean ok
---@return T|string         fn's result, or the error message
function M.try(where, fn)
  local ok, res = pcall(fn)
  if not ok then
    if #entries >= MAX then
      table.remove(entries, 1)
    end
    entries[#entries + 1] = {
      when = os.date("%H:%M:%S"),
      where = tostring(where),
      err = tostring(res),
    }
  end
  return ok, res
end

---@return CmdlineLogEntry[]
function M.entries()
  return entries
end

function M.clear()
  entries = {}
end

---Render the log to a list of display lines.
---@return string[]
function M.render()
  if #entries == 0 then
    return { "nvim-cmdline: no errors recorded" }
  end
  local lines = { ("nvim-cmdline: %d error(s)"):format(#entries), "" }
  for i = #entries, 1, -1 do
    local e = entries[i]
    lines[#lines + 1] = ("%s  %s"):format(e.when, e.where)
    for _, l in ipairs(vim.split(e.err, "\n", { plain = true })) do
      lines[#lines + 1] = "    " .. l
    end
  end
  return lines
end

return M
