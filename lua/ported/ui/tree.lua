--- Drawing a rooted tree.
---
--- The other half of showing a graph. `ui.dag` lays a whole dependency
--- matrix out in layers, which is the right picture when the question is what
--- the project *is*; a tree is the right picture when the question starts
--- somewhere — what does `main` call, what does this symbol contain — and the
--- answer is a walk outward from there.
---
--- Two things make it a drawing of a *graph* rather than of a tree. A graph
--- reaches the same node twice: two functions call the same helper, and
--- expanding it under both draws the same subtree twice and claims the
--- program is bigger than it is. And a graph has cycles, which a naive walk
--- follows until the stack runs out. So a node that has already been drawn is
--- shown — being called from both places is the interesting part — and marked
--- rather than expanded, and a node that closes a loop is marked as the
--- recursion it is.
---
--- Pure: nested tables in, canvas rows out.
local canvas = require('ported.ui.canvas')
local glyphs = require('ported.ui.glyphs')
local text = require('ported.ui.text')

local M = {}

--- The cells one level of depth takes.
M.INDENT = 3

--- What a node wears when it is not expanded: a repeat of one drawn
--- elsewhere, a recursion, or a branch cut off by the depth limit. Also what
--- a guide wears in place of the levels it gave up.
---
--- A function rather than a constant, like the guide pieces below and for the
--- same reason: it is a mark from `ui.glyphs`, and which drawing of it the
--- terminal gets is not known when this module is required.
function M.more()
  return glyphs.get('tree.more')
end

--- The most of a row the guide may take before the outer levels give way.
---
--- Three cells a level and a 38-cell sidebar means the guide has eaten the
--- row by depth twelve, and twelve is not pathological:
--- `src/main/java/com/example/…` is most of the way there before a package
--- starts. Drawn without this, those rows were pipes and nothing else — a
--- row fitted to the panel whose *label* did not fit in it, which is a tree
--- that stops answering the question it is for at exactly the depth where
--- you need it to.
---
--- Half, because what is left has to hold an icon, a name and a git mark.
M.GUIDE_SHARE = 0.5

-- ---------------------------------------------------------------------------
-- Flattening
-- ---------------------------------------------------------------------------

