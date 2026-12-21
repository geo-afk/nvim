-- Colorscheme-derived contrast helper (replaces the 16-file source theme/ engine).
local M = {}

M.LEVELS = {
  UI = 3.0,
  AA = 4.5,
  AAA = 7.0,
}

local function parse_hex(hex)
  if type(hex) == "number" then
    local r = math.floor(hex / 65536) % 256
    local g = math.floor(hex / 256) % 256
    local b = hex % 256
    return r, g, b
  end
  if type(hex) ~= "string" then
    return nil
  end
  local clean = hex:gsub("^#", "")
  if #clean ~= 6 then
    return nil
  end
  return tonumber(clean:sub(1, 2), 16), tonumber(clean:sub(3, 4), 16), tonumber(clean:sub(5, 6), 16)
end

local function channel_lum(c)
  c = c / 255
  if c <= 0.03928 then
    return c / 12.92
  end
  return ((c + 0.055) / 1.055) ^ 2.4
end

function M.luminance(hex)
  local r, g, b = parse_hex(hex)
  if not r then
    return 0
  end
  return 0.2126 * channel_lum(r) + 0.7152 * channel_lum(g) + 0.0722 * channel_lum(b)
end

function M.ratio(fg, bg)
  local l1 = M.luminance(fg)
  local l2 = M.luminance(bg)
  if l1 < l2 then
    l1, l2 = l2, l1
  end
  return (l1 + 0.05) / (l2 + 0.05)
end

function M.ensure(fg, bg, target)
  target = target or M.LEVELS.AA
  if not fg or not bg or M.ratio(fg, bg) >= target then
    return fg
  end
  local r, g, b = parse_hex(fg)
  if not r then
    return fg
  end
  local bg_lum = M.luminance(bg)
  local goal = bg_lum < 0.5 and 255 or 0
  for step = 1, 10 do
    local t = step / 10
    local nr = math.floor(r + (goal - r) * t + 0.5)
    local ng = math.floor(g + (goal - g) * t + 0.5)
    local nb = math.floor(b + (goal - b) * t + 0.5)
    local cand = ("#%02x%02x%02x"):format(nr, ng, nb)
    if M.ratio(cand, bg) >= target then
      return cand
    end
  end
  return bg_lum < 0.5 and "#ffffff" or "#000000"
end

return M
