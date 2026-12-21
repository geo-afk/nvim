--- Machine values, written the way a person would say them.
---
--- Pure, and small on purpose. Every panel in this configuration needs to show
--- a size, an age or a count, and each of them would otherwise grow its own
--- slightly different rounding — which is how one screen says "2 minutes ago"
--- and the next says "0.03 hours".
---
--- It lived in `qol/` and was used from `runner`, `window_manager` and the
--- task board, which made the two directories mutually dependent: the
--- runner's report needed `qol.format` and `qol`'s own todo scanner needed
--- `runner.parse`. Nothing about saying "3 buffers" belongs to a feature, so
--- it sits with the other display primitives instead, and the cycle is
--- gone — see test/structure_spec.lua, which now holds that.
local text = require('ported.ui.text')

local M = {}

-- Two ladders, deliberately. A disk size is counted in powers of two under
-- the short names; a file's own length is counted in thousands, because that
-- is what `wc -c` and `ls -l` report and what a hex dump's header line is
-- describing. Up to PB on both, so the top of either cannot print a full
-- step of the unit below the one it should have moved to.
local UNITS = { 'B', 'KB', 'MB', 'GB', 'TB', 'PB' }
local SI_UNITS = { 'B', 'kB', 'MB', 'GB', 'TB', 'PB' }

--- A file size in powers of 1024. One decimal past bytes, because "1.5 KB"
--- is a size and "1536 B" is a measurement.
---
--- The unit is chosen from the value *as it will be printed*, not from the
--- value before rounding. Those differ at every boundary: 1048575 bytes is
--- 1023.999 KB, which `%.1f` renders as "1024.0 KB" — a size written in a
--- unit it is too large for, and the one formatting bug guaranteed to show
--- up on real data, since a file or a dependency sitting just under a round
--- megabyte is an ordinary thing to be.
function M.bytes(count)
  local size = math.max(0, tonumber(count) or 0)

  local unit = 1
  while unit < #UNITS do
    -- One decimal place is what gets printed, so one decimal place is what
    -- decides the unit: anything that would round up to a full 1024 belongs
    -- in the next unit instead.
    if math.floor(size * 10 + 0.5) / 10 < 1024 then break end
    size, unit = size / 1024, unit + 1
  end

  if unit == 1 then return ('%d B'):format(math.floor(size)) end
  return ('%.1f %s'):format(size, UNITS[unit])
end

