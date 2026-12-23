--------------------------------------------------------------------------------
-- custom/workspace_manager/actions.lua
-- stash / restore / toggle / terminate / remove / rename.
--------------------------------------------------------------------------------
local M = {}

-- ── Source-window detection ───────────────────────────────────────────────────
-- A "source" window is ordinary project/file editing: not stashed by default
-- (see providers.lua's generic catch-all — it would otherwise happily grab
-- main.ts). Pass { force = true } to stash one anyway.
local function is_source_window(win)
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  if vim.api.nvim_win_get_config(win).relative ~= "" then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  return vim.bo[buf].buftype == "" and vim.fn.buflisted(buf) == 1
end

-- ── Focus history ──────────────────────────────────────────────────────────────
-- Computed on demand at stash time from the CURRENT window layout — not a
-- background-tracked history. There is nothing to get stale and nothing
-- running when nothing is stashed.
local function find_fallback_window(exclude)
  local ok, altwin = pcall(function()
    return vim.fn.win_getid(vim.fn.winnr("#"))
  end)
  if ok and altwin ~= 0 and altwin ~= exclude and is_source_window(altwin) then
    return altwin
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if win ~= exclude and is_source_window(win) then
      return win
    end
  end
  for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
      if win ~= exclude and is_source_window(win) then
        return win
      end
    end
  end
  return nil
end

-- ── Stale-buffer cleanup ───────────────────────────────────────────────────────
-- Registered lazily, once, the first time anything is stashed. Per-buffer and
-- `once = true`: no scanning, nothing left running once each fires. The augroup
-- itself is owned by state.lua, so it survives a reload of this module.

--- Which buffer (if any) backs this item and could be deleted out from under
--- it while hidden. Panel/layout providers (managed_terminal, dap,
--- overseer_panel) own their own multi-window lifecycle and are not tracked
--- here — see providers.lua.
local function buf_to_watch(item)
  if item.provider == "generic" then
    return item.meta.buf
  elseif item.provider == "float_term" then
    -- package.loaded, not require(): see providers.lua's float_term.detect.
    local floating = package.loaded["ui.float"]
    if floating then
      local f = floating.get(item.meta.float_id)
      return f and f.buf
    end
  end
  return nil
end

local function ensure_cleanup_autocmd(item)
  local buf = buf_to_watch(item)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local state = require("custom.workspace_manager.state")
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = state.ensure_cleanup_augroup(),
    buffer = buf,
    once = true,
    callback = function()
      if state.pop(item.id) then
        vim.notify('Workspace: "' .. item.label .. '" was deleted while stashed', vim.log.levels.WARN)
      end
    end,
  })
end

-- ── Public actions ─────────────────────────────────────────────────────────────

--- @param opts? { win?: integer, force?: boolean, notify?: boolean, label?: string }
--- @return integer|nil id
function M.stash(opts)
  opts = opts or {}
  local win = opts.win or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(win) then
    return nil
  end

  if is_source_window(win) and not opts.force then
    if opts.notify ~= false then
      vim.notify("Workspace: nothing to stash here (it's a regular file window)", vim.log.levels.INFO)
    end
    return nil
  end

  local buf = vim.api.nvim_win_get_buf(win)
  local providers = require("custom.workspace_manager.providers")
  local state = require("custom.workspace_manager.state")
  local provider = providers.match(win, buf)
  if not provider then
    return nil
  end

  if provider.singleton and state.find_by_provider(provider.name) then
    if opts.notify ~= false then
      vim.notify("Workspace: already stashed", vim.log.levels.INFO)
    end
    return nil
  end

  -- Which tabpage this came from, so restore can put it back there instead of
  -- dropping it into whichever tab happens to be current.
  local tabpage = vim.api.nvim_win_get_tabpage(win)

  -- Provider calls are wrapped: a throw inside any adapter (a plugin API that
  -- moved, a vim.cmd that raises) must read as "could not stash" rather than
  -- surfacing a raw traceback.
  local ok_capture, meta = pcall(provider.capture, win, buf)
  if not ok_capture then
    if opts.notify ~= false then
      vim.notify(
        "Workspace: could not stash this window (" .. provider.name .. ": " .. tostring(meta) .. ")",
        vim.log.levels.WARN
      )
    end
    return nil
  end

  local ok_label, label = pcall(function()
    return opts.label or provider.label(meta)
  end)
  if not ok_label then
    label = provider.name
  end
  local fallback = find_fallback_window(win)

  local ok_hide, hidden = pcall(provider.hide, win, meta)
  if not ok_hide or not hidden then
    if opts.notify ~= false then
      vim.notify('Workspace: could not stash "' .. label .. '"', vim.log.levels.WARN)
    end
    return nil
  end

  local item = state.push({
    provider = provider.name,
    label = label,
    meta = meta,
    tabpage = tabpage,
  })
  ensure_cleanup_autocmd(item)

  if fallback and vim.api.nvim_win_is_valid(fallback) then
    pcall(vim.api.nvim_set_current_win, fallback)
  end

  if opts.notify ~= false then
    vim.notify("Stashed: " .. label, vim.log.levels.INFO)
  end
  return item.id
end

