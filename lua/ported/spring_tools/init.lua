--- Spring Boot Tools: the Spring Boot language server, next to jdtls, for
--- Spring Boot projects.
---
--- What it gives a Spring project: completion, hover and checks in
--- `application*.properties` and `application*.yml` (every property the
--- project's dependencies declare, with its type and default), Spring-aware
--- checks and code actions in Java (beans, `@Value`, request mappings, cron
--- and SpEL expressions, deprecated APIs for the Boot version), and a symbol
--- search over beans and routes (`:SpringSymbols`, `;js`).
---
--- The server is the one VS Code's Spring Boot Tools runs, installed by mason
--- as `vscode-spring-boot-tools`. What VS Code's client does for it is done
--- here: the server is started the way that client starts it
--- (`spring_tools.launch`), jdtls is given the extension's jars
--- (`spring_tools.package`, through `lua/plugins/java.lua`), and the two
--- servers are joined (`spring_tools.bridge`).
---
--- This file is the boundary: autocmds, clients, a command and a key.
local bridge = require("ported.spring_tools.bridge")
local launch = require("ported.spring_tools.launch")
local spring_package = require("ported.spring_tools.package")

local M = {}

M.NAME = "spring-boot"
M.PACKAGE = "vscode-spring-boot-tools"

--- What a root is, when jdtls's own markers are not known yet. The same as
--- nvim-lspconfig's for jdtls, so both servers see the same project.
M.ROOT_MARKERS = {
  "mvnw", "gradlew", "settings.gradle", "settings.gradle.kts", ".git",
  "build.xml", "pom.xml", "build.gradle", "build.gradle.kts",
}

--- Classpath callback id -> the Spring client that asked for it.
local callbacks = {}
--- Spring client id -> the jdtls client its classpath listening was enabled
--- against.
local enabled = {}
--- Root -> whether it is a Spring Boot project, worked out once.
local spring_roots = {}
--- Things said once per session.
local said = {}

local L = vim.log.levels

local function notify(message, level, key)
  if key then
    if said[key] then return end
    said[key] = true
  end
  require("ported.errors").report("Spring Boot Tools", message, level or L.INFO)
end

-- ---------------------------------------------------------------------------
-- The installed package
-- ---------------------------------------------------------------------------

--- The extension directory mason unpacked the .vsix into.
function M.extension_dir()
  return vim.fs.joinpath(vim.fn.stdpath("data"), "mason", "packages", M.PACKAGE, "extension")
end

local installed = nil

--- The installed package: { jar, manifest, extension }, or nil and why.
--- Read once a session; mason replacing it mid-session is picked up by the
--- next editor.
function M.installed()
  if installed then return installed end
  local extension = M.extension_dir()
  local manifest = spring_package.decode(require("ported.utils.file").read(vim.fs.joinpath(extension, "package.json")))
  if not manifest then
    return nil, ("Spring Boot Tools is not installed (mason: %s)"):format(M.PACKAGE)
  end
  -- Beside the package.json it was read with, so the jar and the settings
  -- are always the same version. (Mason's `share/` link to it would start
  -- too: Java resolves the link before reading the jar's `lib/` classpath.)
  local jars = vim.fn.glob(vim.fs.joinpath(extension, "language-server", "spring-boot-language-server-*-exec.jar"), false, true)
  table.sort(jars)
  if #jars == 0 then return nil, "Spring Boot Tools has no language server jar in " .. extension end
  installed = { jar = jars[#jars], manifest = manifest, extension = extension }
  return installed
end

--- The jars jdtls loads for a Spring project, after `existing`; `existing`
--- alone when the package is not installed. Each jar once.
--- @param existing string[]|nil
--- @return string[]
function M.with_bundles(existing)
  local out, seen = {}, {}
  local function add(jar)
    if not seen[jar] then seen[jar] = true; out[#out + 1] = jar end
  end
  for _, jar in ipairs(existing or {}) do add(jar) end
  local package_info = M.installed()
  if package_info then
    for _, jar in ipairs(spring_package.bundles(package_info.manifest, package_info.extension)) do
      if vim.uv.fs_stat(jar) then add(jar) end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Which projects
-- ---------------------------------------------------------------------------

local function markers()
  local config = vim.lsp.config and vim.lsp.config.jdtls
  return config and config.root_markers or M.ROOT_MARKERS
end

--- The root a file's servers use: jdtls's — where its build starts, else
--- by jdtls's markers.
function M.root(path)
  if type(path) ~= "string" or path == "" then return nil end
  local project = require("ported.java.project")
  return project.build_root(path, project.DISK) or vim.fs.root(path, markers())
end

--- Whether `root` is a Spring Boot project.
--- @param root string|nil
--- @return boolean
function M.is_spring(root)
  if not root then return false end
  if spring_roots[root] == nil then
    -- The run/test/debug workflow's rule, one rule for both: the build files,
    -- the build above, parent poms, the version catalog, and convention
    -- plugins in buildSrc or build-logic that apply Spring Boot.
    spring_roots[root] = require("ported.java.spring_workflow").is_spring_root(root)
  end
  return spring_roots[root]
end

-- ---------------------------------------------------------------------------
-- Joining the two servers
-- ---------------------------------------------------------------------------

--- A path with its symbolic links resolved. A buffer's name has them
--- resolved and a root handed over some other way may not: on macOS
--- `/var/…` and `/private/var/…` are one directory that compares unequal.
local function real(path)
  return path and (vim.uv.fs_realpath(path) or path) or nil
end

local function jdtls_for(spring)
  if not spring or not spring.root_dir then return nil end
  local candidates = {}
  for _, client in ipairs(vim.lsp.get_clients({ name = "jdtls" })) do
    candidates[#candidates + 1] = { client = client, root_dir = real(client.root_dir) }
  end
  local picked = bridge.pick_jdtls(real(spring.root_dir), candidates)
  return picked and picked.client
end

--- The Spring client a classpath callback belongs to.
function M.callback_client(command)
  local id = callbacks[command]
  local client = id and vim.lsp.get_client_by_id(id)
  if client and not client:is_stopped() then return client end
  return nil
end

--- jdtls's `workspace/executeClientCommand`, for `lua/plugins/java.lua`:
--- classpath callbacks to the Spring server, everything else to whatever
--- handled them before (nvim-jdtls), looked up when the call comes.
function M.client_command_handler()
  return bridge.client_command_handler(M.callback_client, function(...)
    local previous = vim.lsp.handlers["workspace/executeClientCommand"]
    if previous then return previous(...) end
    return nil, { code = vim.lsp.protocol.ErrorCodes.MethodNotFound, message = "no handler" }
  end)
end

--- Tell a Spring server to ask jdtls for its classpaths, once there is a
--- jdtls to ask. Again if jdtls was restarted: the listener lived in the
--- jdtls that went away, so it is switched off and on.
local function enable_classpath(spring)
  local jdtls = jdtls_for(spring)
  if not jdtls or enabled[spring.id] == jdtls.id then return end
  local again = enabled[spring.id] ~= nil
  enabled[spring.id] = jdtls.id
  local function send(on)
    spring:request("workspace/executeCommand", { command = bridge.ENABLE_CLASSPATH, arguments = { on } }, function() end)
  end
  if again then send(false) end
  send(true)
end

--- Whether `params` is Spring's "preview changes before applying, or apply
--- right away?" — asked before a project-wide quick fix.
local function preview_question_of(params)
  local titles = {}
  for _, action in ipairs(params and params.actions or {}) do titles[#titles + 1] = action.title end
  return table.concat(titles, "|") == "Apply|Preview"
end

--- `window/showMessageRequest` for the Spring server, around `default`.
---
--- Closing its "preview or apply?" answers null, which the protocol allows
--- and Spring does not: it threw, and the fix ended in "-32603: Internal
--- error". So a closed one is answered Preview, and the edit that follows is
--- discarded without being shown (`core.workspace_edit.decline_next`): a
--- cancel, as closing it meant.
--- @param default function  Neovim's handler
--- @return function
function M.preview_question(default)
  return function(err, params, ctx)
    local answer = default(err, params, ctx)
    if answer == vim.NIL and preview_question_of(params) then
      require("ported.core.workspace_edit").decline_next(ctx.client_id)
      return { title = "Preview" }
    end
    return answer
  end
end

local function handlers()
  local out = {}
  out["window/showMessageRequest"] = M.preview_question(vim.lsp.handlers["window/showMessageRequest"])
  local deps = {
    jdtls = function(ctx) return jdtls_for(vim.lsp.get_client_by_id(ctx.client_id)) end,
    listen = function(callback, spring_id, added)
      callbacks[callback] = added and spring_id or nil
    end,
  }
  for method in pairs(bridge.COMMANDS) do out[method] = bridge.handler(method, deps) end

  -- What it knows of the running application: the code it marks, a log
  -- level changed, and the rest of what it says while connected, which the
  -- dashboard asks for rather than being told.
  local live = require("ported.spring_tools.live")
  out["sts/highlight"] = live.highlight
  out["sts/liveprocess/loglevel/updated"] = live.log_level_updated
  for _, method in ipairs({
    "sts/liveprocess/connected", "sts/liveprocess/disconnected", "sts/liveprocess/updated",
    "sts/liveprocess/memory/metrics/updated", "sts/liveprocess/gcpauses/metrics/updated",
  }) do
    out[method] = function() return vim.NIL end
  end
  -- "Go to" from one of its own commands.
  out["sts/moveCursor"] = function(_, params)
    local target = vim.uri.to_buf(params.uri)
    for _, window in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(window) == target then
        local position = params.position or {}
        pcall(vim.api.nvim_win_set_cursor, window, { (position.line or 0) + 1, position.character or 0 })
      end
    end
    return { applied = true }
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Starting
-- ---------------------------------------------------------------------------

local function capabilities()
  local base = vim.lsp.protocol.make_client_capabilities()
  local ok, blink = pcall(require, "blink.cmp")
  if ok and blink.get_lsp_capabilities then base = blink.get_lsp_capabilities(base) end
  return launch.capabilities(base)
end

local function java()
  local ok, executable = pcall(function() return require("ported.java.runtime").best(launch.JAVA_MINIMUM) end)
  return ok and executable or nil
end

--- Start (or join) the Spring server for `buffer`, when it is a Spring
--- project's Java or configuration file.
--- @param buffer integer|nil
--- @return integer|nil  the client id; nil also while Java is still looked for
function M.attach(buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buffer) or vim.bo[buffer].buftype ~= "" then return nil end
  local path = vim.api.nvim_buf_get_name(buffer)
  if not launch.wanted(vim.bo[buffer].filetype, path) then return nil end
  local root = M.root(path)
  if not M.is_spring(root) then return nil end

  local package_info, why = M.installed()
  if not package_info then return notify(why, L.WARN, "missing") end
  local runtime = require("ported.java.runtime")
  if not runtime.ready() then
    runtime.prepare(function() M.attach(buffer) end)
    return nil
  end
  local executable = java()
  if not executable then
    return notify(("Spring Boot Tools needs Java %d or newer, and none was found"):format(launch.JAVA_MINIMUM), L.WARN, "java")
  end

  local options = vim.g.spring_tools or {}
  local config = {
    name = M.NAME,
    cmd = launch.cmd(executable, package_info.jar, options),
    root_dir = root,
    capabilities = capabilities(),
    settings = spring_package.settings(package_info.manifest, options.settings),
    -- Classpath listening is switched on once jdtls is there to answer it.
    init_options = { enableJdtClasspath = false },
    get_language_id = function(bufnr, filetype)
      return launch.language_id(filetype, vim.api.nvim_buf_get_name(bufnr))
    end,
    handlers = handlers(),
    -- What its CodeLenses ask the editor itself to do.
    commands = require("ported.spring_tools.build").commands(),
    on_init = function(client) enable_classpath(client) end,
    on_exit = function(_, _, client_id)
      enabled[client_id] = nil
      for callback, owner in pairs(callbacks) do
        if owner == client_id then callbacks[callback] = nil end
      end
    end,
  }
  return require("utils.lsp_priority").low(function() return vim.lsp.start(config, { bufnr = buffer }) end)
end

-- ---------------------------------------------------------------------------
-- Beans and routes
-- ---------------------------------------------------------------------------

--- The Spring server's symbols — beans (`@+`), request mappings (`@/`) and
--- the rest — in a finder. `query` narrows what is asked for: `/api` asks
--- for `@/api`.
function M.symbols(query)
  local buffer = vim.api.nvim_get_current_buf()
  local client = vim.lsp.get_clients({ name = M.NAME, bufnr = buffer })[1]
    or vim.lsp.get_clients({ name = M.NAME })[1]
  if not client then
    return notify("No Spring Boot language server is running: open a file of a Spring Boot project", L.WARN)
  end
  client:request("workspace/symbol", { query = "@" .. (query or "") }, function(err, result)
    if err then return notify("Spring symbols: " .. tostring(err.message or err), L.ERROR) end
    local items = {}
    for _, symbol in ipairs(result or {}) do
      local location = symbol.location or {}
      local file = location.uri and vim.uri.to_fname(location.uri) or ""
      local line = location.range and location.range.start.line + 1 or 1
      items[#items + 1] = {
        label = symbol.name,
        detail = ("%s:%d"):format(vim.fn.fnamemodify(file, ":~:."), line),
        file = file,
        line = line,
        column = location.range and location.range.start.character or 0,
      }
    end
    require("ui.picker").open(items, {
      name = "SpringSymbols",
      title = require("ui.title")("spring symbols", client.root_dir and vim.fs.basename(client.root_dir)),
      prompt = "symbol",
      filter = true,
      empty = "the server has found no beans or routes yet",
      select_hint = "go",
      on_select = function(item)
        if item.file == "" then return end
        require("ui.window").focus_editor()
        vim.cmd({ cmd = "edit", args = { item.file }, magic = { file = false } })
        pcall(vim.api.nvim_win_set_cursor, 0, { item.line, item.column })
      end,
    })
  end)
end

-- ---------------------------------------------------------------------------
-- The structure
-- ---------------------------------------------------------------------------

--- The project's Spring structure — request mappings, configuration
--- classes, repositories, components, under their packages — as VS Code's
--- "Spring Boot" view shows it. <CR> goes to an item or folds a group,
--- <Tab> folds, `r` asks the server again.
function M.structure()
  local client = vim.lsp.get_clients({ name = M.NAME, bufnr = 0 })[1] or vim.lsp.get_clients({ name = M.NAME })[1]
  if not client then
    return notify("No Spring Boot language server is running: open a file of a Spring Boot project", L.WARN)
  end
  local structure, tree = require("ported.spring_tools.structure"), require("ui.tree")
  local window, canvas = require("ui.window"), require("ui.canvas")
  local width = math.max(50, math.min(100, vim.o.columns - 10))
  local collapsed, nodes, entries, handle = {}, {}, {}, nil

  local function rows()
    entries = tree.flatten(structure.forest(nodes, collapsed), { key = function(node) return node.id end })
    return canvas.pad(tree.rows(entries, width - 2, { empty = "the server has found no Spring structure yet" }), 1, 1)
  end

  local function cursor_entry()
    if not handle then return nil, 0 end
    local index = vim.api.nvim_win_get_cursor(handle.window)[1]
    return entries[index], index
  end

  --- Fold or unfold the group under the cursor: one with something under it.
  local function fold()
    local at, index = cursor_entry()
    local below = entries[index + 1]
    if handle and at and (at.cut or (below and below.depth > at.depth)) then
      collapsed = structure.toggle(collapsed, at.id)
      window.update(handle, rows())
    end
  end

  local function open()
    local at = cursor_entry()
    if not at or not handle then return end
    if not at.file then return fold() end
    window.close(handle.window)
    window.focus_editor()
    vim.cmd({ cmd = "edit", args = { at.file }, magic = { file = false } })
    pcall(vim.api.nvim_win_set_cursor, 0, { at.line, at.column })
  end

  local function fetch(update)
    client:request("workspace/executeCommand", {
      command = "sts/spring-boot/structure",
      arguments = { { updateMetadata = update == true } },
    }, function(err, result)
      if err then return notify("Spring structure: " .. tostring(err.message or err), L.ERROR) end
      nodes = type(result) == "table" and result or {}
      if handle and vim.api.nvim_win_is_valid(handle.window) then
        return window.update(handle, rows())
      end
      handle = window.panel(rows(), {
        name = "SpringStructure",
        title = require("ui.title")("spring structure", client.root_dir and vim.fs.basename(client.root_dir)),
        filetype = "springstructure",
        cursorline = true,
        min_width = width,
        max_height = 0.8,
        keys = {
          ["<CR>"] = { open, "go / fold" },
          ["<Tab>"] = { fold, "fold" },
          r = { function() fetch(true) end, "refresh" },
        },
      })
    end)
  end
  fetch(true)
end

function M.setup()
  local group = vim.api.nvim_create_augroup("spring_tools", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = { "java", "jproperties", "yaml" },
    callback = function(args) M.attach(args.buf) end,
    desc = "Start the Spring Boot language server for a Spring Boot project",
  })
  -- A jdtls that arrives after the Spring server — the usual order, since
  -- jdtls takes seconds to start — is when classpath listening can begin.
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if not client or client.name ~= "jdtls" then return end
      for _, spring in ipairs(vim.lsp.get_clients({ name = M.NAME })) do
        if spring.initialized then enable_classpath(spring) end
      end
    end,
    desc = "Let the Spring Boot language server ask jdtls for classpaths",
  })

  require("ported.core.command").register({
    {
      name = "SpringStructure",
      callback = function() M.structure() end,
      opts = { nargs = 0, desc = "The project's Spring structure: routes, configuration, components" },
    },
    {
      name = "SpringBuildLog",
      callback = function() require("ported.spring_tools.build").log() end,
      opts = { nargs = 0, desc = "Output of the build a Spring CodeLens ran last" },
    },
    {
      name = "SpringSymbols",
      callback = function(args) M.symbols(args.args) end,
      opts = { nargs = "?", desc = "Spring beans and routes (@+ beans, @/ routes)" },
    },
  })
  require("ported.core.keys").set("n", "<leader>js", function() M.symbols() end, { desc = "Spring beans and routes" })
  require("ported.core.keys").set("n", "<leader>jS", function() M.structure() end, { desc = "Spring structure" })
  require("ported.spring_tools.live").setup()

  -- This loads after the first screen; files already open are not missed.
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buffer) then M.attach(buffer) end
  end
end

--- Forget what was worked out (for specs, and after editing a build file).
function M.reset()
  installed, spring_roots, said = nil, {}, {}
end

return M
