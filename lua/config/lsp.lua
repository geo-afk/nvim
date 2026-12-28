local M = {}

-- ── Diagnostic configuration ──────────────────────────────────────────────────
local function setup_diagnostics()
  vim.diagnostic.config({

    virtual_text = false,
    -- virtual_text = {
    --   spacing = 2,
    --   prefix = "●",
    --   source = "if_many",
    --   -- format = function(d)
    --   --   return d.message:sub(1, 80)
    --   -- end,
    -- },
    signs = {
      text = {
        [vim.diagnostic.severity.ERROR] = "󰅚 ",
        [vim.diagnostic.severity.WARN] = "󰀪 ",
        [vim.diagnostic.severity.HINT] = "󰠠 ",
        [vim.diagnostic.severity.INFO] = "󰋼 ",
      },
    },
    underline = true,
    update_in_insert = false,
    severity_sort = true,
    float = {
      border = "rounded",
      source = "if_many",
      --  press gf inside the float to jump to the referenced location.
      focusable = true,
    },
    jump = {
      on_jump = function(diagnostic, bufnr)
        if diagnostic then
          vim.diagnostic.open_float({ bufnr = bufnr, scope = "cursor" })
        end
      end,
    },
  })
end

-- Linked-editing state per client (the 0.12 API toggles per client, not buffer).
local linked_editing_enabled = {}

---Set a buffer-local mapping unless a buffer-local mapping for `lhs` already
---exists (e.g. swag_hover's smart `K`/`gd` in Go buffers, set on FileType,
---which would otherwise be clobbered when the LSP attaches afterwards).
---@param buf integer
---@param lhs string
---@param rhs string|function
---@param opts table
local function map_if_free(buf, lhs, rhs, opts)
  local existing = vim.api.nvim_buf_call(buf, function()
    return vim.fn.maparg(lhs, "n", false, true)
  end)
  -- Replace our own "LSP:" maps and Neovim's default "vim.lsp.buf.*()" maps.
  local desc = existing.desc or ""
  if existing.buffer == 1 and not (desc:match("^LSP:") or desc:match("^vim%.lsp%.")) then
    return
  end
  vim.keymap.set("n", lhs, rhs, opts)
end

