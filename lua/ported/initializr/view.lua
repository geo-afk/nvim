--- The initializer's panel as rows.
---
--- Pure: a form state and the server's model in, canvas rows out, with a
--- table saying what each line is about so the boundary can turn a cursor
--- line into "this field" or "this dependency" without reading text back.
---
--- Problems are drawn on the line they are about rather than collected at
--- the bottom: a refused artifact name is read where the artifact name is.
local canvas = require("ported.ui.canvas")
local form = require("ported.initializr.form")
local glyphs = require("ported.ui.glyphs")
local metadata = require("ported.initializr.metadata")
local text = require("ported.ui.text")

local M = {}

M.LABELS = {
  type = "Project",
  language = "Language",
  bootVersion = "Spring Boot",
  groupId = "Group",
  artifactId = "Artifact",
  name = "Name",
  description = "Description",
  packageName = "Package",
  packaging = "Packaging",
  javaVersion = "Java",
  version = "Version",
  location = "Location",
}

--- The fields, in the three groups the panel separates with a blank line:
--- what kind of project, what it is called, how it is built and where.
M.SECTIONS = {
  { "type", "language", "bootVersion" },
  { "groupId", "artifactId", "name", "description", "packageName" },
  { "packaging", "javaVersion", "version", "location" },
}

local FOLLOWS = {
  name = "from the artifact",
  packageName = "from group and artifact",
}

--- The cell between a row and the panel's border, as `ui.picker` keeps it.
local INSET = 1

--- The heading over the chosen dependencies sits in the label column too.
M.DEPENDENCIES = "Dependencies"

local LABEL_WIDTH = text.width(M.DEPENDENCIES)
for _, label in pairs(M.LABELS) do LABEL_WIDTH = math.max(LABEL_WIDTH, text.width(label)) end

local function option_name(model, field, id)
  for _, option in ipairs(model.selects[field].options) do
    if option.id == id then return option.name end
  end
  return id
end

--- `path` with the home directory written as `~`, and only when it really is
--- under it: `/home/meadow` is not under `/home/me`.
local function from_home(path, home)
  if not home or home == "" then return path end
  home = home:gsub("/+$", "")
  if path == home then return "~" end
  if path:sub(1, #home + 1) == home .. "/" then return "~" .. path:sub(#home + 1) end
  return path
end

--- `value` cut to `cells` from the front, keeping its end: for a path, whose
--- end is the part that says where.
local function keep_tail(value, cells)
  if text.width(value) <= cells then return value end
  local ellipsis = glyphs.get("mark.ellipsis")
  local room = cells - text.width(ellipsis)
  local characters, used, start = text.characters(value), 0, #value + 1
  for index = #characters, 1, -1 do
    local character = characters[index]
    if used + character[3] > room then break end
    used = used + character[3]
    start = character[1]
  end
  return ellipsis .. value:sub(start)
end

--- The cells a value has on a field's line, beside its label and its note.
--- `canvas.spread` keeps its two-cell gap whether or not there is a note.
local function value_room(width, note)
  local inner = math.max(10, width - INSET * 2)
  local spare = (note and text.width(note) or 0) + 2
  return math.max(4, inner - LABEL_WIDTH - 2 - spare)
end

local function line(width, label, value, value_group, note, note_group)
  local inner = math.max(10, width - INSET * 2)
  local left = {
    { text.align(label, LABEL_WIDTH, text.LEFT), "UiMuted" },
    { "  " },
    { text.printable(value), value_group or "UiText" },
  }
  local right = note and { { text.printable(note), note_group or "UiFaint" } } or {}
  return canvas.pad({ canvas.spread(left, right, inner) }, INSET, INSET)[1]
end

local function field_row(state, model, field, width, problems, opts)
  local value = state.values[field]
  local value_group, note, note_group = "UiText", nil, nil

  if form.SELECT[field] then
    value = option_name(model, field, value)
  elseif field == "location" then
    value = from_home(value, opts.home)
  elseif field == "description" and value:match("^%s*$") then
    value, value_group = "the server's default", "UiFaint"
  end
  if FOLLOWS[field] and state.follows[field] then note = FOLLOWS[field] end

  if problems[field] then note, note_group = problems[field], "UiError" end
  if field == "location" then value = keep_tail(text.printable(value), value_room(width, note)) end
  return line(width, M.LABELS[field], value, value_group, note, note_group)
end

local function dependency_row(model, id, width, reason)
  local dependency = model.dependencies[id]
  local inner = math.max(10, width - INSET * 2)
  local left = {
    { "  " },
    reason and { glyphs.get("mark.cross"), "UiError" } or { glyphs.get("mark.check"), "UiSuccess" },
    { " " },
    { text.printable(dependency and dependency.name or id), "UiText" },
  }
  local right = reason and { { reason, "UiError" } } or { { dependency and dependency.group or "", "UiMuted" } }
  return canvas.pad({ canvas.spread(left, right, inner) }, INSET, INSET)[1]
end

--- The panel's rows, and what each line is about.
--- @param state initializr.Form
--- @param model initializr.Model
--- @param width integer
--- @param opts {home: string|nil}|nil
--- @return {rows: table[], targets: table<integer, {kind: "field"|"dependency"|"add", field: string|nil, id: string|nil}>}
function M.build(state, model, width, opts)
  opts = opts or {}
  width = math.max(20, math.floor(tonumber(width) or 60))
  local inner = math.max(10, width - INSET * 2)

  -- A field has at most one message shown: the first, which is the one to fix first.
  local problems = {}
  for _, problem in ipairs(form.problems(state, model)) do
    if problem.field ~= "dependencies" then problems[problem.field] = problems[problem.field] or problem.message end
  end

  local rows, targets = {}, {}
  local function add(row, target)
    rows[#rows + 1] = row
    if target then targets[#rows] = target end
  end
  local function blank() add(canvas.pad({ canvas.fit(canvas.blank(), inner) }, INSET, INSET)[1]) end

  for index, section in ipairs(M.SECTIONS) do
    if index > 1 then blank() end
    for _, field in ipairs(section) do
      add(field_row(state, model, field, width, problems, opts), { kind = "field", field = field })
    end
  end

  blank()
  local count = #state.chosen
  add(line(width, M.DEPENDENCIES, count == 0 and "none yet" or tostring(count), count == 0 and "UiFaint" or "UiText"))
  for _, id in ipairs(state.chosen) do
    local ok, why = metadata.available(model, id, state.values.bootVersion)
    add(dependency_row(model, id, width, not ok and why or nil), { kind = "dependency", id = id })
  end
  add(canvas.pad({ canvas.fit({ { "  + " .. "add dependencies", "UiAccent" } }, inner) }, INSET, INSET)[1], { kind = "add" })

  return { rows = rows, targets = targets }
end

--- One line saying what will be made: for the title, and for the message
--- that says it was.
--- @param state initializr.Form
--- @param model initializr.Model
--- @return string
function M.summary(state, model)
  local count = #state.chosen
  return table.concat({
    option_name(model, "type", state.values.type),
    option_name(model, "language", state.values.language),
    "Spring Boot " .. state.values.bootVersion,
    ("%d %s"):format(count, count == 1 and "dependency" or "dependencies"),
  }, " " .. glyphs.get("mark.dot") .. " ")
end

return M
