-- =============================================================================
--  lua/utils/java.lua  ·  JDK, Mason JDT.LS, Lombok, and DAP bundle helpers
-- =============================================================================

local M = {}

local uv = vim.uv

M.ROOT_MARKERS = {
  "mvnw",
  "mvnw.cmd",
  "gradlew",
  "gradlew.bat",
  "pom.xml",
  "build.gradle",
  "build.gradle.kts",
  "settings.gradle",
  "settings.gradle.kts",
  ".git",
}

local SUPPORTED_EE_VERSIONS = {
  [8] = "JavaSE-1.8",
  [11] = "JavaSE-11",
  [17] = "JavaSE-17",
  [21] = "JavaSE-21",
  [22] = "JavaSE-22",
  [23] = "JavaSE-23",
  [24] = "JavaSE-24",
  [25] = "JavaSE-25",
  [26] = "JavaSE-26",
  [27] = "JavaSE-27",
}

local EXCLUDED_TEST_JARS = {
  ["com.microsoft.java.test.runner-jar-with-dependencies.jar"] = true,
  ["jacocoagent.jar"] = true,
}

local SPRING_BOOT_BUNDLE_JARS = {
  ["io.projectreactor.reactor-core.jar"] = true,
  ["org.reactivestreams.reactive-streams.jar"] = true,
  ["jdt-ls-commons.jar"] = true,
  ["jdt-ls-extension.jar"] = true,
  ["sts-gradle-tooling.jar"] = true,
}

local cached_jdks = nil

local function is_dir(path)
  if not path or path == "" then
    return false
  end
  local stat = uv.fs_stat(path)
  return stat ~= nil and stat.type == "directory"
end

local function is_file(path)
  if not path or path == "" then
    return false
  end
  local stat = uv.fs_stat(path)
  return stat ~= nil and stat.type == "file"
end

local function is_windows()
  return uv.os_uname().sysname:lower():find("windows", 1, true) ~= nil
end

local function java_exe_name()
  return is_windows() and "java.exe" or "java"
end

---Parse a major JDK version integer from a directory name or release file.
---@param home string
---@return integer|nil
local function parse_jdk_major(home)
  local release_file = vim.fs.joinpath(home, "release")
  if is_file(release_file) then
    local ok, lines = pcall(vim.fn.readfile, release_file, "", 20)
    if ok and type(lines) == "table" then
      for _, line in ipairs(lines) do
        local ver = line:match('^JAVA_VERSION="([^"]+)"')
        if ver then
          local major = ver:match("^1%.(%d+)") or ver:match("^(%d+)")
          if major then
            return tonumber(major)
          end
        end
      end
    end
  end

  local base = vim.fs.basename(home)
  local major = base:match("^jdk%-1%.(%d+)") or base:match("jdk%-?(%d+)") or base:match("^(%d+)%.")
  return major and tonumber(major) or nil
end

---Return the OS-specific jdtls config folder name.
---@return string
function M.get_config_dir_name()
  local sysname = uv.os_uname().sysname:lower()
  if sysname:find("windows", 1, true) then
    return "config_win"
  elseif sysname:find("darwin", 1, true) then
    return "config_mac"
  end
  return "config_linux"
end

