-- =============================================================================
--  lua/config/lsp/servers/jdtls.lua  ·  Eclipse JDT.LS configuration builder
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

local function build_capabilities(jdtls_mod)
  local ok_blink, blink = pcall(require, "blink.cmp")
  local caps = ok_blink and blink.get_lsp_capabilities(nil, true) or vim.lsp.protocol.make_client_capabilities()
  caps.textDocument = caps.textDocument or {}
  caps.textDocument.foldingRange = { dynamicRegistration = false, lineFoldingOnly = true }

  local extended = vim.deepcopy(jdtls_mod and jdtls_mod.extendedClientCapabilities or {})
  extended.resolveAdditionalTextEditsSupport = true

  return caps, extended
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

  local cmd = {
    java_utils.select_jdtls_java(),
    "-Declipse.application=org.eclipse.jdt.ls.core.id1",
    "-Dosgi.bundles.defaultStartLevel=4",
    "-Declipse.product=org.eclipse.jdt.ls.core.product",
    "-Dlog.protocol=true",
    "-Dlog.level=ALL",
    "-Xmx2g",
    "--add-modules=ALL-SYSTEM",
    "--add-opens",
    "java.base/java.util=ALL-UNNAMED",
    "--add-opens",
    "java.base/java.lang=ALL-UNNAMED",
  }

  if paths.lombok_jar then
    cmd[#cmd + 1] = "-javaagent:" .. paths.lombok_jar
  end

  vim.list_extend(cmd, {
    "-jar",
    paths.launcher_jar,
    "-configuration",
    paths.config_dir,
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

  return {
    cmd = cmd,
    root_dir = root_dir,
    capabilities = caps,
    settings = settings,
    init_options = {
      bundles = paths.bundles,
      extendedClientCapabilities = extended,
    },
    flags = {
      allow_incremental_sync = true,
    },
  }, nil
end

return M
