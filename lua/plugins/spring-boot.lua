-- =============================================================================
--  lua/plugins/spring-boot.lua  ·  Spring Boot Language Server + JDT.LS bridge
--
--  Provides project-aware completion, hover, validation, and go-to-definition
--  for application*.yml / application*.properties / bootstrap* config files
--  (including Spring dependencies and custom @ConfigurationProperties), plus
--  Spring bean/endpoint symbol search (:SpringBoot / <leader>js).
-- =============================================================================

vim.pack.add({
  { src = "https://github.com/JavaHello/spring-boot.nvim" },
})

local ok_sb, spring_boot = pcall(require, "spring_boot")
if not ok_sb then
  vim.notify("[spring-boot] spring-boot.nvim not loaded – run :PackUpdate and restart.", vim.log.levels.WARN)
  return
end

local java_utils = require("utils.java")
local sb_paths = java_utils.get_spring_boot_paths()

-- Ensure $MASON is populated when mason.nvim has not been lazy-loaded yet so
-- spring_boot health checks and fallback lookups work seamlessly.
if (not vim.env.MASON or vim.env.MASON == "") then
  local mason_dir = vim.fs.normalize(vim.fs.joinpath(vim.fn.stdpath("data"), "mason"))
  if vim.uv.fs_stat(mason_dir) then
    vim.env.MASON = mason_dir
  end
end

-- Align Spring Boot root detection with jdtls (handles Maven/Gradle projects
-- even when .git or mvnw/gradlew wrappers are absent).
local ok_launch, sb_launch = pcall(require, "spring_boot.launch")
if ok_launch and type(sb_launch) == "table" then
  sb_launch.root_markers = java_utils.ROOT_MARKERS
end

spring_boot.setup({
  ls_path = sb_paths.ls_path,
  jars = (#sb_paths.bundles > 0) and sb_paths.bundles or nil,
  java_cmd = java_utils.select_jdtls_java(),
  project_filter = function(root_dir)
    return require("spring_boot.util").has_spring_boot_dependency(root_dir)
  end,
})

---Start jdtls in the background (without attaching to the YAML/properties
---buffer) when a Spring Boot config file is opened before any .java file, so
---spring-boot LS still receives the Maven/Gradle classpath and
---@ConfigurationProperties metadata.
---@param bufnr integer
local function ensure_jdtls_for_config(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].filetype == "java" then
    return
  end

  local target_root = java_utils.find_root(bufnr)
  for _, client in ipairs(vim.lsp.get_clients({ name = "jdtls" })) do
    local croot = client.config and client.config.root_dir
    if croot and vim.fs.normalize(croot) == target_root then
      return
    end
  end

  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end

    local ok_loader, loader = pcall(require, "custom.loader")
    if ok_loader and type(loader.load) == "function" then
      loader.load("plugins.jdtls")
    end

    local ok_jdtls, jdtls = pcall(require, "jdtls")
    if not ok_jdtls then
      return
    end

    local config = require("config.lsp.servers.jdtls").build_config({
      bufnr = bufnr,
      jdtls = jdtls,
    })
    if not config then
      return
    end

    jdtls.start_or_attach(config, nil, { bufnr = bufnr, attach = false })
  end)
end

local group = vim.api.nvim_create_augroup("SpringBootNvimAttach", { clear = true })

vim.api.nvim_create_autocmd("LspAttach", {
  group = group,
  callback = function(ev)
    local client = vim.lsp.get_client_by_id(ev.data.client_id)
    if not client or client.name ~= "spring-boot" then
      return
    end

    vim.keymap.set("n", "<leader>js", "<cmd>SpringBoot<CR>", {
      buffer = ev.buf,
      silent = true,
      desc = "Java: Spring Boot symbols",
    })

    ensure_jdtls_for_config(ev.buf)
  end,
})

-- Trigger LSP attachment for any Spring Boot buffer that opened before this
-- lazy module finished loading.
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_is_loaded(buf) then
    local ft = vim.bo[buf].filetype
    if ft == "java" or ft == "yaml" or ft == "jproperties" then
      pcall(vim.api.nvim_exec_autocmds, "FileType", {
        group = "nvim.lsp.enable",
        buffer = buf,
        modeline = false,
      })
    end
  end
end
