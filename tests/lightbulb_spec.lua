-- tests/lightbulb_spec.lua
-- custom.lightbulb on the shared code-action request layer.

local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed")
  end
end

local function assert_eq(actual, expected, message)
  if actual ~= expected then
    error((message or "values differ") .. string.format(": expected %s, got %s", vim.inspect(expected), vim.inspect(actual)))
  end
end

local lightbulb = require("custom.lightbulb")

local original_get_clients = vim.lsp.get_clients
local original_set_extmark = vim.api.nvim_buf_set_extmark

-- This spec replaces vim.lsp.get_clients() globally, so Neovim's own code is
-- handed the fake clients below too.  Two consequences on Neovim 0.13:
--
--  1. The first require("vim.lsp.diagnostic") runs that module's init, which
--     calls Capability.enable('diagnostics', true) -> _capability.lua:174 ->
--     vim.tbl_keys(client.attached_buffers).  Reached lazily from
--     code_action/lsp.lua:89, i.e. AFTER the stub was installed, so it saw a
--     fake and threw "expected table, got nil".
--     Loading it now, against the real (empty) client list, avoids that.
--
--  2. The VimLeavePre exit handler (lsp.lua:1180) walks get_clients() and calls
--     client:is_stopped() and client.rpc.  The spec restores get_clients at the
--     end, but a mid-spec failure never reached that line, so every failing run
--     also produced a confusing exit-handler error on top of the real one.
--     Restoring from an autocmd makes it unconditional.
--
-- Neither is a defect in custom.lightbulb or custom.code_action: with real
-- clients both fields exist.
pcall(require, "vim.lsp.diagnostic")

vim.api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    vim.lsp.get_clients = original_get_clients
    vim.api.nvim_buf_set_extmark = original_set_extmark
  end,
})

local bufnr = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "line 1", "line 2", "line 3", "line 4", "line 5", "line 6", "line 7" })
vim.api.nvim_win_set_buf(0, bufnr)
vim.bo[bufnr].filetype = "lua"

local clients = {}
local requests = {}
local cancelled = 0
local extmarks = {}

vim.lsp.get_clients = function()
  return clients
end
vim.api.nvim_buf_set_extmark = function(b, ns, line, col, opts)
  extmarks[#extmarks + 1] = { line = line, opts = opts }
  return 1
end

---@param name string
---@param actions table|nil  actions this client returns (nil = does not support)
local function client(id, name, actions)
  return {
    id = id,
    name = name,
    offset_encoding = "utf-16",

    supports_method = function(_, m)
      return actions ~= nil and m == "textDocument/codeAction"
    end,
    request = function(_, method, params, handler)
      requests[#requests + 1] = { client = name, method = method, params = params }
      vim.schedule(function()
        handler(nil, actions)
      end)
      return true, #requests
    end,
    cancel_request = function()
      cancelled = cancelled + 1
    end,
  }
end

local function refresh_on(line)
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  extmarks, requests = {}, {}
  lightbulb.refresh()
  vim.wait(300, function()
    return #requests > 0 and #extmarks > 0
  end, 10)
  vim.wait(50)
end

print("Running lightbulb tests...")

-- 1. No actions → no bulb
clients = { client(1, "lua_ls", {}) }
refresh_on(1)
assert_eq(#extmarks, 0, "no bulb without actions")

-- 2. Actions → bulb on the cursor line, quickfix-only, automatic trigger
clients = { client(1, "lua_ls", { { title = "Fix it", kind = "quickfix" } }) }
refresh_on(2)
assert_eq(#extmarks, 1, "bulb when actions exist")
assert_eq(extmarks[1].line, 1, "bulb on the cursor row (0-indexed)")
assert_ok(extmarks[1].opts.sign_text ~= nil, "bulb uses a sign")
assert_eq(requests[1].params.context.only[1], "quickfix", "asks for quick-fixes only")
assert_eq(requests[1].params.context.triggerKind, 2, "automatic trigger kind")

-- 3. Client without codeAction support → no request, no bulb
clients = { client(1, "lua_ls", nil) }
refresh_on(3)
assert_eq(#requests, 0, "unsupported client not asked")
assert_eq(#extmarks, 0, "no bulb")

-- 4. Same line → no repeat request
clients = { client(1, "lua_ls", { { title = "Fix it" } }) }
refresh_on(4)
assert_eq(#requests, 1, "first refresh requests")
requests = {}
lightbulb.refresh()
assert_eq(#requests, 0, "same line does not request again")

-- 5. Spelling servers are ignored
clients = { client(1, "typos_lsp", { { title = "Change spelling" } }), client(2, "codebook", { { title = "Add word" } }) }
refresh_on(5)
assert_eq(#requests, 0, "spelling servers not asked")
assert_eq(#extmarks, 0, "spelling actions do not light the bulb")

-- 6. One server empty, another with a fix → bulb stays (decided once)
clients = { client(1, "lua_ls", { { title = "Fix it" } }), client(2, "other", {}) }
refresh_on(6)
assert_eq(#requests, 2, "both servers asked")
assert_ok(#extmarks >= 1, "an empty reply from one server must not hide another's fix")

-- 7. Disabled actions do not light the bulb
clients = { client(1, "lua_ls", { { title = "Nope", disabled = { reason = "no" } } }) }
refresh_on(7)
assert_eq(#extmarks, 0, "disabled actions ignored")

vim.lsp.get_clients = original_get_clients
vim.api.nvim_buf_set_extmark = original_set_extmark
print("Lightbulb tests passed!")
