-- lua/custom/loader/events.lua
-- Event-triggered module loading via Neovim autocmds.
--
-- Design principles:
--   • One autocmd per distinct (events × pattern) pair -- never per module.
--     Multiple modules that share the same trigger are batched under one autocmd.
--   • Teardown is manual, not once=true: the autocmd fires, loads all
--     subscribers, and self-destructs only once none of them are still
--     cond-skipped. Avoids the "100 autocmds that fire on every FileType"
--     trap while still giving cond=false modules another chance next firing.
--   • The autocmd group is named deterministically so re-registration is safe
--     across hot-reloads.

local M = {}
local utils = require("custom.loader.utils")
local state = require("custom.loader.state")

-- Registered batch groups: group_key -> { augroup_name, subscriber_list }
local _groups = {}

-- Modules whose trigger fired before VimEnter but asked (spec.after_enter)
-- to stay off the first screen: loaded on the first tick after VimEnter.
local _after_enter = nil

local function load_after_enter(mod, trigger)
  if not _after_enter then
    _after_enter = {}
    vim.api.nvim_create_autocmd("VimEnter", {
      once = true,
      callback = function()
        vim.schedule(function()
          local queued = _after_enter
          _after_enter = nil
          local core = require("custom.loader.core")
          for _, item in ipairs(queued) do
            core.load(item.mod, { trigger = item.trigger .. " (after VimEnter)" })
          end
        end)
      end,
    })
  end
  _after_enter[#_after_enter + 1] = { mod = mod, trigger = trigger }
end

--- Load `mod` (spec.paced) once the file that asked for it is on the screen,
--- its dependencies first, and one module per turn of the event loop.
local function load_paced(mod, trigger)
  local core = require("custom.loader.core")
  local scheduler = require("custom.loader.scheduler")
  local function start()
    for _, name in ipairs(core.steps(mod)) do
      scheduler.schedule_paced(function()
        core.load(name, { trigger = name == mod and trigger .. " (paced)" or "dependency" })
      end)
    end
  end
  if vim.v.vim_did_enter == 1 then
    start()
  else
    vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = vim.schedule_wrap(start) })
  end
end

-- ── Internal ──────────────────────────────────────────────────────────────────

local function group_key(events, pattern)
  return table.concat(events, ",") .. "|" .. (pattern or "*")
end

local function augroup_name(key)
  -- Sanitise: autocmd group names must not contain special chars.
  return "LoaderEv_" .. key:gsub("[^%w_]", "_"):sub(1, 60)
end

local function make_group(events, pattern)
  local key = group_key(events, pattern)
  if _groups[key] then
    return _groups[key]
  end

  local name = augroup_name(key)
  local aug = vim.api.nvim_create_augroup(name, { clear = true })
  local group = { key = key, name = name, id = aug, mods = {} }
  _groups[key] = group

  local is_filetype = false
  for _, e in ipairs(events) do
    if e == "FileType" then
      is_filetype = true
      break
    end
  end

  local ac_opts = {
    group = aug,
    -- Teardown is managed manually below, never by once=true: a module whose
    -- `cond` is false on this firing must get another chance on a later one
    -- instead of being permanently orphaned once the autocmd self-destructs.
    once = false,
    callback = function(ev)
      -- Guard: only trigger on normal buffers for FileType events
      if is_filetype and vim.bo[ev.buf].buftype ~= "" then
        return
      end

      local modules = require("custom.loader.modules")
      local core = require("custom.loader.core")

      -- Keep only mods still cond-skipped; loaded/failed mods are terminal
      -- and drop out. Tear down only once nothing is left to retry.
      local retry = {}
      for _, mod in ipairs(group.mods) do
        local spec = modules.get(mod)
        if spec and spec.paced then
          load_paced(mod, ev.event)
        elseif spec and spec.after_enter and vim.v.vim_did_enter == 0 then
          load_after_enter(mod, ev.event)
        else
          core.load(mod, { trigger = ev.event })
          if modules.get_state(mod) == modules.S.SKIPPED then
            retry[#retry + 1] = mod
          end
        end
      end
      group.mods = retry

      if #group.mods == 0 then
        pcall(vim.api.nvim_del_augroup_by_name, name)
        _groups[key] = nil
      end
    end,
  }
  if pattern then
    ac_opts.pattern = pattern
  end

  local id = vim.api.nvim_create_autocmd(events, ac_opts)
  state.autocmd_ids[#state.autocmd_ids + 1] = id

  return group
end

-- ── Public API ────────────────────────────────────────────────────────────────

--- Trigger `mods` when any of `events` fire, optionally matching `pattern`.
---@param events  string|string[]
---@param mods    string[]
---@param pattern string|nil   autocmd pattern (e.g. "*.py")
function M.on_event(events, mods, pattern)
  events = utils.to_list(events)
  local group = make_group(events, pattern)
  for _, mod in ipairs(mods) do
    if not utils.list_contains(group.mods, mod) then
      group.mods[#group.mods + 1] = mod
    end
  end
end

--- Trigger `mods` when FileType matches any entry in `ft_list`.
---@param ft_list string|string[]
---@param mods    string[]
function M.on_filetype(ft_list, mods)
  ft_list = utils.to_list(ft_list)
  -- FileType pattern is a comma-joined glob list.
  M.on_event({ "FileType" }, mods, table.concat(ft_list, ","))
end

--- Trigger `mods` on BufReadPre/BufNewFile matching `patterns`.
---@param patterns string|string[]
---@param mods     string[]
function M.on_bufread(patterns, mods)
  patterns = utils.to_list(patterns)
  M.on_event({ "BufReadPre", "BufNewFile" }, mods, table.concat(patterns, ","))
end

return M
