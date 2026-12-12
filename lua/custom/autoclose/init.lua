-- =============================================================================
-- lua/custom/autoclose/init.lua
-- Entry point and bootstrap loader for smart editing
-- =============================================================================

local config = require("custom.autoclose.config")
local rules = require("custom.autoclose.rules")
local handlers = require("custom.autoclose.handlers")
local surround = require("custom.autoclose.surround")

local M = {}
local did_setup = false

-- ── Insert-mode mappings (buffer-local) ─────────────────────────────────────
--
-- Pairing maps are attached per buffer, only where pairing applies (file
-- buffers in enabled filetypes; see rules.buffer_enabled).  Prompts,
-- pickers, terminals and disabled filetypes never run autoclose code, and
-- other plugins' buffer-local maps there are left alone.

local ATTACHED = "autoclose_attached"

---Insert-mode lhs → expr callback for the configured pairs.
local function insert_maps()
  local maps = {}
  local pairs_map = config.get("pairs")

  for open, close in pairs(pairs_map) do
    if open == close then
      -- Identical delimiters (quotes): skip-over vs pair vs raw insert.
      maps[open] = {
        desc = "Smart quote: " .. open,
        fn = function()
          return handlers.handle_quote(open, rules.can_close(open, close))
        end,
      }
    else
      maps[open] = {
        desc = "Smart close: " .. open,
        fn = function()
          if rules.can_close(open, close) then
            return open .. close .. handlers.LEFT
          end
          return open
        end,
      }
    end
  end

  for closer in pairs(config.get("closers")) do
    if pairs_map[closer] ~= closer then
      maps[closer] = {
        desc = "Smart skip: " .. closer,
        fn = function()
          return handlers.handle_close(closer)
        end,
      }
    end
  end

  maps["<BS>"] = { desc = "Smart backspace delete", fn = handlers.handle_backspace }
  local fast_wrap = config.get("keymaps").fast_wrap
  if fast_wrap and fast_wrap ~= "" then
    maps[fast_wrap] = { desc = "Fast wrap: move closer past next expression", fn = handlers.fast_wrap, expr = false }
  end
  maps["<CR>"] = { desc = "Smart CR brace expansion", fn = handlers.handle_cr }
  return maps
end

---Attach the insert-mode maps to `buf` when pairing applies there.
---@param buf integer
function M.attach(buf)
  if not vim.api.nvim_buf_is_valid(buf) or vim.b[buf][ATTACHED] then
    return
  end
  if not rules.buffer_enabled(buf) then
    return
  end
  for lhs, m in pairs(insert_maps()) do
    vim.keymap.set("i", lhs, m.fn, { buffer = buf, expr = m.expr ~= false, desc = m.desc })
  end
  vim.b[buf][ATTACHED] = true
end

---Remove the insert-mode maps from `buf`.
---@param buf integer
function M.detach(buf)
  if not vim.api.nvim_buf_is_valid(buf) or not vim.b[buf][ATTACHED] then
    return
  end
  for lhs in pairs(insert_maps()) do
    pcall(vim.keymap.del, "i", lhs, { buffer = buf })
  end
  vim.b[buf][ATTACHED] = nil
end

---Re-evaluate `buf` (filetype/buftype may have changed since attaching).
local function sync(buf)
  if rules.buffer_enabled(buf) then
    M.attach(buf)
  else
    M.detach(buf)
  end
end

---Toggle smart editing globally
function M.toggle()
  config.current.enabled = not config.current.enabled
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      sync(buf)
    end
  end
  local status = config.current.enabled and "enabled" or "disabled"
  vim.notify("[autoclose] smart context editing " .. status, vim.log.levels.INFO)
end

---Initialize smart editing configuration and set up keybindings
---@param opts? table User override options
function M.setup(opts)
  if did_setup then
    return
  end
  did_setup = true

  -- Merge configurations
  config.current = vim.tbl_deep_extend("force", config.defaults, opts or {})

  vim.api.nvim_create_user_command("AutoCloseToggle", function()
    M.toggle()
  end, { desc = "Toggle smart editing globally" })

  -- Attach on buffer entry and whenever filetype/buftype settle (FileType
  -- runs after BufEnter for new files; OptionSet catches buftype changes
  -- made after creation, e.g. prompt buffers).
  local group = vim.api.nvim_create_augroup("AutoCloseAttach", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "FileType" }, {
    group = group,
    callback = function(ev)
      sync(ev.buf)
    end,
  })
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "buftype",
    callback = function()
      sync(vim.api.nvim_get_current_buf())
    end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      sync(buf)
    end
  end

  -- ── 4. Register Surround Keymaps ────────────────────────────────────────────
  local km = config.get("keymaps")

  -- Visual mode surround wrapping
  if km.surround_visual then
    vim.keymap.set("x", km.surround_visual, function()
      surround.visual_surround()
    end, { desc = "Surround visual selection" })
  end

  -- Normal mode surround utilities
  if km.surround_normal then
    vim.keymap.set("n", km.surround_normal, function()
      surround.word_surround()
    end, { desc = "Surround word under cursor" })
  end

  -- Operator surround: <leader>as{motion}{char}, dot-repeatable
  if km.surround_operator then
    vim.keymap.set("n", km.surround_operator, surround.operator, { expr = true, desc = "Surround motion" })
  end

  -- Normal mode surround treesitter node
  if km.surround_node then
    vim.keymap.set("n", km.surround_node, function()
      surround.node_surround()
    end, { desc = "Surround Treesitter node under cursor" })
  end

  -- Normal mode delete surround
  if km.surround_delete then
    vim.keymap.set("n", km.surround_delete, function()
      surround.delete_surround()
    end, { desc = "Delete surrounding pair" })
  end

  -- Normal mode replace surround
  if km.surround_replace then
    vim.keymap.set("n", km.surround_replace, function()
      surround.replace_surround()
    end, { desc = "Replace surrounding pair" })
  end

  -- Global Toggle Keymap
  if km.toggle then
    vim.keymap.set("n", km.toggle, function()
      M.toggle()
    end, { desc = "Toggle smart editing globally" })
  end
end

return M
