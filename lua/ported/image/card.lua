--- The text of an image buffer: what the picture is, said in words.
---
--- The picture itself is drawn in virtual lines under the first line
--- (`image/view.lua`); the buffer's own lines are this card, so whatever
--- cannot draw a picture — a GUI, a terminal without kitty placeholders, a
--- screen reader — still has the file's size, format and state, and the
--- keys. Pure: facts in, `{ lines, marks }` out, the marks being
--- `{ line, start_col, end_col, group }` with 0-based byte columns.
local M = {}

M.GROUPS = {
  title = "ImageTitle",
  fact = "ImageFact",
  muted = "ImageMuted",
  key = "ImageKey",
  error = "ImageError",
}

--- The keys, in the order the hint line lists them.
M.KEYS = {
  { "+ -", "zoom" }, { "0", "fit" }, { "=", "fill" }, { "1", "actual size" },
  { "o", "open outside" }, { "y", "copy path" }, { "<C-l>", "redraw" }, { "q", "close" },
}

local function dims(info)
  if not (info and info.width) then return nil end
  local w, h = require("ported.image.orient").displayed(info.width, info.height, info.orientation)
  return ("%d × %d"):format(w, h)
end

--- A card being written: `add(parts)` appends one line made of `parts`,
--- `{ { text, group|nil }, ... }`, marking each non-empty part that has a
--- group; `card` is `{ lines, marks }` as it grows. The PDF card is written
--- with this too.
--- @return fun(parts: table[]) add
--- @return { lines: string[], marks: table[] } card
function M.builder()
  local card = { lines = {}, marks = {} }
  local function add(parts)
    local text, col = {}, 0
    for _, part in ipairs(parts) do
      text[#text + 1] = part[1]
      if part[2] and #part[1] > 0 then
        card.marks[#card.marks + 1] = { #card.lines, col, col + #part[1], part[2] }
      end
      col = col + #part[1]
    end
    card.lines[#card.lines + 1] = table.concat(text)
  end
  return add, card
end

--- The keys line: each key in `groups.key`, what it does in `groups.muted`.
--- @param keys { [1]: string, [2]: string }[]
--- @param groups { key: string, muted: string }
--- @return table[] parts
function M.hint(keys, groups)
  local parts = {}
  for index, key in ipairs(keys) do
    if index > 1 then parts[#parts + 1] = { "   " } end
    parts[#parts + 1] = { key[1], groups.key }
    parts[#parts + 1] = { " " .. key[2], groups.muted }
  end
  return parts
end

--- @param facts { name: string, path: string, info?: table, bytes?: integer,
---   state: "loading"|"ready"|"error", message?: string, protocol: string,
---   reason?: string, tool?: string }
--- @return { lines: string[], marks: table[] }
function M.render(facts)
  local add, card = M.builder()

  local G = M.GROUPS
  local info = facts.info
  local title = { { facts.name, G.title } }
  local size = dims(info)
  if size then vim.list_extend(title, { { "   " }, { size, G.fact } }) end
  if info then vim.list_extend(title, { { "   " }, { info.format:upper(), G.fact } }) end
  if facts.bytes then vim.list_extend(title, { { "   " }, { require("ported.ui.format").bytes(facts.bytes), G.muted } }) end
  add(title)

  add({ { "" } })
  if facts.state == "error" then
    add({ { "Cannot show this image: " .. (facts.message or "unknown error"), G.error } })
  elseif facts.state == "loading" then
    add({ { ("Converting %s to PNG…"):format(info and info.format:upper() or "the image"), G.muted } })
  elseif facts.protocol == "none" then
    add({ { "No picture here: " .. (facts.reason or "this terminal cannot draw images") .. ".", G.muted } })
  end
  if info and (info.orientation or 1) ~= 1 and facts.tool == "ffmpeg" then
    add({ { "Shown as stored: the camera's rotation needs sips.", G.muted } })
  end

  add(M.hint(M.KEYS, G))
  add({ { facts.path, G.muted } })
  return card
end

--- Highlight provider: every group a link to an atom, so the card's
--- contrast is the contrast the atoms are already held to.
function M.highlights()
  local G = M.GROUPS
  return {
    { G.title, { link = "UiAccent" } },
    { G.fact, { link = "UiText" } },
    { G.muted, { link = "UiMuted" } },
    { G.key, { link = "UiAccent" } },
    { G.error, { link = "UiError" } },
  }
end

return M
