--- The analysis the automatic pass runs on a worker thread: text in,
--- results out, nothing of the editor touched (`utils.parallel`).
local M = {}

--- LuaJIT's default cap is 1,000 traces. A big file's analysis needs about
--- 1,400, and a state that reaches the cap flushes every compiled trace and
--- compiles them all again: four flushes on 20k lines, +30 ms of 175.
local JIT_OPTIONS = "maxtrace=4000"

local tuned = false

--- Raise the trace cap in this LuaJIT state. Called by `analyze` only on a
--- worker thread, whose state is its own; the editor's is never changed.
function M.tune()
  if tuned then return end
  tuned = true
  jit.opt.start(JIT_OPTIONS)
end

--- @param input { lines: string[], ft: string }
--- @return table[] # one per function, as `formula.analyze_all` gives them
function M.analyze(input)
  if vim.is_thread() then M.tune() end
  local parser = require("ported.complexity.parsers").for_filetype(input.ft)
  if not parser then return {} end
  local spans = parser(input.lines)
  if #spans == 0 then return {} end
  return require("ported.complexity.formula").analyze_all(input.lines, spans, input.ft)
end

return M
