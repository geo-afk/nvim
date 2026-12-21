--- Spring Initializr in the editor: start.spring.io's form as a panel, and
--- the project it makes unpacked where you are and opened.
---
--- `:SpringInit` asks the server what it offers (cached for the two hours
--- the server itself says its answer is good for), fills a form with its
--- defaults, and on `c` downloads the project archive, checks it, unpacks it
--- and opens its application class. `:SpringNew` stays as it was: a fixed
--- Gradle web project written without the network, which is what this
--- points at when the server cannot be reached.
---
--- This file is the boundary: processes, files, windows and keys. What the
--- form holds and checks is `initializr.form`, what the server's answer means
--- is `initializr.metadata` and `initializr.version`, what is safe to unpack
--- is `initializr.archive`, and what the panel looks like is `initializr.view`.
local archive = require("ported.initializr.archive")
local form = require("ported.initializr.form")
local metadata = require("ported.initializr.metadata")
local request = require("ported.initializr.request")
local view = require("ported.initializr.view")

local M = {}

M.BASE = "https://start.spring.io"

--- The cache's namespace, and how long an answer is kept: start.spring.io
--- sends `cache-control: max-age=7200` with its metadata.
M.NAMESPACE = "initializr"
M.TTL = 7200

local L = vim.log.levels

--- @class initializr.Session
--- @field model initializr.Model
--- @field state initializr.Form
--- @field base string
--- @field notify fun(message: string, level: integer|nil)
--- @field busy boolean
--- @field handle table|nil  ui.window's panel handle
--- @field targets table<integer, table>|nil  what each line is about

--- The form that is open, if one is. One at a time: a second `:SpringInit`
--- goes back to it rather than starting over. Every key the panel binds runs
--- while it is open, which is why they read it without asking.
--- @type initializr.Session
local session = nil

--- The open form's session: { model, state, handle, targets }, or nil.
function M.current()
  return session
end

local function host_of(base)
  return tostring(base):match("^%a+://([^/]+)") or tostring(base)
end

--- What curl said last: why it gave up.
local said_last = require("ported.utils.shell").last_line

--- Run `argv` and call `done(result)` on the main loop.
local function run(argv, done)
  local ok, err = pcall(vim.system, argv, { text = true }, function(result)
    vim.schedule(function() done(result) end)
  end)
  if not ok then
    vim.schedule(function() done({ code = -1, stdout = "", stderr = tostring(err) }) end)
  end
end

-- ---------------------------------------------------------------------------
-- What the server offers
-- ---------------------------------------------------------------------------

--- The server's model, from the cache or from the server.
--- @param base string
--- @param done fun(model: initializr.Model|nil, err: string|nil)
--- @param opts {curl: string|nil}|nil
function M.metadata(base, done, opts)
  local kv = require("ported.kv")
  kv.get(M.NAMESPACE, base, function(cached)
    local model = type(cached) == "string" and metadata.decode(cached) or nil
    if model then return done(model) end

    run(request.metadata_argv(base, opts), function(result)
      if result.code ~= 0 then
        return done(nil, ("Could not reach %s: %s"):format(host_of(base), said_last(result.stderr)))
      end
      local body, status = request.split_status(result.stdout)
      if status ~= 200 then
        return done(nil, ("%s answered HTTP %s"):format(host_of(base), tostring(status)))
      end
      local decoded, why = metadata.decode(body)
      if not decoded then return done(nil, why) end
      kv.set(M.NAMESPACE, base, body, M.TTL)
      done(decoded)
    end)
  end)
end

-- ---------------------------------------------------------------------------
-- Making the project
-- ---------------------------------------------------------------------------

local function exists(path)
  return vim.uv.fs_lstat(path) ~= nil
end

