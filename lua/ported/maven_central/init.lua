--- Maven Central in the editor: find an artifact and add it to the build,
--- see which dependencies have a newer release, and move one to another
--- version.
---
---   :MavenAdd [query]       ;jm   search, pick, and add it to this module's build
---   :GradlePlugin [query]   ;jp   search the Gradle Plugin Portal, pick, and apply it
---   :MavenUpdate            ;ju   choose a version for the dependency under the cursor
---
--- In a pom.xml, build.gradle(.kts) or *.versions.toml, a dependency or a
--- plugin with a newer release says so at the end of the line its version is
--- written on. A Gradle build with a version catalog gets what is added in
--- the catalog, and refers to it there: `implementation(libs.x)`,
--- `alias(libs.plugins.x)`.
---
--- Answers are kept in `kv` — an artifact's versions for six hours, a
--- search for a day — so opening a build file again asks nothing. Requests
--- for one artifact share one fetch, and no more than six run at once: a
--- pom of forty dependencies is not forty processes.
---
--- `maven_central.api`, `.build` and `.version` are pure; this is the boundary.
local api = require("ported.maven_central.api")
local buffers = require("ported.utils.buffers")
local build = require("ported.maven_central.build")
local version = require("ported.maven_central.version")

local M = {}

M.NAMESPACE = "maven_central"
M.VERSIONS_TTL = 6 * 3600
M.SEARCH_TTL = 24 * 3600
M.PARALLEL = 6

--- Where requests go, for the specs: { curl, search, repository }.
M.endpoints = {}

local L = vim.log.levels
local notify = require("ported.errors").notifier("Maven Central")

-- ---------------------------------------------------------------------------
-- Asking
-- ---------------------------------------------------------------------------

local running, queue = 0, {}

local function pump()
  while running < M.PARALLEL and #queue > 0 do
    local job = table.remove(queue, 1)
    running = running + 1
    local ok, err = pcall(vim.system, job.argv, { text = true }, function(result)
      vim.schedule(function()
        running = running - 1
        job.done(result)
        pump()
      end)
    end)
    if not ok then
      running = running - 1
      local done = job.done
      vim.schedule(function() done({ code = -1, stdout = "", stderr = tostring(err) }) end)
    end
  end
end

