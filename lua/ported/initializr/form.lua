--- The initializer's form: what has been chosen, what follows from what, what
--- is wrong with it, and the request it becomes.
---
--- A state is a value. Every edit returns a new one and leaves the one it was
--- given alone, so the panel redraws from whatever comes back and a spec can
--- hold two states side by side.
---
--- Two fields follow others until they are typed into, the way they do on
--- start.spring.io: the name follows the artifact, and the package follows
--- the group and the artifact. Clearing one makes it follow again.
---
--- Validation is stricter than the server's on purpose. The server answers an
--- invalid package name with `com.example.demo` and says nothing, and turns
--- `shop-api` into `shop_api`; a form that shows the package it will send,
--- and refuses one the server would replace, is a form whose project has the
--- package it said it would.
local metadata = require("ported.initializr.metadata")

local M = {}

--- The fields in the order the panel shows them.
M.FIELDS = {
  "type", "language", "bootVersion",
  "groupId", "artifactId", "name", "description", "packageName",
  "packaging", "javaVersion", "version", "location",
}

local SELECT = {}
for _, field in ipairs(metadata.SELECTS) do SELECT[field] = true end
M.SELECT = SELECT

local KNOWN = {}
for _, field in ipairs(M.FIELDS) do KNOWN[field] = true end

local function words(list)
  local set = {}
  for word in list:gmatch("%S+") do set[word] = true end
  return set
end

--- Reserved words, which no package segment may be. Java's reserved
--- keywords and literals (and `_`, since Java 9); Kotlin's hard keywords;
--- Groovy's on top of Java's.
local JAVA = words([[
  abstract assert boolean break byte case catch char class const continue default do double
  else enum extends final finally float for goto if implements import instanceof int interface
  long native new package private protected public return short static strictfp super switch
  synchronized this throw throws transient try void volatile while true false null _
]])
local KOTLIN = words([[
  as break class continue do else false for fun if in interface is null object package return
  super this throw true try typealias typeof val var when while
]])
local GROOVY = vim.tbl_extend("force", {}, JAVA, words("as def in trait"))

M.KEYWORDS = {
  java = { name = "Java", words = JAVA },
  kotlin = { name = "Kotlin", words = KOTLIN },
  groovy = { name = "Groovy", words = GROOVY },
}

local function trim(value)
  return vim.trim(tostring(value or ""))
end