---Scan standard Windows/Unix JDK locations and return discovered JDK entries.
---@param force_refresh? boolean
---@return table[] entries `{ major = integer|nil, name = string|nil, path = string, java_bin = string }`
function M.detect_jdks(force_refresh)
  if cached_jdks and not force_refresh then
    return cached_jdks
  end

  local seen = {}
  local entries = {}
  local exe = java_exe_name()

  local function add_home(raw_path)
    if not raw_path or raw_path == "" then
      return
    end
    local resolved = uv.fs_realpath(raw_path) or raw_path
    local home = vim.fs.normalize(resolved)
    if seen[home:lower()] or not is_dir(home) then
      return
    end

    local bin = vim.fs.joinpath(home, "bin", exe)
    if not is_file(bin) then
      return
    end

    seen[home:lower()] = true
    local major = parse_jdk_major(home)
    entries[#entries + 1] = {
      major = major,
      name = major and SUPPORTED_EE_VERSIONS[major] or nil,
      path = home,
      java_bin = bin,
    }
  end

  local function scan_glob(pattern)
    local matches = vim.fn.glob(pattern, false, true)
    if type(matches) == "table" then
      for _, match in ipairs(matches) do
        add_home(match)
      end
    end
  end

  if vim.env.JDTLS_JAVA_HOME then
    add_home(vim.env.JDTLS_JAVA_HOME)
  end
  if vim.env.JAVA_HOME then
    add_home(vim.env.JAVA_HOME)
  end

  if is_windows() then
    local pf = vim.env.ProgramFiles or "C:/Program Files"
    local local_app = vim.env.LOCALAPPDATA or ""
    local user_profile = vim.env.USERPROFILE or ""

    scan_glob(vim.fs.joinpath(pf, "Java", "*"))
    scan_glob(vim.fs.joinpath(pf, "Eclipse Adoptium", "*"))
    scan_glob(vim.fs.joinpath(pf, "Microsoft", "jdk-*"))
    scan_glob(vim.fs.joinpath(pf, "Zulu", "*"))
    scan_glob(vim.fs.joinpath(pf, "Amazon Corretto", "*"))

    if local_app ~= "" then
      scan_glob(vim.fs.joinpath(local_app, "mise", "installs", "java", "*"))
    end
    if user_profile ~= "" then
      scan_glob(vim.fs.joinpath(user_profile, ".jdks", "*"))
      scan_glob(vim.fs.joinpath(user_profile, "scoop", "apps", "*jdk*", "current"))
      scan_glob(vim.fs.joinpath(user_profile, "scoop", "apps", "temurin*", "current"))
    end
  else
    scan_glob("/usr/lib/jvm/*")
    scan_glob("/Library/Java/JavaVirtualMachines/*/Contents/Home")
    if vim.env.HOME then
      scan_glob(vim.fs.joinpath(vim.env.HOME, ".sdkman", "candidates", "java", "*"))
      scan_glob(vim.fs.joinpath(vim.env.HOME, ".local", "share", "mise", "installs", "java", "*"))
    end
  end

  table.sort(entries, function(a, b)
    return (a.major or 0) > (b.major or 0)
  end)

  cached_jdks = entries
  return entries
end

---Choose the best Java executable for launching eclipse.jdt.ls (modern jdtls requires JDK >= 25; older >= 21).
---@return string java_bin
function M.select_jdtls_java()
  if vim.env.JDTLS_JAVA_HOME then
    local explicit = vim.fs.joinpath(vim.fs.normalize(vim.env.JDTLS_JAVA_HOME), "bin", java_exe_name())
    if is_file(explicit) then
      return explicit
    end
  end

  local jdks = M.detect_jdks()

  -- Modern eclipse.jdt.ls (>= 1.54+) requires JavaSE-25+ (osgi.ee=JavaSE/25).
  -- Prefer the newest JDK >= 25 (jdks are sorted descending by major), then >= 21.
  for _, jdk in ipairs(jdks) do
    if jdk.major and jdk.major >= 25 then
      return jdk.java_bin
    end
  end

  for _, jdk in ipairs(jdks) do
    if jdk.major and jdk.major >= 21 then
      return jdk.java_bin
    end
  end

  return "java"
end

