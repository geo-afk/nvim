-- =============================================================================
-- lua/custom/lightbulb.lua
-- Code-action indicator built on the shared request layer
-- (custom.code_action.lsp.request).
--
-- Like VS Code, the bulb only asks for quick-fixes by default, so servers
-- that offer an action on almost every line (spelling servers, generic
-- refactors) do not keep it lit.  Each server gets its own params
-- (position encoding, its own diagnostics) and the answer is decided once,
-- after every server replied, so one empty reply cannot hide another
-- server's fix.
-- =============================================================================

local M = {}

local ns = vim.api.nvim_create_namespace("custom_lightbulb")
local state = {
  last_line = {}, -- bufnr -> line already requested (avoids repeats on CursorHold)
  cancel = nil, -- cancels the in-flight request
}

M.config = {
  ignore_ft = { "TelescopePrompt", "toggleterm", "lazy", "netrw", "help" },
  -- Code-action kinds that light the bulb (context.only).  nil = all kinds.
  kinds = { "quickfix" },
  -- Servers whose actions never light the bulb.
  ignore_clients = { "typos_lsp", "codebook" },
  timeout_ms = 1000,
  sign = {
    enabled = true,
    text = "󰌵",
    hl = "DiagnosticSignInfo",
    priority = 10,
  },
  virtual_text = {
    enabled = false,
    text = "󰌵 Code Action",
    hl = "Comment",
  },
  float = {
    enabled = false, -- right-aligned virtual text
    text = "󰌵",
    hl = "DiagnosticSignInfo",
  },
}

-- ── Helpers ──────────────────────────────────────────────────────────────────

local function is_valid_buffer(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local ft = vim.bo[bufnr].filetype
  if vim.startswith(ft, "explorer") or vim.tbl_contains(M.config.ignore_ft, ft) then
    return false
  end
  local bt = vim.bo[bufnr].buftype
  return bt == "" or bt == "acwrite"
end

function M.clear(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  end
end

local function cancel_pending()
  if state.cancel then
    state.cancel()
    state.cancel = nil
  end
end

---@param bufnr integer
---@param line integer 0-indexed
local function render_indicator(bufnr, line)
  M.clear(bufnr)
  local opts = { priority = M.config.sign.priority }
  if M.config.sign.enabled then
    opts.sign_text = M.config.sign.text
    opts.sign_hl_group = M.config.sign.hl
  end
  if M.config.virtual_text.enabled then
    opts.virt_text = { { M.config.virtual_text.text, M.config.virtual_text.hl } }
    opts.virt_text_pos = "eol"
  end
  if M.config.float.enabled then
    opts.virt_text = { { M.config.float.text, M.config.float.hl } }
    opts.virt_text_pos = "right_align"
  end
  pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, line, 0, opts)
end

-- ── Core ─────────────────────────────────────────────────────────────────────

---Request code actions for the cursor line (once per line).
function M.refresh()
  local bufnr = vim.api.nvim_get_current_buf()
  if not is_valid_buffer(bufnr) then
    return
  end
  local winid = vim.api.nvim_get_current_win()
  local line = vim.api.nvim_win_get_cursor(winid)[1] - 1
  if line == state.last_line[bufnr] then
    return
  end
  state.last_line[bufnr] = line

  cancel_pending()
  state.cancel = require("custom.code_action.lsp").request(bufnr, winid, nil, nil, M.config.timeout_ms, function(items)
    state.cancel = nil
    -- Discard if the cursor left this line/buffer while waiting.
    if vim.api.nvim_get_current_buf() ~= bufnr then
      return
    end
    if vim.api.nvim_win_get_cursor(0)[1] - 1 ~= line then
      return
    end
    for _, item in ipairs(items) do
      if not item.action.disabled then
        render_indicator(bufnr, line)
        return
      end
    end
    M.clear(bufnr)
  end, {
    only = M.config.kinds,
    ignore_clients = M.config.ignore_clients,
    silent = true,
    trigger_kind = "automatic",
  })
end

-- ── Setup ────────────────────────────────────────────────────────────────────

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})

  local group = vim.api.nvim_create_augroup("CustomLightbulb", { clear = true })

  -- Normal mode only: no requests while typing.
  vim.api.nvim_create_autocmd("CursorHold", {
    group = group,
    callback = M.refresh,
  })

  -- Moving to another line hides the bulb and cancels a pending request.
  vim.api.nvim_create_autocmd({ "CursorMoved", "InsertEnter", "BufLeave" }, {
    group = group,
    callback = function(ev)
      local bufnr = ev.buf
      if not vim.api.nvim_buf_is_valid(bufnr) then
        return
      end
      local line = vim.api.nvim_win_get_cursor(0)[1] - 1
      if ev.event ~= "CursorMoved" or line ~= state.last_line[bufnr] then
        state.last_line[bufnr] = nil
        cancel_pending()
        M.clear(bufnr)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      state.last_line[ev.buf] = nil
    end,
  })
end

return M
