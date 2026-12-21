--- A panel's chrome: its title, and the line that says which keys do what.
---
--- Pure, and separate from ui.window for that reason — a renderer that wants
--- to put a panel's keys in its body should not have to pull in the module
--- that opens windows to do it.
---
--- One rule governs the file: a panel never writes its own hints. Both shapes
--- here are built from the same keys table the panel actually binds, so what
--- it advertises and what it does cannot drift apart — which they had, in the
--- one panel that hand-wrote its key line.
local canvas = require('ported.ui.canvas')
local glyphs = require('ported.ui.glyphs')
local text = require('ported.ui.text')

local M = {}

--- The footer line naming a panel's keys. A key given as
--- `{ callback, description }` is listed; a bare function is bound but not
--- advertised. <CR> leads, the rest follow alphabetically, and how to close
--- the panel always comes last — a panel that does not say how to leave it
--- is the one people end up closing with :q! out of habit.
---
--- A key the panel binds to `close` itself is not listed: the dock's
--- vocabulary binds both `q` and `<Esc>`, and the line used to say leaving
--- three times, one of them twice. Leaving is said once, in the one place.
function M.hints(keys, opts)
  opts = opts or {}
  local listed = {}
  for lhs, action in pairs(keys or {}) do
    if type(action) == 'table' and action[2] and action[2]:lower() ~= 'close' then
      listed[#listed + 1] = { lhs, action[2] }
    end
  end
  table.sort(listed, function(a, b)
    if (a[1] == '<CR>') ~= (b[1] == '<CR>') then return a[1] == '<CR>' end
    return a[1]:lower() < b[1]:lower()
  end)
  local parts = {}
  for _, pair in ipairs(listed) do parts[#parts + 1] = pair[1] .. ' ' .. pair[2] end
  parts[#parts + 1] = opts.dismiss == false and 'esc close' or 'q close'
  return ' ' .. table.concat(parts, ' · ') .. ' '
end

--- The same hints as canvas rows, wrapped to `width`.
---
--- A border footer holds one line, which is plenty for a panel with four keys
--- and no use at all to one with eighteen. Those panels used to write their
--- own hint lines by hand, in their own spelling, and nothing kept the words
--- and the keymaps in step: the task board advertised a key it no longer had.
--- Both presentations are built from the one keys table now, so a panel can
--- only advertise what it actually binds.
--- @param keys table  as `M.bind` takes them
--- @param width number
--- @param opts table|nil  { dismiss }
--- @return table[]  canvas rows
function M.hint_rows(keys, width, opts)
  width = math.max(8, math.floor(tonumber(width) or 40))

  local parts = {}
  for part in M.hints(keys, opts):gmatch('[^·]+') do
    local body = part:match('^%s*(.-)%s*$')
    if body ~= '' then parts[#parts + 1] = body end
  end

  local rows, line = {}, {}
  local used = 0
  local function flush()
    if #line > 0 then rows[#rows + 1] = canvas.row(line) end
    line, used = {}, 0
  end

  for _, part in ipairs(parts) do
    local key, description = part:match('^(%S+)%s+(.*)$')
    local cost = text.width(part) + (used > 0 and 3 or 0)
    if used > 0 and used + cost > width then flush() end
    if used > 0 then
      line[#line + 1] = { ' ' .. glyphs.get('mark.dot') .. ' ', 'UiSeparator' }
      used = used + 3
    end
    if key then
      line[#line + 1] = { key, 'UiKey' }
      line[#line + 1] = { ' ' }
      line[#line + 1] = { description, 'UiMuted' }
    else
      line[#line + 1] = { part, 'UiMuted' }
    end
    used = used + text.width(part) + 1
  end
  flush()
  return rows
end

--- The parts of a ` name · detail · detail ` string, with the dots.
local function dotted(s)
  local parts = {}
  for part in tostring(s or ''):gmatch('[^·]+') do parts[#parts + 1] = part end
  return parts
end

--- A panel's title, typeset: the name in the float's own title colour, what
--- qualifies it quieter, the separators quieter still.
---
--- Neovim takes a title as chunks, and a title given as one string is painted
--- in one colour — so ` runner · ~/.config/nvim ` read as a single loud phrase
--- with the path shouting as much as the name. Panels still *pass* a string,
--- which is the right thing for a caller to think about and for `size_for` to
--- measure; the typesetting happens here, once, for every float alike.
--- @param title string|nil
--- @return table[]|nil  chunks for nvim_open_win
function M.title_chunks(title)
  if type(title) == 'table' then return glyphs.plain_chunks(title) end
  if type(title) ~= 'string' or title == '' then return nil end

  local parts = dotted(title)
  local chunks = {}
  for index, part in ipairs(parts) do
    if index > 1 then chunks[#chunks + 1] = { glyphs.get('mark.dot'), 'UiSeparator' } end
    -- The spaces around a part belong to the part, so the text is unchanged.
    local lead, body, tail = part:match('^(%s*)(.-)(%s*)$')
    if lead ~= '' then chunks[#chunks + 1] = { lead } end
    if body ~= '' then chunks[#chunks + 1] = { body, index == 1 and 'FloatTitle' or 'UiMuted' } end
    if tail ~= '' then chunks[#chunks + 1] = { tail } end
  end
  -- The dot is swapped above; the rest of the punctuation (`…`, `—`) here.
  return glyphs.plain_chunks(chunks)
end

--- Chunks cut to `width` cells from the right, with an ellipsis where the
--- cut is.
---
--- Neovim cuts a title wider than its window from the *left*, with a `<`:
--- at 32 columns the keys panel was titled "<appings". A name is read from
--- its start, so it is the end that goes.
--- @param chunks table[]|nil
--- @param width number
--- @return table[]|nil
function M.fit_chunks(chunks, width)
  if type(chunks) ~= 'table' then return chunks end
  local total = 0
  for _, chunk in ipairs(chunks) do total = total + text.width(chunk[1] or '') end
  if total <= width then return chunks end

  local out, used = {}, 0
  local room = math.max(0, width - 1)
  for _, chunk in ipairs(chunks) do
    local cells = text.width(chunk[1] or '')
    if used + cells > room then
      local part = text.truncate(chunk[1] or '', room - used + 1, glyphs.get('mark.ellipsis'))
      if part ~= '' then out[#out + 1] = { part, chunk[2] } end
      break
    end
    out[#out + 1] = chunk
    used = used + cells
  end
  -- `truncate` adds the ellipsis when it cut a chunk; a cut that fell
  -- between chunks has none yet.
  local ellipsis = glyphs.get('mark.ellipsis')
  local last = out[#out]
  if not last or last[1]:sub(-#ellipsis) ~= ellipsis then out[#out + 1] = { ellipsis, last and last[2] or nil } end
  return out
end

--- A hint line cut to `width` cells, keeping what matters most.
---
--- Neovim cuts a footer from the left, which took the first key and left
--- the start of the next one reading as a key: "<c clear". What is kept is
--- the first hint, which is the panel's main key, and the last, which is how
--- to leave; hints between go from the end until the line fits, and a `…`
--- says that some did. The full list is one `;?` away.
--- @param hints string|table|nil  as `M.hints` writes them
--- @param width number
--- @return string|table|nil
function M.fit_hints(hints, width)
  if type(hints) ~= 'string' then return M.fit_chunks(hints, width) end
  if text.width(hints) <= width then return hints end
  local parts = {}
  for part in hints:gmatch('[^·]+') do
    local body = part:match('^%s*(.-)%s*$')
    if body ~= '' then parts[#parts + 1] = body end
  end
  local function line(kept) return ' ' .. table.concat(kept, ' · ') .. ' ' end
  if #parts > 2 then
    local first, last = parts[1], parts[#parts]
    for keep = #parts - 2, 0, -1 do
      local kept = { first }
      for index = 2, keep + 1 do kept[#kept + 1] = parts[index] end
      kept[#kept + 1] = glyphs.get('mark.ellipsis')
      kept[#kept + 1] = last
      if text.width(line(kept)) <= width then return line(kept) end
    end
  end
  -- Not even the first and the last: how to leave, alone, cut if it must be.
  local leave = line({ parts[#parts] })
  if text.width(leave) <= width then return leave end
  return text.truncate(leave, width, glyphs.get('mark.ellipsis'))
end

--- A hint line, typeset: each key as a key, each description as prose.
--- @param hints string|table|nil  as `M.hints` writes them, or chunks already
--- @return table[]|nil
function M.hint_chunks(hints)
  if type(hints) == 'table' then return glyphs.plain_chunks(hints) end
  if type(hints) ~= 'string' or hints == '' then return nil end

  local chunks = {}
  for index, part in ipairs(dotted(hints)) do
    if index > 1 then chunks[#chunks + 1] = { glyphs.get('mark.dot'), 'UiSeparator' } end
    local lead, body, tail = part:match('^(%s*)(.-)(%s*)$')
    if lead ~= '' then chunks[#chunks + 1] = { lead } end
    -- `<CR> jump`: the key is the first word, what it does is the rest.
    local key, description = body:match('^(%S+)%s+(.*)$')
    if key then
      chunks[#chunks + 1] = { key, 'UiKey' }
      chunks[#chunks + 1] = { ' ' }
      chunks[#chunks + 1] = { description, 'UiMuted' }
    elseif body ~= '' then
      chunks[#chunks + 1] = { body, 'UiMuted' }
    end
    if tail ~= '' then chunks[#chunks + 1] = { tail } end
  end
  return glyphs.plain_chunks(chunks)
end


return M
