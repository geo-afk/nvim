-- lua/dap/java.lua
-- Java debug adapter configurations extending nvim-jdtls DAP integration.
-- Main-class launch configs are auto-discovered by jdtls.dap.setup_dap_main_class_configs().
-- This module adds remote JVM attach configs without overwriting auto-discovered entries.

local dap_ok, dap = pcall(require, "dap")
if not dap_ok then
  return
end

local u = require("dap.local_utils")

dap.configurations.java = dap.configurations.java or {}

local function has_config(name)
  for _, cfg in ipairs(dap.configurations.java) do
    if cfg.name == name then
      return true
    end
  end
  return false
end

local function append_config(cfg)
  if not has_config(cfg.name) then
    table.insert(dap.configurations.java, cfg)
  end
end

append_config({
  type = "java",
  request = "attach",
  name = "Java: Attach (localhost:5005)",
  hostName = "127.0.0.1",
  port = 5005,
})

append_config({
  type = "java",
  request = "attach",
  name = "Java: Attach (Custom Host / Port)",
  hostName = function()
    return vim.fn.input("JVM host: ", "127.0.0.1")
  end,
  port = function()
    return u.pick_port("JVM debug port", 5005)
  end,
})
