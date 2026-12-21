--- One frame of a native stack as a sanitizer prints it: `#0 0x… in main
--- over_spec.c:3` (Apple clang names a file by its basename), `#2 0x… in
--- run /w/src/run.c:12:5` (llvm-symbolizer), or a library's frame with no
--- source, `#1 0x… in start+0x19f8 (dyld:arm64e+0x31d78)`.
---
--- Pure. Here rather than in memcheck because the runner reads these frames
--- too, and memcheck is built on the runner.
local M = {}

local function strip_ansi(line)
  return (line:gsub("\27%[[%d;]*m", ""))
end

--- `libclang_rt.asan_osx_dynamic.dylib:arm64e+0x41368` and
--- `/lib/x86_64-linux-gnu/libc.so.6+0x29d90` without the offset and the
--- architecture: the library, which is what a reader recognises.
local function module_name(raw)
  return (raw:gsub("%+0x%x+$", ""):gsub(":[%w_]+$", ""))
end

--- One frame of a stack, or nil when the line is not one.
--- @param line string
--- @return MemcheckFrame|nil
function M.parse(line)
  local index, rest = strip_ansi(line):match("^%s*#(%d+)%s+0x%x+%s+(.-)%s*$")
  if not index then return nil end
  local frame = { index = tonumber(index) }

  local body = rest:match("^in%s+(.*)$")
  if not body then
    -- No symbol at all: `(/home/u/a.out+0x401136)`.
    local module = rest:match("^%((.-)%)$")
    frame.module = module and module_name(module) or nil
    return frame
  end

  -- A library frame: `free+0x7c (libclang_rt…dylib:arm64e+0x41368)`. The
  -- parenthesis is the last thing on the line and holds no parenthesis of
  -- its own, which a C++ signature's `at(unsigned long)` never is.
  local func, module = body:match("^(.-)%s+%(([^()]*)%)$")
  if func and module then
    frame.func = func:gsub("%+0x%x+$", "")
    frame.module = module_name(module)
    return frame
  end

  -- A frame with source: the location is the last word, `file:line:col` or
  -- `file:line`; the function is everything before it, spaces and all.
  local name, file, lnum, col = body:match("^(.-)%s+(%S+):(%d+):(%d+)$")
  if not name then name, file, lnum = body:match("^(.-)%s+(%S+):(%d+)$") end
  if name then
    frame.func, frame.file, frame.line, frame.col = name, file, tonumber(lnum), tonumber(col)
    return frame
  end

  frame.func = body
  return frame
end

return M