--- Walk a forest into display order.
---
--- A node is `{ label, children, … }`; everything else on it is carried
--- through untouched, so a caller can hang an address, a count or a highlight
--- group on a node and read it back when the row is drawn. `cut = true` is
--- the one field read here: a node built lazily, down to a limit of its own,
--- uses it to say the branch goes on below what it built.
---
--- opts:
---   `depth`  how far to walk, counted in levels below a root
---   `key`    identity, for deciding what counts as the same node twice;
---            without one, nothing is ever a repeat and a cycle would not
---            terminate, so a graph walk always passes it
---
--- @param roots table[]|nil
--- @param opts table|nil
--- @return table[]  { label, depth, last, trail, repeated, recursive, truncated, … }
function M.flatten(roots, opts)
  opts = opts or {}
  local limit = tonumber(opts.depth) or math.huge
  local key = opts.key

  local out = {}
  -- Every node drawn anywhere, and every node on the path to here. The first
  -- decides what is a repeat, the second what is a recursion, and a recursion
  -- is worth saying out loud where a repeat is merely worth not expanding.
  local drawn, path = {}, {}

  local function walk(nodes, depth, trail)
    for index, child in ipairs(nodes or {}) do
      local last = index == #nodes
      local own_trail = {}
      for position, value in ipairs(trail) do own_trail[position] = value end
      own_trail[#own_trail + 1] = last

      local entry = {}
      for field, value in pairs(child) do
        if field ~= 'children' then entry[field] = value end
      end
      entry.label = tostring(child.label or '?')
      entry.depth = depth
      entry.last = last
      entry.trail = own_trail

      local identity = key and key(child) or nil
      entry.recursive = identity ~= nil and path[identity] == true
      entry.repeated = not entry.recursive and identity ~= nil and drawn[identity] == true
      if identity ~= nil then drawn[identity] = true end

      local children = child.children or {}
      local expandable = #children > 0 and not entry.recursive and not entry.repeated
      local within = depth + 1 <= limit
      -- A node may say for itself that there is more underneath it. A walk
      -- over a large graph keeps the first dozen of forty callees and builds
      -- nothing below the depth limit, so there are no children left to infer
      -- that from — and a branch that was cut has to read as cut rather than
      -- as ended.
      --
      -- Saying so is not the same claim as "draw nothing below this": a node
      -- that kept twelve of forty children has both, and reading the first as
      -- the second dropped the whole subtree and left a forty-row tree one
      -- row tall.
      entry.truncated = child.cut == true or (expandable and not within) or false

      out[#out + 1] = entry

      if expandable and within then
        if identity ~= nil then path[identity] = true end
        walk(children, depth + 1, own_trail)
        if identity ~= nil then path[identity] = nil end
      end
    end
  end

  walk(roots, 0, {})
  return out
end

-- ---------------------------------------------------------------------------
-- Guides
-- ---------------------------------------------------------------------------

--- The lines to the left of a node: a bar for every ancestor that still has
--- siblings below it, and a corner or a tee for the node itself.
---
--- `trail` runs from the root down to and including this node, so the
--- ancestor columns are `trail[2 .. #trail-1]`: the first entry is a root,
--- which sits at column zero and has no line drawn to its left, and the last
--- is the node itself, which gets a connector rather than a bar. Counting
--- either end in draws the tree one level too deep.
---
--- The pieces come back separately — one per level, numbered outward in, each
--- exactly `INDENT` cells wide — because the guide is also a depth scale and
--- a caller may want to paint it as one. `M.guide` is them concatenated,
--- which is what a caller that only wants the shape asks for.
--- @param entry table  as `flatten` produces
--- @return table[]  { text, level }, outermost first
function M.guide_pieces(entry)
  local trail = (entry or {}).trail or {}
  if #trail <= 1 then return {} end

  -- Three cells a level: the line, its arm, and a space before the next
  -- level or the name. Built from the vocabulary rather than written as
  -- `'├─ '`, so the one drawing of a hierarchy in this configuration falls
  -- back to `+- ` on a terminal with no box characters instead of to three
  -- replacement boxes a level.
  local tree = glyphs.set('tree')
  local pieces = {}
  for level = 2, #trail - 1 do
    pieces[#pieces + 1] = { text = trail[level] and '   ' or (tree.vertical .. '  '), level = level - 1 }
  end
  pieces[#pieces + 1] = {
    text = (entry.last and tree.corner or tree.tee) .. tree.dash .. ' ',
    level = #trail - 1,
  }
  return pieces
end

--- @param entry table  as `flatten` produces
--- @return string
function M.guide(entry)
  local drawn = {}
  for _, piece in ipairs(M.guide_pieces(entry)) do drawn[#drawn + 1] = piece.text end
  return table.concat(drawn)
end

-- ---------------------------------------------------------------------------
-- Rows
-- ---------------------------------------------------------------------------

--- A node's detail as canvas pieces: nothing, one string in its group, or
--- the pieces it already is. Empty pieces are dropped, so a list that
--- happens to hold only blanks draws as no detail at all.
--- @param entry table
--- @return table[]  { { text, group }, ... }
function M.detail_chunks(entry)
  local detail = (entry or {}).detail
  if detail == nil then return {} end
  if type(detail) ~= 'table' then
    local said = tostring(detail)
    if said == '' then return {} end
    return { { said, entry.detail_group or 'UiMuted' } }
  end
  local out = {}
  for _, piece in ipairs(detail) do
    local said = piece and piece[1] ~= nil and tostring(piece[1]) or ''
    if said ~= '' then out[#out + 1] = { said, piece[2] or entry.detail_group or 'UiMuted' } end
  end
  return out
end

--- Draw a flattened tree, fitted to `width`.
---
--- A node's `detail` — an address, a count, a kind — is set at the right-hand
--- end of its row, where it reads as a column rather than as more of the
--- label. `group` overrides the colour of one label; `icon` precedes it.
---
--- `detail` is a string drawn in `detail_group`, or a list of `{ text, group }`
--- pieces when one row says two things in two colours — the file tree's
--- diagnostic mark beside its git mark. A string is the one-piece list.
---
--- opts: { empty, group, guide_group }, where `guide_group` is either the
--- group the whole guide is drawn in or a function from a level to one.
--- @param entries table[]|nil  as `flatten` produces
--- @param width number
--- @param opts table|nil
--- @return table[]  canvas rows
function M.rows(entries, width, opts)
  opts = opts or {}
  width = math.max(8, math.floor(tonumber(width) or 40))
  entries = entries or {}

  if #entries == 0 then
    return { canvas.fit(canvas.row({ { opts.empty or 'nothing to show', 'UiFaint' } }), width) }
  end

  -- How many guide pieces a row may draw before the outer ones give way. At
  -- least two, so the node's own connector — which is what says whether it is
  -- the last child — is never the piece that goes.
  local most = math.max(2, math.floor(width * M.GUIDE_SHARE / M.INDENT))
  local more = M.more()

  local rows = {}
  for position, entry in ipairs(entries) do
    local pieces = M.guide_pieces(entry)
    if #pieces > most then
      -- The levels nearest the node are the ones that say where it sits; the
      -- outer ones are context the rows above it already drew. So the outer
      -- ones are dropped and the ellipsis says so, in the colour of the
      -- outermost level it stands for, and three cells wide like the level it
      -- replaces so that what is kept stays in step with itself.
      local kept = { { text = more .. '  ', level = pieces[#pieces - most + 1].level } }
      for index = #pieces - most + 2, #pieces do kept[#kept + 1] = pieces[index] end
      pieces = kept
    end

    local drawn = {}
    for _, piece in ipairs(pieces) do drawn[#drawn + 1] = piece.text end
    local guide = table.concat(drawn)
    local mark = (entry.recursive or entry.repeated or entry.truncated) and (' ' .. more) or ''
    local detail = M.detail_chunks(entry)

    -- One segment for the whole guide, or one per level when the caller
    -- wants depth in the colour: `guide_group` is a group name or a function
    -- from a level to one.
    local left = {}
    if type(opts.guide_group) == 'function' then
      for _, piece in ipairs(pieces) do
        left[#left + 1] = { piece.text, opts.guide_group(piece.level) }
      end
    else
      left[#left + 1] = { guide, opts.guide_group or 'UiSeparator' }
    end
    if entry.icon then left[#left + 1] = { tostring(entry.icon) .. ' ', entry.icon_group or 'UiAccent' } end
    left[#left + 1] = { entry.label, entry.group or opts.group or 'UiText' }
    if mark ~= '' then
      -- The mark says why the branch stops here, and is not part of the name.
      left[#left + 1] = { mark, entry.recursive and 'UiWarning' or 'UiSeparator' }
    end

    rows[position] = canvas.spread(left, #detail > 0 and detail or nil, width)
  end
  return rows
end

--- The width the deepest row would like, so a caller can size a panel around
--- the drawing rather than guessing.
--- @param entries table[]|nil
--- @return number
function M.measure(entries)
  local widest = 0
  for _, entry in ipairs(entries or {}) do
    local detail = 0
    for _, piece in ipairs(M.detail_chunks(entry)) do detail = detail + text.width(piece[1]) end
    local own = text.width(M.guide(entry)) + text.width(entry.label or '')
      + (detail > 0 and detail + 2 or 0)
    widest = math.max(widest, own)
  end
  return widest
end

return M
