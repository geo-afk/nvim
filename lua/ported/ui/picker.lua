--- A list you choose something from.
---
--- Buffers, marks, registers, symbols, todos, windows — all the same panel: a
--- column of labels, a column of detail, and one action per row. Writing that
--- six times produces six slightly different alignments, so it is written
--- once, here in the framework rather than inside whichever feature happened
--- to need it first.
---
--- The row builder is pure and the opener is four lines, which is the split
--- that makes the layout testable.
local canvas = require('ported.ui.canvas')
local fuzzy = require('ported.ui.fuzzy')
local geometry = require('ported.ui.geometry')
local glyphs = require('ported.ui.glyphs')
local preview = require('ported.ui.preview')
local text = require('ported.ui.text')
local navigate = require('ported.ui.navigate')
local window = require('ported.ui.window')

local M = {}

--- The widest a label column may get before detail stops having room.
M.MAX_LABEL = 40
--- The narrowest a label column is made to give the detail beside it room.
M.MIN_LABEL = 20

--- The most rows a filtering picker puts in its buffer.
---
--- Not a limit on what the query matches — the chrome goes on counting every
--- match, and the ranking goes on considering every item. It is a limit on
--- how many of them are typeset, rendered and painted, which is work done for
--- rows that are not on the screen and, past a few screenfuls of scrolling,
--- never will be.
---
--- The manual is where this stopped being theoretical. `mal` matches 8,129 of
--- this machine's 21,024 man pages, and laying all 8,129 out cost 37 ms to
--- build, 12 ms to render and 41 ms to paint — 90 ms per keystroke to draw a
--- panel that is forty rows tall. At 200 the same keystroke costs about 3 ms,
--- and 200 is still five screens of scrolling on a tall terminal.
---
--- A finder is driven by typing, not by scrolling: the answer to "it is not
--- in the first two hundred" is another character, which is why every picker
--- of this kind lists its best and says how many it found.
M.MAX_ROWS = 200

--- The least time between two redraws of a list that is still arriving, ms.
M.STREAM_REDRAW = 50

--- The prefix of `ranked` that gets drawn.
--- @param ranked table[]
--- @return table[]
function M.listed(ranked)
  ranked = ranked or {}
  if #ranked <= M.MAX_ROWS then return ranked end
  return vim.list_slice(ranked, 1, M.MAX_ROWS)
end

--- The row that says how many matches were left off the end, or no row at
--- all when none were.
---
--- A list that simply stops where `MAX_ROWS` falls is a list that looks
--- complete and is not. The count above says `8129/21024` and the rows run
--- out at two hundred; this is the sentence that reconciles them.
---
--- @param remaining integer
--- @param width integer
--- @return table[]
function M.overflow(remaining, width)
  remaining = math.max(0, math.floor(tonumber(remaining) or 0))
  if remaining == 0 then return {} end
  width = math.max(20, math.floor(tonumber(width) or 60))
  local inner = math.max(10, width - M.INSET * 2)
  local noun = remaining == 1 and " more match" or " more matches"
  return canvas.pad({ canvas.fit(canvas.row({
    { "\u{2026} " .. remaining .. noun .. " — keep typing", "UiFaint" },
  }), inner) }, M.INSET)
end

--- Build rows for a list of items.
---
--- An item is { label, detail, icon, group, detail_group, label_kind,
--- detail_kind }: a kind of `"path"` cuts a long one at its head. Labels are
--- measured first and the column sized to the widest, so detail lines up
--- rather than ragged — which is the difference between a list and a pile.
--- The cell every row keeps between itself and the panel's border. The house
--- inset: the runner's output and the task board hold the same one.
M.INSET = 1

