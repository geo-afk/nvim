local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed")
  end
end

local loader = require("custom.loader")
loader.setup({ profile = false, debug = false, max_retries = 1 })

local configured = 0
package.preload["test_loader.base"] = function()
  return { value = 42 }
end
package.preload["test_loader.child"] = function()
  return { loaded = true }
end

loader.register({
  { mod = "test_loader.base" },
  {
    mod = "test_loader.child",
    deps = { "test_loader.base" },
    config = function(mod)
      assert_ok(mod.loaded, "config callback should receive module export")
      configured = configured + 1
    end,
  },
})

assert_ok(loader.load("test_loader.child"), "dependency load should succeed")
assert_ok(loader.is_loaded("test_loader.base"), "dependency should load first")
assert_ok(loader.is_loaded("test_loader.child"), "child should load")
assert_ok(configured == 1, "config callback should run exactly once")
assert_ok(loader.load("test_loader.child"), "cached load should succeed")
assert_ok(configured == 1, "cached load must not repeat config callback")

loader.register({
  { mod = "test_loader.cycle_a", deps = { "test_loader.cycle_b" } },
  { mod = "test_loader.cycle_b", deps = { "test_loader.cycle_a" } },
})
assert_ok(not loader.load("test_loader.cycle_a"), "dependency cycle must fail")

-- A module that is paced leaves the event that asked for it alone, and comes
-- after what it depends on, with the event loop running in between.
do
  local order, turns = {}, 0
  for _, name in ipairs({ "dep", "main" }) do
    package.preload["test_loader.paced_" .. name] = function()
      order[#order + 1] = name .. turns
      return {}
    end
  end
  loader.register({
    { mod = "test_loader.paced_dep" },
    { mod = "test_loader.paced_main", ft = "pacedtest", paced = true, deps = { "test_loader.paced_dep" } },
  })
  local steps = require("custom.loader.core").steps("test_loader.paced_main")
  assert_ok(vim.deep_equal(steps, { "test_loader.paced_dep", "test_loader.paced_main" }), "dependencies come first")
  local scheduler = require("custom.loader.scheduler")
  for _, name in ipairs(steps) do
    scheduler.schedule_paced(function()
      loader.load(name)
      turns = turns + 1
    end)
  end
  assert_ok(#order == 0, "nothing loads in the event itself")
  vim.wait(1000, function() return #order == 2 end)
  assert_ok(vim.deep_equal(order, { "dep0", "main1" }), "one per turn: " .. vim.inspect(order))
end

-- Every key that waits for its module says what it does: until the module is
-- loaded, the spec is all which-key has to show.
do
  local real, specs = package.loaded["custom.loader"], {}
  package.loaded["custom.loader"] = {
    setup = function() end,
    load = function() end,
    bootstrap = function() end,
    register = function(list) vim.list_extend(specs, list) end,
  }
  package.loaded["custom.loader.pack"] = { enable = function() end }
  dofile("init.lua")
  dofile("lua/plugins/init.lua")
  collectgarbage("restart")
  package.loaded["custom.loader"], package.loaded["custom.loader.pack"] = real, nil

  local keys, silent = 0, {}
  for _, spec in ipairs(specs) do
    local list = type(spec.keys) == "string" and { spec.keys } or spec.keys or {}
    for _, key in ipairs(list) do
      keys = keys + 1
      if type(key) ~= "table" or not (key.desc or key.group) then
        silent[#silent + 1] = spec.mod .. " " .. (type(key) == "table" and key[1] or key)
      end
    end
  end
  assert_ok(keys > 100, "the specs were read: " .. keys)
  assert_ok(#silent == 0, "keys without a description: " .. table.concat(silent, ", "))
end

print("Loader tests passed!")