---Build the `settings.java.configuration.runtimes` list from discovered JDKs.
---@return table[]
function M.get_runtimes()
  local jdks = M.detect_jdks()
  local runtimes = {}
  local seen_names = {}
  local default_assigned = false

  for _, jdk in ipairs(jdks) do
    if jdk.name and not seen_names[jdk.name] then
      seen_names[jdk.name] = true
      local entry = {
        name = jdk.name,
        path = jdk.path,
      }
      if not default_assigned then
        entry.default = true
        default_assigned = true
      end
      runtimes[#runtimes + 1] = entry
    end
  end

  return runtimes
end

---Resolve Mason package directory (prefers mason-registry, falls back to stdpath("data")).
---@param pkg_name string
---@return string|nil
function M.get_mason_pkg_dir(pkg_name)
  local fallback = vim.fs.normalize(vim.fs.joinpath(vim.fn.stdpath("data"), "mason", "packages", pkg_name))
  if is_dir(fallback) then
    return fallback
  end

  local ok_reg, registry = pcall(require, "mason-registry")
  if ok_reg and registry then
    local ok_pkg, pkg = pcall(registry.get_package, pkg_name)
    if ok_pkg and pkg and pkg:is_installed() then
      local install_path = pkg.get_install_path and pkg:get_install_path() or fallback
      if is_dir(install_path) then
        return vim.fs.normalize(install_path)
      end
    end
  end

  return nil
end

---Resolve Mason root directory (respects $MASON, falls back to stdpath("data")/mason).
---@return string
local function mason_root_dir()
  if vim.env.MASON and vim.env.MASON ~= "" and is_dir(vim.env.MASON) then
    return vim.fs.normalize(vim.env.MASON)
  end
  return vim.fs.normalize(vim.fs.joinpath(vim.fn.stdpath("data"), "mason"))
end

---Resolve Mason paths for vscode-spring-boot-tools (language server + jdtls extension jars).
---@return { pkg_dir: string|nil, ls_path: string|nil, bundles: string[] }
function M.get_spring_boot_paths()
  local mason_root = mason_root_dir()
  local pkg_dir = M.get_mason_pkg_dir("vscode-spring-boot-tools")
  local share_dir = vim.fs.joinpath(mason_root, "share", "vscode-spring-boot-tools")

  local ls_path = nil
  -- Prefer the package's extension/language-server jar because Spring Tools 2.x
  -- uses a thin exec jar whose MANIFEST Class-Path resolves relative `lib/*.jar`
  -- siblings that Mason's share/ copy omits.
  if pkg_dir then
    local jars = vim.fn.glob(
      vim.fs.joinpath(pkg_dir, "extension", "language-server", "spring-boot-language-server*.jar"),
      false,
      true
    )
    if type(jars) == "table" and jars[1] and jars[1] ~= "" then
      ls_path = vim.fs.normalize(jars[1])
    end
  end
  if not ls_path then
    local share_jar = vim.fs.joinpath(share_dir, "language-server.jar")
    if is_file(share_jar) then
      ls_path = vim.fs.normalize(share_jar)
    end
  end

  local bundles = {}
  local seen = {}
  local function collect_jars(dir)
    if not is_dir(dir) then
      return
    end
    local jars = vim.fn.glob(vim.fs.joinpath(dir, "*.jar"), false, true)
    if type(jars) ~= "table" then
      return
    end
    for _, jar in ipairs(jars) do
      local norm = vim.fs.normalize(jar)
      local fname = vim.fs.basename(norm)
      if SPRING_BOOT_BUNDLE_JARS[fname] and not seen[norm] then
        seen[norm] = true
        bundles[#bundles + 1] = norm
      end
    end
  end

  collect_jars(vim.fs.joinpath(share_dir, "jdtls"))
  if #bundles == 0 then
    collect_jars(vim.fs.joinpath(share_dir, "jars"))
  end
  if #bundles == 0 and pkg_dir then
    collect_jars(vim.fs.joinpath(pkg_dir, "extension", "jars"))
  end

  return {
    pkg_dir = pkg_dir,
    ls_path = ls_path,
    bundles = bundles,
  }
end

---Whether `filename` is a Spring Boot application/bootstrap config file (.yml/.yaml/.properties).
---@param filename string|nil
---@return boolean
function M.is_spring_boot_config_file(filename)
  if not filename or filename == "" then
    return false
  end
  local name = vim.fs.basename(filename)
  return name:match("^application.*%.ya?ml$") ~= nil
    or name:match("^bootstrap.*%.ya?ml$") ~= nil
    or name:match("^application.*%.properties$") ~= nil
    or name:match("^bootstrap.*%.properties$") ~= nil
end

---Collect Mason paths for jdtls, lombok, java-debug-adapter, java-test, and Spring Boot extensions.
---@return table
function M.get_jdtls_paths()
  local jdtls_dir = M.get_mason_pkg_dir("jdtls")
  local debug_dir = M.get_mason_pkg_dir("java-debug-adapter")
  local test_dir = M.get_mason_pkg_dir("java-test")
  local spring_boot = M.get_spring_boot_paths()

  local launcher_jar = nil
  local config_dir = nil
  local lombok_jar = nil

  if jdtls_dir then
    local launchers = vim.fn.glob(vim.fs.joinpath(jdtls_dir, "plugins", "org.eclipse.equinox.launcher_*.jar"), false, true)
    if type(launchers) == "table" and launchers[1] and launchers[1] ~= "" then
      launcher_jar = vim.fs.normalize(launchers[1])
    end

    local cfg = vim.fs.joinpath(jdtls_dir, M.get_config_dir_name())
    if is_dir(cfg) then
      config_dir = vim.fs.normalize(cfg)
    end

    local lombok = vim.fs.joinpath(jdtls_dir, "lombok.jar")
    if is_file(lombok) then
      lombok_jar = vim.fs.normalize(lombok)
    end
  end

  local bundles = {}
  local seen_bundles = {}

  -- java-test ships jars jdtls may have itself, such as org.objectweb.asm. The
  -- same version twice makes jdtls report that its extensions failed to load.
  local own_jars = {}
  if jdtls_dir then
    -- vim.fs.dir only reads the names: vim.fn.glob looks at each of the ~200
    -- files, for 160 ms.
    for name in vim.fs.dir(vim.fs.joinpath(jdtls_dir, "plugins")) do
      own_jars[name] = true
    end
  end

  local function add_bundle(jar)
    if not jar or jar == "" then
      return
    end
    local norm = vim.fs.normalize(jar)
    local fname = vim.fs.basename(norm)
    if EXCLUDED_TEST_JARS[fname] or own_jars[fname] or seen_bundles[norm] then
      return
    end
    seen_bundles[norm] = true
    bundles[#bundles + 1] = norm
  end

  if debug_dir then
    local debug_jars = vim.fn.glob(
      vim.fs.joinpath(debug_dir, "extension", "server", "com.microsoft.java.debug.plugin-*.jar"),
      false,
      true
    )
    for _, jar in ipairs(debug_jars) do
      add_bundle(jar)
    end
  end

  if test_dir then
    local server_dir = vim.fs.joinpath(test_dir, "extension", "server")
    local test_jars = {}
    for name in vim.fs.dir(server_dir) do
      if name:match("%.jar$") then
        test_jars[#test_jars + 1] = name
      end
    end
    table.sort(test_jars)
    for _, name in ipairs(test_jars) do
      add_bundle(vim.fs.joinpath(server_dir, name))
    end
  end

  for _, jar in ipairs(spring_boot.bundles) do
    add_bundle(jar)
  end

  return {
    jdtls_dir = jdtls_dir,
    launcher_jar = launcher_jar,
    config_dir = config_dir,
    lombok_jar = lombok_jar,
    bundles = bundles,
    has_debug = debug_dir ~= nil,
    has_test = test_dir ~= nil,
    has_spring_boot = spring_boot.ls_path ~= nil and #spring_boot.bundles > 0,
  }
end

---Resolve Java project root directory for a buffer (prefers java.project.build_root, falls back to ROOT_MARKERS, buffer dir, or cwd).
---@param bufnr? integer
---@return string
function M.find_root(bufnr)
  bufnr = bufnr or 0
  local bufname = vim.api.nvim_buf_get_name(bufnr)
  if bufname ~= "" then
    local ok_proj, java_project = pcall(require, "ported.java.project")
    if ok_proj and type(java_project.build_root) == "function" then
      local ok_root, broot = pcall(java_project.build_root, bufname, java_project.DISK)
      if ok_root and broot and broot ~= "" then
        return vim.fs.normalize(broot)
      end
    end
  end
  local root = vim.fs.root(bufnr, M.ROOT_MARKERS)
  if root and root ~= "" then
    return vim.fs.normalize(root)
  end
  if bufname ~= "" then
    return vim.fs.normalize(vim.fs.dirname(bufname))
  end
  return vim.fs.normalize(vim.fn.getcwd())
end

---Return a collision-free jdtls workspace directory for `root_dir`.
---@param root_dir string
---@return string
function M.workspace_dir(root_dir)
  local norm_root = vim.fs.normalize(root_dir)
  local project_name = vim.fs.basename(norm_root):gsub("[^%w._-]", "_")
  local hash = vim.fn.sha256(norm_root):sub(1, 8)
  return vim.fs.normalize(vim.fs.joinpath(vim.fn.stdpath("data"), "jdtls-workspace", project_name .. "-" .. hash))
end

return M
