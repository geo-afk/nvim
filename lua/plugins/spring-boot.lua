-- =============================================================================
--  lua/plugins/spring-boot.lua  ·  Spring Boot Language Server + JDT.LS bridge
--
--  Defaults to the ported `lua/spring_tools/` bridge (uses Mason's
--  `vscode-spring-boot-tools` directly, adding :SpringSymbols, :SpringStructure,
--  live process highlights, classpath callbacks, and preview-cancel handling
--  without spawning a second language server).
--
--  Set `vim.g.spring_use_plugin = true` before startup to fall back to the
--  legacy `JavaHello/spring-boot.nvim` plugin.
-- =============================================================================

if vim.g.spring_use_plugin then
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

  if not vim.env.MASON or vim.env.MASON == "" then
    local mason_dir = vim.fs.normalize(vim.fs.joinpath(vim.fn.stdpath("data"), "mason"))
    if vim.uv.fs_stat(mason_dir) then
      vim.env.MASON = mason_dir
    end
  end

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
  return
end

-- Ensure $MASON is populated when mason.nvim has not loaded yet.
if not vim.env.MASON or vim.env.MASON == "" then
  local mason_dir = vim.fs.normalize(vim.fs.joinpath(vim.fn.stdpath("data"), "mason"))
  if vim.uv.fs_stat(mason_dir) then
    vim.env.MASON = mason_dir
  end
end

require("ported.spring_tools").setup()

-- Backwards-compatible alias for the previous :SpringBoot command.
vim.api.nvim_create_user_command("SpringBoot", function(args)
  require("ported.spring_tools").symbols(args.args)
end, { nargs = "?", desc = "Spring Boot symbols (alias for :SpringSymbols)" })
