-- custom/explorer/fileops.lua
--
-- Keeps language servers and open buffers consistent with explorer file
-- operations.
--
-- Rename / move (LSP spec order):
--   1. workspace/willRenameFiles  → server may return a WorkspaceEdit (e.g.
--      updated imports), which is applied before touching the disk
--   2. rename on disk (caller)
--   3. retarget loaded buffers to their new path
--   4. workspace/didRenameFiles
--
-- Delete:
--   1. workspace/willDeleteFiles  → apply returned edit
--   2. close buffers of the deleted paths (caller does this before deleting)
--   3. delete on disk (caller)
--   4. workspace/didDeleteFiles
--
-- Only servers whose fileOperations filters match the path are contacted.

local tree = require("custom.explorer.tree")

local api = vim.api
local ms = vim.lsp.protocol.Methods

local M = {}

-- willRename/willDelete block until the server answers; keep this bounded.
local WILL_TIMEOUT_MS = 2000

-- ── Capability / filter matching ──────────────────────────────────────────

---@param client vim.lsp.Client
---@param op string fileOperations key, e.g. "willRename"
---@param path string normalised absolute path
---@param is_dir boolean
local function op_matches(client, op, path, is_dir)
  local ws = client.server_capabilities and client.server_capabilities.workspace
  local reg = ws and ws.fileOperations and ws.fileOperations[op]
  if not reg then
    return false
  end
  for _, filter in ipairs(reg.filters or {}) do
    local pat = filter.pattern
    if (filter.scheme == nil or filter.scheme == "file") and pat and pat.glob then
      if pat.matches == nil or (pat.matches == "folder") == is_dir then
        local glob, subject = pat.glob, path
        if pat.options and pat.options.ignoreCase then
          glob, subject = glob:lower(), subject:lower()
        end
        local ok, matcher = pcall(vim.glob.to_lpeg, glob)
        if ok and matcher:match(subject) then
          return true
        end
      end
    end
  end
  return false
end