function M.rows(items, opts, width)
  opts = opts or {}
  width = math.max(20, math.floor(tonumber(width) or 60))
  -- A cell either side, so neither the labels on the left nor the counts on
  -- the right touch the border.
  local inner = math.max(10, width - M.INSET * 2)

  if #items == 0 then
    return canvas.pad({ canvas.fit(canvas.row({
      { opts.empty or 'nothing to show', 'UiFaint' },
    }), inner) }, M.INSET)
  end

  local icon_width = 0
  local label_width = 0
  local any_detail, any_current = false, false
  for _, item in ipairs(items) do
    icon_width = math.max(icon_width, text.width(item.icon or ''))
    label_width = math.max(label_width, text.width(item.label or ''))
    any_detail = any_detail or (item.detail ~= nil and item.detail ~= '')
    any_current = any_current or item.current == true
  end
  if icon_width > 0 then icon_width = icon_width + 1 end
  -- The item already in effect wears the pointer, in a column of its own:
  -- a coloured label was the only cue, and the selected row's fill and a
  -- reader who cannot tell the hues apart both take that one away.
  local pointer = any_current and glyphs.get('mark.pointer') or nil
  if pointer then icon_width = icon_width + text.width(pointer) + 1 end
  -- The cap is there so a detail column lines up. With no detail there is
  -- nothing to line up, and a label may have the row — up to the panel's
  -- edge and no further, or the short labels' padding is what gets cut, and
  -- a row that lost nothing ends in an ellipsis.
  -- And at most half the row: at 80 columns a forty-cell label left ten for
  -- the detail, and every row of `;sy` said where with `lua/other…`. Never
  -- below `MIN_LABEL` for it, though: on a panel that small the name is what
  -- there is room for.
  if any_detail then
    label_width = math.min(label_width, M.MAX_LABEL, math.max(M.MIN_LABEL, math.floor(inner / 2)))
  end
  label_width = math.min(label_width, math.max(1, inner - icon_width))

  -- Detail takes whatever is left. When that is nothing, it is dropped rather
  -- than squeezed into an ellipsis that says less than no column at all.
  local detail_width = inner - icon_width - label_width - 2

  local rows = {}
  for index, item in ipairs(items) do
    local segments = {}
    if icon_width > 0 then
      local icon = item.icon or ''
      if pointer then
        local width = icon_width - text.width(pointer) - 1
        segments[#segments + 1] = { text.align(icon, width, text.LEFT), item.icon_group or item.group }
        segments[#segments + 1] = { item.current and pointer .. ' ' or (' '):rep(text.width(pointer) + 1), 'UiAccent' }
      else
        segments[#segments + 1] = { text.align(icon, icon_width, text.LEFT), item.icon_group or item.group }
      end
    end
    -- A ranked row shows *why* it ranked: the characters the query hit are
    -- lit, so a list narrowed by a fuzzy query explains itself instead of
    -- merely reordering.
    local label, label_positions = item.label or '', item.positions
    if item.label_kind == 'path' and text.width(label) > label_width then
      label, label_positions = text.elide_path(label, label_width), nil
    end
    label = text.truncate(label, label_width)
    local label_pad = label_width - text.width(label)
    for _, piece in ipairs(fuzzy.segments(label, label_positions, item.group or 'UiText', 'UiAccent')) do
      segments[#segments + 1] = piece
    end
    if label_pad > 0 then segments[#segments + 1] = { (' '):rep(label_pad) } end

    if item.detail and detail_width > 4 then
      segments[#segments + 1] = { '  ' }
      -- A path is cut at its head, so its end — the file and its line — is
      -- what shows. Its query hits are dropped when it is: they count bytes
      -- of the whole.
      local detail, positions = item.detail, item.detail_positions
      if item.detail_kind == 'path' and text.width(detail) > detail_width then
        detail, positions = text.elide_path(detail, detail_width), nil
      end
      detail = text.truncate(detail, detail_width)
      for _, piece in ipairs(
        fuzzy.segments(detail, positions, item.detail_group or 'UiMuted', 'UiAccent')
      ) do
        segments[#segments + 1] = piece
      end
    end
    rows[index] = canvas.fit(segments, inner)
  end
  return canvas.pad(rows, M.INSET)
end

--- What a query is matched against when the label alone does not match: the
--- label, and the detail behind it.
---
--- Two spaces join them so a query cannot accidentally bridge the gap as a
--- single word, and so the offset back into the detail column is a constant.
local JOIN = '  '

--- What a hit in the name is worth over a hit in the description.
---
--- Scoring the two columns as one string sounds simpler and is wrong: the
--- detail column is long and its length varies, so the *description* ends up
--- deciding between two rows whose names matched identically. On this
--- machine's manual, "malloc" scored malloc_size(3) at 101.55 and malloc(3)
--- at 101.53 — a gap made entirely of the four characters by which one
--- description is longer than the other, and enough to bury the page the
--- reader asked for. What someone types into a finder is nearly always a
--- name, so a name match is scored on the name alone and then lifted clear
--- of every description match.
M.NAME_WEIGHT = 1000

local function haystack(item)
  local label = item.label or ''
  if not item.detail or item.detail == '' then return label end
  return label .. JOIN .. item.detail
end

--- Split one position list, indexed into the joined string, into the hits
--- belonging to each column.
local function split_positions(positions, label)
  local boundary = #(label or '')
  local label_hits, detail_hits = {}, {}
  for _, position in ipairs(positions or {}) do
    if position <= boundary then
      label_hits[#label_hits + 1] = position
    else
      local offset = position - boundary - #JOIN
      if offset >= 1 then detail_hits[#detail_hits + 1] = offset end
    end
  end
  return label_hits, detail_hits
end

--- How `item` matches `query`, or nil.
local function scored_entry(item, index, query)
  local label = item.label or ''
  -- The name first, on its own merits.
  local score, positions = fuzzy.score(label, query)
  if score then
    return { score = score + M.NAME_WEIGHT, positions = positions, item = item, index = index }
  end
  -- Only when the name does not match at all is the description consulted,
  -- so searching by what a page does still works — it just never outranks
  -- searching by what it is called. With none there is nothing more to ask.
  if not item.detail or item.detail == '' then return nil end
  score, positions = fuzzy.score(haystack(item), query)
  if not score then return nil end
  return { score = score, positions = positions, joined = true, item = item, index = index }
end

--- Best first. Original order decides a genuine tie, so the list does not
--- reshuffle itself between keystrokes that change nothing.
local function better(left, right)
  if left.score ~= right.score then return left.score > right.score end
  return left.index < right.index
end

--- A row for `item` as it stands, with no query.
local function unscored(item)
  local entry = vim.tbl_extend('force', {}, item)
  entry.source = item
  return entry
end

--- A row for a scored entry: a copy of its item and what the query hit.
local function drawn(entry)
  local out = unscored(entry.item)
  out.score, out.positions, out.detail_positions = entry.score, entry.positions, {}
  if entry.joined then
    out.positions, out.detail_positions = split_positions(entry.positions, entry.item.label or '')
  end
  return out
end

--- Narrow and order a list against a query.
---
--- ui/fuzzy.lua has been here, tested, since the first picker was written —
--- its own header observes that a scoring function is the thing that turns a
--- list into a finder — and nothing called it. This is that call.
---
--- An empty query returns the list as it stands, in its own order: an
--- unfiltered list and a filtered one are the same code path, which is what
--- keeps the first keystroke from reshuffling anything that was not asked
--- about.
---
--- Returns copies carrying `positions` (into the label) and
--- `detail_positions` (into the detail), so a row can show exactly what the
--- query hit. `source` is the caller's original item, untouched.
function M.rank(items, query)
  query = tostring(query or '')

  local ranked = {}
  if query == '' then
    for index, item in ipairs(items or {}) do
      ranked[index] = unscored(item)
    end
    return ranked
  end

  local scored = {}
  for index, item in ipairs(items or {}) do
    scored[#scored + 1] = scored_entry(item, index, query)
  end
  table.sort(scored, better)
  for position, entry in ipairs(scored) do ranked[position] = drawn(entry) end
  return ranked
end

--- The best `limit` of `scored`, best first, without sorting the rest: a
--- heap with the worst kept entry on top.
local function best(scored, limit)
  local kept, size = {}, 0
  for index = 1, #scored do
    local entry = scored[index]
    if size < limit then
      size = size + 1
      local at = size
      while at > 1 do
        local parent = math.floor(at / 2)
        if not better(kept[parent], entry) then break end
        kept[at], at = kept[parent], parent
      end
      kept[at] = entry
    elseif better(entry, kept[1]) then
      local at = 1
      while true do
        local child = at * 2
        if child > size then break end
        if child < size and better(kept[child], kept[child + 1]) then child = child + 1 end
        if not better(entry, kept[child]) then break end
        kept[at], at = kept[child], child
      end
      kept[at] = entry
    end
  end
  table.sort(kept, better)
  return kept
end

--- `M.rank` for a list that grows and a query that is typed, doing only what
--- changed: items that arrived since are scored alone, and a longer query is
--- asked only of what matched the shorter one — nothing else can match it.
--- Only the rows drawn are sorted and copied, until `all` is asked for.
--- Over 60,000 files ranking everything held each keystroke 70 to 150 ms.
function M.ranking()
  local self = {}
  local list ---@type table[]|nil
  local scored = {} ---@type table[]
  local query, seen, sorted = '', 0, false

  --- Forget what was scored: the items themselves changed.
  function self.reset() list = nil end

  function self.update(items, next_query)
    next_query = tostring(next_query or '')
    local same = items == list and seen <= #items
    if not same or next_query ~= query then
      local narrower = same and query ~= '' and next_query:sub(1, #query) == query
      local from = narrower and scored or nil
      scored, sorted = {}, false
      if from then
        for index = 1, #from do
          scored[#scored + 1] = scored_entry(from[index].item, from[index].index, next_query)
        end
      else
        seen = 0
      end
    end
    list, query = items, next_query
    if query == '' then
      seen = 0
      return
    end
    for index = seen + 1, #items do
      local entry = scored_entry(items[index], index, query)
      if entry then
        scored[#scored + 1] = entry
        sorted = false
      end
    end
    seen = #items
  end

  function self.count() return query == '' and #(list or {}) or #scored end

  --- The first `limit` rows, as `M.rank` returns them.
  --- @return table[]
  function self.top(limit)
    local out = {}
    if query == '' then
      local items = list or {}
      for index = 1, math.min(limit, #items) do out[index] = unscored(items[index]) end
      return out
    end
    for index, entry in ipairs(sorted and vim.list_slice(scored, 1, limit) or best(scored, limit)) do
      out[index] = drawn(entry)
    end
    return out
  end

  --- Every item that matches, best first: the caller's own items.
  --- @return table[]
  function self.all()
    if query == '' then return vim.list_slice(list or {}) end
    if not sorted then table.sort(scored, better) end
    sorted = true
    local out = {}
    for index, entry in ipairs(scored) do out[index] = entry.item end
    return out
  end

  return self
end

--- The query line above a filtering picker, and the rule under it.
---
--- The query is drawn rather than typed into a real prompt — a floating
--- panel in normal mode has no command line of its own — so it ends in a
--- block that stands in for the cursor. Without it the panel reads as a
--- static list with a stray word on top.
--- `inset` is for a caller that has already inset its rows. The sidebar's
--- tree does — every row in that panel is padded once, in one place — so a
--- query line that insets itself again is a query line one cell out from
--- every row under it, with its count one cell short of the right edge.
function M.chrome(opts, query, shown, total, width)
  opts = opts or {}
  width = math.max(20, math.floor(tonumber(width) or 60))
  local inset = math.max(0, math.floor(tonumber(opts.inset) or M.INSET))

  local prompt = opts.prompt or 'filter'
  local count = shown == total and tostring(total) or ('%d/%d'):format(shown, total)
  local left = { { prompt .. ' ', 'UiMuted' }, { '\u{276f} ', 'UiAccent' }, { query, 'UiText' }, { '\u{2588}', 'UiFaint' } }

  local inner = math.max(10, width - inset * 2)
  -- Space, not a rule: the house separator everywhere in this interface.
  return canvas.pad({
    canvas.spread(left, { { count, 'UiMuted' } }, inner),
    canvas.fit(canvas.blank(), inner),
  }, inset)
end

--- The footer a picker shows: what <CR> does (`select_hint`, "select" by
--- default), each action given as `{ callback, description }`, and how to
--- close it. An action given as a bare function still works but is not
--- advertised. `dismiss` is false for a picker you type into, where `q` is a
--- letter.
---
--- `search` is a plain list that `/` searches, and says so; `searching` is
--- that list while it is being searched, where the letters are the query and
--- Escape goes back to the list rather than closing it.
function M.footer(opts, dismiss, search)
  local listed = {}
  if opts.on_select then listed['<CR>'] = { true, opts.select_hint or 'select' } end
  if search == 'searching' then
    return (window.hints(listed, { dismiss = false }):gsub('esc close', 'esc back'))
  end
  if search then listed['/'] = { true, 'search' } end
  for key, action in pairs(opts.actions or {}) do
    if type(action) == 'table' then listed[key] = { true, action[2] } end
  end
  return window.hints(listed, { dismiss = dismiss })
end

--- The chrome sits above the list, so the first result is this far down.
local HEADER_ROWS = 2

local function callback_of(action)
  return type(action) == 'table' and action[1] or action
end

--- Open a picker.
---
--- opts: { title, name, empty, on_select, actions } where `actions` maps a key
--- to a function receiving (item, index). The panel closes before a selection
--- runs, because almost every selection moves the cursor somewhere else and a
--- panel left open over the destination is just in the way.
---
--- An item carrying a `key` binds that key to selecting *that* item, wherever
--- the cursor is. A list that shows a letter beside each row is promising the
--- letter does something; leaving it inert makes the label a decoration that
--- reads as an instruction.
function M.open(items, opts)
  opts = opts or {}
  local width = math.floor(geometry.screen().width * 0.7)

  if opts.filter then return M.open_filtered(items, opts, width) end

  local rows = M.rows(items, opts, width)

  -- Where each item stands in the list as given: a selection made from a
  -- search reports that, not its place among what the search kept.
  local position = {}
  for index, item in ipairs(items) do position[item] = index end

  --- The search session (`M.search`), whose `listed` is what it drew while
  --- a search is on and nil while the list is a list.
  local search
  local handle

  local function selected()
    local line = vim.api.nvim_win_get_cursor(handle.window)[1]
    if not (search and search.listed) then return items[line], line end
    local entry = search.listed[line - HEADER_ROWS]
    local item = entry and (entry.source or entry)
    return item, item and position[item]
  end

  local function act(callback)
    return function()
      local item, index = selected()
      window.close(handle.window)
      if item and callback then callback(item, index) end
    end
  end

  local keys = {}
  if opts.on_select then keys['<CR>'] = act(opts.on_select) end
  for key, action in pairs(opts.actions or {}) do
    keys[key] = act(callback_of(action))
  end

  if opts.on_select then
    for index, item in ipairs(items) do
      if item.key and item.key ~= '' and not keys[item.key] then
        keys[item.key] = function()
          window.close(handle.window)
          opts.on_select(item, index)
        end
      end
    end
  end

  local searchable = #items > 0 and not keys['/']

  local function draw_search(query)
    local shown = M.rank(items, query)
    local listed = M.listed(shown)
    -- A row's own key is a letter of the query now, so it is not drawn:
    -- beside a row it promises a keystroke that would type instead.
    for _, entry in ipairs(listed) do
      if entry.key and entry.icon == entry.key then entry.icon = '' end
    end
    search.listed = listed
    window.update(handle, canvas.concat(
      M.chrome({ prompt = 'search' }, query, #shown, #items, width),
      M.rows(listed, opts, width),
      M.overflow(#shown - #listed, width)))
    window.options(handle.window, { cursorline = #listed > 0 })
    pcall(vim.api.nvim_win_set_cursor, handle.window, { HEADER_ROWS + 1, 0 })
  end

  if searchable then keys['/'] = { function() search.start() end, 'search' } end

  handle = window.panel(rows, {
    name = opts.name,
    title = opts.title,
    filetype = 'qolpicker',
    footer = M.footer(opts, nil, searchable),
    -- An empty list's one line is a sentence, not a choice: drawn as the
    -- selected row it reads as a list of one, waiting for <CR>.
    cursorline = #items > 0,
    keys = keys,
    -- A paste is a search for what was pasted: the buffer is unmodifiable,
    -- and a paste into it stopped at E21.
    paste = searchable and function(pasted) search.paste(pasted) end or nil,
  })
  if searchable then
    local found
    search = M.search(handle, {
      keys = keys,
      footer = { M.footer(opts, nil, true), M.footer(opts, nil, 'searching') },
      draw = function(query)
        draw_search(query)
      end,
      before_leave = function() found = selected() end,
      leave = function()
        search.listed = nil
        window.update(handle, M.rows(items, opts, width))
        window.options(handle.window, { cursorline = #items > 0 })
        pcall(vim.api.nvim_win_set_cursor, handle.window, { found and position[found] or 1, 0 })
      end,
      searching = vim.tbl_extend('force', navigate.keys({
        typing = true,
        window = function() return handle.window end,
        stops = function() return navigate.span(HEADER_ROWS + 1, #search.listed) end,
      }), { ['<CR>'] = keys['<CR>'] or function() end }),
    })
  end
  -- The list opens on the item that wears the pointer: the pointer says
  -- "you are here", and a selection three rows above it says otherwise.
  local start = M.start_index(items)
  if start and handle and vim.api.nvim_win_is_valid(handle.window) then
    pcall(vim.api.nvim_win_set_cursor, handle.window, { start, 0 })
  end
  return handle
end

--- Let a panel be searched with `/`: a plain list, the diagnostics.
---
--- A panel that is not a filtering picker is driven by letters — j, k, the
--- keys its rows wear, its actions — so typing cannot narrow it until the
--- reader says so. `start` takes the keys over: every printable key (and
--- every global mapping spelled in them, `typing_keys`) types, `QUERY_KEYS`
--- edit, `<Esc>` leaves. Leaving gives the panel its own keys back.
---
--- The panel draws; this keeps the query and the keys. opts:
---   keys         the panel's own keys, bound again on the way out
---   draw(query)  redraw for a query, on every change
---   leave()      redraw the whole panel; `before_leave()` runs first, while
---                the searched rows are still there to read
---   searching    more keys while searching (<CR>, the arrows)
---   footer       { while listed, while searching }
--- Returns { start(text), stop(), paste(text), query() }.
function M.search(handle, opts)
  local session = {}
  local query
  local bound = {}

  local function footer(hints)
    if not hints or not vim.api.nvim_win_is_valid(handle.window) then return end
    local config = vim.api.nvim_win_get_config(handle.window)
    config.footer = window.hint_chunks(require('ported.ui.chrome').fit_hints(hints, math.max(1, config.width or 40)))
    config.footer_pos = config.footer_pos or 'right'
    pcall(vim.api.nvim_win_set_config, handle.window, config)
  end

  local function changed(next_query)
    query = next_query
    opts.draw(query)
  end

  function session.stop()
    if query == nil then return end
    if opts.before_leave then opts.before_leave() end
    for lhs in pairs(bound) do pcall(vim.keymap.del, 'n', lhs, { buffer = handle.buffer }) end
    bound, query = {}, nil
    window.bind(handle, opts.keys)
    opts.leave()
    footer((opts.footer or {})[1])
  end

  function session.start(text)
    if query == nil then
      query = ''
      for _, entry in ipairs(M.typing_keys()) do
        bound[entry.lhs] = function() changed(query .. entry.char) end
      end
      for lhs, action in pairs(M.QUERY_KEYS) do
        bound[lhs] = function() changed(M.edit_query(query, action)) end
      end
      for lhs, action in pairs(opts.searching or {}) do bound[lhs] = action end
      -- The one key the panel and its search both mean, and mean differently.
      bound['<Esc>'] = session.stop
      window.bind(handle, bound, { dismiss = false })
      footer((opts.footer or {})[2])
    end
    changed(query .. (text or ''))
  end

  --- A paste types into a search, and starts one: the panel's buffer is
  --- unmodifiable, and a paste into it stopped at E21.
  function session.paste(pasted)
    session.start(require('ported.ui.prompt').pasted(pasted))
  end

  function session.query() return query end
  return session
end

--- The narrowest a list's search is drawn.
M.SEARCH_WIDTH = 40

--- Search a list that is not a picker: `/` over entries of one or more rows.
---
--- The lists read as prose — messages, mappings, errors, diagnostics, a
--- results panel — each draw their own rows and map a row back to what it
--- stands for. This takes that as entries, `{ rows, value, text }`, and does
--- the rest: the query line and its count over the entries that match, all
--- of each one's rows; the arrows stepping an entry at a time (one folded
--- over three rows is one step, never half-lit); <CR> handing `on_select`
--- the entry's value; <Esc> putting the whole list back, `header` and all,
--- on the first row of the entry the search was on. opts:
---   entries     { rows: table[], value: any, text: string|nil }[]
---   header      rows above the entries in the whole list, not searched
---   width       the cells the panel's rows are fitted to
---   inset       the query line's own inset (0 when `render` pads)
---   render      fun(rows, width): rows — how the panel fits rows to paint
---               them, at `width` (wider than its own while searching: see
---               `SEARCH_WIDTH`)
---   match       fun(entry, query): boolean; every word in `text` by default
---   keys        the panel's own keys, bound again on the way out
---   on_select   fun(value, row) — <CR> while searching; `row` is which of
---               the entry's rows the cursor is on (1 for its first)
---   select_hint what <CR> is called, for the footer ("select")
---   empty       what is said when nothing matches
--- Returns `M.search`'s session, plus `value()`: what the cursor is on.
function M.search_list(handle, opts)
  local items = require('ported.ui.items')
  local render = opts.render or function(rows, _) return rows end
  -- The query line needs room for what is typed and the count beside it: a
  -- list of short messages opened twenty cells wide, and searching it drew
  -- `search ❯ beta█   0…`. So a search is at least this wide, and the panel
  -- goes back to its own width when it is over.
  local searching_width = math.max(opts.width,
    math.min(M.SEARCH_WIDTH, geometry.screen().width - 8 - 2 * (opts.inset or 0)))
  local match = opts.match or function(entry, query) return items.matches_words(query, entry.text) end
  local by_row, last = {}, 0
  local first = HEADER_ROWS + 1

  local function entry_here()
    if not vim.api.nvim_win_is_valid(handle.window) then return nil end
    local line = vim.api.nvim_win_get_cursor(handle.window)[1]
    local entry = by_row[line]
    if not entry then return nil end
    local row = 1
    while by_row[line - row] == entry do row = row + 1 end
    return entry, row
  end

  local function draw(query)
    local matched = {}
    for _, entry in ipairs(opts.entries) do
      if match(entry, query) then matched[#matched + 1] = entry end
    end
    local body = {}
    by_row = {}
    for _, entry in ipairs(matched) do
      for _, row in ipairs(entry.rows) do
        body[#body + 1] = row
        by_row[HEADER_ROWS + #body] = entry
      end
    end
    if #matched == 0 then body = { canvas.row({ { opts.empty or 'nothing matches', 'UiFaint' } }) } end
    last = HEADER_ROWS + #body
    window.update(handle, render(canvas.concat(
      M.chrome({ prompt = 'search', inset = opts.inset or 0 }, query, #matched, #opts.entries,
        searching_width + 2 * (opts.inset or 0)),
      body), searching_width))
    window.options(handle.window, { cursorline = #matched > 0 })
    pcall(vim.api.nvim_win_set_cursor, handle.window, { first, 0 })
  end

  --- The first row of each entry.
  local function stops()
    local rows = {}
    for line = first, last do
      if by_row[line] and by_row[line] ~= by_row[line - 1] then rows[#rows + 1] = line end
    end
    return rows
  end

  local found
  local session = M.search(handle, {
    keys = opts.keys,
    footer = {
      window.hints(opts.keys),
      (window.hints(opts.on_select and { ['<CR>'] = { true, opts.select_hint or 'select' } } or {},
        { dismiss = false }):gsub('esc close', 'esc back')),
    },
    draw = draw,
    before_leave = function() found = entry_here() end,
    leave = function()
      local rows = {}
      for _, row in ipairs(opts.header or {}) do rows[#rows + 1] = row end
      local at
      for _, entry in ipairs(opts.entries) do
        if entry == found then at = #rows + 1 end
        vim.list_extend(rows, entry.rows)
      end
      by_row = {}
      window.update(handle, render(rows, opts.width))
      window.options(handle.window, { cursorline = #opts.entries > 0 })
      pcall(vim.api.nvim_win_set_cursor, handle.window, { at or 1, 0 })
    end,
    searching = vim.tbl_extend('force', navigate.keys({
      typing = true, blocks = true, stops = stops, window = function() return handle.window end,
    }), {
      ['<CR>'] = function()
        local entry, row = entry_here()
        if entry and opts.on_select then opts.on_select(entry.value, row) end
      end,
    }),
  })
  function session.value()
    local entry = entry_here()
    return entry and entry.value
  end
  return session
end

--- The row a list opens on: the first item marked `current`, or nil for the
--- top. A plain list draws one row per item, so the index is the row.
--- @param items table[]
--- @return integer|nil
function M.start_index(items)
  for index, item in ipairs(items or {}) do
    if item.current == true then return index end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- A list with a preview beside it
-- ---------------------------------------------------------------------------

--- At this many columns the preview goes beside the list; below it, under.
M.SIDE_BY_SIDE = 100
--- The share of the screen a previewing picker takes.
M.AREA_WIDTH, M.AREA_HEIGHT = 0.9, 0.8
--- The list's share of that area, across or down.
M.LIST_SHARE = 0.45

--- Where the list and its preview go on a screen `bounds` big. Pure.
---
--- Rects are what `ui.window.float` takes: the inside of each window, the
--- border drawn round it — so two side by side are each two cells narrower
--- than their share, and the two shares fill the area exactly without
--- either border lying over the other.
--- @param bounds table  a `ui.geometry` rect: the screen
--- @return {list: table, preview: table, beside: boolean}
function M.layout(bounds)
  local width = math.max(24, math.min(bounds.width - 2, math.floor(bounds.width * M.AREA_WIDTH)))
  local height = math.max(8, math.min(bounds.height - 2, math.floor(bounds.height * M.AREA_HEIGHT)))
  local col = bounds.col + math.max(0, math.floor((bounds.width - width) / 2))
  local row = bounds.row + math.max(0, math.floor((bounds.height - height) / 2))
  local beside = bounds.width >= M.SIDE_BY_SIDE
  if beside then
    local share = math.floor(width * M.LIST_SHARE)
    return {
      beside = true,
      list = geometry.rect(col, row, share - 2, height - 2),
      preview = geometry.rect(col + share, row, width - share - 2, height - 2),
    }
  end
  local share = math.floor(height * M.LIST_SHARE)
  return {
    beside = false,
    list = geometry.rect(col, row, width - 2, share - 2),
    preview = geometry.rect(col, row + share, width - 2, height - share - 2),
  }
end

-- ---------------------------------------------------------------------------
-- The filtering picker
-- ---------------------------------------------------------------------------

--- Every key that means "the character on it". Bound one at a time because a
--- floating panel in normal mode has no prompt to read from: the query is a
--- string this module keeps, and typing is how it grows.
function M.printable_keys()
  local keys = {}
  for byte = 0x20, 0x7e do
    local char = string.char(byte)
    -- `<` and `|` and a bare space have to be written the way nvim_set_keymap
    -- reads them back, or the mapping is for something else entirely.
    keys[#keys + 1] = { lhs = char == '<' and '<lt>' or char, char = char }
  end
  return keys
end

--- `printable_keys`, and a shadow for every global normal-mode mapping
--- spelled in printable keys: `{ lhs = "zz", char = "zz" }`.
---
--- Neovim prefers a global mapping already whole in the typeahead over a
--- buffer-local `nowait` key that is only its prefix. A burst typed into a
--- panel — `zzz`, or the leader and two letters — was therefore the global
--- mapping and a stray letter: a recentre and `z`. A buffer-local mapping
--- of the same keys outranks the global one, so each is bound here to type
--- its own text. Read when a panel starts typing, so a caller deletes the
--- list it bound rather than asking again.
--- @return {lhs: string, char: string}[]
function M.typing_keys()
  local keys = M.printable_keys()
  for _, mapping in ipairs(vim.api.nvim_get_keymap('n')) do
    local raw = vim.api.nvim_replace_termcodes(mapping.lhs or '', true, true, true)
    if #raw > 1 and raw:match('^[\32-\126]+$') then
      keys[#keys + 1] = { lhs = mapping.lhs, char = raw }
    end
  end
  return keys
end

--- The keys that edit a query, and what each does to it: the prompt's own
--- line editor, with the cursor kept at the end. A query cut a byte at a
--- time was a query that stopped being text halfway through `é`.
M.QUERY_KEYS = { ['<BS>'] = 'backspace', ['<C-w>'] = 'kill_word', ['<C-u>'] = 'clear' }

--- `query` after one of `QUERY_KEYS`' actions, or after typing `payload`.
--- Pure. ui.prompt is required here and not at the top because it requires
--- this module for its list.
--- @param query string
--- @param action string
--- @param payload string|nil
--- @return string
function M.edit_query(query, action, payload)
  query = tostring(query or '')
  return require('ported.ui.prompt').apply({ value = query, cursor = #query }, action, payload).value
end

--- How long a live picker waits after a keystroke before asking again: a
--- word typed at speed is one search, not six.
M.LIVE_DELAY = 60

--- A picker you type into.
---
--- opts adds: { prompt, query, on_select, actions, keep_open, preview, live,
--- stream, on_close }.
---
--- `preview(item)` returns what `ui.preview.show` takes, and puts a pane
--- beside the list that follows the cursor.
---
--- `live(query, emit)` is a list somebody else answers: every query is
--- handed to it (after `LIVE_DELAY`) and it calls `emit(items)` with what it
--- found, as often as it likes, appending; it returns a function that
--- cancels it. Nothing is ranked — the producer has already decided what
--- matched, and in what order (a grep's).
---
--- `stream(emit)` is a list that arrives in instalments, ranked as usual:
--- `emit(items)` appends, and the query applies to everything so far. It
--- returns a cancel function too. Both are cancelled when the picker closes. A thousand
--- man pages is not a list anyone scrolls, so the list this opens is the
--- ranked one and the query is live: every keystroke re-ranks and redraws.
---
--- `on_backspace()` is what <BS> does with nothing typed — go up a folder —
--- and closes the picker.
---
--- `keep_open` is for choosing several things: <CR> runs `on_select(item,
--- index, handle)` and leaves the picker where it is — query, cursor and
--- all — so the caller can mark what was chosen with `handle.replace` and
--- the next pick is a keystroke away. Escape is how it is done.
function M.open_filtered(items, opts, width)
  items = items or {}
  local placed = opts.preview and M.layout(geometry.screen()) or nil
  width = placed and placed.list.width or width or math.floor(geometry.screen().width * 0.7)

  local state = { query = tostring(opts.query or ''), listed = {}, pane = nil, cancel = nil }
  local ranking = M.ranking()
  local handle
  local selected

  local function show_preview()
    if not state.pane then return end
    local item = selected()
    local ok, spec = pcall(opts.preview, item)
    preview.show(state.pane, item and ok and spec or nil)
  end

  local function draw(keep_cursor)
    if not handle or not vim.api.nvim_win_is_valid(handle.window) then return end
    state.drawn_at = vim.uv.now()
    -- What matched, and the part of it that is drawn; they differ only past
    -- M.MAX_ROWS. The count in the chrome is the former, so narrowing still
    -- reports honestly on the whole list. A live list is not ranked.
    ranking.update(items, opts.live and '' or state.query)
    local matched = ranking.count()
    state.listed = ranking.top(M.MAX_ROWS)
    local rows = canvas.concat(
      M.chrome(opts, state.query, matched, #items, width),
      M.rows(state.listed, opts, width),
      M.overflow(matched - #state.listed, width))
    window.update(handle, rows)
    window.options(handle.window, { cursorline = #state.listed > 0 })

    -- A new query means a new best answer, so the cursor returns to the top
    -- of the list. Moving within an unchanged list must not.
    local line = keep_cursor and vim.api.nvim_win_get_cursor(handle.window)[1] or HEADER_ROWS + 1
    local last = HEADER_ROWS + math.max(#state.listed, 1)
    pcall(vim.api.nvim_win_set_cursor, handle.window,
      { math.max(HEADER_ROWS + 1, math.min(line, last)), 0 })
    show_preview()
  end

  function selected()
    local line = vim.api.nvim_win_get_cursor(handle.window)[1]
    -- The drawn rows, so the overflow line at the bottom selects nothing
    -- rather than the two-hundred-and-first match.
    local entry = state.listed[line - HEADER_ROWS]
    return entry and (entry.source or entry)
  end

  --- Where `item` stands in the list as given — what a selection reports, as
  --- a plain list's does — or its row among the matches for a list somebody
  --- else answers, which has no other order. Looked up on a selection, not
  --- on every cursor move: the manual's list is 21,024 long.
  local function place(item)
    for index, candidate in ipairs(items) do
      if candidate == item then return index end
    end
    return vim.api.nvim_win_get_cursor(handle.window)[1] - HEADER_ROWS
  end

  --- Ask the live producer again, after the typing pauses.
  local timer
  local function ask()
    if not opts.live then return draw(false) end
    if state.cancel then pcall(state.cancel) end
    state.cancel = nil
    items = {}
    draw(false)
    if not timer then timer = vim.uv.new_timer() end
    local clock = timer
    if not clock then return end
    local asked = state.query
    clock:stop()
    clock:start(M.LIVE_DELAY, 0, vim.schedule_wrap(function()
      if asked ~= state.query or not vim.api.nvim_win_is_valid(handle.window) then return end
      local ok, cancel = pcall(opts.live, asked, function(found)
        if asked ~= state.query then return end
        vim.list_extend(items, found or {})
        draw(true)
      end)
      if ok then state.cancel = cancel end
    end))
  end

  local function act(callback)
    return function()
      local item = selected()
      local index = item and place(item)
      window.close(handle.window)
      if item and callback then callback(item, index) end
    end
  end

  -- j and k are letters here, so the list is walked with the keys that are
  -- not, and <C-f>/<C-b> walk what it points at.
  local keys = navigate.keys({
    typing = true,
    window = function() return handle.window end,
    stops = function() return navigate.span(HEADER_ROWS + 1, math.max(#state.listed, 1)) end,
    moved = show_preview,
    scroll = opts.preview and function(way) preview.scroll(state.pane, 10 * way) end or nil,
    taken = opts.actions,
  })
  if opts.on_select and opts.keep_open then
    keys['<CR>'] = function()
      local item = selected()
      if item then opts.on_select(item, place(item), handle) end
    end
  elseif opts.on_select then
    keys['<CR>'] = act(opts.on_select)
  end
  for key, action in pairs(opts.actions or {}) do keys[key] = act(callback_of(action)) end
  for lhs, action in pairs(M.QUERY_KEYS) do
    if not keys[lhs] then
      keys[lhs] = function()
        if lhs == '<BS>' and state.query == '' and opts.on_backspace then
          window.close(handle.window)
          return opts.on_backspace()
        end
        state.query = M.edit_query(state.query, action)
        ask()
      end
    end
  end

  for _, entry in ipairs(M.typing_keys()) do
    if not keys[entry.lhs] then
      keys[entry.lhs] = function()
        state.query = state.query .. entry.char
        ask()
      end
    end
  end

  handle = window.panel({}, {
    name = opts.name,
    title = opts.title,
    filetype = 'qolpicker',
    cursorline = true,
    width = width,
    rect = placed and placed.list or nil,
    keys = keys,
    dismiss = false,
    footer = M.footer(opts, false),
    -- A paste is typing too: the query is one line.
    paste = function(pasted)
      state.query = state.query .. require('ported.ui.prompt').pasted(pasted)
      ask()
    end,
    on_close = function()
      if state.cancel then pcall(state.cancel) end
      state.cancel = nil
      if timer then
        pcall(function()
          timer:stop()
          timer:close()
        end)
        timer = nil
      end
      preview.close(state.pane)
      state.pane = nil
      if opts.on_close then pcall(opts.on_close, state.query) end
    end,
  })
  if placed then
    state.pane = preview.open(placed.preview, { title = opts.preview_title or 'preview' })
    -- A click, or anything else that moves the cursor, moves the preview too.
    vim.api.nvim_create_autocmd('CursorMoved', {
      buffer = handle.buffer,
      callback = function() show_preview() end,
    })
  end

  --- What the query matches now, every one of them — not only the rows drawn:
  --- the quickfix list wants the whole answer.
  --- @return table<string, any>[]
  function handle.matches()
    ranking.update(items, opts.live and '' or state.query)
    return ranking.all()
  end

  --- The query as typed, for a caller that remembers it (a resume).
  function handle.query() return state.query end

  --- Swap the list this picker is narrowing, in place.
  ---
  --- For a list that arrives in instalments. The manual is the case: the
  --- names of every page can be had in about 30 ms from the filesystem, and
  --- what each page *does* costs a `man -k .` that takes between a third of
  --- a second and nearly two. Waiting for the second to show the first means
  --- pressing the key and watching nothing happen; opening on the names and
  --- upgrading when the descriptions land means the picker is there
  --- immediately and gets better while it is read.
  ---
  --- The cursor stays where it is rather than returning to the top. A
  --- redraw the reader did not ask for must not move what they were looking
  --- at — which is also why this is not simply the query being re-applied.
  function handle.replace(next_items)
    if not vim.api.nvim_win_is_valid(handle.window) then return end
    items = next_items or {}
    ranking.reset()
    draw(true)
  end

  if opts.stream then
    local ok, cancel = pcall(opts.stream, function(found)
      if not vim.api.nvim_win_is_valid(handle.window) then return end
      vim.list_extend(items, found or {})
      -- The first rows at once; after that a list arriving in hundreds of
      -- pieces is drawn now and then, not at every one.
      if state.redraw then return end
      local wait = M.STREAM_REDRAW - (vim.uv.now() - (state.drawn_at or 0))
      if wait <= 0 or #state.listed == 0 then return draw(true) end
      state.redraw = true
      vim.defer_fn(function()
        state.redraw = nil
        draw(true)
      end, wait)
    end)
    if ok then state.cancel = cancel end
  end

  if opts.live then ask() else draw(false) end
  return handle
end

return M
