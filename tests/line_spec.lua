-- tests/line_spec.lua
-- Statusline + tabline (see docs/line-eval.md).
--
-- The defect that prompted this file -- an autocmd registered for an event that
-- does not exist in Neovim 0.13 -- was invisible at runtime: the tabline still
-- drew, so nothing looked wrong, while five user commands and the ColorScheme
-- hook had silently failed to register.  The event-name check below is the
-- durable guard for that whole class.

local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed", 2)
  end
end

local function assert_eq(got, want, message)
  if got ~= want then
    error(
      ("%s\n  expected: %s\n  got:      %s"):format(message or "values differ", vim.inspect(want), vim.inspect(got)),
      2
    )
  end
end

vim.o.lines, vim.o.columns = 40, 160

-- ---------------------------------------------------------------------------
-- setup() must complete
--
-- tabline.setup() called setup_autocmds() last and nvim_utils.autocmd() does
-- not pcall, so one rejected event name aborted the rest of setup.
-- ---------------------------------------------------------------------------

local statusline = require("ui.statusline")
local tabline = require("ui.tabline")

do
  local ok, err = pcall(statusline.setup)
  assert_ok(ok, "statusline.setup() must not throw: " .. tostring(err))
  local ok2, err2 = pcall(tabline.setup)
  assert_ok(ok2, "tabline.setup() must not throw: " .. tostring(err2))
end

-- ---------------------------------------------------------------------------
-- Every autocmd event this config registers must exist in THIS Neovim
--
-- "BufModifiedSet" does not exist in 0.13; nvim_create_autocmd() rejects it.
-- ---------------------------------------------------------------------------

