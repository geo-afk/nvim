-- tabline/render.lua
-- Draws the bar: the explorer's title over the explorer, the pinned tabs, as
-- many of the others as fit around the active one, and on the right what is
-- stashed and the tab pages.
--
-- Everything is measured in cells. Tabs are built outwards from the active
-- one until the row is full, so the cost depends on the width of the screen
-- and not on how many buffers there are.
--
-- The styles that keep the active file in the middle are in stage.lua.

local M = {}

local api = vim.api
local buffers = require("ui.tabline.buffers")
local highlights = require("ui.tabline.highlights")
local parts = require("ui.tabline.parts")
local stage = require("ui.tabline.stage")
local glyphs = require("ui.glyphs")
local text = require("ui.text")

local _config = nil ---@type TablineConfig|nil

--- The longest name when the row is short of room.
local TIGHT_NAME = 16

-- Names change only with the list, and the list is a new table when it does.
local names, names_for = {}, nil

function M.setup(config)
  _config = config
  names_for = nil
end

--- One buffer's tab.
---@param buf integer
---@param is { active: boolean, visible: boolean, tight: boolean }
---@param mark table
local function build(buf, is, mark)
  local p = highlights.palette
  local tab = parts.piece()
  local bo = vim.bo[buf]
  local accent = is.active and _config.style == "accent"

  local bg, fg = p.bar, is.visible and p.text or p.dim
  if is.active then
    bg = accent and require("ui.project").of(buf).color or p.page
    fg = accent and p.on_accent or p.text
  end
  -- On a project's colour everything is one ink: the shapes tell it apart.
  local function ink(own)
    return highlights.on(accent and p.on_accent or own or fg, bg, is.active)
  end
  local body = ink()

  if accent then
    tab.add(highlights.on(bg, p.bar), mark.left)
  elseif is.active then
    tab.add(highlights.on(require("ui.project").of(buf).color, bg), mark.edge)
  end
  tab.click("TablineHandleClick", buf)
  if not is.active then
    tab.add(body, " ")
  end

  if buffers.is_pinned(buf) then
    tab.add(ink(), mark.pinned .. " ")
  end
  if _config.show_bufnr then
    tab.add(body, buf .. " ")
  end
  local icon, icon_color = parts.icon(buf, mark)
  if icon and not (is.tight and not is.active) then
    tab.add(ink(icon_color), icon .. " ")
  end

  local room = is.tight and not is.active and TIGHT_NAME or _config.max_name_length
  parts.label(tab, buf, names[buf], room, body, ink(is.active and p.dim or p.faint))
  parts.badges(tab, buf, mark, ink, _config)
  parts.close(tab, buf, mark, ink, _config.show_close and not (is.tight and not is.active))
  tab.add(body, " ")
  tab.click()
  if accent then
    tab.add(highlights.on(bg, p.bar), mark.right)
  end
  return tab
end

-- ─── the ends of the row ──────────────────────────────────────────────────

--- The width of the explorer when the tabs start beside it, else nil.
---@return integer|nil
local function explorer_width()
  local state = package.loaded["custom.explorer.state"]
  local win = state and state.win
  if not (_config and _config.offset_explorer and win and api.nvim_win_is_valid(win)) then
    return nil
  end
  if
    api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage()
    or api.nvim_win_get_config(win).relative ~= ""
    or api.nvim_win_get_position(win)[2] ~= 0
  then
    return nil
  end
  local width = api.nvim_win_get_width(win)
  -- A wide one leaves the tabs too little.
  return width <= vim.o.columns / 2 and width or nil
end

--- The cells before the first tab: the statusline shares the bar's middle.
---@return integer
function M.offset()
  local width = explorer_width()
  return width and width + 1 or 0
end

--- The explorer's title, as wide as the explorer, so that tabs start where
--- the text does. Nothing when it is not at the left edge.
local function over_explorer()
  local width = explorer_width()
  if not width then
    return nil
  end
  local title = parts.piece()
  title.add("TabLine", text.pad_right(text.truncate("  Explorer", width), width))
  title.add(highlights.on(highlights.palette.faint, highlights.palette.bar), glyphs.get("buffer.divider"))
  return title
end