local function split_dots(value)
  local parts = {}
  for part in (value .. "."):gmatch("([^.]*)%.") do parts[#parts + 1] = part end
  return parts
end

--- The package start.spring.io would make of a group and an artifact, made
--- valid: a character that cannot be in an identifier becomes `_` (the server
--- does this to `-`), a part that starts with a digit gets a `_` before it,
--- a keyword gets one after it, and empty parts are dropped.
--- @param group string
--- @param artifact string
--- @return string
function M.package_for(group, artifact)
  local parts = {}
  for _, part in ipairs(split_dots(trim(group) .. "." .. trim(artifact))) do
    if part ~= "" then
      part = part:gsub("[^%w_]", "_")
      if part:match("^%d") then part = "_" .. part end
      if JAVA[part] then part = part .. "_" end
      parts[#parts + 1] = part
    end
  end
  return table.concat(parts, ".")
end

--- @class initializr.Form
--- @field values table<string, string>
--- @field chosen string[]  dependency ids, in the order they were chosen
--- @field follows {name: boolean, packageName: boolean}
--- @field offered table<string, string[]>  each choice's option ids

--- A form filled with the server's defaults.
--- @param model initializr.Model
--- @param opts {location: string, javaVersion: string|nil}
--- @return initializr.Form
function M.new(model, opts)
  opts = opts or {}
  local offered, values = {}, {}
  for _, field in ipairs(metadata.SELECTS) do
    local ids = {}
    for index, option in ipairs(model.selects[field].options) do ids[index] = option.id end
    offered[field] = ids
    values[field] = model.selects[field].default
  end
  -- The JDK this machine runs, when the server offers it, is a better
  -- default than the oldest one the server supports.
  if opts.javaVersion and vim.tbl_contains(offered.javaVersion, opts.javaVersion) then
    values.javaVersion = opts.javaVersion
  end

  local texts = model.texts
  values.groupId = texts.groupId or "com.example"
  values.artifactId = texts.artifactId or "demo"
  values.version = texts.version or "0.0.1-SNAPSHOT"
  values.description = ""
  values.name = values.artifactId
  values.packageName = M.package_for(values.groupId, values.artifactId)
  values.location = opts.location or ""

  return { values = values, chosen = {}, follows = { name = true, packageName = true }, offered = offered }
end

local function copy(state)
  return {
    values = vim.tbl_extend("force", {}, state.values),
    chosen = { unpack(state.chosen) },
    follows = { name = state.follows.name, packageName = state.follows.packageName },
    -- Never edited, so shared.
    offered = state.offered,
  }
end

local function derive(state)
  local values = state.values
  if state.follows.name then values.name = values.artifactId end
  if state.follows.packageName then values.packageName = M.package_for(values.groupId, values.artifactId) end
  return state
end

--- Set one field. Returns the new state, and why not when the value was
--- refused (the state then is the one given).
--- @param state initializr.Form
--- @param field string
--- @param value string
--- @return initializr.Form
--- @return string|nil
function M.set(state, field, value)
  if not KNOWN[field] then return state, "no such field: " .. tostring(field) end
  if SELECT[field] and not vim.tbl_contains(state.offered[field], value) then
    return state, ("%s is not a %s start.spring.io offers"):format(tostring(value), field)
  end

  local next_state = copy(state)
  -- A description is prose; everything else is an identifier of some kind,
  -- where a space at either end is a typing accident.
  local cleaned = field == "description" and tostring(value or "") or trim(value)
  if field == "name" or field == "packageName" then
    next_state.follows[field] = cleaned == ""
  end
  next_state.values[field] = cleaned
  return derive(next_state)
end

--- Step a choice to its next (`delta` 1) or previous (-1) option, wrapping.
--- A text field is returned as it is.
--- @param state initializr.Form
--- @param field string
--- @param delta integer
--- @return initializr.Form
function M.cycle(state, field, delta)
  local options = state.offered[field]
  if not options then return state end
  local at = 1
  for index, id in ipairs(options) do
    if id == state.values[field] then at = index end
  end
  local target = ((at - 1 + delta) % #options) + 1
  return (M.set(state, field, options[target]))
end

--- Whether a dependency is chosen.
function M.chosen(state, id)
  return vim.tbl_contains(state.chosen, id)
end

--- Choose a dependency, or unchoose it if it was chosen.
--- @param state initializr.Form
--- @param id string
--- @return initializr.Form
function M.toggle(state, id)
  local next_state = copy(state)
  if M.chosen(state, id) then
    next_state.chosen = vim.tbl_filter(function(other) return other ~= id end, state.chosen)
  else
    next_state.chosen[#next_state.chosen + 1] = id
  end
  return next_state
end

-- ---------------------------------------------------------------------------
-- What is wrong
-- ---------------------------------------------------------------------------

local COORDINATE = "letters, digits, `-`, `_` and `.` only"

local function check_group(value)
  if value == "" then return "required" end
  if not value:match("^[%w_%-%.]+$") then return COORDINATE end
  for _, part in ipairs(split_dots(value)) do
    if part == "" then return "has an empty part" end
  end
end

local function check_artifact(value)
  if value == "" then return "required" end
  -- It is also the directory the project is unpacked into, so it may not
  -- start with a dot: not `.`, not `..`, not a hidden directory.
  if not value:match("^[%w_%-][%w_%-%.]*$") then return COORDINATE end
end

local function check_package(value, language)
  if value == "" then return "required" end
  local keywords = M.KEYWORDS[language] or M.KEYWORDS.java
  for _, part in ipairs(split_dots(value)) do
    if part == "" then return "has an empty part" end
    if not part:match("^[%a_][%w_]*$") then return ("`%s` is not an identifier"):format(part) end
    if keywords.words[part] then return ("`%s` is a keyword in %s"):format(part, keywords.name) end
  end
end

local function check_version(value)
  if value == "" then return "required" end
  if value:find("%s") then return "no spaces" end
end

--- Everything that stands between this form and a project, in field order.
--- @param state initializr.Form
--- @param model initializr.Model
--- @return {field: string, message: string}[]
function M.problems(state, model)
  local values, out = state.values, {}
  local function add(field, message)
    if message then out[#out + 1] = { field = field, message = message } end
  end
  add("groupId", check_group(values.groupId))
  add("artifactId", check_artifact(values.artifactId))
  add("name", values.name == "" and "required" or nil)
  add("packageName", check_package(values.packageName, values.language))
  add("version", check_version(values.version))
  add("location", values.location == "" and "where should it go?" or nil)
  for _, id in ipairs(state.chosen) do
    local ok, why = metadata.available(model, id, values.bootVersion)
    if not ok then
      local dependency = model.dependencies[id]
      add("dependencies", ("%s %s"):format(dependency and dependency.name or id, why))
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- The request
-- ---------------------------------------------------------------------------

--- The query start.spring.io's `starter.tgz` takes, as ordered pairs.
---
--- `baseDir` is the artifact, so the archive holds one directory and
--- unpacking it cannot scatter files into the folder it lands in. An empty
--- description is left out rather than sent, so the server's own default
--- goes in the build file; where the project goes is not the server's
--- business at all.
--- @param state initializr.Form
--- @return {[1]: string, [2]: string}[]
function M.query(state)
  local values = state.values
  local pairs_out = {}
  local function add(key, value)
    if value and trim(value) ~= "" then pairs_out[#pairs_out + 1] = { key, value } end
  end
  add("type", values.type)
  add("language", values.language)
  add("bootVersion", values.bootVersion)
  add("baseDir", values.artifactId)
  add("groupId", values.groupId)
  add("artifactId", values.artifactId)
  add("name", values.name)
  add("description", values.description)
  add("packageName", values.packageName)
  add("packaging", values.packaging)
  add("javaVersion", values.javaVersion)
  add("version", values.version)
  add("dependencies", table.concat(state.chosen, ","))
  return pairs_out
end

--- Percent-encode everything but RFC 3986's unreserved characters.
--- @param value string
--- @return string
function M.encode(value)
  return (tostring(value):gsub("[^%w%-%._~]", function(char)
    return ("%%%02X"):format(char:byte())
  end))
end

--- The URL that answers this form with a project archive.
--- @param base string  e.g. https://start.spring.io
--- @param state initializr.Form
--- @return string
function M.url(base, state)
  local parts = {}
  for _, pair in ipairs(M.query(state)) do
    parts[#parts + 1] = M.encode(pair[1]) .. "=" .. M.encode(pair[2])
  end
  return tostring(base):gsub("/+$", "") .. "/starter.tgz?" .. table.concat(parts, "&")
end

return M
