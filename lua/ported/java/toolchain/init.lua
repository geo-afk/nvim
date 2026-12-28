--- The JDK each Java project runs on, switched per project the way mise
--- switches a shell: by the project's own pin, else by what its build
--- declares (java.toolchain.choose has the order).
---
---   :JavaToolchain            which JDK this project gets, why, and jdtls's
---   :JavaToolchain install    install the JDK the project asks for, with mise
---
--- The editor's environment is the directory it was started in: open a Java 17
--- project from an editor started in a Java 25 one and every build ran on 25.
--- So each process started *for* a project is given that project's JDK —
--- runner jobs and terminals through `env` (java.environment), jdtls's
--- compiler and Gradle import through `jdtls` — while jdtls itself always runs
--- on the newest JDK installed, whatever the project pins (java.runtime).
---
--- Mise is asked with `mise ls --current --json java` in the project's
--- directory (about 10 ms), and the answer is kept until one of the files that
--- could change it does.
local choose = require("ported.java.toolchain.choose")
local said_last = require("ported.utils.shell").last_line

local M = {}

local cache = {}
local offered = {}

local function report(message, level)
  require("ported.errors").report("Java toolchain", message, level or vim.log.levels.WARN)
end

local warned = {}
local function warn_once(key, message)
  if warned[key] then return end
  warned[key] = true
  report(message)
end

local function home() return vim.uv.os_homedir() end

--- Mise's global configuration files: a pin from one of these is the
--- machine's default, not the project's choice.
--- @return string[]
function M.global_configs()
  return require("ported.utils.mise_paths").global_configs(vim.env, home(), vim.uv.fs_realpath)
end

-- Every file whose change could change the answer for a project.
local LOCAL = {
  "mise.toml", ".mise.toml", "mise.local.toml", ".mise.local.toml", ".tool-versions", ".java-version", ".sdkmanrc",
  ".mise/config.toml", ".config/mise.toml", ".config/mise/config.toml", "mise/config.toml",
}
local BUILD = { "pom.xml", "build.gradle", "build.gradle.kts", "gradle.properties" }

local function stamp_of(path)
  local stat = vim.uv.fs_stat(path)
  return stat and ("%d.%d"):format(stat.mtime.sec, stat.mtime.nsec) or "-"
end

