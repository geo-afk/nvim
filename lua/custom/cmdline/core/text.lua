-- nvim-cmdline/core/text.lua
-- Display-width string helpers.
--
-- completion.lua had trunc()/pad_to() and ui.lua had truncate_label(), which
-- did almost the same thing by different rules: truncate_label() counted BYTES
-- (#text), so a label of multi-byte glyphs was cut far too early, while trunc()
-- counted display cells.  One implementation, cell-based, in the pure layer.

local M = {}

local strwidth = vim.api.nvim_strwidth

---Display width in cells.
---@param s string
---@return integer
function M.width(s)
  return type(s) == "string" and strwidth(s) or 0
end

---Truncate `s` to at most `max_cells` display cells, appending "…" when cut.
---@param s string
---@param max_cells integer
---@return string
function M.truncate(s, max_cells)
  if type(s) ~= "string" then
    return ""
  end
  if type(max_cells) ~= "number" or max_cells <= 0 then
    return ""
  end
  if strwidth(s) <= max_cells then
    return s
  end
  if max_cells == 1 then
    return "…"
  end
  local t = s
  while #t > 0 and strwidth(t) > max_cells - 1 do
    t = t:sub(1, -2)
  end
  return t .. "…"
end

---Pad `s` on the right until it occupies exactly `cells` display cells.
---@param s string
---@param cells integer
---@return string
function M.pad(s, cells)
  s = type(s) == "string" and s or ""
  local w = strwidth(s)
  if w >= cells then
    return s
  end
  return s .. string.rep(" ", cells - w)
end

---Truncate then pad, so the result is exactly `cells` wide.
---@param s string
---@param cells integer
---@return string
function M.fit(s, cells)
  return M.pad(M.truncate(s, cells), cells)
end

return M
