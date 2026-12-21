--- Where a build file names its dependencies' versions, and where a new
--- dependency goes: Maven's pom.xml, Gradle's build.gradle and
--- build.gradle.kts, and Gradle's version catalog.
---
--- A dependency is found where its version is *written*, which is not always
--- where it is declared: `${jackson.version}` is written under
--- `<properties>`, `version.ref = "jackson"` under `[versions]`. That is the
--- line an upgrade edits and the line its hint goes on. A dependency with no
--- version — managed by a parent, a BOM or a plugin — has nothing to show.
---
--- Pure: lines in, lines and positions out.
local rules = require("ported.indent.rules")

local M = {}

--- @class maven_central.Dependency
--- @field group string
--- @field artifact string
--- @field version string
--- @field lnum integer  the line the version is written on
--- @field from integer  its first byte
--- @field to integer  its last byte
--- @field property string|nil  the property or catalog version it is written as
--- @field plugin string|nil  a Gradle plugin's id: its versions are the Plugin Portal's
--- @field first integer  the first line of its declaration
--- @field last integer  the last line of its declaration

--- Which kind of build file `path` is, or nil.
--- @param path string
--- @return "maven"|"gradle"|"catalog"|nil
function M.kind(path)
  local name = vim.fs.basename(path or "")
  if name == "pom.xml" then return "maven" end
  if name == "build.gradle" or name == "build.gradle.kts" then return "gradle" end
  if name:match("%.versions%.toml$") then return "catalog" end
  return nil
end

local function indent_of(line) return (line or ""):match("^%s*") end

local function unit(lines, default)
  local found = rules.detect(lines)
  if found and found.width then return (" "):rep(found.width) end
  if found and found.tabs then return "\t" end
  return (" "):rep(default)
end

-- ---------------------------------------------------------------------------
-- Maven
-- ---------------------------------------------------------------------------

local BLOCKS = { dependency = true, plugin = true, parent = true, extension = true }
local FIELDS = { groupId = "group", artifactId = "artifact", version = "version" }

--- The pom as one text, its comments blanked out byte for byte (newlines
--- kept), and where each line starts in it. One text, not lines: a tag may
--- be written over several, and every generated pom opens `<project` so.
local function text_of(lines)
  local text = table.concat(lines, "\n")
  text = text:gsub("<!%-%-.-%-%->", function(comment) return (comment:gsub("[^\n]", " ")) end)
  local starts, at = {}, 1
  for index, line in ipairs(lines) do
    starts[index] = at
    at = at + #line + 1
  end
  return text, starts
end

--- The line and column of byte `offset`, looked for from line `hint` on.
local function position(starts, offset, hint)
  local lnum = hint
  while starts[lnum + 1] and starts[lnum + 1] <= offset do lnum = lnum + 1 end
  return lnum, offset - starts[lnum] + 1
end