---Keymaps that depend on what the server supports.  Idempotent: also run
---when a server registers capabilities dynamically after LspAttach (jdtls
---registers textDocument/definition that way, so a check at attach time
---alone left gd unmapped in Java buffers).
---@param client vim.lsp.Client
---@param buf integer
local function capability_keymaps(client, buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local opts = function(desc)
    return { buffer = buf, desc = desc }
  end

  -- Navigation (grn/gra/grr/gri/K are Neovim defaults; extras below)
  if client:supports_method("textDocument/definition") then
    map_if_free(buf, "gd", vim.lsp.buf.definition, opts("LSP: Definition"))
    -- Peeks live under <leader>c so J (join lines), gi and gm keep their
    -- built-in meanings in LSP buffers.
    -- vim.keymap.set("n", "<leader>cd", function()
    vim.keymap.set("n", "J", function()
      require("utils.peek").peek_definition()
    end, opts("Peek Definition"))
  end

  if client:supports_method("textDocument/declaration") then
    vim.keymap.set("n", "gD", vim.lsp.buf.declaration, opts("LSP: Declaration"))
  end

  if client:supports_method("textDocument/hover") then
    local function hover()
      if #vim.lsp.get_clients({ bufnr = buf, name = "jdtls" }) > 0 then
        require("custom.java_hover").hover(buf)
        return
      end
      vim.lsp.buf.hover({ border = "rounded", focusable = true })
    end
    -- <C-k> is left alone: it is global window navigation (config/keymaps.lua).
    map_if_free(buf, "K", hover, opts("LSP: Hover documentation"))
  end

  if client:supports_method("textDocument/signatureHelp") then
    vim.keymap.set("n", "gs", vim.lsp.buf.signature_help, opts("LSP: Signature help"))
  end

  if client:supports_method("textDocument/rename") then
    vim.keymap.set("n", "<leader>cr", function()
      require("config.lsp.functions.rename").rename()
    end, opts("LSP: Rename all instances"))
  end

  if client:supports_method("textDocument/implementation") then
    vim.keymap.set("n", "<leader>cI", function()
      require("utils.peek").peek_implementation()
    end, opts("Peek Implementation"))
  end

  if client:supports_method("textDocument/documentSymbol") then
    -- <leader>cS, not <leader>cs: that is clangd's Switch Source/Header.
    vim.keymap.set("n", "<leader>cS", function()
      require("utils.peek").peek_symbols()
    end, opts("Peek Symbols"))
  end

  -- Diagnostics
  vim.keymap.set("n", "<leader>cx", function()
    require("utils.peek").peek_diagnostics()
  end, opts("Peek Diagnostics"))
end

-- ── Shared LspAttach handler ──────────────────────────────────────────────────
local function setup_attach()
  -- Re-apply capability keymaps after dynamic registration.
  local register = vim.lsp.handlers["client/registerCapability"]
  if register and not vim.g.config_lsp_register_wrapped then
    vim.g.config_lsp_register_wrapped = true
    vim.lsp.handlers["client/registerCapability"] = function(err, result, ctx, config)
      local ret = register(err, result, ctx, config)
      local client = vim.lsp.get_client_by_id(ctx.client_id)
      if client then
        vim.schedule(function()
          for b in pairs(client.attached_buffers) do
            capability_keymaps(client, b)
          end
        end)
      end
      return ret
    end
  end

  vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("config_lsp_attach", { clear = true }),
    callback = function(ev)
      local client = vim.lsp.get_client_by_id(ev.data.client_id)
      if not client then
        return
      end
      local buf = ev.buf
      local opts = function(desc)
        return { buffer = buf, desc = desc }
      end

      require("config.lsp.setup.ts_keymap").setup(buf, client)
      require("config.lsp.setup.go").goSemanticToken(client)
      require("config.lsp.setup.ts").ts_setup(client)
      require("config.lsp.setup.angular").setup(client)
      require("config.lsp.setup.clangd").setup(buf, client)
      require("config.lsp.setup.java").setup(buf, client)

      -- Capability-gated keymaps (re-applied when a server registers
      -- capabilities after attaching; see setup_attach).
      capability_keymaps(client, buf)

      -- <leader>ca / <leader>cA are mapped globally by custom.code_action.setup().

      -- Inlay hints toggle
      if client:supports_method("textDocument/inlayHint") then
        vim.lsp.inlay_hint.enable(false, { bufnr = buf })
        vim.keymap.set("n", "<leader>ch", function()
          local enabled = vim.lsp.inlay_hint.is_enabled({ bufnr = buf })
          vim.lsp.inlay_hint.enable(not enabled, { bufnr = buf })
          vim.notify("Inlay hints " .. (enabled and "disabled" or "enabled"), vim.log.levels.INFO)
        end, opts("[0.12] Toggle inlay hints"))
      end

      -- [0.12-new] Code lens
      if client:supports_method("textDocument/codeLens") then
        require("custom.codelens").on_attach(client, buf)
      end

      -- [0.12-new] Workspace diagnostics
      -- if client:supports_method("workspace/diagnostic") then
      --   vim.keymap.set("n", "<leader>dW", function()
      --     vim.diagnostic.setqflist({ scope = "workspace" })
      --     vim.cmd("copen")
      --   end, opts("[0.12] Workspace diagnostics"))
      -- end

      -- [0.12-new] Linked editing range
      if client:supports_method("textDocument/linkedEditingRange") then
        local client_id = client.id
        vim.keymap.set("n", "<leader>ce", function()
          local next = not linked_editing_enabled[client_id]
          linked_editing_enabled[client_id] = next
          vim.lsp.linked_editing_range.enable(next, { client_id = client_id })
          vim.notify(
            ("Linked editing %s (%s)"):format(next and "enabled" or "disabled", client.name),
            vim.log.levels.INFO
          )
        end, opts("[0.12] Toggle linked editing ranges"))
      end

      local server_capabilities = client.server_capabilities

      if server_capabilities ~= nil then
        if server_capabilities.documentHighlightProvider then
          local hl_group = vim.api.nvim_create_augroup("lsp_doc_hl_" .. buf, { clear = true })
          vim.api.nvim_create_autocmd("CursorHold", {
            buffer = buf,
            group = hl_group,
            callback = vim.lsp.buf.document_highlight,
          })
          vim.api.nvim_create_autocmd({ "CursorMoved", "InsertEnter" }, {
            buffer = buf,
            group = hl_group,
            callback = vim.lsp.buf.clear_references,
          })
          vim.api.nvim_create_autocmd("LspDetach", {
            buffer = buf,
            group = hl_group,
            once = true,
            callback = function()
              pcall(vim.lsp.buf.clear_references)
              pcall(vim.api.nvim_del_augroup_by_name, "lsp_doc_hl_" .. buf)
            end,
          })
        end
      end
    end,
  })
end

-- ── Server configurations ─────────────────────────────────────────────────────
-- Note: jdtls is started per-project by plugins.jdtls (via nvim-jdtls).
M.servers = {
  gopls = "go",
  html = "html",
  cssls = "cssls",
  lemminx = "lemminx",
  jsonls = "jsonls",
  sqls = "sqls",
  lua_ls = "lua_ls",
  codebook = "codebook",
  typos_lsp = "typos_lsp",
  just_lsp = "just_lsp",
  vtsls = "vtsls",
  yamlls = "yamlls",
  biome = "biome",
  angularls = "angularls",
  tailwindcss = "tailwindcss",

  docker_language_server = "docker-language-server", -- Mason name
  clangd = "clangd",
  pyright = "pyright",
}