---Clients that registered `op` for at least one of `entries`, with the
---matching entries for each.
---@param op string
---@param entries {path: string, is_dir: boolean}[]
---@return {client: vim.lsp.Client, entries: table[]}[]
local function interested_clients(op, entries)
  local out = {}
  for _, client in ipairs(vim.lsp.get_clients()) do
    local matched = {}
    for _, e in ipairs(entries) do
      if op_matches(client, op, e.path, e.is_dir) then
        matched[#matched + 1] = e
      end
    end
    if #matched > 0 then
      out[#out + 1] = { client = client, entries = matched }
    end
  end
  return out
end

local function is_dir(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "directory"
end

local function uri(path)
  return vim.uri.from_fname(path)
end

---Send a will* request and apply the returned WorkspaceEdit.
local function request_will(op, method, entries, to_params)
  for _, it in ipairs(interested_clients(op, entries)) do
    local client = it.client
    local resp = client:request_sync(method, to_params(it.entries), WILL_TIMEOUT_MS, 0)
    if resp and resp.err then
      vim.notify(
        ("[explorer] %s: %s failed: %s"):format(client.name, method, resp.err.message or vim.inspect(resp.err)),
        vim.log.levels.WARN
      )
    elseif resp and resp.result then
      vim.lsp.util.apply_workspace_edit(resp.result, client.offset_encoding)
    end
  end
end

local function notify_did(op, method, entries, to_params)
  for _, it in ipairs(interested_clients(op, entries)) do
    it.client:notify(method, to_params(it.entries))
  end
end

-- ── Rename / move ─────────────────────────────────────────────────────────

---@alias ExplorerRenamePair {old: string, new: string, is_dir?: boolean}

local function rename_entries(pairs_)
  local entries = {}
  for _, p in ipairs(pairs_) do
    local d = p.is_dir
    if d == nil then
      d = is_dir(p.old) or is_dir(p.new)
    end
    -- Filters are matched against the old path for will*, new for did*.
    entries[#entries + 1] = { path = tree.norm(p.old), new = tree.norm(p.new), is_dir = d }
  end
  return entries
end

local function rename_params(entries)
  local files = {}
  for _, e in ipairs(entries) do
    files[#files + 1] = { oldUri = uri(e.path), newUri = uri(e.new) }
  end
  return { files = files }
end

---Call before renaming on disk.
---@param pairs_ ExplorerRenamePair[]
function M.will_rename(pairs_)
  request_will("willRename", ms.workspace_willRenameFiles, rename_entries(pairs_), rename_params)
end

---Call after renaming on disk (and after rename_buffers).
---@param pairs_ ExplorerRenamePair[]
function M.did_rename(pairs_)
  notify_did("didRename", ms.workspace_didRenameFiles, rename_entries(pairs_), rename_params)
end

---Loaded buffers whose file is `path` or lives under it.
---@return {buf: integer, path: string}[]
local function buffers_under(path)
  path = tree.norm(path)
  local out = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
      local name = api.nvim_buf_get_name(buf)
      if name ~= "" then
        local norm = tree.norm(name)
        if norm == path or vim.startswith(norm, path .. "/") then
          out[#out + 1] = { buf = buf, path = norm }
        end
      end
    end
  end
  return out
end

---Point open buffers at their new paths so saving them writes the new file
---instead of silently recreating the old one.
---@param pairs_ ExplorerRenamePair[]
function M.rename_buffers(pairs_)
  for _, p in ipairs(pairs_) do
    local old_root, new_root = tree.norm(p.old), tree.norm(p.new)
    for _, b in ipairs(buffers_under(old_root)) do
      local new_path = new_root .. b.path:sub(#old_root + 1)
      local ok = pcall(api.nvim_buf_set_name, b.buf, new_path)
      if ok then
        -- nvim_buf_set_name leaves an unlisted placeholder buffer with the
        -- old name; drop it so the old path cannot be resurrected from it.
        local stale = vim.fn.bufnr(b.path)
        if stale > 0 and stale ~= b.buf and not api.nvim_buf_is_loaded(stale) then
          pcall(api.nvim_buf_delete, stale, { force = true })
        end
        -- Unmodified buffers are reloaded so 'notedited' is cleared and a
        -- later :w just works.  Modified buffers keep their changes; :w will
        -- ask for ! rather than overwrite anything unexpectedly.
        if not vim.bo[b.buf].modified then
          pcall(api.nvim_buf_call, b.buf, function()
            vim.cmd("silent! edit!")
          end)
        end
      end
    end
  end
end

-- ── Create ────────────────────────────────────────────────────────────────

local function file_params(entries)
  local files = {}
  for _, e in ipairs(entries) do
    files[#files + 1] = { uri = uri(e.path) }
  end
  return { files = files }
end

---Call before creating on disk: a server may fill the new file in (a package
---declaration, a module header).
---@param entries {path: string, is_dir: boolean}[]
function M.will_create(entries)
  request_will("willCreate", ms.workspace_willCreateFiles, entries, file_params)
end

---@param entries {path: string, is_dir: boolean}[]
function M.did_create(entries)
  notify_did("didCreate", ms.workspace_didCreateFiles, entries, file_params)
end

-- ── Delete ────────────────────────────────────────────────────────────────

local function delete_entries(paths)
  local entries = {}
  for _, p in ipairs(paths) do
    entries[#entries + 1] = { path = tree.norm(p), is_dir = is_dir(p) }
  end
  return entries
end

---Call before deleting on disk.
---@param paths string[]
function M.will_delete(paths)
  request_will("willDelete", ms.workspace_willDeleteFiles, delete_entries(paths), file_params)
end

---Call after deleting on disk with the paths that were actually removed.
---Directory-ness cannot be stat'ed any more, so callers pass it along.
---@param entries {path: string, is_dir: boolean}[]
function M.did_delete(entries)
  notify_did("didDelete", ms.workspace_didDeleteFiles, entries, file_params)
end

---Close buffers for paths about to be deleted, keeping window layout.
---Modified buffers are left open (their unsaved changes are not discarded)
---and returned so the caller can warn about them.
---@param paths string[]
---@return string[] kept paths of modified buffers that were left open
function M.close_buffers(paths)
  local kept = {}
  for _, path in ipairs(paths) do
    for _, b in ipairs(buffers_under(path)) do
      if vim.bo[b.buf].modified then
        kept[#kept + 1] = b.path
      else
        -- Swap every window showing the buffer to another buffer first so
        -- deleting it never closes a window.
        for _, win in ipairs(vim.fn.win_findbuf(b.buf)) do
          pcall(api.nvim_win_call, win, function()
            local alt = vim.fn.bufnr("#")
            if alt > 0 and alt ~= b.buf and vim.bo[alt].buflisted then
              vim.cmd("buffer " .. alt)
            else
              vim.cmd("enew")
            end
          end)
        end
        pcall(api.nvim_buf_delete, b.buf, { force = true })
      end
    end
  end
  return kept
end

return M
