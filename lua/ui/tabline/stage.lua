-- tabline/stage.lua
-- The styles with the active file in the middle of the row and the others,
-- numbered and by project, on either side of it:
--
--   carousel  the files of this project; the other projects folded at the ends
--   ribbon    every file of every project on one strip
--   wings     this project on the left, the other projects on the right
--   strip     like the ribbon, with the names left out
--
-- The middle is kept while both sides have room there; a side that needs more
-- takes what the other leaves, so nothing is hidden beside an empty stretch.

local M = {}

local buffers = require("ui.tabline.buffers")
local highlights = require("ui.tabline.highlights")
local parts = require("ui.tabline.parts")
local color = require("ui.theme.color")
local text = require("ui.text")

--- Whether a style numbers the files of each project from one.
M.STYLES = {
  carousel = { per_project = true },
  ribbon = { per_project = false },
  wings = { per_project = true },
  strip = { per_project = false },
}

--- Cells a side keeps for saying how many are hidden: " ‹ 123 ".
local COUNTER = 7

--- How much of its colour a name keeps, by how far from the middle it is.
local FADE = { 1, 0.85, 0.7, 0.6 }

--- For projects whose own colour another one has already.
local SPARE = { "web", "go", "python", "rust", "c_cpp", "html", "lua" }

---@class TablineItem
---@field width integer|nil
---@field build fun(): TablinePiece
---@field goto_buf integer  where a click on "more" goes when this is the first hidden

---@param build fun(): TablinePiece
local function item(goto_buf, build)
  local built
  return {
    goto_buf = goto_buf,
    build = function()
      built = built or build()
      return built
    end,
  }
end

