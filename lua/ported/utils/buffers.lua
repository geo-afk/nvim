--- Buffers by what they hold.
---
--- `bufnr(name)` reads its argument as a pattern when no buffer has that
--- exact name, so a path with `[` or `*` in it can find another file's
--- buffer; every caller that wanted "the buffer of this file", or its lines,
--- had written its own.
local M = {}

--- The loaded buffer holding the file `path`, or nil.
---
--- `bufnr` looks for the exact name first — the way the editor names a
--- buffer, `/var` resolved to `/private/var` and a relative name to its full
--- one, which a plain comparison of names misses — and only when none has it
--- reads `path` as a pattern: with app/i/page.tsx open, app/[id]/page.tsx
--- answered app/i's buffer. So its answer is checked to be the same file.
--- @param path string
--- @return integer|nil
function M.loaded(path)
  if not path or path == "" then return nil end
  local buffer = vim.fn.bufnr(path)
  if buffer <= 0 or not vim.api.nvim_buf_is_loaded(buffer) then return nil end
  local name = vim.api.nvim_buf_get_name(buffer)
  if name == path then return buffer end
  local full = vim.fn.fnamemodify(path, ":p")
  local real = vim.uv.fs_realpath(full)
  if real then return vim.uv.fs_realpath(name) == real and buffer or nil end
  -- Not on disk (a buffer not saved yet): as names, as the editor makes them.
  return vim.fn.fnamemodify(name, ":p") == full and buffer or nil
end

--- The lines of the file `path`: its buffer's when it is loaded — what is
--- being edited, saved or not — else the file's on disk; nil when there is
--- neither.
--- @param path string
--- @return string[]|nil
function M.lines(path)
  local buffer = M.loaded(path)
  if buffer then return vim.api.nvim_buf_get_lines(buffer, 0, -1, false) end
  if vim.fn.filereadable(path) ~= 1 then return nil end
  local ok, lines = pcall(vim.fn.readfile, path)
  return ok and lines or nil
end

--- Whether `buffer` holds nothing: one line, and it empty.
--- @param buffer integer
--- @return boolean
function M.empty(buffer)
  return vim.api.nvim_buf_line_count(buffer) == 1 and vim.api.nvim_buf_get_lines(buffer, 0, 1, false)[1] == ""
end

return M
