-- tabline/parts.lua
-- What every style of the bar is put together from.

local M = {}

local api = vim.api
local buffers = require("ui.tabline.buffers")
local glyphs = require("ui.glyphs")
local text = require("ui.text")

--- The glyphs of the tier in force, looked up once per draw.
---@param config TablineConfig
function M.marks(config)
  local nerd = glyphs.tier() == "nerd"
  -- Here and not per tab: looking for a module that is missing is slow.
  local ok, icons = pcall(require, "mini.icons")
  return {
    icons = nerd and ok and icons or nil,
    left = nerd and "\u{e0be}" or " ",
    right = nerd and "\u{e0bc}" or " ",
    close = nerd and config.close_icon or glyphs.get("mark.times"),
    modified = glyphs.get("buffer.modified"),
    readonly = glyphs.get("buffer.readonly"),
    pinned = glyphs.get("buffer.pinned"),
    terminal = glyphs.get("buffer.terminal"),
    divider = glyphs.get("buffer.divider"),
    edge = glyphs.get("mark.edge"),
    error = glyphs.get("severity.error"),
    warn = glyphs.get("severity.warn"),
    more_left = glyphs.get("buffer.more_left"),
    more_right = glyphs.get("buffer.more_right"),
  }
end

---@class TablinePiece
---@field parts string[]  statusline items
---@field width integer   cells they take
---@field add fun(group: string, str: string)
---@field click fun(handler: string|nil, id: integer|nil)

--- A run of drawn text and the cells it takes.
---@return TablinePiece
function M.piece()
  local self = { parts = {}, width = 0 }
  function self.add(group, str)
    self.parts[#self.parts + 1] = "%#" .. group .. "#" .. str:gsub("%%", "%%%%")
    self.width = self.width + api.nvim_strwidth(str)
  end
  --- What is added from here on answers a click, until the next one.
  function self.click(handler, id)
    self.parts[#self.parts + 1] = handler and ("%" .. id .. "@v:lua." .. handler .. "@") or "%X"
  end
  return self
end

---@return string|nil icon, string|nil fg
function M.icon(buf, mark)
  if vim.bo[buf].buftype == "terminal" then
    return mark.terminal, nil
  end
  if not mark.icons then
    return nil, nil
  end
  local name = api.nvim_buf_get_name(buf)
  if name == "" then
    return "\u{f0219}", nil
  end
  local icon, group = mark.icons.get("file", name)
  return icon, group and require("ui.theme.color").first(group, "fg")
end

--- A buffer's name in at most `room` cells (0: any number of them).
---@param into TablinePiece
---@param label TablineLabel|nil
---@param room integer
---@param name_group string
---@param dir_group string
function M.label(into, buf, label, room, name_group, dir_group)
  label = label or { name = "[?]" }
  if vim.bo[buf].buftype == "terminal" then
    label = buffers.terminal_label(buf) -- the shell renames it as it goes
  end
  local free = room <= 0
  local name = free and label.name or text.elide_middle(label.name, room)
  if label.dir then
    -- What gives way first is the folder: the name is what is looked for.
    local left = room - api.nvim_strwidth(name) - 1
    if free or left >= 3 then
      into.add(dir_group, (free and label.dir or text.elide_middle(label.dir, left)) .. "/")
    end
  end
  into.add(name_group, name)
end

--- Errors, or else warnings; and whether it can be written.
---@param into TablinePiece
---@param ink fun(color: string|nil): string  the group for a colour
function M.badges(into, buf, mark, ink, config)
  local p = require("ui.tabline.highlights").palette
  local bo = vim.bo[buf]
  if config.show_diagnostics then
    local count = vim.diagnostic.count(buf)
    local errors, warnings = count[vim.diagnostic.severity.ERROR], count[vim.diagnostic.severity.WARN]
    if errors then
      into.add(ink(p.error), " " .. mark.error .. " " .. errors)
    elseif warnings then
      into.add(ink(p.warn), " " .. mark.warn .. " " .. warnings)
    end
  end
  if config.show_readonly and (bo.readonly or not bo.modifiable) and bo.buftype ~= "terminal" then
    into.add(ink(p.warn), " " .. mark.readonly)
  end
end

--- One slot: unsaved changes, else the close button. Clicking either closes.
---@param closable boolean whether there is room for the button
function M.close(into, buf, mark, ink, closable)
  local p = require("ui.tabline.highlights").palette
  if M.unsaved(buf) then
    into.click("TablineHandleClose", buf)
    into.add(ink(p.warn), " " .. mark.modified)
  elseif closable and not buffers.is_pinned(buf) then
    into.click("TablineHandleClose", buf)
    into.add(ink(p.faint), " " .. mark.close)
  end
  into.click("TablineHandleClick", buf)
end

---@return boolean
function M.unsaved(buf)
  return vim.bo[buf].modified and vim.bo[buf].buftype ~= "terminal"
end

return M