local function is_directory(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "directory"
end

--- `~/x` and a relative path, made absolute.
local function absolute(path)
  if path == "~" or path:sub(1, 2) == "~/" then path = vim.uv.os_homedir() .. path:sub(2) end
  return vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
end

--- Download, check and unpack the project, calling `done(target, opened)`
--- or `done(nil, why)`. Nothing is left behind either way: the archive is a
--- temporary file, and it is unpacked into a staging directory beside the
--- target and moved into place whole, so a project is there complete or not
--- at all, and only its own directory ever leaves the staging area.
local function generate(job, done)
  local download = vim.fn.tempname() .. ".tgz"
  local staging

  local function finish(target, detail)
    vim.fn.delete(download)
    if staging then vim.fn.delete(staging, "rf") end
    done(target, detail)
  end

  run(request.archive_argv(job.url, download), function(fetched)
    if fetched.code ~= 0 then
      return finish(nil, ("Could not reach %s: %s"):format(job.host, said_last(fetched.stderr)))
    end
    local _, status = request.split_status(fetched.stdout)
    if status ~= 200 then
      return finish(nil, metadata.refusal(require("ported.utils.file").read(download))
        or ("%s answered HTTP %s"):format(job.host, tostring(status)))
    end

    run(request.list_argv(download), function(listed)
      if listed.code ~= 0 then
        return finish(nil, ("%s sent something that is not a project archive: %s"):format(
          job.host, said_last(listed.stderr)))
      end
      local entries = archive.entries(listed.stdout)
      local ok, why = archive.check(entries, job.base)
      if not ok then return finish(nil, why) end

      staging = vim.fs.joinpath(job.location, (".spring-initializr-%d-%d"):format(
        vim.uv.os_getpid(), vim.uv.hrtime()))
      if not vim.uv.fs_mkdir(staging, tonumber("700", 8)) then
        staging = nil
        return finish(nil, "Could not write in " .. job.location)
      end

      run(request.unpack_argv(download, staging), function(unpacked)
        if unpacked.code ~= 0 then
          return finish(nil, "Could not unpack the project: " .. said_last(unpacked.stderr))
        end
        -- Asked again: the download took a while, and something may have
        -- been put there meanwhile. A rename onto it must not happen.
        if exists(job.target) then
          return finish(nil, job.target .. " already exists")
        end
        local moved, move_err = vim.uv.fs_rename(vim.fs.joinpath(staging, job.base), job.target)
        if not moved then return finish(nil, "Could not move the project into place: " .. tostring(move_err)) end
        local opened = archive.application(entries, job.base, job.language)
        finish(job.target, opened and vim.fs.joinpath(job.location, opened) or nil)
      end)
    end)
  end)
end

-- ---------------------------------------------------------------------------
-- The panel
-- ---------------------------------------------------------------------------

local function panel_width()
  local columns = require("ported.ui.geometry").screen().width
  return math.max(48, math.min(80, columns - 8))
end

local function line_of(predicate)
  local best
  for line, target in pairs(session.targets or {}) do
    if predicate(target) and (not best or line < best) then best = line end
  end
  return best
end

local function draw()
  if not session then return end
  local window = require("ported.ui.window")
  local title = require("ported.ui.title")
  local built = view.build(session.state, session.model, panel_width(), { home = vim.uv.os_homedir() })
  session.targets = built.targets
  local heading = title("spring initializr", session.busy and ("creating" .. require("ported.ui.glyphs").get("mark.ellipsis")) or view.summary(session.state, session.model))
  if session.handle then
    window.update(session.handle, built.rows, { title = heading })
  end
  return built, heading
end

local function focus()
  if session and session.handle then require("ported.ui.window").focus(session.handle.window) end
end

local function under_cursor()
  if not session or not vim.api.nvim_win_is_valid(session.handle.window) then return nil end
  local line = vim.api.nvim_win_get_cursor(session.handle.window)[1]
  return session.targets[line]
end

local function update(next_state, err)
  if err then session.notify(err, L.WARN) end
  session.state = next_state
  draw()
end

local function step(delta)
  local target = under_cursor()
  if not target or target.kind ~= "field" or not form.SELECT[target.field] then return end
  update(form.cycle(session.state, target.field, delta))
end

local function edit_field(field)
  local current = session
  local function back(next_state, err)
    if session ~= current then return end
    focus()
    if next_state then update(next_state, err) end
  end

  if form.SELECT[field] then
    local options = session.model.selects[field].options
    vim.ui.select(options, {
      prompt = view.LABELS[field],
      format_item = function(option) return option.name end,
    }, function(choice)
      if not choice then return back(nil) end
      back(form.set(session.state, field, choice.id))
    end)
    return
  end

  vim.ui.input({ prompt = view.LABELS[field] .. ": ", default = session.state.values[field] }, function(answer)
    if answer == nil then return back(nil) end
    back(form.set(session.state, field, answer))
  end)
end

local function dependency_items()
  local glyphs = require("ported.ui.glyphs")
  local boot = session.state.values.bootVersion
  local items = {}
  for _, dependency in ipairs(session.model.order) do
    local ok, why = metadata.available(session.model, dependency.id, boot)
    items[#items + 1] = {
      id = dependency.id,
      label = dependency.name,
      detail = ok and (dependency.group .. " " .. glyphs.get("mark.dot") .. " " .. dependency.description) or why,
      icon = form.chosen(session.state, dependency.id) and glyphs.get("mark.check") or " ",
      icon_group = "UiSuccess",
      group = ok and "UiText" or "UiFaint",
      detail_group = ok and "UiMuted" or "UiError",
    }
  end
  return items
end

local function pick_dependencies()
  local current = session
  local picker = require("ported.ui.picker")
  local title = require("ported.ui.title")
  local handle = picker.open(dependency_items(), {
    name = "SpringInitializrDependencies",
    title = title("dependencies", "Spring Boot " .. session.state.values.bootVersion),
    prompt = "dependency",
    filter = true,
    keep_open = true,
    select_hint = "choose",
    empty = "no dependency matches",
    on_select = function(item, _, picked)
      if session ~= current then return end
      update(form.toggle(session.state, item.id))
      picked.replace(dependency_items())
    end,
  })
  -- Escape leaves the picker; the form is where the cursor goes back to.
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(handle.window),
    once = true,
    callback = function()
      vim.schedule(function()
        if session == current then focus() end
      end)
    end,
  })