--- Run `argv` when there is room, and call `done(result)` on the main loop.
local function run(argv, done)
  queue[#queue + 1] = { argv = argv, done = done }
  pump()
end

--- What curl said last: why it gave up.
local said_last = require("ported.utils.shell").last_line

--- `body`, or nil and why not, from a finished curl.
local function body_of(result, what)
  if result.code ~= 0 then return nil, ("Could not reach Maven Central for %s: %s"):format(what, said_last(result.stderr)) end
  local body, status = api.split_status(result.stdout)
  if status == 404 then return nil, what .. (what:find("^plugin ") and " is not on the Gradle Plugin Portal" or " is not on Maven Central") end
  if status ~= 200 then return nil, ("Maven Central answered HTTP %s for %s"):format(tostring(status), what) end
  return body
end

local waiting = {}

--- An artifact's versions, from the cache or from Maven Central — or, for
--- a Gradle plugin's marker artifact (`opts.portal`), the Gradle Plugin Portal.
--- @param group string
--- @param artifact string
--- @param done fun(versions: string[]|nil, err: string|nil)
--- @param opts {portal: boolean|nil}|nil
function M.versions(group, artifact, done, opts)
  local portal = opts and opts.portal
  local key = (portal and "portal:" or "versions:") .. group .. ":" .. artifact
  if waiting[key] then
    table.insert(waiting[key], done)
    return
  end
  waiting[key] = { done }
  local function finish(versions, err)
    local callbacks = waiting[key] or {}
    waiting[key] = nil
    for _, callback in ipairs(callbacks) do callback(versions, err) end
  end
  local kv = require("ported.kv")
  kv.get(M.NAMESPACE, key, function(cached)
    if type(cached) == "table" and #cached > 0 then return finish(cached) end
    local where = portal and { curl = M.endpoints.curl, repository = M.endpoints.portal or api.PORTAL } or M.endpoints
    run(api.metadata_argv(group, artifact, where), function(result)
      local body, why = body_of(result, portal and ("plugin " .. group) or (group .. ":" .. artifact))
      if not body then return finish(nil, why) end
      local versions, bad = api.parse_metadata(body)
      if not versions then return finish(nil, group .. ":" .. artifact .. ": " .. bad) end
      kv.set(M.NAMESPACE, key, versions, M.VERSIONS_TTL)
      finish(versions)
    end)
  end)
end

--- The artifacts a search finds, best first.
--- @param query string
--- @param done fun(results: maven_central.Result[]|nil, err: string|nil)
function M.search(query, done)
  local key = "search:" .. vim.trim(query):lower()
  local kv = require("ported.kv")
  kv.get(M.NAMESPACE, key, function(cached)
    if type(cached) == "table" and #cached > 0 then return done(api.rank(cached, query)) end
    local function attempt(tries)
      run(api.search_argv(query, M.endpoints), function(result)
        -- The index now and then takes the connection and says nothing;
        -- asked again, it answers (`api.SEARCH_TIMEOUT`).
        if result.code == api.TIMED_OUT then
          if tries > 1 then return attempt(tries - 1) end
          return done(nil, ("Maven Central's search did not answer %d times running; try again"):format(api.SEARCH_TRIES))
        end
        local body, why = body_of(result, ("%q"):format(query))
        if not body then return done(nil, why) end
        local results, bad = api.parse_search(body)
        if not results then return done(nil, bad) end
        if #results > 0 then kv.set(M.NAMESPACE, key, results, M.SEARCH_TTL) end
        done(api.rank(results, query))
      end)
    end
    attempt(api.SEARCH_TRIES)
  end)
end

-- ---------------------------------------------------------------------------
-- The hints
-- ---------------------------------------------------------------------------

M.HINTS = vim.api.nvim_create_namespace("maven_central_hints")

local function kind_of(buffer)
  return build.kind(vim.api.nvim_buf_get_name(buffer))
end

--- Say, at the end of each version's line, which dependencies of `buffer`
--- have a newer release. Drawn as each answer comes, against the lines as
--- they are then: a line that has changed since it was asked about is left.
--- @param buffer integer
function M.annotate(buffer)
  if buffer == 0 then buffer = vim.api.nvim_get_current_buf() end
  local kind = kind_of(buffer)
  if not kind or not vim.api.nvim_buf_is_loaded(buffer) then return end
  vim.api.nvim_buf_clear_namespace(buffer, M.HINTS, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
  local arrow = require("ported.ui.glyphs").get("key.up")
  for _, dep in ipairs(build.dependencies(lines, kind)) do
    M.versions(dep.group, dep.artifact, function(versions)
      if not versions or not vim.api.nvim_buf_is_valid(buffer) then return end
      local now = vim.api.nvim_buf_get_lines(buffer, dep.lnum - 1, dep.lnum, false)[1]
      if now ~= lines[dep.lnum] then return end
      local newer = version.upgrade(versions, dep.version)
      if newer then
        pcall(vim.api.nvim_buf_set_extmark, buffer, M.HINTS, dep.lnum - 1, 0, {
          virt_text = { { ("  %s %s"):format(arrow, newer), "MavenCentralNewer" } },
          virt_text_pos = "eol",
          hl_mode = "combine",
        })
      end
    end, { portal = dep.plugin ~= nil })
  end
end

--- @param theme table
--- @return table[]
function M.highlights(theme)
  return { { "MavenCentralNewer", require("ported.ui.severity").attrs(theme, "watch") } }
end

-- ---------------------------------------------------------------------------
-- Changing the build
-- ---------------------------------------------------------------------------

local BUILD_FILES = { "pom.xml", "build.gradle.kts", "build.gradle" }

--- The build file a dependency for `buffer` goes in: the buffer itself when
--- it is one (a version catalog included), else the nearest module's above it.
local function target_of(buffer)
  local name = vim.api.nvim_buf_get_name(buffer)
  local kind = build.kind(name)
  if kind then return name end
  local dir = name ~= "" and vim.fs.root(name, BUILD_FILES) or vim.fs.root(vim.fn.getcwd(), BUILD_FILES)
  if not dir then return nil end
  for _, file in ipairs(BUILD_FILES) do
    local path = vim.fs.joinpath(dir, file)
    if vim.uv.fs_stat(path) then return path end
  end
end

--- Write `lines` as `path`'s: into its buffer when it is open, saved unless
--- it had changes of somebody's own; to the disk otherwise. Either way jdtls
--- is told the build changed (`java.sync`): a save by its autocmd, a write
--- to the disk here.
local function write(path, lines)
  local buffer = buffers.loaded(path)
  if buffer then
    local had_changes = vim.bo[buffer].modified
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
    if not had_changes then
      vim.api.nvim_buf_call(buffer, function() vim.cmd("silent write") end)
      return true
    end
    return false
  end
  vim.fn.writefile(lines, path)
  require("ported.java.sync").changed(path)
  return true
end

local function read(path)
  return buffers.lines(path)
end

--- The version catalog a Gradle build at `path` keeps its versions in:
--- `gradle/libs.versions.toml` at the top of its build, when there is one.
local function catalog_for(path)
  local project = require("ported.java.project")
  local root = project.build_root(path, project.DISK) or vim.fs.dirname(path)
  local catalog = vim.fs.joinpath(root, "gradle", "libs.versions.toml")
  return vim.uv.fs_stat(catalog) and catalog or nil
end

local function short(path) return vim.fn.fnamemodify(path, ":~:.") end

--- Write each `{ path, lines }`, and say `summary` with what was not saved.
local function apply(edits, summary)
  local unsaved = {}
  for _, edit in ipairs(edits) do
    if not write(edit[1], edit[2]) then unsaved[#unsaved + 1] = short(edit[1]) end
  end
  notify(summary .. (#unsaved > 0 and (" (not saved, as it had changes of its own: " .. table.concat(unsaved, ", ") .. ")") or ""))
end

--- What to change in a Gradle build for an entry of its catalog: the
--- catalog's new lines (nil when it has the entry), the build's new lines,
--- and the entry's name; or nil and why not. `added`, `why` and `alias` are
--- what `build.add_library` or `build.add_catalog_plugin` answered;
--- `build_add(alias)` makes the build's change.
local function through_catalog(added, why, alias, build_add)
  if not alias then return nil, why end
  local changed, at = build_add(alias)
  if not changed then return nil, at end
  return { catalog = added, build = changed, alias = alias }
end

--- Add `group:artifact:v` to the build `origin`'s file belongs to: its
--- version catalog and a reference to it, when it keeps one.
local function add(origin, coords)
  local path = target_of(origin)
  if not path then
    notify("No pom.xml or build.gradle above this file", L.WARN)
    return
  end
  local lines = read(path)
  if not lines then
    notify("Could not read " .. path, L.ERROR)
    return
  end
  local name = vim.api.nvim_buf_get_name(origin)
  if not build.kind(name) and name:find("/src/test/", 1, true) then coords.scope = "test" end
  local kind = build.kind(path)
  local coordinates = ("%s:%s:%s"):format(coords.group, coords.artifact, coords.version)
  local scope = coords.scope == "test" and ", for tests" or ""

  if kind == "catalog" then
    local changed, at, alias = build.add_library(lines, coords)
    if not changed then
      notify(tostring(at), L.WARN)
      return
    end
    return apply({ { path, changed } }, ("Added %s to %s as %s"):format(coordinates, short(path), alias))
  end

  local catalog = kind == "gradle" and catalog_for(path) or nil
  if catalog then
    local catalog_lines = read(catalog) or {}
    local added, why, alias = build.add_library(catalog_lines, coords)
    local plan, bad = through_catalog(added, why, alias, function(name_in_catalog)
      return build.add(lines, "gradle", coords, { kotlin = path:match("%.kts$") ~= nil, accessor = build.accessor(name_in_catalog) })
    end)
    if not plan then
      notify(tostring(bad), L.WARN)
      return
    end
    local edits = {}
    if plan.catalog then edits[#edits + 1] = { catalog, plan.catalog } end
    edits[#edits + 1] = { path, plan.build }
    return apply(edits, ("Added %s to %s as %s, and %s to %s%s"):format(coordinates, short(catalog), plan.alias,
      build.accessor(plan.alias), short(path), scope))
  end

  local changed, at = build.add(lines, kind --[[@as "maven"|"gradle"]], coords, { kotlin = path:match("%.kts$") ~= nil })
  if not changed then
    notify(tostring(at), L.WARN)
    return
  end
  apply({ { path, changed } }, ("Added %s to %s%s"):format(coordinates, short(path), scope))
end

--- Add the newest release of `group:artifact`, or `wanted`.
local function add_artifact(origin, group, artifact, wanted)
  if wanted then return add(origin, { group = group, artifact = artifact, version = wanted }) end
  M.versions(group, artifact, function(versions, err)
    if not versions then
      notify(err, L.ERROR)
      return
    end
    local chosen = version.newest(versions) or version.sorted(versions)[1]
    add(origin, { group = group, artifact = artifact, version = chosen })
  end)
end

--- Search Maven Central for `query`, choose one, and add it to this
--- module's build. `group:artifact` or `group:artifact:version` skips the
--- search. Asks for the query when there is none.
--- @param query string|nil
function M.add(query)
  local origin = vim.api.nvim_get_current_buf()
  local function go(text)
    if not text or vim.trim(text) == "" then return end
    local group, artifact, wanted = api.coordinates(text)
    if group then return add_artifact(origin, group, artifact, wanted) end
    notify("Searching Maven Central for " .. vim.trim(text) .. require("ported.ui.glyphs").get("mark.ellipsis"))
    M.search(text, function(results, err)
      if not results then
        notify(err, L.ERROR)
        return
      end
      if #results == 0 then
        notify("Nothing on Maven Central matches " .. vim.trim(text), L.WARN)
        return
      end
      vim.ui.select(vim.list_slice(results, 1, 20), {
        prompt = "Add to the build",
        format_item = function(result)
          return ("%s:%s  (%d versions)"):format(result.group, result.artifact, result.versions)
        end,
      }, function(result)
        if result then add_artifact(origin, result.group, result.artifact) end
      end)
    end)
  end
  if query and vim.trim(query) ~= "" then return go(query) end
  vim.ui.input({ prompt = "Maven Central: " }, go)
end

-- ---------------------------------------------------------------------------
-- Gradle plugins
-- ---------------------------------------------------------------------------

--- The plugins the Gradle Plugin Portal's search finds, in its order.
--- @param query string
--- @param done fun(results: {id: string, description: string}[]|nil, err: string|nil)
function M.search_plugins(query, done)
  run(api.plugin_search_argv(query, { curl = M.endpoints.curl, portal_search = M.endpoints.portal_search }), function(result)
    local body, why = body_of(result, ("%q"):format(query))
    if not body then return done(nil, why) end
    done(api.parse_plugin_search(body))
  end)
end

--- Apply plugin `id`, at its newest release, in the build `origin` belongs
--- to: through its version catalog when it keeps one.
local function apply_plugin(origin, id)
  local path = target_of(origin)
  local kind = path and build.kind(path)
  if not path or kind == "maven" then
    return notify("A Gradle plugin goes in a Gradle build" .. (path and "; this one is Maven's" or ", and there is none above this file"), L.WARN)
  end
  M.versions(id, id .. ".gradle.plugin", function(versions, err)
    if not versions then
      notify(err, L.ERROR)
      return
    end
    local chosen = version.newest(versions) or version.sorted(versions)[1]
    local lines = read(path) or {}
    if kind == "catalog" then
      local changed, at, alias = build.add_catalog_plugin(lines, id, chosen)
      if not changed then
        notify(tostring(at), L.WARN)
        return
      end
      return apply({ { path, changed } }, ("Added plugin %s %s to %s as %s"):format(id, chosen, short(path), alias))
    end
    local kotlin = path:match("%.kts$") ~= nil
    local catalog = catalog_for(path)
    if catalog then
      local added, why, alias = build.add_catalog_plugin(read(catalog) or {}, id, chosen)
      local plan, bad = through_catalog(added, why, alias, function(name_in_catalog)
        return build.add_plugin(lines, id, chosen, { kotlin = kotlin, accessor = build.accessor(name_in_catalog, true) })
      end)
      if not plan then
        notify(tostring(bad), L.WARN)
        return
      end
      local edits = {}
      if plan.catalog then edits[#edits + 1] = { catalog, plan.catalog } end
      edits[#edits + 1] = { path, plan.build }
      return apply(edits, ("Added plugin %s %s to %s as %s, applied in %s"):format(id, chosen, short(catalog), plan.alias, short(path)))
    end
    local changed, at = build.add_plugin(lines, id, chosen, { kotlin = kotlin })
    if not changed then
      notify(tostring(at), L.WARN)
      return
    end
    apply({ { path, changed } }, ("Applied plugin %s %s in %s"):format(id, chosen, short(path)))
  end, { portal = true })
end

--- Search the Gradle Plugin Portal for `query`, choose one, and apply it in
--- this module's build. A plugin id (`com.diffplug.spotless`) skips the
--- search. Asks for the query when there is none.
--- @param query string|nil
function M.add_plugin(query)
  local origin = vim.api.nvim_get_current_buf()
  local function go(text)
    if not text or vim.trim(text) == "" then return end
    local id = text:match("^%s*([%w_%-]+%.[%w_.%-]+)%s*$")
    if id then return apply_plugin(origin, id) end
    notify("Searching the Gradle Plugin Portal for " .. vim.trim(text) .. require("ported.ui.glyphs").get("mark.ellipsis"))
    M.search_plugins(text, function(results, err)
      if not results then
        notify(err, L.ERROR)
        return
      end
      if #results == 0 then
        notify("No Gradle plugin matches " .. vim.trim(text), L.WARN)
        return
      end
      vim.ui.select(results, {
        prompt = "Apply in the build",
        format_item = function(result) return ("%s  %s"):format(result.id, result.description) end,
      }, function(result)
        if result then apply_plugin(origin, result.id) end
      end)
    end)
  end
  if query and vim.trim(query) ~= "" then return go(query) end
  vim.ui.input({ prompt = "Gradle plugin: " }, go)
end

--- Choose a version for the dependency on the cursor's line, newest release
--- first, and write it where the version is written.
function M.update()
  local buffer = vim.api.nvim_get_current_buf()
  local kind = kind_of(buffer)
  if not kind then
    notify("Not a pom.xml, build.gradle or version catalog", L.WARN)
    return
  end
  local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
  local dep = build.at(build.dependencies(lines, kind), vim.api.nvim_win_get_cursor(0)[1], lines)
  if not dep then
    notify("No dependency with a version on this line", L.WARN)
    return
  end
  M.versions(dep.group, dep.artifact, function(versions, err)
    if not versions then
      notify(err, L.ERROR)
      return
    end
    local newest = version.newest(versions, dep.version)
    vim.ui.select(version.sorted(versions), {
      prompt = dep.plugin and ("%s, now %s"):format(dep.plugin, dep.version)
        or ("%s:%s, now %s"):format(dep.group, dep.artifact, dep.version),
      format_item = function(v)
        local notes = {}
        if v == newest then notes[#notes + 1] = "newest release" end
        if v == dep.version then notes[#notes + 1] = "current" end
        if not version.stable(v) then notes[#notes + 1] = "pre-release" end
        return #notes > 0 and ("%s  (%s)"):format(v, table.concat(notes, ", ")) or v
      end,
    }, function(chosen)
      if not chosen or chosen == dep.version or not vim.api.nvim_buf_is_valid(buffer) then return end
      local now = vim.api.nvim_buf_get_lines(buffer, dep.lnum - 1, dep.lnum, false)[1]
      if now ~= lines[dep.lnum] then
        notify("The line changed while versions were fetched; try again", L.WARN)
        return
      end
      vim.api.nvim_buf_set_text(buffer, dep.lnum - 1, dep.from - 1, dep.lnum - 1, dep.to, { chosen })
      notify(("%s %s %s %s%s"):format(dep.plugin or (dep.group .. ":" .. dep.artifact), dep.version, require("ported.ui.glyphs").get("key.right"),
        chosen, dep.property and (" (" .. dep.property .. ")") or ""))
      M.annotate(buffer)
    end)
  end, { portal = dep.plugin ~= nil })
end

-- ---------------------------------------------------------------------------
-- Setup
-- ---------------------------------------------------------------------------

M.PATTERNS = { "pom.xml", "build.gradle", "build.gradle.kts", "*.versions.toml" }

function M.setup()
  require("ported.ui.highlights").register("maven_central", M.highlights)
  local group = vim.api.nvim_create_augroup("maven_central", { clear = true })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
    group = group,
    pattern = M.PATTERNS,
    callback = function(args) M.annotate(args.buf) end,
    desc = "Say which dependencies have a newer release on Maven Central",
  })
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buffer) and kind_of(buffer) then M.annotate(buffer) end
  end
  require("ported.core.command").register({
    { name = "MavenAdd", callback = function(args) M.add(args.args) end,
      opts = { nargs = "?", desc = "Find an artifact on Maven Central and add it to this module's build" } },
    { name = "GradlePlugin", callback = function(args) M.add_plugin(args.args) end,
      opts = { nargs = "?", desc = "Find a plugin on the Gradle Plugin Portal and apply it in this module's build" } },
    { name = "MavenUpdate", callback = function() M.update() end,
      opts = { nargs = 0, desc = "Choose a version for the dependency under the cursor" } },
  })
  vim.keymap.set("n", "<leader>jM", function() M.add() end, { desc = "Java: Add dependency (Maven Central)" })
  vim.keymap.set("n", "<leader>jU", function() M.update() end, { desc = "Java: Choose dependency version" })
  vim.keymap.set("n", "<leader>jp", function() M.add_plugin() end, { desc = "Java: Apply Gradle plugin" })
end

return M