local function stamp(root)
  local parts = { vim.env.MISE_JAVA_VERSION or "", stamp_of(require("ported.java.runtime").mise_installs()) }
  local dir = root
  while dir do
    for _, name in ipairs(LOCAL) do parts[#parts + 1] = stamp_of(vim.fs.joinpath(dir, name)) end
    local above = vim.fs.dirname(dir)
    if above == dir then break end
    dir = above
  end
  for _, path in ipairs(M.global_configs()) do parts[#parts + 1] = stamp_of(path) end
  for _, name in ipairs(BUILD) do parts[#parts + 1] = stamp_of(vim.fs.joinpath(root, name)) end
  return table.concat(parts, "|")
end

--- What mise pins for `root`, or nil (no mise, no java configured, or mise
--- could not answer — said once).
local MISE_PIN = { "ls", "--current", "--json", "java" }

--- What mise said about a root when M.prepare asked, until M.for_root uses it.
local answers = {}

local function mise_pin(root)
  local mise = vim.fn.exepath("mise")
  if mise == "" then return nil end
  local result = answers[root]
  answers[root] = nil
  if not result then
    local ok
    ok, result = pcall(function()
      return vim.system(vim.list_extend({ mise }, MISE_PIN), { cwd = root, text = true }):wait(5000)
    end)
    if not ok then return nil end
  end
  if result.code ~= 0 then
    local said = vim.trim(result.stderr or ""):match("[^\n]+") or ("exit " .. result.code)
    warn_once("mise:" .. root, ("mise could not say which Java %s uses: %s"):format(vim.fs.basename(root), said))
    return nil
  end
  return choose.pin(result.stdout)
end

--- The project a path belongs to: the top of its build, or nil outside one.
--- @param path string|nil
--- @return string|nil
function M.root(path)
  if not path or path == "" then path = vim.fn.getcwd() end
  local root = require("ported.java.project").build_root(vim.fs.normalize(path), require("ported.java.project").DISK)
  return root and (vim.uv.fs_realpath(root) or root) or nil
end

--- The JDKs on this machine (java.runtime's discovery, mise's installs too).
function M.candidates()
  return require("ported.java.runtime").select(nil, 21).candidates
end

--- The decision for a project, kept until a file it rests on changes.
--- @param root string
--- @return table|nil choice, table|nil problem
function M.for_root(root)
  local now = stamp(root)
  local known = cache[root]
  if known and known.stamp == now then return known.choice, known.problem end
  local requirement = require("ported.java.project").detect(root, function(path) return require("ported.utils.file").read(path) end)
  local choice, problem = choose.decide({
    pin = mise_pin(root),
    global = M.global_configs(),
    requirement = requirement,
    candidates = M.candidates(),
  })
  cache[root] = { stamp = now, choice = choice, problem = problem }
  return choice, problem
end

--- Call `done` once M.for_root(root) and M.jdtls can answer without waiting
--- for another program: mise is asked in the background here.
--- @param root string|nil  the project's directory
--- @param done fun()
function M.prepare(root, done)
  require("ported.java.runtime").prepare(function()
    root = root and M.root(root)
    local mise = root and vim.fn.exepath("mise") or ""
    if mise == "" or (cache[root] and cache[root].stamp == stamp(root)) then return done() end
    local ok = pcall(vim.system, vim.list_extend({ mise }, MISE_PIN), { cwd = root, text = true, timeout = 5000 }, function(result)
      vim.schedule(function()
        answers[root] = result
        done()
      end)
    end)
    if not ok then done() end
  end)
end

--- Forget every decision (after an install).
function M.reset()
  cache, answers = {}, {}
  require("ported.java.runtime").reset()
end

local function describe(problem, root)
  if problem.kind == "missing" then
    return ("%s asks for Java %s (%s), which is not installed. :JavaToolchain install installs it with mise")
      :format(vim.fs.basename(root), problem.requested, problem.source)
  end
  return ("jdtls needs Java %d or newer and this machine has %s. :JavaToolchain install installs temurin-25 with mise")
    :format(problem.need, #problem.have > 0 and table.concat(problem.have, ", ") or "none")
end

--- What a process started for the project at `cwd` is given: nil outside a
--- Java build, and nil when there is nothing to decide.
--- @param cwd string|nil
--- @param path string|nil  the PATH to start from (the editor's)
--- @return table<string, string>|nil
function M.env(cwd, path)
  local root = M.root(cwd)
  if not root then return nil end
  local choice, problem = M.for_root(root)
  if problem then warn_once("problem:" .. root .. problem.requested, describe(problem, root)) end
  if not choice then return nil end
  return choose.environment(choice, path or vim.env.PATH or "", M.candidates(), function(entry)
    return vim.uv.fs_realpath(entry) or entry
  end)
end

--- jdtls's configuration for its project: every JDK as a runtime with the
--- project's the default (what it compiles against), and the project's JDK
--- for the Gradle import, whose daemon must run on a Java its Gradle knows.
--- When no JDK can run jdtls at all, the reason is said and an install
--- offered, rather than leaving an exit code.
--- @param config table
--- @return table
function M.jdtls(config)
  local candidates = M.candidates()
  local server = choose.server_problem(candidates, 21)
  if server then M.offer(server, config.root_dir) end

  local root = config.root_dir and M.root(config.root_dir)
  if not root then return config end
  local choice, problem = M.for_root(root)
  if problem then M.offer(problem, root) end
  if not choice then return config end

  local by_major = {}
  for _, candidate in ipairs(candidates) do
    if candidate.home and (not by_major[candidate.major] or candidate.major == choice.major) then
      by_major[candidate.major] = candidate.home
    end
  end
  by_major[choice.major] = choice.home
  local majors = vim.tbl_keys(by_major)
  table.sort(majors)
  local runtimes = {}
  for _, major in ipairs(majors) do
    runtimes[#runtimes + 1] = { name = "JavaSE-" .. major, path = by_major[major], default = major == choice.major }
  end
  local settings = { java = { configuration = { runtimes = runtimes }, import = { gradle = { java = { home = choice.home } } } } }
  -- `force` replaces lists whole: the runtimes are this list, not a merge
  -- with java.runtime's (which knew only the JDKs this directory showed).
  config.settings = vim.tbl_deep_extend("force", config.settings or {}, settings)
  config.init_options = config.init_options or {}
  config.init_options.settings = vim.tbl_deep_extend("force", config.init_options.settings or {}, settings)
  return config
end

--- Say what is wrong, once per problem, and offer to fix it.
function M.offer(problem, root)
  local key = problem.kind .. ":" .. (problem.requested or problem.need or "") .. ":" .. tostring(root)
  if offered[key] then return end
  offered[key] = true
  local message = describe(problem, root or vim.fn.getcwd())
  if vim.fn.exepath("mise") == "" then
    return report((message:gsub(":JavaToolchain install installs.*$", "install one, then restart jdtls")))
  end
  vim.schedule(function()
    local target = problem.kind == "missing" and problem.requested or "temurin-25"
    vim.ui.select({ "Install java@" .. target .. " with mise", "Not now" },
      { prompt = message:gsub(" :JavaToolchain install.*$", ""), kind = "java_toolchain" },
      function(choice)
        if choice and choice:find("^Install") then M.install(target, root) end
      end)
  end)
end

--- `mise install java@<target>`, then everything that depended on what was
--- installed is asked again: the decisions, java.runtime's discovery, and the
--- Java buffers, whose FileType starts jdtls (as mason does after an install).
--- @param target string|nil  default: what the current project lacks
--- @param root string|nil
function M.install(target, root)
  root = root or M.root() or vim.fn.getcwd()
  if not target then
    local _, problem = M.for_root(root)
    local server = choose.server_problem(M.candidates(), 21)
    target = problem and problem.requested or (server and "temurin-25")
    if not target then return report(vim.fs.basename(root) .. " has every JDK it needs", vim.log.levels.INFO) end
  end
  local mise = vim.fn.exepath("mise")
  if mise == "" then return report("mise is not installed, so java@" .. target .. " cannot be installed from here") end
  report(("installing java@%s with mise…"):format(target), vim.log.levels.INFO)
  vim.system({ mise, "install", "java@" .. target }, { cwd = root, text = true }, function(result)
    vim.schedule(function()
      if result.code ~= 0 then
        local said = said_last(result.stderr)
        return report(("mise could not install java@%s: %s"):format(target, said))
      end
      M.reset()
      offered, warned = {}, {}
      report(("java@%s is installed"):format(target), vim.log.levels.INFO)
      for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(buffer) and vim.bo[buffer].filetype == "java" then
          vim.api.nvim_exec_autocmds("FileType", { buffer = buffer, modeline = false })
        end
      end
    end)
  end)
end

--- :JavaToolchain
function M.show(root)
  root = root or M.root(vim.api.nvim_buf_get_name(0) ~= "" and vim.api.nvim_buf_get_name(0) or nil)
  if not root then return report("not in a Java build (no pom.xml, build.gradle or settings.gradle above here)") end
  local choice, problem = M.for_root(root)
  local server = require("ported.java.runtime").best(25) or require("ported.java.runtime").best(21)
  local lines = { vim.fs.basename(root) .. ":" }
  if choice then
    lines[#lines + 1] = ("  Java %d  %s  (%s)"):format(choice.major, choice.home, choice.why)
  elseif problem then
    lines[#lines + 1] = "  " .. describe(problem, root)
  else
    lines[#lines + 1] = "  nothing decides; processes get the editor's own JAVA_HOME"
  end
  lines[#lines + 1] = "  jdtls runs on " .. (server or "nothing: no JDK 21 or newer is installed")
  report(table.concat(lines, "\n"), vim.log.levels.INFO)
end

function M.setup()
  require("ported.core.command").register({
    {
      name = "JavaToolchain",
      callback = function(args)
        if args.fargs[1] == "install" then return M.install(args.fargs[2]) end
        if args.fargs[1] and args.fargs[1] ~= "show" then return report(("unknown subcommand %q"):format(args.fargs[1])) end
        M.show()
      end,
      opts = {
        nargs = "*",
        force = true,
        desc = "The JDK this Java project runs on, and why",
        complete = function(lead) return vim.tbl_filter(function(s) return vim.startswith(s, lead) end, { "show", "install" }) end,
      },
    },
  })
end

return M
