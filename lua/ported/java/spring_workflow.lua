--- Spring Boot workflow boundary: commands, filesystem writes, and terminals.
local command = require("ported.core.command")
local file = require("ported.utils.file")
local gradle = require("ported.java.gradle")
local jvm = require("ported.runner.jvm")
local maven = require("ported.java.maven")
local project = require("ported.java.spring_project")

local M = {}

--- A module's own build file: where `bootRun` and `spring-boot:run` are.
local BUILD_FILES = { "pom.xml", "build.gradle", "build.gradle.kts" }
--- The top of a build, whose build file may be where the plugin comes from.
local TOP_MARKERS = { "settings.gradle", "settings.gradle.kts", "mvnw", "gradlew" }

local notify = require("ported.errors").notifier("Spring Boot")

local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

--- The build files' text at `dir`, appended to `texts`.
local function read_build(dir, texts)
  for _, name in ipairs({ "pom.xml", "build.gradle", "build.gradle.kts", "gradle/libs.versions.toml" }) do
    local text = file.read(vim.fs.joinpath(dir, name))
    if text then texts[#texts + 1] = text end
  end
end

--- The build files' text a module's Spring-ness is read from: its own, the
--- top of its Gradle build's, and its Maven parent poms' (a module inherits
--- the starter parent from one).
local function build_texts(root)
  local texts = {}
  read_build(root, texts)
  local top = vim.fs.root(root, TOP_MARKERS)
  if top and top ~= root then read_build(top, texts) end
  local dir = vim.fs.dirname(root)
  for _ = 1, 4 do
    if not dir or not exists(vim.fs.joinpath(dir, "pom.xml")) then break end
    read_build(dir, texts)
    dir = vim.fs.dirname(dir)
  end
  return texts, top or root
end

--- How long a build's convention plugins are remembered: the runner asks
--- whether a file is Spring's on every keystroke that runs something.
M.CONVENTIONS_TTL = 10000
local conventions = {}

--- The convention plugins a Gradle build defines that apply Spring Boot, from
--- the script plugins in its `buildSrc` and `build-logic`.
local function convention_ids(top)
  local cached = conventions[top]
  if cached and vim.uv.now() - cached.at < M.CONVENTIONS_TTL then return cached.ids end
  local files = {}
  for _, dir in ipairs({ "buildSrc", "build-logic" }) do
    for _, extension in ipairs({ "gradle.kts", "gradle" }) do
      local pattern = vim.fs.joinpath(top, dir, "**", "src", "main", "*", "*." .. extension)
      for _, path in ipairs(vim.fn.glob(pattern, false, true)) do
        files[#files + 1] = { path = path, text = file.read(path) }
      end
    end
  end
  local ids = project.convention_ids(files)
  conventions[top] = { ids = ids, at = vim.uv.now() }
  return ids
end

--- Whether the module at `root` is a Spring Boot one: its build files name
--- Spring Boot, or apply a convention plugin of its build's that does.
local function is_spring(root)
  local texts, top = build_texts(root)
  return project.is_spring(texts, convention_ids(top))
end
M.is_spring_root = is_spring

--- Whether the module at `root` has the actuator, which live data is read
--- through.
function M.has_actuator(root)
  return project.has_actuator((build_texts(root)))
end

--- The Spring Boot module a file belongs to: { root, tool }, or nil.
--- @param start_path string|nil  a file or directory; the current buffer's, else the working directory
--- @return {root: string, tool: "maven"|"gradle"}|nil
function M.project(start_path)
  local start = start_path
  if not start or start == "" then
    start = vim.api.nvim_buf_get_name(0)
    if start == "" then start = vim.fn.getcwd() end
  end
  local root = vim.fs.root(start, BUILD_FILES) or vim.fs.root(vim.fn.getcwd(), BUILD_FILES)
  if not root or not is_spring(root) then return nil end
  return { root = root, tool = exists(vim.fs.joinpath(root, "pom.xml")) and "maven" or "gradle" }
end

--- Find the Spring Boot module root for a file/path.
--- @param start_path string|nil
--- @return string|nil
function M.root(start_path)
  local found = M.project(start_path)
  return found and found.root or nil
end

--- The profiles a project's configuration files name, for completion.
--- @param start_path string|nil
--- @return string[]
function M.profiles(start_path)
  local found = M.project(start_path)
  if not found then return {} end
  local resources = vim.fs.joinpath(found.root, "src", "main", "resources")
  local paths = {}
  for _, pattern in ipairs({ "application-*", "bootstrap-*" }) do
    vim.list_extend(paths, vim.fn.glob(vim.fs.joinpath(resources, pattern), false, true))
  end
  return project.profiles(paths)
end

--- The class a module's application starts in, from its main sources.
--- @param root string
--- @return string|nil
function M.main_class(root)
  local files = {}
  for _, language in ipairs({ { "java", "java" }, { "kotlin", "kt" }, { "java", "kt" } }) do
    local pattern = vim.fs.joinpath(root, "src", "main", language[1], "**", "*." .. language[2])
    for _, path in ipairs(vim.fn.glob(pattern, false, true)) do
      local text = file.read(path)
      if text and text:find("@SpringBootApplication", 1, true) then files[#files + 1] = { path = path, text = text } end
    end
  end
  return project.main_class(files)
end

--- Return a shell command suitable for the generic Java code runner.
--- @param action "run"|"test"|"debug"|"build"|"clean"
--- @param start_path string|nil
--- @param opts {profile: string|nil, port: integer|nil, jvm_args: string[]|nil, init_script: string|nil}|nil
--- @return string|nil, string|nil
function M.shell_command(action, start_path, opts)
  local found = M.project(start_path)
  if not found then return nil, "No Spring Boot project (Maven or Gradle) found." end

  local task, why = project.task_for(action, found.tool, opts)
  if not task then return nil, why or ("Unsupported Spring Boot action: " .. tostring(action)) end

  -- The project's wrapper, from the module up to the top of the build, and
  -- the right one of its two scripts for this platform; the tool on PATH
  -- only where there is none (`runner.jvm`).
  local executable, missing = jvm.executable(found.tool, found.root, {
    exists = function(dir, name) return exists(dir .. "/" .. name) end,
    exepath = vim.fn.exepath,
  })
  if not executable then return nil, missing end
  -- A module of a Maven reactor is built from the reactor's top, where the
  -- modules it depends on are built with it; from its own directory they
  -- are looked for in the local repository, and are not there.
  local top, module = found.root, nil
  if found.tool == "maven" then top, module = maven.reactor(found.root) end
  if module and (action == "test" or action == "build") then
    return ("cd %s && %s"):format(vim.fn.shellescape(top),
      jvm.command(executable, ("-pl %s -am %s"):format(vim.fn.shellescape(module), task)))
  end
  if module and (action == "run" or action == "debug") and maven.needs_siblings(found.root) then
    local main = M.main_class(found.root)
    if not main then
      return nil, ("No @SpringBootApplication class in %s to start"):format(vim.fs.joinpath(found.root, "src", "main"))
    end
    local java, bad = project.java_command(main, opts)
    if not java then return nil, bad end
    return ("cd %s && %s && cd %s && %s"):format(vim.fn.shellescape(top),
      jvm.command(executable, ("-pl %s -am %s"):format(vim.fn.shellescape(module), project.REACTOR_PREPARE)),
      vim.fn.shellescape(found.root), java)
  end
  local line = ("cd %s && %s"):format(vim.fn.shellescape(found.root), jvm.command(executable, task))
  -- Gradle builds each independent module on its own worker, but only
  -- when asked; utils.cpu adds --parallel unless the task already has it.
  if found.tool == "gradle" then line = require("ported.utils.cpu").parallelize(line) end
  return line
end

--- Create and open a Spring Boot web starter.
--- @param name string
--- @param parent string|nil
function M.new(name, parent)
  local template, err = project.template({ name = name })
  gradle.new_project(template, err, {
    parent = parent,
    entry = template and { "src", "main", "java", (template.package_name:gsub("%.", "/")),
      template.application_class .. ".java" },
    label = "Spring Boot",
    run_hint = ":SpringRun or :CodeTest",
    notify = notify,
  })
end

--- A port nothing is listening on, from the system: bind to port 0, read
--- which one it gave, let it go.
--- @return integer|nil
function M.free_port()
  local tcp = vim.uv.new_tcp()
  if not tcp then return nil end
  local ok = tcp:bind("127.0.0.1", 0)
  local name = ok and tcp:getsockname() or nil
  tcp:close()
  return name and name.port or nil
end

--- The command that starts a project's application, and what it was given:
--- `{ debug_port, jmx_port }`.
---
--- `debug` waits for a debugger on a port of its own. Both read their live
--- data over JMX on another (`spring_project.live_jvm_args`), unless
--- `vim.g.spring_live` is false. Maven takes both on its command line;
--- Gradle from an init script written to the cache.
--- @param action "run"|"debug"
--- @param start_path string|nil
--- @param profile string|nil
--- @return string|nil command
--- @return table|string info_or_reason  { debug_port, jmx_port }, or why there is no command
function M.app_command(action, start_path, profile)
  local found = M.project(start_path)
  if not found then return nil, "No Spring Boot project (Maven or Gradle) found." end
  local info, opts = {}, { profile = profile }
  if action == "debug" then
    info.debug_port = M.free_port() or project.DEBUG_PORT
    opts.port = info.debug_port
  end
  if vim.g.spring_live ~= false and not M.has_actuator(found.root) then
    -- VS Code's client asks the same of the classpath: without the actuator
    -- there is nothing over JMX to read, and no port is opened for it.
    info.live_off = ("%s has no spring-boot-starter-actuator, so its live data cannot be read"):format(
      vim.fs.basename(found.root))
  elseif vim.g.spring_live ~= false then
    for _ = 1, 3 do
      local port = M.free_port()
      if port and port ~= info.debug_port then info.jmx_port = port; break end
    end
    if info.jmx_port then opts.jvm_args = project.live_jvm_args(info.jmx_port, vim.fs.basename(found.root)) end
  end
  if found.tool == "gradle" and (info.debug_port or opts.jvm_args) then
    local dir = vim.fs.joinpath(vim.fn.stdpath("cache"), "spring")
    vim.fn.mkdir(dir, "p")
    local script = vim.fs.joinpath(dir, ("bootrun-%d.gradle"):format(info.jmx_port or info.debug_port))
    local text = project.gradle_init_script({ debug_port = info.debug_port, jvm_args = opts.jvm_args })
    if vim.fn.writefile(vim.split(text, "\n"), script) ~= 0 then return nil, "Could not write " .. script end
    opts.init_script = script
  end
  local command, why = M.shell_command(action, start_path, opts)
  if not command then return nil, why or "No command for this project" end
  return command, info
end

--- The command that starts a project's application waiting for a debugger,
--- and the port it waits on.
--- @param start_path string|nil
--- @param profile string|nil
--- @return string|nil command
--- @return integer|string|nil port_or_reason
function M.debug_command(start_path, profile)
  local command, info = M.app_command("debug", start_path, profile)
  if not command or type(info) ~= "table" then return nil, tostring(info) end
  return command, info.debug_port
end

local function real(path)
  return path and (vim.uv.fs_realpath(path) or path) or nil
end

--- Attach nvim-dap to a Spring application waiting on `port`. Through
--- jdtls's adapter when a jdtls holds the project — started from a buffer
--- that jdtls is attached to, since that is the jdtls it asks — and through
--- kotlin-debug-adapter otherwise. `what` is what waits, when it is not the
--- application: "The tests".
function M.attach(port, origin, root, what)
  local where = ("%s %s waiting for a debugger on port %d"):format(
    what or "The application", what and what:match("s$") and "are" or "is", port)
  local ok, dap = pcall(require, "dap")
  if not ok then return notify(where .. "; nvim-dap is not available to attach one.", vim.log.levels.WARN) end

  local roots, by_root = {}, {}
  for _, client in ipairs(vim.lsp.get_clients({ name = "jdtls" })) do
    local dir = real(client.root_dir)
    if dir then roots[#roots + 1] = dir; by_root[dir] = client end
  end
  local jdtls_root = project.jdtls_root(real(root), roots)
  local config = project.attach_config(dap.adapters or {}, port, root, {
    jdtls_root = jdtls_root,
    name = what and (what:gsub("^The ", ""):gsub("^%l", string.upper) .. " (attach)") or nil,
  })
  if not config then
    return notify(where .. "; there is no debug adapter that can attach (jdtls's, or kotlin-debug-adapter).",
      vim.log.levels.WARN)
  end

  local from = origin
  if config.type == "java" then
    config.cwd = by_root[jdtls_root].root_dir
    from = next(by_root[jdtls_root].attached_buffers or {}) or origin
  end
  local function start() dap.run(config) end
  if from and vim.api.nvim_buf_is_valid(from) then vim.api.nvim_buf_call(from, start) else start() end
  return true
end

--- Run a Spring Boot action.
---
--- `run` and `debug` start the application as one of the editor's Spring
--- apps (`java.spring_dashboard`): a job of its own, so a second project's
--- app runs beside it rather than replacing it, and under `debug` the
--- debugger is attached when the JVM says it is listening. `test`, `build`
--- and `clean` finish, and go to the runner's panel, where their output is
--- read and their failures listed.
--- @param action "run"|"test"|"debug"|"build"|"clean"
--- @param profile string|nil
--- @param start_path string|nil  a file of the project; the current buffer's when nil
function M.run(action, profile, start_path)
  vim.cmd("silent! wall")
  local origin = vim.api.nvim_get_current_buf()
  local found = M.project(start_path)
  local shell, err, info
  if action == "debug" or action == "run" then
    shell, info = M.app_command(action --[[@as "run"|"debug"]], start_path, profile)
    if not shell then err = info end
  else
    shell, err = M.shell_command(action, start_path, { profile = profile })
  end
  if not shell or not found then
    notify(tostring(err or "No Spring Boot project (Maven or Gradle) found."), vim.log.levels.ERROR)
    return
  end
  if action ~= "run" and action ~= "debug" then
    return require("ported.runner").run(shell, { focus = true })
  end
  require("ported.java.spring_dashboard").start({
    root = found.root,
    tool = found.tool,
    action = action --[[@as "run"|"debug"]],
    profile = profile,
    command = shell,
    jmx_port = type(info) == "table" and info.jmx_port or nil,
    live_off = type(info) == "table" and info.live_off or nil,
    on_listening = action == "debug" and function(port) return M.attach(port, origin, found.root) end or nil,
  })
end

--- Start a project's application again, as `run` or `debug`, with the
--- profile it had.
function M.restart(root, action)
  local app = require("ported.java.spring_apps").find(require("ported.java.spring_dashboard").apps(), root)
  M.run(action, app and app.profile, root)
end

--- This workflow's tasks, for the runner's registry.
---
--- Priority 95, above `kmp` and above `mvn`: a Spring project *is* a Maven
--- project, so `mvn:run` applies to it too, and `mvn spring-boot:run` is the
--- better answer where it applies. Each command returns nil when the file is
--- not part of a Spring project, which is `runner.dispatch` moving on to the
--- next candidate rather than running the wrong thing.
--- @return table
function M.tasks()
  local function command_for(action)
    return function(path)
      if not M.root(path) then return nil end
      return M.shell_command(action, path)
    end
  end
  -- An application is started as one of the editor's Spring apps, not as a
  -- run of the runner's: it keeps running beside others, and `debug`
  -- attaches the debugger. The command is the label a dry run shows.
  --- A source file outside `src/` — a script with a `main` of its own — is
  --- not the application, and is left to the build to run as itself.
  local SOURCE = { java = true, kt = true, groovy = true }
  local function the_applications(path)
    if not SOURCE[path:match("%.(%w+)$") or ""] then return true end
    return path:find("/src/", 1, true) ~= nil
  end
  local function app_for(action)
    return function(path)
      if not the_applications(path) or not M.root(path) then return nil end
      local label, why = M.shell_command(action, path)
      if not label then return nil, why end
      return { editor = function() M.run(action, nil, path) end, label = label }
    end
  end
  return {
    {
      name = "spring",
      -- Kotlin and Groovy apps, and the configuration files, as well as Java:
      -- `;rr` in application.yml runs the application it configures.
      when = {
        filetype = { "java", "kotlin", "groovy", "jproperties", "yaml" },
        root = { "pom.xml", "build.gradle", "build.gradle.kts" },
      },
      priority = 95,
      run = app_for("run"),
      debug = app_for("debug"),
      test = command_for("test"),
    },
  }
end

--- `:SpringRun` and `:SpringDebug` complete the profiles the project's
--- configuration files name, after a comma too (`dev,lo` -> `dev,local`).
local function profile_completion(lead)
  local before, last = lead:match("^(.*,)([^,]*)$")
  before, last = before or "", last or lead
  local out = {}
  for _, name in ipairs(M.profiles()) do
    if name:sub(1, #last) == last then out[#out + 1] = before .. name end
  end
  return out
end

function M.setup()
  require("ported.runner").register(M.tasks())

  command.register({
    {
      name = "SpringNew",
      callback = function(args)
        local name, parent = args.fargs[1], args.fargs[2]
        if not name then
          vim.ui.input({ prompt = "Spring Boot project name: " }, function(answer)
            if answer and answer ~= "" then M.new(answer) end
          end)
          return
        end
        M.new(name, parent)
      end,
      opts = { nargs = "*", desc = "Create a Spring Boot project" },
    },
    {
      name = "SpringInit",
      -- start.spring.io's form: every build, language, Boot version and
      -- dependency it offers. `:SpringNew` is the same without the network.
      callback = function(args)
        -- The newest JDK here, which `java.runtime` asks once per binary.
        local ok, _, major = pcall(function() return require("ported.java.runtime").best(1) end)
        require("ported.initializr").open({
          location = args.args ~= "" and args.args or nil,
          javaVersion = ok and major and tostring(major) or nil,
        })
      end,
      opts = { nargs = "?", complete = "dir", desc = "Start a project from start.spring.io's form" },
    },
    {
      name = "SpringRun",
      callback = function(args) M.run("run", args.args ~= "" and args.args or nil) end,
      opts = { nargs = "?", complete = profile_completion, desc = "Run this Spring Boot project, e.g. :SpringRun dev" },
    },
    {
      name = "SpringDebug",
      callback = function(args) M.run("debug", args.args ~= "" and args.args or nil) end,
      opts = { nargs = "?", complete = profile_completion, desc = "Debug this Spring Boot project, attached when it is up" },
    },
    {
      name = "SpringApps",
      callback = function() require("ported.java.spring_dashboard").open({ restart = M.restart }) end,
      opts = { nargs = 0, desc = "The Spring applications running: log, browser, stop, restart, debug" },
    },
    {
      name = "SpringLog",
      callback = function()
        local found = M.project()
        if not require("ported.java.spring_dashboard").toggle(found and found.root) then
          notify("No Spring application has been started", vim.log.levels.INFO)
        end
      end,
      opts = { nargs = 0, desc = "Show or hide this project's Spring application's log" },
    },
    {
      name = "SpringStop",
      callback = function()
        local found = M.project()
        if not found or not require("ported.java.spring_dashboard").stop(found.root) then
          notify("No application of this project is running", vim.log.levels.WARN)
        end
      end,
      opts = { nargs = 0, desc = "Stop this project's Spring application" },
    },
  })

  vim.keymap.set("n", "<leader>jn", "<cmd>SpringNew<CR>", { desc = "Java: New Spring Boot project" })
  require("ported.core.keys").set("n", "<leader>ji", "<cmd>SpringInit<CR>", { desc = "Java: Spring Initializr" })
  vim.keymap.set("n", "<leader>jR", "<cmd>SpringRun<CR>", { desc = "Java: Run Spring Boot" })
  require("ported.core.keys").set("n", "<leader>jd", "<cmd>SpringDebug<CR>", { desc = "Java: Debug Spring Boot (attach)" })
  require("ported.core.keys").set("n", "<leader>ja", "<cmd>SpringApps<CR>", { desc = "Java: Spring apps running" })
  require("ported.core.keys").set("n", "<leader>jL", "<cmd>SpringLog<CR>", { desc = "Java: Spring app log (toggle)" })
  require("ported.core.keys").set("n", "<leader>jX", "<cmd>SpringStop<CR>", { desc = "Java: Stop Spring Boot app" })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("spring_apps", { clear = true }),
    callback = function()
      local dashboard = package.loaded["ported.java.spring_dashboard"]
      if dashboard then dashboard.stop_all() end
    end,
    desc = "Stop the Spring applications the editor started",
  })
end

return M
