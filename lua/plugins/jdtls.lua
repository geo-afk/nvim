-- =============================================================================
--  lua/plugins/jdtls.lua  ·  nvim-jdtls (Eclipse JDT.LS + DAP + Test runner)
-- =============================================================================

vim.pack.add({
  { src = "https://github.com/mfussenegger/nvim-jdtls" },
})

local ok_jdtls, jdtls = pcall(require, "jdtls")
if not ok_jdtls then
  vim.notify("[jdtls] nvim-jdtls not loaded – run :PackUpdate and restart.", vim.log.levels.WARN)
  return
end

local server_builder = require("config.lsp.servers.jdtls")
local java_utils = require("utils.java")
local warned_missing = false

local function wanted(bufnr)
  return vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].filetype == "java"
end

---The jdtls that serves `root` already, if there is one.
local function running(root)
  for _, client in ipairs(vim.lsp.get_clients({ name = "jdtls", _uninitialized = true })) do
    if client.root_dir == root and not client:is_stopped() then
      return client
    end
  end
end

local function start(bufnr, root)
  if not wanted(bufnr) then
    return
  end
  -- Working out the configuration takes ~200 ms, and is for starting jdtls:
  -- the next file of a project joins the one that runs.
  local client = running(root)
  if client then
    vim.lsp.buf_attach_client(bufnr, client.id)
    return
  end

  local config, err = server_builder.build_config({
    bufnr = bufnr,
    jdtls = jdtls,
  })

  if not config then
    if not warned_missing then
      warned_missing = true
      vim.schedule(function()
        vim.notify("[jdtls] " .. tostring(err), vim.log.levels.WARN, { title = "Java LSP" })
      end)
    end
    return
  end

  -- The file it was asked for: another may be in front by now.
  require("utils.lsp_priority").low(function()
    return jdtls.start_or_attach(config, nil, { bufnr = bufnr })
  end)
end

local function attach_java(bufnr)
  if not wanted(bufnr) or not vim.startswith(vim.uri_from_bufnr(bufnr), "file://") then
    return
  end
  local root = java_utils.find_root(bufnr)
  if running(root) then
    return start(bufnr, root)
  end
  local ok, toolchain = pcall(require, "ported.java.toolchain")
  if not ok then
    return start(bufnr, root)
  end
  toolchain.prepare(root, function()
    start(bufnr, root)
  end)
end

local group = vim.api.nvim_create_augroup("NvimJdtlsAttach", { clear = true })

vim.api.nvim_create_autocmd("FileType", {
  group = group,
  pattern = "java",
  callback = function(ev)
    attach_java(ev.buf)
  end,
})

vim.api.nvim_create_user_command("JavaInfo", function()
  local paths = java_utils.get_jdtls_paths()
  local jdks = java_utils.detect_jdks()
  local root = java_utils.find_root(0)
  local workspace = java_utils.workspace_dir(root)
  local lines = {
    "Java Environment:",
    "  jdtls JVM : " .. java_utils.select_jdtls_java(),
    "  root_dir  : " .. root,
    "  workspace : " .. workspace,
    "  jdtls pkg : " .. tostring(paths.jdtls_dir or "NOT INSTALLED"),
    "  lombok    : " .. tostring(paths.lombok_jar or "not found"),
    "  DAP debug : " .. (paths.has_debug and "ready" or "missing (java-debug-adapter)"),
    "  Test run  : " .. (paths.has_test and "ready" or "missing (java-test)"),
    "  Spring    : " .. (paths.has_spring_boot and "ready" or "missing (vscode-spring-boot-tools)"),
    "  Bundles   : " .. tostring(#paths.bundles),
    "  JDKs      :",
  }
  for _, jdk in ipairs(jdks) do
    lines[#lines + 1] = ("    - %s (%s)"):format(jdk.name or ("JDK-" .. tostring(jdk.major or "?")), jdk.path)
  end
  vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO, { title = "JavaInfo" })
end, { desc = "Show Java / jdtls runtime and Mason status" })

-- Attach immediately to any already-loaded Java buffer (handles lazy FileType loading).
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "java" then
    attach_java(buf)
  end
end
