--- lsp-keymapper/keymap.lua
--- Utilities for inspecting existing keymaps and registering new ones.

local M = {}

--- `lhs` as the bytes it is typed as: "<leader>ca" and " ca" are one key.
--- @param lhs string
--- @return string
function M.raw(lhs)
  return vim.api.nvim_replace_termcodes(lhs, true, true, true)
end

--- Find the mapping of `lhs`, however either side spells it.
--- @param lhs string
--- @param mode string
--- @param bufnr integer
--- @return vim.api.keyset.get_keymap|nil
function M.lookup(lhs, mode, bufnr)
  local wanted = M.raw(lhs)
  -- Buffer-local first: it is the one that answers.
  for _, maps in ipairs({ vim.api.nvim_buf_get_keymap(bufnr or 0, mode), vim.api.nvim_get_keymap(mode) }) do
    for _, map in ipairs(maps) do
      if (map.lhsraw or map.lhs) == wanted or map.lhsrawalt == wanted then
        return map
      end
    end
  end
  return nil
end

--- Remove a binding made by `M.set`.
--- @param bufnr integer
--- @param modes string[]
--- @param lhs string
function M.unset(bufnr, modes, lhs)
  for _, mode in ipairs(modes) do
    pcall(vim.keymap.del, mode, lhs, { buffer = bufnr })
  end
end

--- Check whether a given key sequence is already mapped in a buffer.
--- Returns the conflicting map entry, or nil if the key is free.
---
--- @param lhs    string   The key sequence to check, e.g. "gd" or "<leader>rn"
--- @param mode   string   The mode to check, e.g. "n"
--- @param bufnr  integer  Buffer handle (0 = current)
--- @return vim.api.keyset.get_keymap|nil
function M.find_conflict(lhs, mode, bufnr)
  return M.lookup(lhs, mode, bufnr)
end

--- Describe a keymap entry as a short human-readable string.
---
--- @param map vim.api.keyset.get_keymap
--- @return string
function M.describe(map)
  if not map then
    return "(none)"
  end

  local rhs = map.desc or map.rhs or "a Lua function"
  local src = map.buffer and map.buffer ~= 0 and "buf-local" or "global"
  return string.format("%s (%s)", rhs, src)
end

--- Register a buffer-local keymap for a given LSP action.
---
--- @param bufnr   integer    Buffer handle
--- @param modes   string[]   Modes, e.g. { "n" }
--- @param lhs     string     Key sequence chosen by the user
--- @param fn      function   The LSP handler to bind
--- @param label   string     Description for `which-key` / docs
function M.set(bufnr, modes, lhs, fn, label)
  for _, mode in ipairs(modes) do
    vim.keymap.set(mode, lhs, fn, {
      buffer = bufnr,
      desc = label,
      noremap = true,
      silent = true,
    })
  end
end

--- Bulk-register a set of mappings from the persistent store.
--- `mappings` is a list of `{ lhs, cap_key }` records as persisted by the UI.
---
--- @param bufnr    integer
--- @param mappings table[]  Each entry: { lhs = string, cap_key = string }
--- @param registry table<string, LspCapabilityDef>
function M.apply_bulk(bufnr, mappings, registry)
  for _, entry in ipairs(mappings) do
    local def = registry[entry.cap_key]
    if def then
      M.set(bufnr, def.modes, entry.lhs, def.fn, def.label)
    end
  end
end

return M