--- The same size counted in thousands, as the SI means them: 2000 bytes is
--- "2.0 kB" here and "2.0 KB" — 2048 bytes — above. The lowercase k is the
--- SI's own and the only honest way to tell the two apart in one glance.
---
--- The magnitude comes from a logarithm rather than a division loop, with a
--- nudge off the boundary: `math.log(1e6, 1000)` can compute as
--- 1.9999999999998, because a transcendental log and repeated
--- multiplication do not round to the same bit pattern, and a megabyte
--- reported as 1000.0 kB is the same defect as "1024.0 KB" above.
function M.si_bytes(count)
  local size = math.max(0, tonumber(count) or 0)
  if size <= 0 then return '0 B' end

  local magnitude = math.max(0, math.min(math.floor(math.log(size, 1000) + 1e-9), #SI_UNITS - 1))
  if magnitude == 0 then return ('%d B'):format(size) end
  return ('%.1f %s'):format(size / (1000 ^ magnitude), SI_UNITS[magnitude + 1])
end

--- How long ago, in the units a person would actually use. Anything in the
--- future — a clock skew, a file written by another machine — reads as now
--- rather than as a negative duration.
function M.relative_time(seconds)
  local age = tonumber(seconds) or 0
  if age < 60 then return 'just now' end
  if age < 3600 then return M.plural(math.floor(age / 60), 'minute') .. ' ago' end
  if age < 86400 then return M.plural(math.floor(age / 3600), 'hour') .. ' ago' end
  if age < 172800 then return 'yesterday' end
  if age < 86400 * 365 then return M.plural(math.floor(age / 86400), 'day') .. ' ago' end
  return 'over a year ago'
end

--- A count with its noun, agreeing in number. Zero takes the plural, which is
--- what English does and what "0 errors" should say.
function M.plural(count, singular, plural)
  count = math.floor(tonumber(count) or 0)
  if count == 1 then return '1 ' .. singular end
  return count .. ' ' .. (plural or (singular .. 's'))
end

--- A path a reader recognises: home collapsed to a tilde, and shortened from
--- the *front* when it has to be cut. The tail of a path says which file it
--- is; the head only says which machine.
function M.short_path(path, home, limit)
  if not path or path == '' then return '' end
  home = home or (vim.env and vim.env.HOME)

  local shortened = path
  if home and home ~= '' and shortened:sub(1, #home) == home then
    shortened = '~' .. shortened:sub(#home + 1)
  end

  limit = tonumber(limit)
  if not limit or text.width(shortened) <= limit then return shortened end

  local tail = shortened
  while text.width('…/' .. tail) > limit do
    local cut = tail:find('/')
    if not cut then
      return '…' .. tail:sub(-(limit - 1))
    end
    tail = tail:sub(cut + 1)
  end
  return '…/' .. tail
end

--- A large number, shortened. For counts that are read as magnitudes rather
--- than as exact values.
function M.count(value)
  local number = math.floor(tonumber(value) or 0)
  if number < 1000 then return tostring(number) end
  if number < 1000000 then return ('%.1fk'):format(number / 1000) end
  return ('%.1fM'):format(number / 1000000)
end

--- Neovim's notation for a key, and the mark that is printed on that key.
---
--- The marks are `ui.glyphs`' `key` family, which is the one family there
--- whose ascii drawings are words: a keycap is read inline in a hint line,
--- where `S-TAB` is what Vim's own documentation calls that key and a single
--- letter would be a riddle.
local KEY_GLYPHS = {
  ['<leader>'] = 'key.leader',
  ['<cr>'] = 'key.enter',
  ['<enter>'] = 'key.enter',
  ['<esc>'] = 'key.escape',
  ['<tab>'] = 'key.tab',
  ['<s-tab>'] = 'key.shift_tab',
  ['<space>'] = 'key.space',
  ['<bs>'] = 'key.backspace',
  ['<up>'] = 'key.up',
  ['<down>'] = 'key.down',
  ['<left>'] = 'key.left',
  ['<right>'] = 'key.right',
}

--- Characters Vim spells out because they mean something else inside a
--- mapping. On a keycap they are just the character.
local LITERAL_KEYS = {
  ['<lt>'] = '<',
  ['<bar>'] = '|',
  ['<bslash>'] = '\\',
}

local MODIFIER_GLYPHS = {
  m = 'key.meta',
  a = 'key.meta',
  s = 'key.shift',
  d = 'key.command',
}

--- A key sequence written the way it is typed rather than the way it is
--- configured. `<leader>ff` is four tokens of noise in a list of twenty.
function M.key(sequence)
  if not sequence or sequence == '' then return '' end

  -- Every bracketed token is handled in one pass, lowercased for lookup.
  -- Neovim's own notation is case-insensitive inside the brackets, so <Esc>,
  -- <ESC> and <esc> are the same key and matching them literally would need
  -- one pattern per spelling.
  local glyphs = require('ported.ui.glyphs')
  local shown = tostring(sequence):gsub('<[^<>]+>', function(token)
    local named = KEY_GLYPHS[token:lower()]
    if named then return glyphs.get(named) end
    local literal = LITERAL_KEYS[token:lower()]
    if literal then return literal end

    local modifier, key = token:match('^<(%a)%-(.)>$')
    if modifier then
      modifier = modifier:lower()
      -- Control is `^` at every tier: that is what a terminal has called it
      -- since before it had a font to be patched.
      if modifier == 'c' then return '^' .. key end
      local mark = MODIFIER_GLYPHS[modifier]
      if mark then return glyphs.get(mark) .. key end
    end
    return token
  end)
  return shown
end

return M
