--------------------------------------------------------------------------------
-- custom/workspace_manager/picker.lua
-- Lists everything currently stashed; selecting an entry restores it, and the
-- other actions (remove / terminate / rename) are reachable from here too so
-- the registry is manageable without memorising ids.
-- Uses the shared ui.picker
-- rather than pulling in Telescope for a four-line list.
--------------------------------------------------------------------------------
local M = {}

local ICONS = {
  float_term = "󰆍",
  managed_terminal = "󰆍",
  dap = "󰙨",
  overseer_panel = "󰑮",
  quickfix = "󰈇",
  generic = "󰆧",
}

--- Compact "how long ago" for the age column. Exported because
--- :WorkspaceList renders the same column.
--- @param stashed_at integer|nil os.time() when the item was stashed
--- @return string
function M.relative_age(stashed_at)
  if not stashed_at then
    return ""
  end
  local seconds = math.max(0, os.time() - stashed_at)
  if seconds < 60 then
    return "just now"
  elseif seconds < 3600 then
    return math.floor(seconds / 60) .. "m ago"
  elseif seconds < 86400 then
    return math.floor(seconds / 3600) .. "h ago"
  end
  return math.floor(seconds / 86400) .. "d ago"
end

--- Which tab a stashed window came from, when it is not this one.
local function tab_note(item)
  if not (item.tabpage and vim.api.nvim_tabpage_is_valid(item.tabpage)) then
    return ""
  end
  if item.tabpage == vim.api.nvim_get_current_tabpage() then
    return ""
  end
  return "tab " .. vim.api.nvim_tabpage_get_number(item.tabpage) .. "  ·  "
end

function M.open()
  local state = require("custom.workspace_manager.state")
  local actions = require("custom.workspace_manager.actions")
  local items = state.list()

  if #items == 0 then
    vim.notify("Workspace: nothing stashed", vim.log.levels.INFO)
    return
  end

  local rows = {}
  for i, item in ipairs(items) do
    rows[i] = {
      label = item.label,
      detail = tab_note(item) .. M.relative_age(item.stashed_at),
      icon = ICONS[item.provider] or ICONS.generic,
      id = item.id,
    }
  end

  -- The picker closes before an action runs; reopen it on what is left.
  local function reopen()
    if #state.list() > 0 then
      M.open()
    end
  end
  local function then_reopen(fn)
    return function(row)
      fn(row)
      vim.schedule(reopen)
    end
  end

  return require("ui").picker(rows, {
    name = "StashedWindows",
    title = " stashed windows ",
    select_hint = "restore",
    on_select = function(row)
      actions.restore({ id = row.id })
    end,
    actions = {
      d = { then_reopen(function(row)
        actions.remove(row.id)
      end), "forget" },
      x = {
        function(row)
          actions.confirm_terminate(row.id, function()
            vim.schedule(reopen)
          end)
        end,
        "terminate",
      },
      r = {
        function(row)
          vim.ui.input({ prompt = 'Rename "' .. row.label .. '" to: ', default = row.label }, function(name)
            if name and name ~= "" then
              actions.rename(row.id, name)
            end
            vim.schedule(M.open)
          end)
        end,
        "rename",
      },
    },
  })
end

return M
