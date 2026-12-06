-- =============================================================================
--  lua/config/lsp/setup/java.lua  ·  Buffer-local jdtls keymaps & DAP hookup
-- =============================================================================

local M = {}

local function setup_dap_once(client)
  if client._java_dap_configured then
    return
  end
  client._java_dap_configured = true

  local paths = require("utils.java").get_jdtls_paths()
  if not paths.has_debug then
    return
  end

  local ok_jdtls, jdtls = pcall(require, "jdtls")
  if not ok_jdtls then
    return
  end

  pcall(jdtls.setup_dap, { hotcodereplace = "auto" })

  local ok_dap, jdtls_dap = pcall(require, "jdtls.dap")
  if ok_dap and type(jdtls_dap.setup_dap_main_class_configs) == "function" then
    vim.schedule(function()
      pcall(jdtls_dap.setup_dap_main_class_configs)
    end)
  end
end

---Configure Java LSP buffer keymaps and DAP integration on jdtls attach.
---@param bufnr integer
---@param client vim.lsp.Client
function M.setup(bufnr, client)
  if not client or client.name ~= "jdtls" then
    return
  end

  setup_dap_once(client)

  local ok_jdtls, jdtls = pcall(require, "jdtls")
  if not ok_jdtls then
    return
  end

  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, {
      buffer = bufnr,
      silent = true,
      noremap = true,
      desc = desc,
    })
  end

  map("n", "<leader>jo", jdtls.organize_imports, "Java: Organize imports")
  map("n", "<leader>jv", jdtls.extract_variable, "Java: Extract variable")
  map("x", "<leader>jv", function()
    jdtls.extract_variable(true)
  end, "Java: Extract variable")
  map("n", "<leader>jc", jdtls.extract_constant, "Java: Extract constant")
  map("x", "<leader>jc", function()
    jdtls.extract_constant(true)
  end, "Java: Extract constant")
  map("x", "<leader>jm", function()
    jdtls.extract_method(true)
  end, "Java: Extract method")

  map("n", "<leader>ju", jdtls.update_project_config, "Java: Update project config")
  map("n", "<leader>jr", "<cmd>JdtSetRuntime<CR>", "Java: Set JDK runtime")
  map("n", "<leader>jb", function()
    jdtls.compile("incremental")
  end, "Java: Incremental compile")
  map("n", "<leader>jB", function()
    jdtls.compile("full")
  end, "Java: Full compile")
  map("n", "<leader>jw", "<cmd>JdtWipeDataAndRestart<CR>", "Java: Wipe workspace & restart")

  map("n", "<leader>jt", jdtls.test_nearest_method, "Java: Debug/run nearest test")
  map("n", "<leader>jT", jdtls.test_class, "Java: Debug/run test class")
  map("n", "<leader>djt", jdtls.test_nearest_method, "DAP Java: Debug nearest test")
  map("n", "<leader>djc", jdtls.test_class, "DAP Java: Debug test class")
  map("n", "<leader>djm", function()
    local ok_dap, jdtls_dap = pcall(require, "jdtls.dap")
    if ok_dap then
      jdtls_dap.setup_dap_main_class_configs()
      vim.notify("Refreshed Java main class DAP configs", vim.log.levels.INFO, { title = "Java DAP" })
    end
  end, "DAP Java: Refresh main class configs")
  map("n", "<leader>djh", "<cmd>JdtHotcodeReplace<CR>", "DAP Java: Hot code replace")
end

return M
