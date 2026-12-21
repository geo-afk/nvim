--- Commands jdtls may ask this editor to run (`workspace/executeClientCommand`)
--- that nvim-jdtls does not answer. nvim-jdtls's handler looks in the
--- client's own `commands` first, so they go on the config (a copy: this is pure).
---
--- `_java.reloadBundles.command`: asked as jdtls starts, answered "not
--- supported on client" until now (`:checkhealth fieldlog`). VS Code's Java
--- answers with the extension jars it contributes; here those are
--- `init_options.bundles`, read when asked, so jars added after this (Spring
--- Boot Tools') are in the answer.
local M = {}

--- @param config table  a jdtls client config (not changed)
--- @return table config  a copy, with the commands added
function M.with(config)
  local out = vim.tbl_extend("force", {}, config)
  out.commands = vim.tbl_extend("force", {}, config.commands or {})
  out.commands["_java.reloadBundles.command"] = function()
    return vim.deepcopy((out.init_options or {}).bundles or {})
  end
  return out
end

return M
