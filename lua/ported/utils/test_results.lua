--- A test run's tally and its one-line summary, whatever ran it: the C test
--- runner (c_tests.output) and the JUnit report reader (java.junit_report)
--- both answer with these.
local M = {}

--- How many passed, failed and were skipped.
--- @param results {status: "passed"|"failed"|"skipped"}[]
--- @return {passed: integer, failed: integer, skipped: integer}
function M.counts(results)
  local out = { passed = 0, failed = 0, skipped = 0 }
  for _, result in ipairs(results) do out[result.status] = out[result.status] + 1 end
  return out
end

--- `3 passed, 1 failed in 1.2 s`: passed always, the others when not zero.
--- @param counts {passed: integer, failed: integer, skipped: integer}
--- @param seconds number|nil
--- @return string
function M.summary(counts, seconds)
  local parts = { ("%d passed"):format(counts.passed) }
  if counts.failed > 0 then parts[#parts + 1] = ("%d failed"):format(counts.failed) end
  if counts.skipped > 0 then parts[#parts + 1] = ("%d skipped"):format(counts.skipped) end
  return ("%s in %.1f s"):format(table.concat(parts, ", "), seconds or 0)
end

local GLYPH = { passed = "mark.check", failed = "mark.cross", skipped = "mark.dot" }
local GROUP = { passed = "UiSuccess", failed = "UiError", skipped = "UiFaint" }

--- The sign a test's result is drawn with beside it, as extmark options.
--- @param status "passed"|"failed"|"skipped"
--- @return { sign_text: string, sign_hl_group: string }
function M.sign(status)
  return { sign_text = require("ported.ui.glyphs").get(GLYPH[status]), sign_hl_group = GROUP[status] }
end

return M