--- @param opts? { id?: integer, notify?: boolean }
--- @return boolean
function M.restore(opts)
  opts = opts or {}
  local state = require("custom.workspace_manager.state")
  local item = opts.id and state.get(opts.id) or state.peek()
  if not item then
    if opts.notify ~= false then
      vim.notify("Workspace: nothing to restore", vim.log.levels.INFO)
    end
    return false
  end

  -- Put it back in the tabpage it came from. Geometry was captured against
  -- that tab's layout, and "the exact same window back" is the whole promise;
  -- without this, a terminal stashed in tab 1 reappeared in whatever tab was
  -- current. If that tabpage is gone, fall through to the current one.
  local switched_tab = false
  if item.tabpage and vim.api.nvim_tabpage_is_valid(item.tabpage) then
    if item.tabpage ~= vim.api.nvim_get_current_tabpage() then
      switched_tab = pcall(vim.api.nvim_set_current_tabpage, item.tabpage)
    end
  end

  local providers = require("custom.workspace_manager.providers")
  local provider = providers.get(item.provider)
  -- pcall, and treat a throw exactly like a falsy return: without this a
  -- raising provider escaped as a traceback AND skipped the state.pop below,
  -- leaving the item stuck in the registry with no way to restore or drop it.
  local result
  if provider then
    local ok_restore, res = pcall(provider.restore, item.meta)
    result = ok_restore and res or nil
  end
  -- Panel providers (managed_terminal, dap, overseer_panel, quickfix) answer
  -- `true` for "I opened myself" without proving anything appeared. If the
  -- plugin's open() silently no-ops we would otherwise pop the item and report
  -- "Restored", with nothing on screen and no way back. Confirm a window the
  -- provider recognises is actually present.
  if result == true and provider.detect then
    local found = false
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_is_valid(win) then
        local ok_detect, matched = pcall(provider.detect, win, vim.api.nvim_win_get_buf(win))
        if ok_detect and matched then
          found = true
          break
        end
      end
    end
    if not found then
      result = nil
    end
  end

  if not result then
    vim.notify(
      'Workspace: could not restore "' .. item.label .. '" (its window/buffer/task no longer exists)',
      vim.log.levels.WARN
    )
    state.pop(item.id)
    return false
  end

  state.pop(item.id)
  if type(result) == "number" then
    pcall(vim.api.nvim_set_current_win, result)
  end
  if opts.notify ~= false then
    -- Say so when restoring moved the user, rather than silently jumping tabs.
    local where = switched_tab and " (switched tab)" or ""
    vim.notify("Restored: " .. item.label .. where, vim.log.levels.INFO)
  end
  return true
end

--- Minimize/restore in one key: stash the current window if it's a
--- stashable auxiliary UI, otherwise restore the most recently stashed item.
function M.toggle()
  local win = vim.api.nvim_get_current_win()
  if not is_source_window(win) then
    local id = M.stash({ win = win, notify = false })
    if id then
      local state = require("custom.workspace_manager.state")
      vim.notify("Stashed: " .. state.get(id).label, vim.log.levels.INFO)
      return true
    end
  end
  return M.restore()
end

--- Drop an item from the registry without restoring it.
function M.remove(id)
  local state = require("custom.workspace_manager.state")
  local item = state.pop(id)
  if item then
    vim.notify('Workspace: removed "' .. item.label .. '" (left as-is, not restored)', vim.log.levels.INFO)
    return true
  end
  return false
end

--- Explicitly terminate the underlying process/session, then drop it.
--- Distinct from remove(): remove() leaves the terminal/session running
--- hidden; terminate() ends it.
function M.terminate(id)
  local state = require("custom.workspace_manager.state")
  local item = id and state.get(id) or state.peek()
  if not item then
    return false
  end
  -- Remove from the registry BEFORE deleting anything: provider.terminate()
  -- may synchronously delete a buffer, which fires the BufWipeout/BufDelete
  -- cleanup autocmd (see ensure_cleanup_autocmd) inline. Popping first makes
  -- that autocmd a no-op instead of emitting a spurious "deleted while
  -- stashed" warning for a deletion we ourselves just asked for.
  state.pop(item.id)
  local providers = require("custom.workspace_manager.providers")
  local provider = providers.get(item.provider)
  if provider and provider.terminate then
    local ok_term, err = pcall(provider.terminate, item.meta)
    if not ok_term then
      -- The item is already out of the registry, so report the failure rather
      -- than claiming a clean kill.
      vim.notify(
        'Workspace: terminating "' .. item.label .. '" failed (' .. tostring(err) .. ")",
        vim.log.levels.ERROR
      )
      return false
    end
  end
  vim.notify('Workspace: terminated "' .. item.label .. '"', vim.log.levels.WARN)
  return true
end

--- `terminate`, asked for by a person: it ends a process, so ask first.
---@param id integer|nil
---@param done fun(terminated: boolean)|nil
function M.confirm_terminate(id, done)
  local state = require("custom.workspace_manager.state")
  local item = id and state.get(id) or state.peek()
  if not item then
    vim.notify("Workspace: nothing stashed", vim.log.levels.INFO)
    return
  end
  vim.ui.select({ "End it", "Keep it" }, { prompt = 'End "' .. item.label .. '"?' }, function(_, choice)
    local yes = choice == 1
    if yes then
      M.terminate(item.id)
    end
    if done then
      done(yes)
    end
  end)
end

function M.rename(id, name)
  local state = require("custom.workspace_manager.state")
  local item = id and state.get(id) or state.peek()
  if not item or not name or name == "" then
    return false
  end
  item.label = name
  return true
end

--- Empty the registry.
--- @param opts? { terminate?: boolean }
---   terminate = true also kills each item's underlying process/session. Without
---   it the hidden windows stay hidden with no registry entry, which strands
---   anything still running (see :WorkspaceClear's warning).
--- @return integer count
function M.clear(opts)
  opts = opts or {}
  local state = require("custom.workspace_manager.state")
  local providers = require("custom.workspace_manager.providers")
  local n = state.count()
  for _ = 1, n do
    local item = state.pop()
    if item and opts.terminate then
      local provider = providers.get(item.provider)
      if provider and provider.terminate then
        pcall(provider.terminate, item.meta)
      end
    end
  end
  return n
end

M._is_source_window = is_source_window -- exposed for tests only

return M
