-- =============================================================================
--  lua/config/lsp/servers/jdtls.lua  ·  Eclipse JDT.LS configuration builder
--
--  Merged with source java/* improvements:
--    - java.jvm GC/memory/stdio-safety flags (direct -XX/-D/-Xlog args)
--    - java.configuration versioned OSGi cache dir + exit-13 auto-recovery
--    - java.import.generatesMetadataFilesAtProjectRoot = false
--    - workspace.fileOperations rename capabilities
--    - java.gradle local distribution fallback (wrapper-less projects)
--    - java.project.detect + java.runtime project compiler settings
--    - java.wrapper hash installation
--    - java.certs private CA trust store injection
--    - java.toolchain project JDK / mise pin integration
--    - spring_tools extension bundles + classpath bridge handler
--    - java.client_commands + java.task_tags diagnostic filter
-- =============================================================================

local java_utils = require("utils.java")

local M = {}

M.root_markers = java_utils.ROOT_MARKERS

M.settings = {
  java = {
    eclipse = {
      downloadSources = true,
    },
    maven = {
      downloadSources = true,
    },
    import = {
      generatesMetadataFilesAtProjectRoot = false,
    },
    configuration = {
      updateBuildConfiguration = "interactive",
      runtimes = java_utils.get_runtimes(),
    },
    implementationsCodeLens = {
      enabled = true,
    },
    referencesCodeLens = {
      enabled = true,
    },
    references = {
      includeDecompiledSources = true,
    },
    inlayHints = {
      parameterNames = {
        enabled = "all",
      },
    },
    signatureHelp = {
      enabled = true,
    },
    contentProvider = {
      preferred = "fernflower",
    },
    format = {
      enabled = true,
    },
    completion = {
      favoriteStaticMembers = {
        "org.junit.Assert.*",
        "org.junit.Assume.*",
        "org.junit.jupiter.api.Assertions.*",
        "org.junit.jupiter.api.Assumptions.*",
        "org.junit.jupiter.api.DynamicContainer.*",
        "org.junit.jupiter.api.DynamicTest.*",
        "org.assertj.core.api.Assertions.*",
        "org.hamcrest.MatcherAssert.assertThat",
        "org.hamcrest.Matchers.*",
        "org.mockito.Mockito.*",
        "org.mockito.ArgumentMatchers.*",
        "org.mockito.Answers.*",
        "java.util.Objects.requireNonNull",
        "java.util.Objects.requireNonNullElse",
        "java.util.stream.Collectors.*",
      },
      filteredTypes = {
        "com.sun.*",
        "io.micrometer.shaded.*",
        "java.awt.*",
        "jdk.*",
        "sun.*",
      },
      importOrder = {
        "java",
        "javax",
        "jakarta",
        "org",
        "com",
      },
    },
    sources = {
      organizeImports = {
        starThreshold = 9999,
        staticStarThreshold = 9999,
      },
    },
    codeGeneration = {
      toString = {
        template = "${object.className}{${member.name()}=${member.value}, ${otherMembers}}",
      },
      hashCodeEquals = {
        useJava7Objects = true,
      },
      useBlocks = true,
      generateComments = true,
    },
  },
}

local cleared_config_areas = {}

local GRADLE_FILES = { "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts" }

---@param root_dir string
local function detect_local_gradle_home(root_dir)
  -- Looking for a gradle that is not there walks the whole PATH (80 ms).
  local uses_gradle = vim.iter(GRADLE_FILES):any(function(name)
    return vim.uv.fs_stat(vim.fs.joinpath(root_dir, name)) ~= nil
  end)
  if not uses_gradle then
    return nil, nil
  end
  local ok_g, gradle = pcall(require, "ported.java.gradle")
  if not ok_g then
    return nil, nil
  end
  local exe = vim.fn.exepath("gradle")
  if exe == "" then
    return nil, gradle
  end
  local resolved = vim.uv.fs_realpath(exe) or exe
  local home = gradle.installation(resolved, function(dir)
    return #vim.fn.glob(vim.fs.joinpath(dir, "lib", "gradle-launcher-*.jar"), false, true) > 0
  end)
  return home, gradle
end

local function stamped_config_dir(paths, workspace_dir)
  local base_area = vim.fs.normalize(vim.fs.joinpath(vim.fn.stdpath("cache"), "jdtls", vim.fs.basename(workspace_dir), "config"))
  local ok_cfg, cfg_mod = pcall(require, "ported.java.configuration")
  if not ok_cfg then
    return paths.config_dir
  end
  local stamp = cfg_mod.stamp(paths.launcher_jar, function(dir)
    return vim.fn.glob(vim.fs.joinpath(dir, "plugins", "org.eclipse.equinox.launcher_*.jar"), false, true)
  end)
  if not stamp then
    return paths.config_dir
  end
  local stamped = cfg_mod.directory(base_area, stamp)
  -- Copy baseline OSGi config.ini into the versioned cache area on first use.
  if vim.fn.isdirectory(stamped) == 0 and paths.config_dir and vim.fn.isdirectory(paths.config_dir) == 1 then
    vim.fn.mkdir(stamped, "p")
    local src_ini = vim.fs.joinpath(paths.config_dir, "config.ini")
    local dst_ini = vim.fs.joinpath(stamped, "config.ini")
    if vim.fn.filereadable(src_ini) == 1 and vim.fn.filereadable(dst_ini) == 0 then
      local ok_r, lines = pcall(vim.fn.readfile, src_ini)
      if ok_r then
        pcall(vim.fn.writefile, lines, dst_ini)
      end
    end
  end
  return vim.fn.isdirectory(stamped) == 1 and stamped or paths.config_dir
end

local function recover_config_area(area)
  local ok_cfg, cfg_mod = pcall(require, "ported.java.configuration")
  if not ok_cfg then
    return
  end
  local cause
  if area then
    local logs = {}
    for _, path in ipairs(vim.fn.glob(vim.fs.joinpath(area, "*.log"), false, true)) do
      local stat = vim.uv.fs_stat(path)
      if stat then
        logs[#logs + 1] = { path = path, modified = stat.mtime.sec }
      end
    end
    local newest = cfg_mod.newest(logs)
    if newest then
      local ok_r, lines = pcall(vim.fn.readfile, newest)
      if ok_r then
        cause = cfg_mod.cause(table.concat(lines, "\n"))
      end
    end
  end
  cause = cause or "the Eclipse platform threw on the way up (exit 13)"

  if area and not cleared_config_areas[area] and cfg_mod.clearable(area, vim.fn.stdpath("cache")) then
    cleared_config_areas[area] = true
    vim.fn.delete(area, "rf")
    require("ported.errors").report("jdtls", cause .. " — cleared the configuration area and started again", vim.log.levels.WARN)
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "java" then
        vim.api.nvim_buf_call(buf, function()
          pcall(vim.api.nvim_exec_autocmds, "FileType", { pattern = "java" })
        end)
      end
    end
  else
    require("ported.errors").report("jdtls", cause, vim.log.levels.ERROR)
  end
end

local function build_capabilities(jdtls_mod)
  local ok_blink, blink = pcall(require, "blink.cmp")
  local caps = ok_blink and blink.get_lsp_capabilities(nil, true) or vim.lsp.protocol.make_client_capabilities()
  caps.textDocument = caps.textDocument or {}
  caps.textDocument.foldingRange = { dynamicRegistration = false, lineFoldingOnly = true }
  caps.workspace = vim.tbl_deep_extend("force", caps.workspace or {}, {
    fileOperations = { willRename = true, didRename = true },
  })

  local extended = vim.deepcopy(jdtls_mod and jdtls_mod.extendedClientCapabilities or {})
  extended.resolveAdditionalTextEditsSupport = true

  return caps, extended
end

local function append_jvm_args(cmd)
  local seen = {}
  for _, a in ipairs(cmd) do
    seen[a] = true
  end
  local ok_jvm, java_jvm = pcall(require, "ported.java.jvm")
  if ok_jvm and type(java_jvm.args) == "table" then
    for _, flag in ipairs(java_jvm.args) do
      if not seen[flag] then
        cmd[#cmd + 1] = flag
        seen[flag] = true
      end
    end
  end
end

---Build the nvim-jdtls configuration table for `bufnr`.
---@param opts? { bufnr?: integer, jdtls?: table }
---@return table|nil config
---@return string|nil err
function M.build_config(opts)
  opts = opts or {}
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local paths = java_utils.get_jdtls_paths()

  if not paths.launcher_jar or not paths.config_dir then
    return nil, "jdtls Mason package is not installed yet (run :MasonInstall jdtls)"
  end

  local root_dir = java_utils.find_root(bufnr)
  local workspace_dir = java_utils.workspace_dir(root_dir)
  vim.fn.mkdir(workspace_dir, "p")

  local config_area = stamped_config_dir(paths, workspace_dir)

  local cmd = {
    java_utils.select_jdtls_java(),
    "-Declipse.application=org.eclipse.jdt.ls.core.id1",
    "-Dosgi.bundles.defaultStartLevel=4",
    "-Declipse.product=org.eclipse.jdt.ls.core.product",
    "-Dlog.protocol=true",
    "-Dlog.level=ALL",
    -- maven-build-cache-extension looks for the .mvn folder of the project, and in
    -- jdtls's own Maven it throws when there is none: the project is not imported
    -- ("<artifactId> does not exist"). jdtls has no use for that cache. Builds in
    -- a terminal are not touched.
    "-Dmaven.build.cache.enabled=false",
    "-Xmx2g",
    "--add-modules=ALL-SYSTEM",
    "--add-opens",
    "java.base/java.util=ALL-UNNAMED",
    "--add-opens",
    "java.base/java.lang=ALL-UNNAMED",
  }

  -- Apply GC/memory/metadata/stdout-safety flags directly to the JVM command.
  append_jvm_args(cmd)

  if paths.lombok_jar then
    cmd[#cmd + 1] = "-javaagent:" .. paths.lombok_jar
  end

  vim.list_extend(cmd, {
    "-jar",
    paths.launcher_jar,
    "-configuration",
    config_area,
    "-data",
    workspace_dir,
  })

  local jdtls_mod = opts.jdtls
  if not jdtls_mod then
    local ok_jdtls, mod = pcall(require, "jdtls")
    if ok_jdtls then
      jdtls_mod = mod
    end
  end

  local caps, extended = build_capabilities(jdtls_mod)

  -- Refresh runtimes dynamically in case a new JDK was added during the session.
  local settings = vim.deepcopy(M.settings)
  settings.java.configuration.runtimes = java_utils.get_runtimes()

  -- Fallback Gradle home for wrapper-less projects.
  local gradle_home, gradle_mod = detect_local_gradle_home(root_dir)
  local gradle_settings = (gradle_home and gradle_mod) and gradle_mod.settings(gradle_home) or nil
  if gradle_settings then
    settings = vim.tbl_deep_extend("force", settings, gradle_settings)
  end

  -- Project-specific compiler runtime from pom.xml / build.gradle / mise.
  local ok_proj, java_project = pcall(require, "ported.java.project")
  local ok_rt, java_runtime = pcall(require, "ported.java.runtime")
  if ok_proj and ok_rt then
    local function read(path)
      if vim.fn.filereadable(path) ~= 1 then
        return nil
      end
      local ok_r, lines = pcall(vim.fn.readfile, path)
      return ok_r and table.concat(lines, "\n") or nil
    end
    local requirement = java_project.detect(root_dir, read)
    local selection = java_runtime.select(requirement, 25)
    local project_settings = java_runtime.project_settings(selection)
    if project_settings then
      settings = vim.tbl_deep_extend("force", settings, project_settings)
    end
  end

  local bundles = vim.deepcopy(paths.bundles or {})
  local init_options = {
    bundles = bundles,
    extendedClientCapabilities = extended,
    -- jdtls imports the project with what it is told here.  The same settings
    -- sent once it runs come too late for the import: libraries were taken in
    -- without their sources, and so without documentation.
    settings = settings,
  }

  local config = {
    cmd = cmd,
    root_dir = root_dir,
    capabilities = caps,
    settings = settings,
    init_options = init_options,
    flags = {
      allow_incremental_sync = true,
    },
    -- Neovim does not wait for servers when it quits, and on Windows they end
    -- with it: jdtls was cut off while saving its workspace, and the next start
    -- had to repair it. It takes about a second, and six were seen after such a
    -- repair; this is the most it may take, in ms.
    exit_timeout = 15000,
    handlers = {},
  }

  -- Trust/install project Gradle wrapper hash when using Gradle.
  local ok_wrap, java_wrapper = pcall(require, "ported.java.wrapper")
  if ok_wrap and jdtls_mod then
    pcall(java_wrapper.install, jdtls_mod, function()
      return gradle_home
    end)
  end

  -- Inject project private CA trust store for Maven/Gradle/jdtls.
  local ok_certs, java_certs = pcall(require, "ported.java.certs")
  if ok_certs then
    local ok_c, updated = pcall(java_certs.jdtls, config)
    if ok_c and type(updated) == "table" then
      config = updated
    end
  end

  -- Apply project JDK toolchain (mise pin / closest installed JDK).
  local ok_tc, java_toolchain = pcall(require, "ported.java.toolchain")
  if ok_tc then
    local ok_t, updated = pcall(java_toolchain.jdtls, config)
    if ok_t and type(updated) == "table" then
      config = updated
    end
  end

  -- Spring Boot Tools extension jars + classpath bridge.
  local ok_st, spring_tools = pcall(require, "ported.spring_tools")
  if ok_st then
    if spring_tools.is_spring(config.root_dir) then
      config.init_options = config.init_options or {}
      config.init_options.bundles = spring_tools.with_bundles(config.init_options.bundles)
    end
    config.handlers["workspace/executeClientCommand"] = spring_tools.client_command_handler()
  end

  -- Handle extra jdtls client commands nvim-jdtls does not implement.
  local ok_cc, client_commands = pcall(require, "ported.java.client_commands")
  if ok_cc then
    local ok_c, updated = pcall(client_commands.with, config)
    if ok_c and type(updated) == "table" then
      config = updated
    end
  end

  -- Filter duplicate TODO/FIXME/XXX compiler problems.
  local ok_tt, task_tags = pcall(require, "ported.java.task_tags")
  if ok_tt then
    config.handlers["textDocument/publishDiagnostics"] =
      task_tags.handler((config.handlers or {})["textDocument/publishDiagnostics"])
  end

  -- Started by nvim-jdtls, which does not know what vim.lsp.config("*") says.
  config.on_exit = require("utils.lsp_problems").on_exit

  -- Auto-recover from stale OSGi configuration area (exit 13).
  local ok_cfg, cfg_mod = pcall(require, "ported.java.configuration")
  if ok_cfg then
    local area = cfg_mod.area(config.cmd)
    local prev_exit = config.on_exit
    config.on_exit = function(code, signal, client_id)
      if prev_exit then
        pcall(prev_exit, code, signal, client_id)
      end
      if cfg_mod.recoverable(code) then
        vim.schedule(function()
          recover_config_area(area)
        end)
      end
    end
  end

  return config, nil
end

return M