--- Every declaration a pom makes, with or without a version, its
--- properties, and the lines `add` needs: where the project's own list of
--- dependencies opens and closes, and where a new one would go.
local function read_pom(lines)
  local declared, properties, lists = {}, {}, {}
  local text, starts = text_of(lines)
  local stack, block, at, lnum = {}, nil, 1, 1
  while true do
    local from, to, closing, name = text:find("<(/?)([%w_.%-]+)[^<>]*>", at)
    if not from then break end
    lnum = position(starts, from, lnum)
    local self_closing = text:sub(to - 1, to) == "/>"
    at = to + 1
    if closing == "/" then
      if name == "dependencies" and stack[#stack - 1] == "project" then lists.close = lnum end
      if block and BLOCKS[name] and stack[#stack] == name then
        block.last = lnum
        declared[#declared + 1] = block
        block = nil
      end
      if stack[#stack] == name then stack[#stack] = nil end
    elseif not self_closing then
      local parent = stack[#stack]
      stack[#stack + 1] = name
      if name == "dependencies" and parent == "project" then lists.open = lnum end
      -- A new list goes where the POM reference puts it: after
      -- dependencyManagement, before build, reporting and profiles.
      if (name == "build" or name == "reporting" or name == "profiles") and parent == "project" and not lists.before then
        lists.before = lnum
      end
      if BLOCKS[name] then
        block = { first = lnum, kind = name }
      elseif FIELDS[name] or parent == "properties" then
        local value_from, value, value_to = text:match("^%s*()([^<\n]-)()%s*</" .. vim.pesc(name) .. ">", to + 1)
        if value then
          local line, column = position(starts, value_from, lnum)
          local entry = { value = value, lnum = line, from = column, to = column + (value_to - value_from) - 1 }
          if parent == "properties" then properties[name] = entry end
          if block and parent == block.kind and FIELDS[name] then block[FIELDS[name]] = entry end
        end
      end
    end
  end
  return declared, properties, lists
end

local function pom_dependencies(lines)
  local declared, properties = read_pom(lines)
  local out, seen = {}, {}
  for _, block in ipairs(declared) do
    local group = block.group and block.group.value or (block.kind == "plugin" and "org.apache.maven.plugins" or nil)
    local artifact, written = block.artifact and block.artifact.value, block.version
    local property = written and written.value:match("^%${([^}]+)}$")
    if property then written = properties[property] end
    if group and artifact and written and not written.value:find("${", 1, true) and written.value ~= "" then
      local key = written.lnum .. ":" .. written.from
      if not seen[key] then
        seen[key] = true
        out[#out + 1] = {
          group = group, artifact = artifact, version = written.value,
          lnum = written.lnum, from = written.from, to = written.to,
          property = property, first = block.first, last = block.last,
        }
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Gradle
-- ---------------------------------------------------------------------------

local COORDINATE = "^([%w_.%-]+):([%w_.%-]+):([%w_.%-+]+)"

--- `g:a:v` in quotes, anywhere on a line, and the version's bytes.
local function coordinates_on(line, lnum, out)
  local at = 1
  while true do
    local from, to, quote = line:find("([\"'])", at)
    if not from then return end
    local close = line:find(quote, to + 1, true)
    if not close then return end
    local text = line:sub(from + 1, close - 1)
    local group, artifact, version = text:match(COORDINATE)
    if group and not version:find("$", 1, true) then
      local start = from + 1 + #group + 1 + #artifact + 1
      out[#out + 1] = { group = group, artifact = artifact, version = version,
        lnum = lnum, from = start, to = start + #version - 1, first = lnum, last = lnum }
    end
    at = close + 1
  end
end

--- `group: 'g', name: 'a', version: 'v'`, Groovy's or Kotlin's.
local function named_on(line, lnum, out)
  local function field(key)
    local _, _, quote = line:find("%f[%w]" .. key .. "%s*[:=]%s*([\"'])")
    if not quote then return nil end
    local open = select(2, line:find("%f[%w]" .. key .. "%s*[:=]%s*[\"']"))
    local close = line:find(quote, open + 1, true)
    return close and { value = line:sub(open + 1, close - 1), from = open + 1, to = close - 1 } or nil
  end
  local group, name, version = field("group"), field("name"), field("version")
  if group and name and version and not version.value:find("$", 1, true) then
    out[#out + 1] = { group = group.value, artifact = name.value, version = version.value,
      lnum = lnum, from = version.from, to = version.to, first = lnum, last = lnum }
  end
end

--- A plugin, as a dependency on its marker artifact: the Gradle Plugin
--- Portal publishes each plugin's versions as `<id>:<id>.gradle.plugin`.
local function plugin(id, version, lnum, from, extra)
  local out = { group = id, artifact = id .. ".gradle.plugin", plugin = id, version = version,
    lnum = lnum, from = from, to = from + #version - 1, first = lnum, last = lnum }
  for key, value in pairs(extra or {}) do out[key] = value end
  return out
end

--- `id 'x' version 'v'`, `id("x") version "v"` and `kotlin("jvm") version "v"`.
local function plugin_on(line, lnum, out)
  local _, _, _, id, _, from, version = line:find([[^%s*id%s*%(?%s*(["'])([%w_.%-]+)%1%s*%)?%s+version%s*%(?%s*(["'])()([^"']+)%3]])
  if not id then
    local name
    _, _, name, from, version = line:find([[^%s*kotlin%s*%(%s*"([%w_.%-]+)"%s*%)%s+version%s*%(?%s*"()([^"]+)"]])
    if name then id = "org.jetbrains.kotlin." .. name end
  end
  if id and not version:find("$", 1, true) then out[#out + 1] = plugin(id, version, lnum, from) end
end

local function gradle_dependencies(lines)
  local out = {}
  for lnum, line in ipairs(lines) do
    if not line:find("^%s*//") then
      if line:find("^%s*id[%s(]") or line:find("^%s*kotlin%s*%(") then
        plugin_on(line, lnum, out)
      else
        local before = #out
        coordinates_on(line, lnum, out)
        if #out == before then named_on(line, lnum, out) end
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Version catalog
-- ---------------------------------------------------------------------------

local function catalog_dependencies(lines)
  local section, versions, out, seen = nil, {}, {}, {}
  for lnum, line in ipairs(lines) do
    local name = line:match("^%s*%[([%w_.%-]+)%]")
    if name then section = name end
    if section == "versions" then
      local key, from, value, to = line:match('^%s*([%w_.%-]+)%s*=%s*"()([^"]*)()"')
      if key then versions[key] = { value = value, lnum = lnum, from = from, to = to - 1 } end
    end
  end
  for lnum, line in ipairs(lines) do
    local name = line:match("^%s*%[([%w_.%-]+)%]")
    if name then section = name end
    if section == "libraries" and not name then
      local before = #out
      if line:match('^%s*[%w_.%-]+%s*=%s*"') then coordinates_on(line, lnum, out) end
      if #out == before and line:find("{", 1, true) then
        local module = line:match('module%s*=%s*"([^"]+)"')
        local group, artifact
        if module then group, artifact = module:match("^([^:]+):([^:]+)$") end
        group = group or line:match('group%s*=%s*"([^"]+)"')
        artifact = artifact or line:match('name%s*=%s*"([^"]+)"')
        local ref = line:match('version%.ref%s*=%s*"([^"]+)"')
        local from, value, to = line:match('version%s*=%s*"()([^"]*)()"')
        local written = ref and versions[ref] or (value and { value = value, lnum = lnum, from = from, to = to - 1 })
        if group and artifact and written then
          local key = written.lnum .. ":" .. written.from
          if not seen[key] then
            seen[key] = true
            out[#out + 1] = { group = group, artifact = artifact, version = written.value, lnum = written.lnum,
              from = written.from, to = written.to, property = ref, first = lnum, last = lnum }
          end
        end
      end
    elseif section == "plugins" and not name then
      -- `x = "id:version"`, or `x = { id = "...", version[.ref] = "..." }`.
      local id, from, value = line:match('^%s*[%w_.%-]+%s*=%s*"([%w_.%-]+):()([^"]+)"')
      if id then
        out[#out + 1] = plugin(id, value, lnum, from)
      else
        id = line:match('id%s*=%s*"([^"]+)"')
        local ref = line:match('version%.ref%s*=%s*"([^"]+)"')
        local inline_from, inline = line:match('version%s*=%s*"()([^"]*)"')
        local written = ref and versions[ref] or (inline and { value = inline, lnum = lnum, from = inline_from })
        if id and written then
          local key = written.lnum .. ":" .. written.from
          if not seen[key] then
            seen[key] = true
            out[#out + 1] = plugin(id, written.value, written.lnum, written.from, { property = ref, first = lnum, last = lnum })
          end
        end
      end
    end
  end
  return out
end

--- The dependencies whose versions `lines` write, in the order declared.
--- @param lines string[]
--- @param kind "maven"|"gradle"|"catalog"
--- @return maven_central.Dependency[]
function M.dependencies(lines, kind)
  if kind == "maven" then return pom_dependencies(lines) end
  if kind == "gradle" then return gradle_dependencies(lines) end
  if kind == "catalog" then return catalog_dependencies(lines) end
  return {}
end

--- The dependency on line `lnum`: the one whose version is written there,
--- else, with `lines`, the one whose declaration holds it.
--- @param deps maven_central.Dependency[]
--- @param lnum integer
--- @param lines string[]|nil
--- @return maven_central.Dependency|nil
function M.at(deps, lnum, lines)
  for _, dep in ipairs(deps) do
    if dep.lnum == lnum then return dep end
  end
  if lines then
    for _, dep in ipairs(deps) do
      if lnum >= dep.first and lnum <= dep.last then return dep end
    end
  end
  return nil
end

--- `line` with `dep`'s version replaced by `version`.
--- @param line string
--- @param dep maven_central.Dependency
--- @param version string
--- @return string
function M.replace(line, dep, version)
  return line:sub(1, dep.from - 1) .. version .. line:sub(dep.to + 1)
end

-- ---------------------------------------------------------------------------
-- Adding one
-- ---------------------------------------------------------------------------

--- Whether `lines` declare `group:artifact` already, with a version or not.
local function declares(lines, kind, group, artifact)
  if kind == "maven" then
    for _, block in ipairs((read_pom(lines))) do
      if block.group and block.group.value == group and block.artifact and block.artifact.value == artifact then return true end
    end
    return false
  end
  local needle = group .. ":" .. artifact
  for _, line in ipairs(lines) do
    local at = line:find(needle, 1, true)
    if at and line:sub(at + #needle, at + #needle):match("[:\"']") then return true end
  end
  return false
end

local function pom_entry(indent, step, coords)
  local inner = indent .. step
  local out = {
    indent .. "<dependency>",
    inner .. "<groupId>" .. coords.group .. "</groupId>",
    inner .. "<artifactId>" .. coords.artifact .. "</artifactId>",
    inner .. "<version>" .. coords.version .. "</version>",
  }
  if coords.scope and coords.scope ~= "compile" then out[#out + 1] = inner .. "<scope>" .. coords.scope .. "</scope>" end
  out[#out + 1] = indent .. "</dependency>"
  return out
end

local function add_to_pom(lines, coords)
  local _, _, lists = read_pom(lines)
  local step = unit(lines, 2)
  local out = vim.list_extend({}, lines)
  if lists.open and lists.close then
    local indent = indent_of(lines[lists.close]) .. step
    for index, line in ipairs(pom_entry(indent, step, coords)) do table.insert(out, lists.close + index - 1, line) end
    return out, lists.close
  end
  local at = lists.before
  if not at then
    for lnum = #lines, 1, -1 do
      if lines[lnum]:find("</project>", 1, true) then at = lnum; break end
    end
  end
  if not at then return nil, "no <project> to put it in" end
  local entry = { step .. "<dependencies>" }
  vim.list_extend(entry, pom_entry(step .. step, step, coords))
  entry[#entry + 1] = step .. "</dependencies>"
  for index, line in ipairs(entry) do table.insert(out, at + index - 1, line) end
  return out, at + 1
end

--- `lines` with `text` added at the end of the top-level `name { }` block
--- and the line it is on, or nil when there is no such block. A block
--- written on one line, `plugins { id 'java' }`, is opened up first: it
--- closes on the line it opens on, and what was put before its brace went
--- above it, outside the block.
--- @param lines string[]
--- @param name string
--- @param text string
--- @return string[]|nil lines
--- @return integer|nil line  nil with the lines
local function insert_in_block(lines, name, text)
  local step = unit(lines, 4)
  for lnum, line in ipairs(lines) do
    local inner = line:match("^" .. name .. "%s*{(.*)}%s*$")
    if inner and not inner:find("[{}]") then
      local out = vim.list_extend({}, lines)
      local opened = { name .. " {" }
      if vim.trim(inner) ~= "" then opened[#opened + 1] = step .. vim.trim(inner) end
      opened[#opened + 1] = step .. text
      opened[#opened + 1] = "}"
      table.remove(out, lnum)
      for index, row in ipairs(opened) do table.insert(out, lnum + index - 1, row) end
      return out, lnum + #opened - 2
    end
    if line:find("^" .. name .. "%s*{") then
      local depth = 0
      for close = lnum, #lines do
        local current = lines[close]
        depth = depth + select(2, current:gsub("{", "")) - select(2, current:gsub("}", ""))
        if depth <= 0 then
          local indent = step
          for row = lnum + 1, close - 1 do
            if lines[row]:find("%S") then indent = indent_of(lines[row]); break end
          end
          local out = vim.list_extend({}, lines)
          table.insert(out, close, indent .. text)
          return out, close
        end
      end
      return nil, nil
    end
  end
  return nil, nil
end

--- Whether `text` appears on a line as a whole name: `libs.a` is not in `libs.ab`.
local function mentions(lines, text)
  for _, line in ipairs(lines) do
    local at = line:find(text, 1, true)
    if at and not line:sub(at + #text, at + #text):match("[%w_.%-]") then return true end
  end
  return false
end

local function add_to_gradle(lines, coords, kotlin, accessor)
  local configuration = coords.scope == "test" and "testImplementation" or "implementation"
  local notation = coords.group .. ":" .. coords.artifact .. ":" .. coords.version
  local text = kotlin and ('%s("%s")'):format(configuration, notation) or ("%s '%s'"):format(configuration, notation)
  if accessor then text = kotlin and ("%s(%s)"):format(configuration, accessor) or ("%s %s"):format(configuration, accessor) end
  local out, at = insert_in_block(lines, "dependencies", text)
  if out then return out, at --[[@as integer]] end
  out = vim.list_extend({}, lines)
  if #out > 0 and out[#out] ~= "" then out[#out + 1] = "" end
  vim.list_extend(out, { "dependencies {", unit(lines, 4) .. text, "}" })
  return out, #out - 1
end

--- `lines` with a dependency on `coords` added where the build keeps them,
--- and the line it starts on; or nil and why not.
--- @param lines string[]
--- @param kind "maven"|"gradle"|"catalog"
--- @param coords {group: string, artifact: string, version: string, scope: string|nil}  `scope` "test" for tests
--- @param opts {kotlin: boolean|nil, accessor: string|nil}|nil  Gradle's Kotlin DSL; the catalog's name for it, `libs.x`
--- @return string[]|nil lines
--- @return integer|string at  the new line, or why not
function M.add(lines, kind, coords, opts)
  if kind == "catalog" then return nil, "a version catalog is referenced from a build file: add it there" end
  opts = opts or {}
  if declares(lines, kind, coords.group, coords.artifact) or (opts.accessor and mentions(lines, opts.accessor)) then
    return nil, ("%s:%s is already in this build"):format(coords.group, coords.artifact)
  end
  if kind == "maven" then return add_to_pom(lines, coords) end
  if kind == "gradle" then return add_to_gradle(lines, coords, opts.kotlin, opts.accessor) end
  return nil, "not a build file"
end

-- ---------------------------------------------------------------------------
-- Version catalogs and plugins
-- ---------------------------------------------------------------------------

--- Where `[name]` starts, and its last line that is not blank; nil when the
--- catalog has no such section.
local function section(lines, name)
  local start, last
  for lnum, line in ipairs(lines) do
    local header = line:match("^%s*%[([%w_.%-]+)%]")
    if header then
      if start then break end
      if header == name then start, last = lnum, lnum end
    elseif start and line:find("%S") then
      last = lnum
    end
  end
  return start, last
end

--- The names a catalog section uses, and the entry already there for `match`.
local function entries(lines, name, match)
  local start = section(lines, name)
  local taken, found = {}, nil
  if not start then return taken, nil end
  for lnum = start + 1, #lines do
    local line = lines[lnum]
    if line:match("^%s*%[") then break end
    local alias = line:match("^%s*([%w_.%-]+)%s*=")
    if alias then
      taken[alias:lower()] = true
      if not found and match(line) then found = alias end
    end
  end
  return taken, found
end

--- First parts Gradle refuses for an alias: they are the catalog's own accessors.
local RESERVED = { bundles = true, versions = true, plugins = true }

local function sanitize(text)
  return (text:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", ""))
end

--- A name Gradle accepts for `base` in a catalog where `taken` are used:
--- lower case, a letter first, not a reserved first part, and not taken —
--- made unique by `prefix`, then by a number.
local function alias_for(base, prefix, taken)
  local alias = sanitize(base)
  local first = alias:match("^[^%-]+") or ""
  if alias == "" or not alias:match("^%a") or RESERVED[first] or taken[alias] then
    alias = sanitize(prefix) .. "-" .. alias
  end
  local unique, n = alias, 2
  while taken[unique] do unique, n = alias .. "-" .. n, n + 1 end
  return unique
end

--- `lines` with `entry` added at the end of `[name]`, made if need be, and
--- the line it is on.
local function insert_in_section(lines, name, entry)
  local out = vim.list_extend({}, lines)
  local start, last = section(lines, name)
  if start then
    table.insert(out, last + 1, entry)
    return out, last + 1
  end
  if #out > 0 and out[#out] ~= "" then out[#out + 1] = "" end
  vim.list_extend(out, { "[" .. name .. "]", entry })
  return out, #out
end

--- How a build file names a catalog entry: `libs.assertj.core`,
--- `libs.plugins.diffplug.spotless`.
--- @param alias string
--- @param is_plugin boolean|nil
--- @return string
function M.accessor(alias, is_plugin)
  return "libs." .. (is_plugin and "plugins." or "") .. alias:gsub("[%-_]", ".")
end

--- `lines` (a version catalog) with `coords` in `[libraries]`, the line it
--- is on and its name; or nil, why not, and the name it already has.
--- @param lines string[]
--- @param coords {group: string, artifact: string, version: string}
--- @return string[]|nil lines
--- @return integer|string at  or why not
--- @return string alias
function M.add_library(lines, coords)
  local module = coords.group .. ":" .. coords.artifact
  local taken, existing = entries(lines, "libraries", function(line)
    return line:find('"' .. module .. '"', 1, true) or line:find('"' .. module .. ":", 1, true)
      or (line:find('group%s*=%s*"' .. vim.pesc(coords.group) .. '"') and line:find('name%s*=%s*"' .. vim.pesc(coords.artifact) .. '"'))
  end)
  if existing then return nil, ("%s is already in the catalog, as %s"):format(module, existing), existing end
  local alias = alias_for(coords.artifact, coords.group:match("([^.]+)$") or coords.group, taken)
  local out, at = insert_in_section(lines, "libraries",
    ('%s = { module = "%s", version = "%s" }'):format(alias, module, coords.version))
  return out, at, alias
end

--- A plugin id's name in a catalog: its id without the domain's top level,
--- `com.diffplug.spotless` → `diffplug-spotless`.
local TOP_LEVEL = { org = true, com = true, io = true, net = true, dev = true, me = true, de = true, co = true, app = true }

--- `lines` (a version catalog) with plugin `id` in `[plugins]`, the line it
--- is on and its name; or nil, why not, and the name it already has.
--- @param lines string[]
--- @param id string
--- @param version string
--- @return string[]|nil lines
--- @return integer|string at  or why not
--- @return string alias
function M.add_catalog_plugin(lines, id, version)
  local taken, existing = entries(lines, "plugins", function(line)
    return line:find('id%s*=%s*"' .. vim.pesc(id) .. '"') or line:find('"' .. id .. ":", 1, true)
  end)
  if existing then return nil, ("%s is already in the catalog, as %s"):format(id, existing), existing end
  local parts = vim.split(id, ".", { plain = true })
  if #parts > 1 and TOP_LEVEL[parts[1]] then table.remove(parts, 1) end
  local alias = alias_for(table.concat(parts, "-"), "plugin", taken)
  local out, at = insert_in_section(lines, "plugins", ('%s = { id = "%s", version = "%s" }'):format(alias, id, version))
  return out, at, alias
end

--- `lines` (a Gradle build) with plugin `id` applied in its `plugins {}`
--- block, made at the top if need be, and the line it is on; or nil and why
--- not. With `accessor`, through the catalog: `alias(libs.plugins.x)`.
--- @param lines string[]
--- @param id string
--- @param version string
--- @param opts {kotlin: boolean|nil, accessor: string|nil}|nil
--- @return string[]|nil lines
--- @return integer|string at  or why not
function M.add_plugin(lines, id, version, opts)
  opts = opts or {}
  local kotlin_name = id:match("^org%.jetbrains%.kotlin%.([%w_.%-]+)$")
  for _, line in ipairs(lines) do
    if line:find("[\"']" .. vim.pesc(id) .. "[\"']") or (kotlin_name and line:find('kotlin%s*%(%s*"' .. vim.pesc(kotlin_name) .. '"')) then
      return nil, id .. " is already applied in this build"
    end
  end
  if opts.accessor and mentions(lines, opts.accessor) then return nil, id .. " is already applied in this build" end
  local text = opts.accessor and ("alias(%s)"):format(opts.accessor)
    or opts.kotlin and ('id("%s") version "%s"'):format(id, version)
    or ("id '%s' version '%s'"):format(id, version)
  local inserted, line = insert_in_block(lines, "plugins", text)
  if inserted then return inserted, line --[[@as integer]] end
  local out = vim.list_extend({}, lines)
  -- The plugins block comes first in a build, after its comments and imports.
  local at = 1
  while at <= #lines and (lines[at]:find("^%s*//") or lines[at]:find("^%s*/?%*") or lines[at]:find("^import%s")) do at = at + 1 end
  for index, line in ipairs({ "plugins {", unit(lines, 4) .. text, "}", "" }) do table.insert(out, at + index - 1, line) end
  return out, at + 1
end

return M
