--- start.spring.io's metadata, read into what the form needs.
---
--- The server answers `GET /` with `Accept: application/vnd.initializr.v2.2+json`
--- by describing itself: each choice it offers (build, language, Boot version,
--- packaging, Java version) with its default, the text fields' defaults, and
--- every dependency, grouped, each with the range of Boot versions it works
--- with. Reading that rather than hard-coding it is what keeps the form
--- current: a new Boot release, a new Java version or a new dependency appears
--- here the day the server offers it.
---
--- Pure: JSON text in, a model out.
local version = require("ported.initializr.version")

local M = {}

--- The choices, in the order a person makes them.
M.SELECTS = { "type", "language", "bootVersion", "packaging", "javaVersion" }

--- The free-text fields the server gives defaults for.
M.TEXTS = { "groupId", "artifactId", "version", "name", "description", "packageName" }

local function decode_json(text)
  if type(text) ~= "string" or text == "" then return nil end
  local ok, value = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  if ok and type(value) == "table" then return value end
  return nil
end

local function string_or_nil(value)
  return type(value) == "string" and value or nil
end

--- A type is a whole project when the server says so in its tags; a server
--- old enough to have no tags is asked by its action instead. The build-file
--- types (`maven-build`, `gradle-build`) answer a lone pom.xml or build.gradle.
local function is_project(option)
  local tags = type(option.tags) == "table" and option.tags or nil
  if tags and tags.format then return tags.format == "project" end
  return type(option.action) == "string" and option.action:match("starter%.zip$") ~= nil
end

local function read_select(field, data)
  local values = type(data) == "table" and data.values or nil
  if type(values) ~= "table" then return nil end

  local options = {}
  for _, value in ipairs(values) do
    if type(value) == "table" and type(value.id) == "string"
      and (field ~= "type" or is_project(value)) then
      options[#options + 1] = {
        id = value.id,
        name = string_or_nil(value.name) or value.id,
        description = string_or_nil(value.description),
      }
    end
  end
  if #options == 0 then return nil end

  -- A default that is not on offer is no default; the first option is the
  -- server's own idea of the most likely one.
  local default = options[1].id
  for _, option in ipairs(options) do
    if option.id == data.default then default = option.id end
  end
  return { default = default, options = options }
end

local function read_dependencies(data)
  local values = type(data) == "table" and data.values or nil
  if type(values) ~= "table" then return nil end

  local groups, by_id, order = {}, {}, {}
  for _, group in ipairs(values) do
    if type(group) == "table" and type(group.values) == "table" then
      local entry = { name = string_or_nil(group.name) or "", dependencies = {} }
      for _, value in ipairs(group.values) do
        if type(value) == "table" and type(value.id) == "string" and not by_id[value.id] then
          local range_text = string_or_nil(value.versionRange)
          local dependency = {
            id = value.id,
            name = string_or_nil(value.name) or value.id,
            description = string_or_nil(value.description) or "",
            group = entry.name,
            range_text = range_text,
            range = range_text and version.range(range_text) or nil,
          }
          entry.dependencies[#entry.dependencies + 1] = dependency
          by_id[value.id] = dependency
          order[#order + 1] = dependency
        end
      end
      groups[#groups + 1] = entry
    end
  end
  return groups, by_id, order
end

--- @class initializr.Model
--- @field selects table<string, {default: string, options: {id: string, name: string, description: string|nil}[]}>
--- @field texts table<string, string|nil>
--- @field groups {name: string, dependencies: table[]}[]
--- @field dependencies table<string, table>  by id
--- @field order table[]  every dependency, in the order the groups list them

--- Read the server's answer.
--- @param text string  the response body
--- @return initializr.Model|nil
--- @return string|nil why not
function M.decode(text)
  local data = decode_json(text)
  if not data or vim.islist(data) then
    return nil, "start.spring.io did not answer with Initializr metadata"
  end

  local selects = {}
  for _, field in ipairs(M.SELECTS) do
    selects[field] = read_select(field, data[field])
    if not selects[field] then
      return nil, ("start.spring.io's metadata has no %s to choose from"):format(field)
    end
  end

  local groups, by_id, order = read_dependencies(data.dependencies)
  if not groups then return nil, "start.spring.io's metadata lists no dependencies" end

  local texts = {}
  for _, field in ipairs(M.TEXTS) do
    local entry = data[field]
    local default = type(entry) == "table" and string_or_nil(entry.default) or nil
    texts[field] = default ~= "" and default or nil
  end

  return { selects = selects, texts = texts, groups = groups, dependencies = by_id, order = order }
end

--- Whether a Boot version can have a dependency, and if not, why.
---
--- A range this cannot read, or a Boot version it cannot read, leaves the
--- answer to the server: offering something it then refuses costs one
--- round trip and its refusal names the dependency, whereas hiding something
--- it would have accepted costs the dependency.
--- @param model initializr.Model
--- @param id string
--- @param boot string  a bootVersion id
--- @return boolean
--- @return string|nil why not
function M.available(model, id, boot)
  local dependency = model.dependencies[id]
  if not dependency then return false, "not offered by start.spring.io" end
  if not dependency.range then return true end
  local parsed = version.parse(boot)
  if not parsed then return true end
  if version.contains(dependency.range, parsed) then return true end
  return false, "needs Spring Boot " .. version.describe(dependency.range)
end

--- The sentence in the server's refusal: `{"message": ...}`, or its `error`
--- when it gave no message. Nil when the body is not one of its refusals —
--- a proxy's error page is not something to show as the server's reason.
--- @param body string|nil
--- @return string|nil
function M.refusal(body)
  local data = decode_json(body)
  if not data or vim.islist(data) then return nil end
  local message = string_or_nil(data.message)
  if message and message ~= "" then return message end
  local error_name = string_or_nil(data.error)
  if error_name and error_name ~= "" then return error_name end
  return nil
end

return M
