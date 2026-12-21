--- The Spring structure of a project — its stereotypes: request mappings,
--- configuration classes, repositories, beans, each under its package — as
--- the language server gives it (`sts/spring-boot/structure`), turned into a
--- forest `ui.tree` draws. VS Code shows it as its "Spring Boot" view.
---
--- Pure.
local M = {}

--- A node's place in the code: an item has one (`location`, a file the
--- project holds); a group's `reference` points into the server's own jar,
--- which is not a place to go.
local function place(attributes)
  local location = attributes.location
  if type(location) ~= "table" or type(location.uri) ~= "string" or not location.uri:match("^file:") then return nil end
  local start = location.range and location.range.start or {}
  return vim.uri.to_fname(location.uri), (start.line or 0) + 1, start.character or 0
end

--- The forest for `ui.tree`: { label, id, children, file, line, column,
--- group, detail, cut }. A node in `collapsed` (by its id) keeps its children
--- to itself and says how many it holds.
--- @param nodes table[]  the server's
--- @param collapsed table<string, true>
--- @param depth integer|nil
--- @return table[]
function M.forest(nodes, collapsed, depth)
  depth = depth or 0
  local out = {}
  for _, raw in ipairs(type(nodes) == "table" and nodes or {}) do
    local attributes = raw.attributes or {}
    local file, line, column = place(attributes)
    local children = raw.children or {}
    local id = attributes.nodeId or attributes.text
    local group
    if depth == 0 then
      group = "UiTitle"
    elseif file then
      group = "UiText"
    elseif #children > 0 and depth >= 2 then
      group = "UiAccent"
    else
      group = "UiMuted"
    end
    local entry = {
      label = attributes.text or "?",
      id = id,
      file = file,
      line = line,
      column = column,
      group = group,
    }
    if collapsed[id] and #children > 0 then
      entry.cut = true
      entry.detail = tostring(#children)
      entry.children = {}
    else
      entry.children = M.forest(children, collapsed, depth + 1)
    end
    out[#out + 1] = entry
  end
  return out
end

--- `collapsed` with `id` toggled; a new set.
--- @param collapsed table<string, true>
--- @param id string
--- @return table<string, true>
function M.toggle(collapsed, id)
  local out = vim.tbl_extend("force", {}, collapsed)
  if out[id] then out[id] = nil else out[id] = true end
  return out
end

return M
