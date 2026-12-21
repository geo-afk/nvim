--- Per-project trust for the JVM: certificates a project needs (a company's
--- Nexus, a proxy's CA, a self-signed dev server) without touching the JDK's
--- own `cacerts` or weakening TLS.
---
---   ;jc  or  :JavaCerts menu      every action below, as a menu
---   :JavaCerts                    the project's certificates (d removes one)
---   :JavaCerts add {file}         trust the certificates in a PEM or DER file
---   :JavaCerts fetch {host[:port]} trust the CA a server presents
---   :JavaCerts remove | undo | rebuild
---   :JavaCerts env                the JAVA_TOOL_OPTIONS line, for a terminal
---
--- A project with certificates gets a trust store of its own — the JDK's
--- roots plus its certificates, built by keytool (java.certs.plan) — and every
--- JVM started for it is pointed at that store: the runner's jobs through
--- JAVA_TOOL_OPTIONS (`env`), jdtls through its launcher (`jdtls`). A project
--- without certificates is not touched at all.
---
--- The decisions are pure (registry, plan, options, anchor, hint); this file
--- reads and writes files, runs keytool and openssl, and asks before trusting.
local registry = require("ported.java.certs.registry")
local plural = require("ported.ui.format").plural
local uf = require("ported.utils.file")
local said_last = require("ported.utils.shell").last_line
local plan = require("ported.java.certs.plan")
local options = require("ported.java.certs.options")

local M = {}

--- Values exported as JAVA_TOOL_OPTIONS, so the runner can leave out the line
--- each JVM prints about it (options.picked_up).
M.injected = {}

local cache = { stamp = false, projects = {} }
local warned = {}

local function report(message, level)
  require("ported.errors").report("Java certificates", message, level or vim.log.levels.WARN)
end

local function warn_once(key, message)
  if warned[key] then return end
  warned[key] = true
  report(message)
end

local function name(root) return vim.fs.basename(root) end

function M.dir()
  return vim.g.java_certs_dir or vim.fs.joinpath(vim.fn.stdpath("data"), "java-certs")
end

local function index_path() return vim.fs.joinpath(M.dir(), "projects.json") end

local function stamp(path)
  local stat = vim.uv.fs_stat(path)
  return stat and ("%d.%d:%d"):format(stat.mtime.sec, stat.mtime.nsec, stat.size) or nil
end

--- Every project's certificates, by root. Read again only when the file
--- changes, so another editor's `:JavaCerts add` is seen without a restart and
--- asking costs one stat otherwise.
--- @return table<string, { entries: table[], previous: table[]|nil }>
function M.projects()
  local path = index_path()
  local now = stamp(path)
  if now ~= cache.stamp then
    cache.stamp, cache.projects = now, {}
    local text = now and uf.bytes(path)
    if text then cache.projects = registry.decode(text) end
  end
  return cache.projects
end

local function save(projects)
  vim.fn.mkdir(M.dir(), "p")
  local path = index_path()
  assert(require("ported.utils.file").write_atomic(path, registry.encode(projects)))
  cache.projects, cache.stamp = projects, stamp(path)
end

local function real(path)
  path = vim.fs.normalize(path)
  return vim.uv.fs_realpath(path) or path
end

local MARKERS = {
  { "mvnw", "gradlew", "settings.gradle", "settings.gradle.kts" },
  { "pom.xml", "build.gradle", "build.gradle.kts" },
  ".git",
}

--- The project a file or directory belongs to: the top of its build.
--- @param path string|nil  the current file, else the working directory
--- @return string
function M.root(path)
  if not path or path == "" then path = vim.fn.getcwd() end
  return real(vim.fs.root(path, MARKERS) or (vim.fn.isdirectory(path) == 1 and path or vim.fs.dirname(path)))
end

--- The registered project `path` is in, nearest first.
--- @param path string
--- @return string|nil root
function M.registered(path)
  local projects = M.projects()
  if next(projects) == nil then return nil end
  path = real(path)
  local best
  for root, project in pairs(projects) do
    local inside = path == root or path:sub(1, #root + 1) == root .. "/"
    if inside and #project.entries > 0 and (not best or #root > #best) then best = root end
  end
  return best
end

--- The JDK whose roots a store starts from: `vim.g.java_certs_jdk`,
--- $JAVA_HOME, the `java` on PATH, or the newest one java.runtime found. Any
--- of them will do — the public roots are the same list — so the first with a
--- `cacerts` wins, and java.runtime (which may start a JVM) is asked last.
--- @return { source: string, source_id: string, keytool: string|nil }|nil
function M.jdk()
  local function at(home)
    if not home or home == "" then return nil end
    for _, relative in ipairs({ "lib/security/cacerts", "jre/lib/security/cacerts" }) do
      local cacerts = vim.fs.joinpath(home, relative)
      local stat = vim.uv.fs_stat(cacerts)
      if stat and stat.type == "file" then
        local keytool = vim.fs.joinpath(home, "bin", "keytool")
        if vim.fn.executable(keytool) ~= 1 then keytool = vim.fn.exepath("keytool") end
        return {
          source = real(cacerts),
          source_id = ("%s|%d|%d"):format(real(cacerts), stat.size, stat.mtime.sec),
          keytool = keytool ~= "" and keytool or nil,
        }
      end
    end
  end
  local function of(executable)
    local resolved = executable and executable ~= "" and vim.uv.fs_realpath(executable)
    return resolved and vim.fs.dirname(vim.fs.dirname(resolved)) or nil
  end
  return at(vim.g.java_certs_jdk) or at(vim.env.JAVA_HOME) or at(of(vim.fn.exepath("java")))
    or at(of(select(2, pcall(function() return require("ported.java.runtime").best(8) end))))
end

local function plan_for(root, entries)
  local jdk = M.jdk() or {}
  return plan.build({
    keytool = jdk.keytool,
    source = jdk.source,
    source_id = jdk.source_id or "",
    entries = entries or {},
    dir = M.dir(),
    key = require("ported.java.workspace").key(root),
    nonce = ("%d-%d"):format(vim.uv.os_getpid(), vim.uv.hrtime()),
  })
end

--- Run a plan's steps in order; the first failure stops it and removes what
--- it left behind. `sync` waits for each keytool, else each is awaited by
--- callback and `done` runs on the main loop.
local function execute(built, sync, done)
  local index = 0
  local function finish(ok, err)
    if not ok then
      for _, path in ipairs(built.cleanup) do os.remove(path) end
    end
    done(ok, err)
  end
  local function step()
    index = index + 1
    local current = built.steps[index]
    if not current then return finish(true) end
    if current.op == "run" then
      local function check(result)
        if result.code ~= 0 then
          local said = vim.trim((result.stderr or "") .. " " .. (result.stdout or ""))
          return finish(false, ("keytool failed (exit %d): %s"):format(result.code, said))
        end
        step()
      end
      local on_exit = not sync and function(result) vim.schedule(function() check(result) end) end or nil
      local ok, process = pcall(vim.system, current.argv, { text = true, timeout = 60000 }, on_exit)
      if not ok then return finish(false, tostring(process)) end
      if sync then check(assert(process):wait()) end
      return
    end
    local ok, err = true, nil ---@type boolean|nil, string|nil
    if current.op == "copy" then
      ok, err = vim.uv.fs_copyfile(current.from, current.to)
      -- A JDK installed read-only (Nix, a package manager) copies read-only.
      if ok then vim.uv.fs_chmod(current.to, tonumber("644", 8)) end
    elseif current.op == "write" then
      local file
      file, err = io.open(current.path, "wb")
      ok = file ~= nil
      if file then
        file:write(current.text)
        file:close()
      end
    elseif current.op == "rename" then
      ok, err = vim.uv.fs_rename(current.from, current.to)
    elseif current.op == "remove" then
      os.remove(current.path)
    end
    if not ok then return finish(false, ("could not %s: %s"):format(current.op, tostring(err))) end
    step()
  end
  step()
end

--- Remove the project's stores that are neither current nor what `undo` would
--- return to: a new JDK leaves the old one behind otherwise, every time.
local function prune(root)
  local project = M.projects()[root] or { entries = {} }
  local keep = {}
  for _, entries in ipairs({ project.entries, project.previous or {} }) do
    local built = plan_for(root, entries)
    if built then keep[built.path] = true end
  end
  local prefix = vim.fs.basename(plan.prefix(M.dir(), require("ported.java.workspace").key(root)))
  for file, kind in vim.fs.dir(M.dir()) do
    local path = vim.fs.joinpath(M.dir(), file)
    if kind == "file" and file:sub(1, #prefix) == prefix and vim.endswith(file, plan.SUFFIX) and not keep[path] then
      os.remove(path)
    end
  end
end

--- The project's trust store, built when it is missing.
--- @param root string
--- @param sync boolean
--- @param done fun(path: string|nil, err: string|nil)
function M.store(root, sync, done)
  local project = M.projects()[root]
  local built, err = plan_for(root, project and project.entries or {})
  if not built then return done(nil, err) end
  if vim.uv.fs_stat(built.path) then return done(built.path) end
  vim.fn.mkdir(M.dir(), "p")
  execute(built, sync, function(ok, failure)
    if not ok then return done(nil, failure) end
    prune(root)
    done(built.path)
  end)
end

local function store_now(root)
  local path, err
  M.store(root, true, function(p, e) path, err = p, e end)
  return path, err
end

--- What a job started in `cwd` adds to its environment: nil for a project
--- with no certificates of its own, which is almost every project.
---
--- The store is built here if it is missing — after a JDK upgrade, or the
--- first run on another machine — because the job about to start would fail
--- without it. Otherwise this is a stat.
--- @param cwd string|nil
--- @return table<string, string>|nil
function M.env(cwd)
  local root = M.registered(cwd or vim.fn.getcwd())
  if not root then return nil end
  local path, err = store_now(root)
  if not path then
    warn_once("store:" .. root, ("%s runs without its certificates: %s"):format(name(root), err))
    return nil
  end
  local value, why = options.merge(vim.env.JAVA_TOOL_OPTIONS, path)
  if not value then
    if why == "own" then
      warn_once("own", "JAVA_TOOL_OPTIONS already names a trust store, so the projects' own are not applied")
    end
    return nil
  end
  M.injected[value] = true
  return { JAVA_TOOL_OPTIONS = value }
end

--- jdtls's configuration for a project with certificates: the server's own
--- JVM (where Maven resolves dependencies) through its launcher, and the
--- Gradle daemon it imports with through `java.import.gradle.jvmArguments`.
--- @param config table  nvim-jdtls's start configuration; returned changed
--- @return table
function M.jdtls(config)
  local root = config.root_dir and M.registered(config.root_dir)
  if not root then return config end
  local path, err = store_now(root)
  if not path then
    warn_once("store:" .. root, ("jdtls starts without %s's certificates: %s"):format(name(root), err))
    return config
  end
  if type(config.cmd) == "table" then
    -- An earlier store's arguments go: attaching again after a rebuild
    -- must name the new store, once.
    local cmd = vim.tbl_filter(function(arg) return not arg:find("-Djavax.net.ssl.trustStore", 1, true) end, config.cmd)
    vim.list_extend(cmd, options.jvm_args(path))
    config.cmd = cmd
  end
  local function gradle(settings)
    settings = settings or {}
    local import = vim.tbl_get(settings, "java", "import", "gradle") or {}
    local existing = import.jvmArguments
    if type(existing) == "string" and existing:find("-Djavax.net.ssl.trustStore=", 1, true) then return settings end
    local flags = table.concat(options.flags(path), " ")
    local value = type(existing) == "string" and existing ~= "" and (existing .. " " .. flags) or flags
    return vim.tbl_deep_extend("force", settings, { java = { import = { gradle = { jvmArguments = value } } } })
  end
  config.settings = gradle(config.settings)
  config.init_options = config.init_options or {}
  config.init_options.settings = gradle(config.init_options.settings)
  return config
end

-- ---------------------------------------------------------------------------
-- Commands
-- ---------------------------------------------------------------------------

local function current_root()
  local file = vim.api.nvim_buf_get_name(0)
  return M.root(file ~= "" and vim.bo.buftype == "" and file or nil)
end

local function parse(der)
  local cert, err = require("ported.cacert.x509").parse(der)
  if not cert then return nil, err end
  cert.pem = require("ported.cacert.pem").encode(der)
  return cert
end

--- The certificates in a file: PEM, or a single DER certificate.
--- @return table[]|nil certs, string|nil error
function M.read(path)
  local text = uf.bytes(path)
  if not text then return nil, "cannot read " .. path end
  local ders = require("ported.cacert.pem").decode(text) or {}
  if #ders == 0 and text:byte(1) == 0x30 then ders = { text } end
  if #ders == 0 then return nil, "no certificates in " .. path end
  local certs = {}
  for index, der in ipairs(ders) do
    local cert, err = parse(der)
    if not cert then return nil, ("%s, certificate %d: %s"):format(path, index, err) end
    certs[#certs + 1] = cert
  end
  return certs
end

local NOTES = {
  leaf = " — the server's own certificate, which must be trusted again when the server renews it",
  ["self-signed"] = " — self-signed",
}

--- Ask, one certificate at a time; `done` gets the ones trusted.
local function confirm(items, root, done)
  local report_ = require("ported.cacert.report")
  local accepted, index = {}, 0
  local function ask()
    index = index + 1
    local item = items[index]
    if not item then return done(accepted) end
    local cert = item.cert
    local expired = cert.not_after < os.time() and " (EXPIRED)" or ""
    local prompt = ("Trust %s for %s? SHA-256 %s… expires %s%s%s"):format(
      cert.subject ~= "" and cert.subject or "(no subject)", name(root),
      report_.colon(cert.fingerprint:sub(1, 32)), report_.date(cert.not_after), expired, NOTES[item.kind] or "")
    vim.ui.select({ "Trust", "Don't trust" }, { prompt = prompt, kind = "java_certs" }, function(choice)
      if choice == "Trust" then accepted[#accepted + 1] = cert end
      ask()
    end)
  end
  ask()
end

local function rebuild(root, what)
  M.store(root, false, function(path, err)
    if not path then
      if (M.projects()[root] or { entries = {} }).entries[1] then report(("%s: %s"):format(name(root), err)) end
      return
    end
    report(("%s: %s; the trust store is ready for the next run (restart jdtls with :JdtRestart)")
      :format(name(root), what), vim.log.levels.INFO)
  end)
end

local function change(root, entries, what)
  local projects = vim.tbl_extend("force", {}, M.projects())
  local before = projects[root] and projects[root].entries or {}
  projects[root] = { entries = entries, previous = before }
  save(projects)
  if #entries == 0 then
    prune(root)
    return report(("%s: %s; it trusts only the JDK's roots now"):format(name(root), what), vim.log.levels.INFO)
  end
  rebuild(root, what)
end


--- Trust `certs` (already confirmed) for `root`.
function M.trust(root, certs, source)
  local entries = (M.projects()[root] or { entries = {} }).entries
  local added = 0
  for _, cert in ipairs(certs) do
    local ok
    entries, ok = registry.add(entries, cert, source)
    if ok then added = added + 1 end
  end
  if added == 0 then
    return report(("%s already trusts %s"):format(name(root), #certs == 1 and "that certificate" or "those certificates"),
      vim.log.levels.INFO)
  end
  change(root, entries, plural(added, "certificate") .. " trusted")
end

function M.add(path, root)
  root = root or current_root()
  local certs, err = M.read(path)
  if not certs then return report(err) end
  local items = vim.tbl_map(function(cert)
    local _, kind = require("ported.java.certs.anchor").choose({ cert })
    return { cert = cert, kind = kind }
  end, certs)
  confirm(items, root, function(accepted)
    if #accepted > 0 then M.trust(root, accepted, path) end
  end)
end

--- `host`, `host:port`, or a URL; nil for anything that could be read as a flag.
--- @return string|nil host, string|nil port
function M.address(text)
  text = vim.trim(text or ""):gsub("^%a+://", ""):gsub("/.*$", "")
  local host, port = text:match("^([%w][%w%.%-]*):?(%d*)$")
  if not host then return nil end
  return host, port ~= "" and port or "443"
end

function M.fetch(target, root)
  root = root or current_root()
  local host, port = M.address(target)
  if not host then return report(("not a host: %q (expected host or host:port)"):format(target or "")) end
  local openssl = require("ported.cacert.openssl").executable()
  if not openssl then return report("openssl was not found, so the server's certificates cannot be fetched") end
  local address = host .. ":" .. port
  vim.system({ openssl, "s_client", "-connect", address, "-servername", host, "-showcerts" },
    { text = true, stdin = "", timeout = 15000 }, function(result)
      vim.schedule(function()
        local ders = require("ported.cacert.pem").decode(result.stdout or "") or {}
        if #ders == 0 then
          local said = said_last(result.stderr)
          return report(("%s sent no certificates%s"):format(address, said ~= "" and (": " .. said) or ""))
        end
        local chain = {}
        for _, der in ipairs(ders) do
          local cert = parse(der)
          if cert then chain[#chain + 1] = cert end
        end
        local cert, kind = require("ported.java.certs.anchor").choose(chain)
        if not cert then return report(kind) end
        confirm({ { cert = cert, kind = kind } }, root, function(accepted)
          if #accepted > 0 then M.trust(root, accepted, address) end
        end)
      end)
    end)
end

function M.remove(fingerprint, root)
  root = root or current_root()
  local entries = (M.projects()[root] or { entries = {} }).entries
  local rest, removed = registry.remove(entries, fingerprint)
  if not removed then return report("that certificate is not trusted for " .. name(root)) end
  vim.ui.select({ "Remove", "Keep" }, {
    prompt = ("Stop trusting %s for %s? (:JavaCerts undo brings it back)"):format(removed.subject, name(root)),
    kind = "java_certs",
  }, function(choice)
    if choice == "Remove" then change(root, rest, "removed " .. removed.alias) end
  end)
end

function M.undo(root)
  root = root or current_root()
  local project = M.projects()[root]
  if not (project and project.previous) then return report("nothing to undo for " .. name(root), vim.log.levels.INFO) end
  change(root, project.previous, "undone")
end

local function items(root)
  local now = os.time()
  return vim.tbl_map(function(entry)
    local expired = (entry.not_after or math.huge) < now
    return {
      label = entry.subject ~= "" and entry.subject or entry.alias,
      detail = ("%s · %s · %s %s"):format(entry.alias, entry.fingerprint:sub(1, 16),
        expired and "expired" or "expires", require("ported.cacert.report").date(entry.not_after or 0)),
      detail_group = expired and "UiWarning" or nil,
      entry = entry,
    }
  end, (M.projects()[root] or { entries = {} }).entries)
end

function M.list(root)
  root = root or current_root()
  local list = items(root)
  if #list == 0 then
    return report(("%s trusts only the JDK's roots. :JavaCerts add {file} or :JavaCerts fetch {host}"):format(name(root)),
      vim.log.levels.INFO)
  end
  require("ported.ui.picker").open(list, {
    name = "JavaCerts",
    title = require("ported.ui.title")("java certificates", name(root)),
    empty = "no certificates",
    on_select = function(item)
      local cert = parse(require("ported.cacert.pem").decode(item.entry.pem)[1])
      if not cert then return end
      local width = math.max(56, math.min(84, math.floor(vim.o.columns * 0.9) - 4))
      require("ported.ui.window").panel(
        require("ported.cacert.report").detail_rows(require("ported.cacert.trust").new({ cert }), cert, os.time(), width),
        { name = "JavaCert", title = require("ported.ui.title")("certificate"), filetype = "cacert", cursorline = false })
    end,
    actions = {
      d = function(item) M.remove(item.entry.fingerprint, root) end,
    },
  })
end

function M.show_env(root)
  root = root or current_root()
  local registered = M.registered(root)
  if not registered then return report(name(root) .. " has no certificates of its own", vim.log.levels.INFO) end
  local environment = M.env(registered)
  if environment then
    report(("export JAVA_TOOL_OPTIONS=%q"):format(environment.JAVA_TOOL_OPTIONS), vim.log.levels.INFO)
  end
end

--- What can be done to `root`'s certificates, as the `;jc` menu offers it:
--- adding always, the rest only once there is something to act on.
--- @return { id: string, label: string }[]
local function menu_choices(root)
  local project = M.projects()[root] or { entries = {} }
  local count = #project.entries
  local choices = {}
  local function offer(id, label) choices[#choices + 1] = { id = id, label = label } end
  if count > 0 then offer("list", ("list the %s"):format(plural(count, "trusted certificate"))) end
  offer("add", "add certificates from a file (PEM or DER)…")
  offer("fetch", "fetch and trust the CA a server presents…")
  if count > 0 then offer("remove", "stop trusting a certificate…") end
  if project.previous then offer("undo", "undo the last change") end
  if count > 0 then
    offer("rebuild", "rebuild the trust store from the JDK's cacerts")
    offer("env", "show the JAVA_TOOL_OPTIONS line, for a terminal")
  end
  return choices
end

local remove_one

--- `;jc`: the project's certificates and everything `:JavaCerts` does, as a menu.
function M.menu(root)
  root = root or current_root()
  local actions = {
    list = function() M.list(root) end,
    add = function()
      vim.ui.input({ prompt = "Certificate file: ", completion = "file" }, function(path)
        if path and vim.trim(path) ~= "" then M.add(vim.fn.expand(vim.trim(path)), root) end
      end)
    end,
    fetch = function()
      vim.ui.input({ prompt = "Trust the CA of host[:port]: " }, function(target)
        if target and vim.trim(target) ~= "" then M.fetch(vim.trim(target), root) end
      end)
    end,
    remove = function() remove_one(root) end,
    undo = function() M.undo(root) end,
    rebuild = function() M.rebuild(root) end,
    env = function() M.show_env(root) end,
  }
  vim.ui.select(menu_choices(root), {
    prompt = "Java certificates for " .. name(root),
    kind = "java_certs",
    format_item = function(choice) return choice.label end,
  }, function(choice)
    if choice then actions[choice.id]() end
  end)
end

remove_one = function(root)
  local list = items(root)
  if #list == 0 then return M.list(root) end
  vim.ui.select(list, { prompt = "Stop trusting", format_item = function(item) return item.label end },
    function(item) if item then M.remove(item.entry.fingerprint, root) end end)
end

function M.rebuild(root)
  root = root or current_root()
  local built = plan_for(root, (M.projects()[root] or { entries = {} }).entries)
  if built then os.remove(built.path) end
  rebuild(root, "rebuilt")
end

local SUBCOMMANDS = {
  list = function() M.list() end,
  add = function(arg)
    if not arg then return report(":JavaCerts add {file}") end
    M.add(vim.fn.expand(arg))
  end,
  fetch = function(arg)
    if not arg then return report(":JavaCerts fetch {host[:port]}") end
    M.fetch(arg)
  end,
  remove = function() remove_one(current_root()) end,
  undo = function() M.undo() end,
  rebuild = function() M.rebuild() end,
  env = function() M.show_env() end,
  menu = function() M.menu() end,
}

function M.setup()
  require("ported.core.keys").set("n", "<leader>jC", function() M.menu() end, { desc = "Java: Certificates (cacerts)" })
  require("ported.core.command").register({
    {
      name = "JavaCerts",
      callback = function(args)
        local sub = SUBCOMMANDS[args.fargs[1] or "list"]
        if not sub then return report(("unknown subcommand %q"):format(args.fargs[1])) end
        sub(args.fargs[2])
      end,
      opts = {
        nargs = "*",
        force = true,
        desc = "The certificates this Java project trusts beyond the JDK's",
        complete = function(lead, line)
          local words = vim.split(line, "%s+", { trimempty = false })
          if #words <= 2 then
            return vim.tbl_filter(function(s) return vim.startswith(s, lead) end, vim.tbl_keys(SUBCOMMANDS))
          end
          if words[2] == "add" then return vim.fn.getcompletion(lead, "file") end
          return {}
        end,
      },
    },
  })
end

return M