do
  local valid = {}
  for _, e in ipairs(vim.fn.getcompletion("", "event")) do
    valid[e:lower()] = true
  end

  local pattern = "(nvim_create_autocmd|nvim_utils%.autocmd|utils%.autocmd)"
  local roots = { "lua/ui/statusline", "lua/ui/tabline" }
  local checked, bad = 0, {}

  local function scan(path)
    local fd = io.open(path, "r")
    if not fd then
      return
    end
    local src = fd:read("*a")
    fd:close()
    -- find autocmd call sites and pull the quoted names out of the first arg
    for call in src:gmatch("nvim_utils%.autocmd%s*%((.-)%)") do
      for name in call:gmatch('"([A-Za-z]+)"') do
        -- skip pattern= values and option names by only accepting CamelCase
        if name:match("^%u") then
          checked = checked + 1
          if not valid[name:lower()] then
            bad[#bad + 1] = ("%s: %s"):format(path, name)
          end
        end
      end
    end
    for call in src:gmatch("nvim_create_autocmd%s*%((.-)%)") do
      for name in call:gmatch('"([A-Za-z]+)"') do
        if name:match("^%u") then
          checked = checked + 1
          if not valid[name:lower()] then
            bad[#bad + 1] = ("%s: %s"):format(path, name)
          end
        end
      end
    end
  end

  for _, root in ipairs(roots) do
    for _, f in ipairs(vim.fn.glob(root .. "/**/*.lua", false, true)) do
      scan(f)
    end
  end

  assert_ok(checked > 0, "the event scan must actually find some autocmd call sites")
  assert_eq(#bad, 0, "autocmd events that do not exist in this Neovim:\n    " .. table.concat(bad, "\n    "))
end

-- ---------------------------------------------------------------------------
-- The commands and hooks that the aborted setup used to lose
-- ---------------------------------------------------------------------------

do
  local cmds = vim.api.nvim_get_commands({})
  for _, name in ipairs({
    "TablineNext",
    "TablinePrev",
    "TablineClose",
    "TablineMoveLeft",
    "TablineMoveRight",
  }) do
    assert_ok(cmds[name] ~= nil, (":%s must be registered"):format(name))
  end

  local events = {}
  for _, a in ipairs(vim.api.nvim_get_autocmds({ group = "CustomTabline" })) do
    events[a.event] = true
  end
  assert_ok(events.ColorScheme, "the tabline must re-apply highlights on ColorScheme")
  assert_ok(events.OptionSet, "the modified indicator needs OptionSet (the 0.13 replacement for BufModifiedSet)")
end

-- ---------------------------------------------------------------------------
-- Both eval bridges must degrade, not throw
--
-- They are wired as 'statusline' / 'tabline' expressions, so a throwing
-- component errors on EVERY redraw rather than once.
-- ---------------------------------------------------------------------------

do
  local render = require("ui.tabline.render")
  local real = render.render
  render.render = function()
    error("induced failure")
  end
  local ok, result = pcall(tabline.render)
  render.render = real
  assert_ok(ok, "tabline.render() must not propagate a component error")
  assert_ok(type(result) == "string", "tabline.render() must still return a string")
  assert_ok(result:find("error", 1, true) ~= nil, "the failure should be visible in the tabline, not silent")

  local builder = require("ui.statusline.builder")
  local rb = builder.render
  builder.render = function()
    error("induced failure")
  end
  local sl = statusline.eval()
  builder.render = rb
  assert_ok(type(sl) == "string" and sl:find("error", 1, true) ~= nil, "statusline.eval() must degrade to a string")
end

-- ---------------------------------------------------------------------------
-- Render budget
--
-- Both are re-evaluated on every redraw, so they sit directly in the
-- keystroke path.
-- ---------------------------------------------------------------------------

do
  local BUDGET_MS = 5 * (tonumber(vim.env.NVIM_TEST_BUDGET_FACTOR) or 1)
  local builder = require("ui.statusline.builder")
  local win = vim.api.nvim_get_current_win()

  local function ms(fn, n)
    n = n or 100
    fn()
    local t0 = vim.uv.hrtime()
    for _ = 1, n do
      fn()
    end
    return (vim.uv.hrtime() - t0) / 1e6 / n
  end

  local sl_ms = ms(function()
    return builder.render(win)
  end)
  assert_ok(sl_ms < BUDGET_MS, ("statusline render took %.3f ms, over the %d ms budget"):format(sl_ms, BUDGET_MS))

  local tl_ms = ms(function()
    return tabline.render()
  end)
  assert_ok(tl_ms < BUDGET_MS, ("tabline render took %.3f ms, over the %d ms budget"):format(tl_ms, BUDGET_MS))

  -- Cost must not grow with the buffer count: names are cached per buffer.
  for _ = 1, 40 do
    vim.cmd("badd " .. vim.fn.fnameescape(vim.fn.tempname() .. ".lua"))
  end
  local tl_many = ms(function()
    return tabline.render()
  end)
  assert_ok(tl_many < BUDGET_MS, ("tabline render with 40+ buffers took %.3f ms"):format(tl_many))
  assert_ok(
    tl_many < tl_ms * 6 + 1,
    ("tabline render must not scale with buffer count (%.3f ms -> %.3f ms)"):format(tl_ms, tl_many)
  )
end

-- ---------------------------------------------------------------------------
-- Neither may shell out on the render path
-- ---------------------------------------------------------------------------

do
  local blocked = {}
  local real_system, real_popen = vim.fn.system, io.popen
  vim.fn.system = function(...)
    blocked[#blocked + 1] = "vim.fn.system"
    return real_system(...)
  end
  io.popen = function(...)
    blocked[#blocked + 1] = "io.popen"
    return real_popen(...)
  end

  local builder = require("ui.statusline.builder")
  builder.mark_dirty_all()
  builder.render(vim.api.nvim_get_current_win())
  tabline.render()

  vim.fn.system, io.popen = real_system, real_popen
  assert_eq(#blocked, 0, "render must not spawn a process: " .. table.concat(blocked, ", "))
end

-- ---------------------------------------------------------------------------
-- ui2 config keys must still be accepted by THIS Neovim
--
-- lua/ui/messages.lua passed msg.cmd.height and msg.msg.timeout, both removed in
-- 0.13.  ui2.enable() raises on either, which took ui.messages down and with it
-- ui.cmdline (declared as a dependency), so the cmdline subsystem stopped
-- loading entirely.  The autocmd-event check above guards the sibling class;
-- this guards this one.
-- ---------------------------------------------------------------------------

do
  local ok_ui2, ui2 = pcall(require, "vim._core.ui2")
  if ok_ui2 and type(ui2) == "table" and type(ui2.enable) == "function" then
    -- Re-apply exactly what ui/messages.lua applies, and require it not to raise.
    local src = io.open("lua/ui/messages.lua", "r")
    assert_ok(src ~= nil, "lua/ui/messages.lua must be readable")
    local body = src:read("*a")
    src:close()

    -- %b() must begin AT the "(", so capture the whole balanced group.
    local call = body:match("ui2%.enable(%b())")
    assert_ok(call ~= nil, "the ui2.enable() call must be findable in lua/ui/messages.lua")

    local chunk, err = loadstring and loadstring("return " .. call) or load("return " .. call)
    assert_ok(chunk ~= nil, "the ui2.enable() argument must parse: " .. tostring(err))
    local parsed_ok, opts = pcall(chunk)
    assert_ok(parsed_ok and type(opts) == "table", "the ui2.enable() argument must evaluate to a table")

    local enable_ok, enable_err = pcall(ui2.enable, opts)
    assert_ok(
      enable_ok,
      "ui2.enable() rejects a key this config passes -- it was removed upstream: " .. tostring(enable_err)
    )

    -- and 'messagesopt' must accept what ui/messages.lua sets
    local mopt = body:match('vim%.o%.messagesopt%s*=%s*"([^"]+)"')
    if mopt then
      local saved = vim.o.messagesopt
      local mok, merr = pcall(function()
        vim.o.messagesopt = mopt
      end)
      vim.o.messagesopt = saved
      assert_ok(mok, ("'messagesopt' value %q is rejected: %s"):format(mopt, tostring(merr)))
    end
  end
end

print("line_spec: ok")
