--- Which part of a buffer is worth looking at.
---
--- Every inline annotator in this configuration answers the same question
--- before it does anything: which lines can the reader actually see, plus
--- enough margin that a small scroll does not fall off the end. Two of them
--- — bits/engine.lua and colors/engine.lua — had already answered it, in
--- byte-for-byte identical copies of the same twelve lines. The third,
--- qol/todo.lua, had not, and scanned the whole buffer on every keystroke:
--- 14 ms of a 16.5 ms tick on a 2,000-line file, and linear in the file from
--- there.
---
--- The arithmetic is pure and lives in `bounds`; `range` is the four lines
--- that ask the editor where its windows are looking.
local M = {}

--- Lines kept either side of what is on screen.
---
--- Wide enough that scrolling does not immediately leave the annotated
--- region, narrow enough that the work stays proportional to a screen rather
--- than to a file. Per system, in perf/profile.lua.
M.MARGIN = 100

--- How much of a buffer to annotate when no window is showing it.
---
--- There is no viewport to speak of, but a buffer can still be annotated
--- ahead of being displayed, so a bounded prefix is done rather than either
--- nothing or everything. Per system, in perf/profile.lua.
M.FALLBACK = 300

--- The lines to annotate, given what is on screen.
---
--- `first`/`last` are one-based and inclusive, as `line("w0")`/`line("w$")`
--- report them. `last == 0` means no window is showing the buffer.
---
--- @param first number  topmost visible line, or math.huge when none
--- @param last number   bottommost visible line, or 0 when none
--- @param count number  lines in the buffer
--- @param margin number|nil
--- @param fallback number|nil
--- @return number first, number last  one-based, inclusive, clamped
function M.bounds(first, last, count, margin, fallback)
  count = math.max(0, math.floor(tonumber(count) or 0))
  margin = math.max(0, math.floor(tonumber(margin) or M.MARGIN))
  fallback = math.max(0, math.floor(tonumber(fallback) or M.FALLBACK))

  if last == 0 then
    return 1, math.min(count, fallback)
  end
  return math.max(1, first - margin), math.min(count, last + margin)
end

--- The lines of `buffer` worth annotating right now.
---
--- A buffer can be shown in several windows at once, scrolled to different
--- places; the union is annotated, because each of them is being read.
---
--- `line()` takes the window to answer about as its second argument, which
--- is what the two readings below rely on. The first version switched into
--- each window with `nvim_win_call` to ask about "this one" — a window
--- context switch and a closure allocation per window, twice, every time an
--- annotator rendered. Seven annotators repaint on a scroll, so on three
--- windows that was forty-two switches to read six numbers; naming the
--- window instead costs 0.80 µs against 1.55 µs for the same answer.
---
--- @param buffer number
--- @param margin number|nil
--- @param fallback number|nil
--- @return number first, number last  one-based, inclusive
function M.range(buffer, margin, fallback)
  if not vim.api.nvim_buf_is_valid(buffer) then return 1, 0 end

  local first, last = math.huge, 0
  for _, window in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(window) == buffer then
      first = math.min(first, vim.fn.line("w0", window))
      last = math.max(last, vim.fn.line("w$", window))
    end
  end

  return M.bounds(first, last, vim.api.nvim_buf_line_count(buffer), margin, fallback)
end

return M