local function get_capabilities()
  local ok, blink = pcall(require, "blink.cmp")
  local caps = ok and blink.get_lsp_capabilities(nil, true) or vim.lsp.protocol.make_client_capabilities()
  -- Add universally useful extensions (Fix #14)
  caps.textDocument.foldingRange = { dynamicRegistration = false, lineFoldingOnly = true }
  caps.textDocument.colorProvider = { dynamicRegistration = false }
  return caps
end

local function ensure_mason_bin_on_path()
  local bin = vim.fs.joinpath(vim.fn.stdpath("data"), "mason", "bin")
  if vim.uv.fs_stat(bin) == nil then
    return
  end

  local sep = package.config:sub(1, 1) == "\\" and ";" or ":"
  local path = vim.env.PATH or ""
  for entry in vim.gsplit(path, sep, { plain = true }) do
    if vim.fs.normalize(entry) == vim.fs.normalize(bin) then
      return
    end
  end

  vim.env.PATH = bin .. sep .. path
end

function M.setup_lsps()
  ensure_mason_bin_on_path()

  local problems = require("utils.lsp_problems")

  -- Default setup  lsp clients
  vim.lsp.config("*", {
    capabilities = get_capabilities(),
    on_exit = problems.on_exit,
  })

  -- Configure every server first, then enable them in one call: each
  -- vim.lsp.enable() re-runs FileType handling for all open buffers.
  local names = {}
  for key, value in pairs(M.servers) do
    local ok, config = pcall(require, "config.lsp.servers." .. value)

    if ok then
      vim.lsp.config(key, config)
      names[#names + 1] = key
    else
      vim.notify("Failed to load LSP config  " .. key .. ": " .. tostring(config), vim.log.levels.WARN)
      problems.record(key, { kind = "config", reason = "has a config file that does not load", short = "config error" })
    end
  end
  table.sort(names)
  vim.lsp.enable(names, true)
  problems.setup()
end
-- ── Utility commands ──────────────────────────────────────────────────────────
local function setup_commands()
  -- [0.12-new] vim.lsp.get_configs() – list all configured servers
  vim.api.nvim_create_user_command("LspConfigs", function()
    local configs = vim.lsp.get_configs()
    local names = vim.tbl_keys(configs)
    table.sort(names)
    vim.notify("Configured LSPs:\n  " .. table.concat(names, "\n  "), vim.log.levels.INFO)
  end, { desc = "[0.12] List all configured LSP servers" })

  -- [0.12-new] vim.lsp.is_enabled() – lightweight enabled check
  vim.api.nvim_create_user_command("LspIsEnabled", function(o)
    local name = o.args ~= "" and o.args or "lua_ls"
    local enabled = vim.lsp.is_enabled(name)
    vim.notify(name .. ": " .. (enabled and "ENABLED" or "DISABLED"), vim.log.levels.INFO)
  end, { nargs = "?", desc = "[0.12] Check if LSP config is enabled" })

  -- [0.12-new] vim.diagnostic.status() summary
  vim.api.nvim_create_user_command("DiagStatus", function()
    vim.notify("Diagnostics: " .. vim.diagnostic.status(), vim.log.levels.INFO)
  end, { desc = "[0.12] Show diagnostic status string" })
end

-- ── Handler Guards ────────────────────────────────────────────────────────────
local function setup_handler_guards()
  -- Only methods that still dispatch through vim.lsp.handlers. Since 0.11,
  -- hover and signatureHelp use their own callbacks and never reach these.
  local guarded_methods = {
    "textDocument/documentHighlight",
    "textDocument/documentSymbol",
  }

  for _, method in ipairs(guarded_methods) do
    local original_handler = vim.lsp.handlers[method]
    if original_handler then
      vim.lsp.handlers[method] = function(err, result, ctx, config)
        local bufnr = ctx and ctx.bufnr
        if bufnr and (not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr)) then
          return
        end
        return original_handler(err, result, ctx, config)
      end
    end
  end
end

-- ── Public entry point ────────────────────────────────────────────────────────
function M.setup()
  -- Colour swatches come from nvim-highlight-colors (plugins/color-highlight,
  -- all filetypes incl. Tailwind); LSP document colours would draw the same
  -- backgrounds a second time in CSS/HTML/JSX.
  vim.lsp.document_color.enable(false)

  -- LSP reference highlights (set once instead of on every LspAttach).
  local function set_reference_hl()
    vim.api.nvim_set_hl(0, "LspReferenceRead", { link = "MatchParen" })
    vim.api.nvim_set_hl(0, "LspReferenceText", { link = "MatchParen" })
    vim.api.nvim_set_hl(0, "LspReferenceWrite", { link = "MatchParen" })
  end
  set_reference_hl()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("config_lsp_hl", { clear = true }),
    callback = set_reference_hl,
  })

  setup_diagnostics()
  setup_attach()
  setup_commands()
  setup_handler_guards()
  require("utils.lsp_watch").setup()

  -- Initialize custom LSP enhancements
  pcall(function()
    require("custom.codelens").setup()
  end)
end

return M