end

local function remove_dependency()
  local target = under_cursor()
  if target and target.kind == "dependency" then update(form.toggle(session.state, target.id)) end
end

local function edit()
  local target = under_cursor()
  if not target then return end
  if target.kind == "field" then return edit_field(target.field) end
  if target.kind == "dependency" then return remove_dependency() end
  if target.kind == "add" then return pick_dependencies() end
end

local function point_at(field)
  local line = line_of(function(target)
    if field == "dependencies" then return target.kind == "dependency" end
    return target.kind == "field" and target.field == field
  end)
  if line then pcall(vim.api.nvim_win_set_cursor, session.handle.window, { line, 0 }) end
end

local function opened(target, file)
  local window = require("ported.ui.window")
  vim.cmd({ cmd = "cd", args = { target }, magic = { file = false } })
  window.focus_editor()
  if file then vim.cmd({ cmd = "edit", args = { file }, magic = { file = false } }) end
end

local function create()
  if session.busy then return end
  local values = session.state.values

  local problems = form.problems(session.state, session.model)
  if #problems > 0 then
    local first = problems[1]
    point_at(first.field)
    local label = view.LABELS[first.field] or "Dependencies"
    return session.notify(("%s: %s"):format(label, first.message), L.WARN)
  end

  local location = absolute(values.location)
  if not is_directory(location) then
    point_at("location")
    return session.notify("No such directory: " .. location, L.WARN)
  end
  local target = vim.fs.joinpath(location, values.artifactId)
  if exists(target) then
    point_at("artifactId")
    return session.notify(target .. " already exists; choose another artifact or location", L.WARN)
  end

  local current = session
  local summary = view.summary(session.state, session.model)
  session.busy = true
  draw()

  local function settled(made, detail)
    if session == current then
      session.busy = false
      draw()
    end
    if not made then return current.notify(detail, L.ERROR) end

    if session == current then require("ported.ui.window").close(session.handle.window) end
    opened(made, detail)
    current.notify(("Created %s: %s\n%s"):format(values.artifactId, summary, made))
  end

  generate({
    url = form.url(session.base, session.state),
    host = host_of(session.base),
    base = values.artifactId,
    language = values.language,
    location = location,
    target = target,
  }, function(made, detail)
    -- Whatever goes wrong in here, the form must not stay "creating…" with
    -- `c` refused for good: the flag is cleared and the error is said.
    local ok, err = xpcall(settled, debug.traceback, made, detail)
    if not ok then
      if session == current then
        session.busy = false
        draw()
      end
      current.notify("Creating the project failed: " .. tostring(err), L.ERROR)
    end
  end)
end

local function open_panel(model, opts)
  local window = require("ported.ui.window")
  session = {
    model = model,
    base = opts.base,
    notify = opts.notify,
    busy = false,
    state = form.new(model, {
      location = opts.location,
      javaVersion = opts.javaVersion,
    }),
  }
  local built, heading = assert(draw())
  local current = session

  session.handle = window.panel(built.rows, {
    name = "SpringInitializr",
    title = heading,
    filetype = "springinit",
    cursorline = true,
    keys = {
      ["<CR>"] = { edit, "edit" },
      l = { function() step(1) end, "next" },
      h = function() step(-1) end,
      ["<Tab>"] = function() step(1) end,
      ["<S-Tab>"] = function() step(-1) end,
      a = { pick_dependencies, "add" },
      x = { remove_dependency, "remove" },
      c = { create, "create" },
    },
    on_close = function()
      -- The one place the form stops being open, so the one place it is nil.
      ---@diagnostic disable-next-line: cast-local-type
      if session == current then session = nil end
    end,
  })
end

--- Open the form.
---
--- `javaVersion` is the one to start on when the server offers it — the JDK
--- this machine runs is a better default than the oldest the server
--- supports, and `java.spring_workflow` knows which that is.
--- @param opts {base: string|nil, location: string|nil, javaVersion: string|nil, notify: function|nil}|nil
function M.open(opts)
  opts = opts or {}
  if session and session.handle and vim.api.nvim_win_is_valid(session.handle.window) then
    return focus()
  end

  local base = opts.base or vim.g.spring_initializr_url or M.BASE
  local notify = opts.notify or require("ported.errors").notifier("Spring Initializr")
  if not require("ported.kv").peek(M.NAMESPACE, base) then
    notify("Asking " .. host_of(base) .. " what it offers" .. require("ported.ui.glyphs").get("mark.ellipsis"))
  end

  M.metadata(base, function(model, err)
    if not model then
      notify(err .. "\n:SpringNew makes a Gradle web project without the network.", L.ERROR)
      return
    end
    open_panel(model, {
      base = base,
      notify = notify,
      location = opts.location or vim.fn.getcwd(),
      javaVersion = opts.javaVersion,
    })
  end)
end

return M