--- As many of `items`, the nearest to the middle first, as fit in `limit`.
---@return TablinePiece[] shown, integer width, boolean whole
local function fill(items, limit, glyph, on_left)
  local shown, width = {}, 0
  for i, entry in ipairs(items) do
    local built = entry.build()
    if width + built.width > limit - (i < #items and COUNTER or 0) then
      local left = #items - i + 1
      local more = parts.piece()
      more.click("TablineHandleMore", entry.goto_buf)
      more.add("TabLine", on_left and (" %s %d "):format(glyph, left) or (" %d %s "):format(left, glyph))
      more.click()
      if width + more.width <= limit then
        shown[#shown + 1] = more
        width = width + more.width
      end
      return shown, width, false
    end
    shown[#shown + 1] = built
    width = width + built.width
  end
  return shown, width, true
end

--- A colour for each project on the bar, no two the same while there are any.
local function project_colors(groups)
  local accents = require("ui.theme.accents")
  local taken, out = {}, {}
  for _, group in ipairs(groups) do
    local own = group.project.color
    for _, name in ipairs(SPARE) do
      if not taken[own] then
        break
      end
      own = accents[name]
    end
    taken[own] = true
    out[group] = own
  end
  return out
end

---@class TablineStage
---@field config TablineConfig
---@field mark table
---@field names table<integer, TablineLabel>
---@field active integer|nil
---@field visible table<integer, boolean>
---@field room integer

---@param ctx TablineStage
---@return string[] parts  exactly `ctx.room` cells, when the active file fits in them
function M.draw(ctx)
  local p, mark, config = highlights.palette, ctx.mark, ctx.config
  local style = config.style
  local groups = buffers.groups()
  if #groups == 0 then
    return {}
  end
  local colors = project_colors(groups)
  local chip_bg = color.mix(p.text, p.bar, 0.12)
  -- With nothing active yet the bar still needs a middle.
  local focus = ctx.active or groups[1].bufs[1]

  -- Where everything is: the number it goes by and how far it is.
  local place, home, home_at, total = {}, nil, 1, 0
  for g, group in ipairs(groups) do
    for k, buf in ipairs(group.bufs) do
      total = total + 1
      place[buf] = { group = group, k = k, index = total }
      if buf == focus then
        home, home_at = group, g
      end
    end
  end
  local at = place[focus].index
  local function number(buf)
    return M.STYLES[style].per_project and place[buf].k or place[buf].index
  end
  local function project_name(group)
    return group.project.name ~= "" and text.elide_middle(group.project.name, 16) or "files"
  end

  local function title(into, group)
    if group ~= groups[1] then
      into.add(highlights.on(p.faint, p.bar), mark.divider .. " ")
    end
    into.add(highlights.on(colors[group], p.bar), project_name(group) .. " ")
  end

  --- A file away from the middle.
  local function slot(buf)
    local spot = place[buf]
    local name = parts.piece()
    if spot.k == 1 and not M.STYLES[style].per_project then
      title(name, spot.group)
    end
    local share = FADE[math.min(math.abs(spot.index - at), #FADE)]
    local fg = ctx.visible[buf] and p.text or color.mix(p.dim, p.bar, share)
    local function on(bg)
      return function(own)
        return highlights.on(own or fg, bg)
      end
    end
    name.click("TablineHandleClick", buf)
    if style == "strip" then
      -- The number is all there is, so it says how the file is too.
      local errors = config.show_diagnostics and vim.diagnostic.count(buf)[vim.diagnostic.severity.ERROR]
      local state = errors and p.error or parts.unsaved(buf) and p.warn
      local sign = errors and mark.error or parts.unsaved(buf) and mark.modified or ""
      name.add(on(chip_bg)(state or colors[spot.group]), " " .. number(buf) .. sign .. " ")
      name.click()
      name.add(on(p.bar)(), " ")
      return name
    end
    local ink = on(p.bar)
    name.add(on(chip_bg)(colors[spot.group]), " " .. number(buf) .. " ")
    name.add(ink(), " " .. (buffers.is_pinned(buf) and mark.pinned .. " " or ""))
    parts.label(name, buf, ctx.names[buf], config.max_name_length, ink(), ink(p.faint))
    parts.badges(name, buf, mark, ink, config)
    parts.close(name, buf, mark, ink, false)
    name.click()
    name.add(ink(), "  ")
    return name
  end

  --- A project that is not open: its name, its files, and what is the matter.
  local function fold(group)
    local out = parts.piece()
    local function ink(own)
      return highlights.on(own or p.dim, p.bar)
    end
    out.click("TablineHandleMore", buffers.last_in(group))
    out.add(ink(colors[group]), " " .. project_name(group))
    out.add(ink(), " " .. #group.bufs)
    local errors, unsaved = false, false
    for _, buf in ipairs(group.bufs) do
      errors = errors or (config.show_diagnostics and vim.diagnostic.count(buf)[vim.diagnostic.severity.ERROR] ~= nil)
      unsaved = unsaved or parts.unsaved(buf)
    end
    if errors then
      out.add(ink(p.error), " " .. mark.error)
    end
    if unsaved then
      out.add(ink(p.warn), " " .. mark.modified)
    end
    out.click()
    out.add(ink(), " ")
    return out
  end

  --- The active file.
  local middle = parts.piece()
  if place[focus].k == 1 and not M.STYLES[style].per_project then
    title(middle, home)
  end
  local chip = highlights.on(p.on_accent, colors[home], true)
  local function lit(own)
    return highlights.on(own or p.text, chip_bg, true)
  end
  middle.click("TablineHandleClick", focus)
  middle.add(chip, " " .. (style == "wings" and project_name(home) .. " " or "") .. number(focus) .. " ")
  middle.add(lit(), " " .. (buffers.is_pinned(focus) and mark.pinned .. " " or ""))
  local icon, icon_color = parts.icon(focus, mark)
  if icon then
    middle.add(lit(icon_color), icon .. " ")
  end
  parts.label(middle, focus, ctx.names[focus], config.max_name_length, lit(), lit(p.dim))
  parts.badges(middle, focus, mark, lit, config)
  parts.close(middle, focus, mark, lit, config.show_close)
  middle.add(lit(), " ")
  middle.click()

  -- What is on each side, from the middle outwards.
  local left, right = {}, {}
  local function slots(into, bufs, from, to, step)
    for i = from, to, step do
      into[#into + 1] = item(bufs[i], function()
        return slot(bufs[i])
      end)
    end
  end
  local function folds(into, from, to, step)
    for g = from, to, step do
      into[#into + 1] = item(buffers.last_in(groups[g]), function()
        return fold(groups[g])
      end)
    end
  end

  local room = ctx.room
  -- The folded projects of the carousel stand at the ends of the row, and
  -- take at most a quarter of it each.
  local ends = { {}, {} }
  if style == "carousel" then
    slots(left, home.bufs, place[focus].k - 1, 1, -1)
    slots(right, home.bufs, place[focus].k + 1, #home.bufs, 1)
    local before, after = {}, {}
    folds(before, home_at - 1, 1, -1)
    folds(after, home_at + 1, #groups, 1)
    local limit = math.floor(room / 4)
    local width_l, width_r
    ends[1], width_l = fill(before, limit, mark.more_left, true)
    ends[2], width_r = fill(after, limit, mark.more_right, false)
    room = room - width_l - width_r
  elseif style == "wings" then
    local rest = {}
    for _, buf in ipairs(home.bufs) do
      if buf ~= focus then
        rest[#rest + 1] = buf
      end
    end
    slots(left, rest, 1, #rest, 1)
    for g = 1, #groups do
      if g ~= home_at then
        folds(right, g, g, 1)
      end
    end
  else
    local all = buffers.get_buffers()
    slots(left, all, at - 1, 1, -1)
    slots(right, all, at + 1, #all, 1)
  end

  local wings = style == "wings"
  local gap = 2 -- on each side of the active file
  local free = math.max(0, room - middle.width - 2 * gap)
  local half = math.floor(free / 2)
  local left_glyph = wings and mark.more_right or mark.more_left
  local shown_l, used_l, whole_l = fill(left, free, left_glyph, not wings)
  local shown_r, used_r, whole_r = fill(right, free, mark.more_right, false)
  local need_l, need_r = whole_l and used_l or math.huge, whole_r and used_r or math.huge
  local limit_l = math.min(need_l, math.max(half, free - need_r))
  local limit_r = math.min(need_r, free - limit_l)
  if used_l > limit_l then
    shown_l, used_l = fill(left, limit_l, left_glyph, not wings)
  end
  if used_r > limit_r then
    shown_r, used_r = fill(right, limit_r, mark.more_right, false)
  end

  local out = {}
  local function put(list, backwards)
    for i = backwards and #list or 1, backwards and 1 or #list, backwards and -1 or 1 do
      vim.list_extend(out, list[i].parts)
    end
  end
  local function blank(cells)
    out[#out + 1] = "%#TabLineFill#" .. (" "):rep(cells)
  end

  -- The blank before the active file; what is left over comes after it.
  local start = math.max(0, math.min(math.max(half, used_l), free - used_r) - used_l)
  local after = math.max(0, free - used_l - used_r - start)
  put(ends[1], true)
  if wings then
    -- The wings stand at the ends of the row, not at the active file.
    put(shown_l)
    blank(start + gap)
    put({ middle })
    blank(gap + after)
    put(shown_r)
  else
    blank(start + gap) -- each file on the left ends in a gap of its own
    put(shown_l, true)
    put({ middle })
    blank(gap)
    put(shown_r)
    blank(after)
  end
  put(ends[2])
  return out
end

return M
