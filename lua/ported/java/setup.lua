-- Central bootstrap for the ported `lua/java/` modules.
local M = {}

local initialized = false

function M.setup()
  if initialized then
    return
  end
  initialized = true

  -- Populate $MASON before jdtls / spring_tools look for Mason-installed jars.
  require("ported.core.toolpath").apply()

  local modules = {
    "ported.java.environment",
    "ported.java.new_file",
    "ported.java.classfile",
    "ported.java.maven",
    "ported.java.style",
    "ported.java.sync",
    "ported.java.tests",
    "ported.java.spring_workflow",
    "ported.java.certs",
    "ported.java.toolchain",
  }

  for _, name in ipairs(modules) do
    require("ported.core.safe").call("Java module setup failed: " .. name, function()
      local mod = require(name)
      if type(mod.setup) == "function" then
        mod.setup()
      end
    end)
  end
end

return M
