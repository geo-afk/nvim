--- Reading colours out of highlight groups, and mixing them.
---
--- The one place a colour is parsed, looked up or blended; the statusline, the
--- tabline, the command line and the theme's own modules each had a copy.
local M = {}

--- `#rrggbb` for a colour as Neovim hands it over (a number) or as it is
--- written; nil for anything else.
--- @param value any
--- @return string|nil
function M.hex(value)
  if type(value) == "number" then return ("#%06x"):format(value) end
  if type(value) == "string" and value:match("^#%x%x%x%x%x%x$") then return value end
  return nil
end

--- @param value any
--- @return integer|nil r, integer|nil g, integer|nil b
function M.rgb(value)
  local hex = M.hex(value)
  if not hex then return nil end
  return tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
end

local function join(r, g, b)
  local function byte(c) return math.max(0, math.min(255, math.floor(c + 0.5))) end
  return ("#%02x%02x%02x"):format(byte(r), byte(g), byte(b))
end

--- A group's definition with its links followed; empty when it has none.
--- @param name string
--- @return table
function M.group(name)
  local ok, def = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return ok and def or {}
end

--- The first of `groups` that sets `attr` ("fg" or "bg").
--- @param groups string|string[]
--- @param attr string
--- @return string|nil
function M.first(groups, attr)
  for _, name in ipairs(type(groups) == "table" and groups or { groups }) do
    local hex = M.hex(M.group(name)[attr])
    if hex then return hex end
  end
  return nil
end

--- `share` of `top` over the rest of `base`: 0 is `base`, 1 is `top`.
--- @param top string
--- @param base string
--- @param share number
--- @return string
function M.mix(top, base, share)
  local r1, g1, b1 = M.rgb(top)
  local r2, g2, b2 = M.rgb(base)
  if not r1 or not r2 then return base end
  local rest = 1 - share
  return join(r1 * share + r2 * rest, g1 * share + g2 * rest, b1 * share + b2 * rest)
end

--- `value` with every channel multiplied: below 1 darkens.
--- @param value string
--- @param factor number
--- @return string|nil
function M.scale(value, factor)
  local r, g, b = M.rgb(value)
  return r and join(r * factor, g * factor, b * factor) or nil
end

return M
