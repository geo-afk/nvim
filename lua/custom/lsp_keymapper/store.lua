--- lsp-keymapper/store.lua
--- Lightweight JSON-based persistence layer.
--- Bindings are stored in `stdpath("data")/custom/lsp_keymapper/bindings.json`
--- as:  { ["<client_name>"] = { { cap_key, lhs }, … } }

local M = {}

local function data_path()
  -- joinpath, not concatenation: stdpath("data") carries no trailing separator,
  -- so `stdpath("data") .. "custom/…"` pointed at a SIBLING directory
  -- (…/nvim-datacustom/lsp_keymapper/) instead of a subdirectory of the data
  -- directory, and every saved binding went somewhere nothing reads from.
  return vim.fs.joinpath(vim.fn.stdpath("data"), "custom", "lsp_keymapper", "bindings.json")
end

local function write_all(path, all)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  vim.fn.writefile({ vim.json.encode(all) }, path)
end

--- Load all saved bindings from disk.
--- @return table<string, table[]>  keyed by client name
function M.load_all()
  local path = data_path()
  local ok, content = pcall(vim.fn.readfile, path)
  if not ok or not content or #content == 0 then
    return {}
  end
  local raw = table.concat(content, "\n")
  -- Guarded: init.lua's auto_apply calls this on every LspAttach, so a
  -- truncated or hand-edited file must degrade to "no saved bindings" rather
  -- than throwing in every buffer that attaches a language server.
  local ok_decode, decoded = pcall(vim.json.decode, raw)
  if not ok_decode then
    vim.notify("lsp-keymapper: ignoring unreadable " .. path, vim.log.levels.WARN)
    return {}
  end
  return type(decoded) == "table" and decoded or {}
end

--- Persist a single binding entry for a client.
---
--- @param client_name  string  LSP client name, e.g. "lua_ls"
--- @param cap_key      string  Capability key, e.g. "hoverProvider"
--- @param lhs          string  The key sequence chosen by the user
function M.save(client_name, cap_key, lhs)
  local path = data_path()
  local all = M.load_all()
  local entries = all[client_name] or {}

  -- Remove any existing entry for this cap_key so we don't duplicate
  local filtered = {}
  for _, e in ipairs(entries) do
    if e.cap_key ~= cap_key then
      table.insert(filtered, e)
    end
  end

  table.insert(filtered, { cap_key = cap_key, lhs = lhs })
  all[client_name] = filtered

  write_all(path, all)
end

--- Return the saved bindings for a specific client.
---
--- @param client_name  string
--- @return table[]  list of { cap_key, lhs }
function M.load(client_name)
  local all = M.load_all()
  return all[client_name] or {}
end

--- Delete a single saved binding for a client.
---
--- @param client_name  string
--- @param cap_key      string
function M.delete(client_name, cap_key)
  local path = data_path()
  local all = M.load_all()
  local entries = all[client_name] or {}
  local filtered = {}
  for _, e in ipairs(entries) do
    if e.cap_key ~= cap_key then
      table.insert(filtered, e)
    end
  end
  all[client_name] = filtered
  write_all(path, all)
end

--- Wipe all saved bindings for a client (useful for resetting).
---
--- @param client_name  string
function M.clear(client_name)
  local path = data_path()
  local all = M.load_all()
  all[client_name] = nil
  write_all(path, all)
end

return M