--- What is stashed, and the tab pages when there is more than one.
local function right_end()
  local p = highlights.palette
  local out = parts.piece()
  -- Asked only when something has loaded it: before that nothing is stashed.
  local stash = package.loaded["custom.workspace_manager.state"]
  local stashed = _config.show_stash and stash and stash.count() or 0
  if stashed > 0 then
    out.click("TablineHandleStash", 0)
    out.add(highlights.on(p.warn, p.bar), (" %s %d stashed "):format(glyphs.get("mark.bullet"), stashed))
    out.click()
  end
  local pages = api.nvim_list_tabpages()
  if #pages > 1 then
    local current = api.nvim_get_current_tabpage()
    for i, page in ipairs(pages) do
      out.parts[#out.parts + 1] = "%" .. i .. "T"
      out.add(page == current and "TabLineSel" or "TabLine", " " .. i .. " ")
    end
    out.parts[#out.parts + 1] = "%T"
  end
  return out
end

-- ─── render ───────────────────────────────────────────────────────────────

--- The stretch of `list` around `at` that fits in `room` cells.
---@return integer first, integer last
local function stretch(list, at, room, width_of)
  local first, last = at, at
  local used = width_of(list[at])
  local left, right = true, true
  while left or right do
    right = right and last < #list and used + width_of(list[last + 1]) <= room
    if right then
      last = last + 1
      used = used + width_of(list[last])
    end
    left = left and first > 1 and used + width_of(list[first - 1]) <= room
    if left then
      first = first - 1
      used = used + width_of(list[first])
    end
  end
  return first, last
end

---@return string
function M.render()
  if not _config then
    return ""
  end
  local all = buffers.get_buffers()
  if names_for ~= all then
    names, names_for = {}, all
    -- Under its project's name a file need only differ from the others there.
    local lists = { all }
    if stage.STYLES[_config.style] then
      lists = vim.tbl_map(function(group)
        return group.bufs
      end, buffers.groups())
    end
    for _, list in ipairs(lists) do
      names = vim.tbl_extend("force", names, buffers.get_display_names(list))
    end
  end

  local mark = parts.marks(_config)
  local active = buffers.active()
  local visible = {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    visible[api.nvim_win_get_buf(win)] = true
  end

  local before, after = over_explorer(), right_end()
  local room = vim.o.columns - (before and before.width or 0) - after.width

  if stage.STYLES[_config.style] then
    local row = stage.draw({
      config = _config,
      mark = mark,
      names = names,
      active = active,
      visible = visible,
      room = room,
    })
    return table.concat(before and before.parts or {}) .. table.concat(row) .. "%#TabLineFill#%=" .. table.concat(after.parts)
  end

  local pinned, others = {}, {}
  local at = 1
  for _, buf in ipairs(all) do
    if api.nvim_buf_is_valid(buf) then
      local list = buffers.is_pinned(buf) and pinned or others
      list[#list + 1] = buf
      if buf == active and list == others then
        at = #others
      end
    end
  end

  local tabs, tight = {}, false
  local function tab_of(buf)
    if not tabs[buf] then
      tabs[buf] = build(buf, { active = buf == active, visible = visible[buf] or false, tight = tight }, mark)
    end
    return tabs[buf]
  end
  local function width_of(buf)
    return tab_of(buf).width + 1 -- and the divider
  end
  local function pins_width()
    local sum = 0
    for _, buf in ipairs(pinned) do
      sum = sum + width_of(buf)
    end
    return sum
  end

  -- In full; else without the icons and buttons of the others; else as many
  -- as fit, and at each end how many do not.
  local first, last = 1, 0
  if #others > 0 then
    first, last = stretch(others, at, room - pins_width(), width_of)
    if last - first + 1 < #others then
      tight, tabs = true, {}
      first, last = stretch(others, at, room - pins_width(), width_of)
      if last - first + 1 < #others then
        local counters = 2 * (#tostring(#others) + 4)
        first, last = stretch(others, at, room - pins_width() - counters, width_of)
      end
    end
  elseif pins_width() > room then
    tight, tabs = true, {}
  end

  local out = {}
  local function put(from)
    vim.list_extend(out, from.parts)
  end
  local function counter(label, buf)
    local more = parts.piece()
    more.click("TablineHandleMore", buf)
    more.add("TabLine", label)
    more.click()
    put(more)
  end

  if before then
    put(before)
  end
  local drawn = vim.list_extend({}, pinned)
  if first > 1 then
    drawn[#drawn + 1] = "left"
  end
  vim.list_extend(drawn, others, first, last)

  local faint = highlights.on(highlights.palette.faint, highlights.palette.bar)
  local previous
  for _, buf in ipairs(drawn) do
    if buf == "left" then
      counter((" %s %d "):format(mark.more_left, first - 1), others[first - 1])
    else
      -- The active tab has edges of its own.
      if type(previous) == "number" then
        local edge = buf == active or previous == active
        out[#out + 1] = "%#" .. faint .. "#" .. (edge and " " or mark.divider)
      end
      put(tab_of(buf))
    end
    previous = buf
  end
  if last < #others then
    counter((" %d %s "):format(#others - last, mark.more_right), others[last + 1])
  end

  out[#out + 1] = "%#TabLineFill#%="
  put(after)
  return table.concat(out)
end

return M
