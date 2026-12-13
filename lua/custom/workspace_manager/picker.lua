--------------------------------------------------------------------------------
-- custom/workspace_manager/picker.lua
-- Lists everything currently stashed; selecting an entry restores it, and the
-- other actions (remove / terminate / rename) are reachable from here too so
-- the registry is manageable without memorising ids.
-- Reuses custom.ui's existing picker component (custom/ui/components/picker.lua)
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

local function format_item(item)
  -- ICONS values carry no trailing space: the format string owns the spacing,
  -- which previously produced a double gap.
  local icon = ICONS[item.provider] or ICONS.generic
  local age = M.relative_age(item.stashed_at)
  local tab = ""
  if item.tabpage and vim.api.nvim_tabpage_is_valid(item.tabpage) then
    if item.tabpage ~= vim.api.nvim_get_current_tabpage() then
      tab = " (tab " .. vim.api.nvim_tabpage_get_number(item.tabpage) .. ")"
    end
  end
  return string.format("%s %s%s  ·  %s", icon, item.label, tab, age)
end

function M.open()
  local state = require("custom.workspace_manager.state")
  local actions = require("custom.workspace_manager.actions")
  local items = state.list()

  if #items == 0 then
    vim.notify("Workspace: nothing stashed", vim.log.levels.INFO)
    return
  end

  local ui
  -- Re-open after an action so the list never shows an entry that is gone.
  local function refresh()
    if ui and ui.close then
      pcall(ui.close)
    end
    vim.schedule(function()
      M.open()
    end)
  end

  ui = require("custom.ui").picker({
    items = items,
    format_item = format_item,
    title = " Stashed windows ",
    footer = " <CR> restore  ·  d forget  ·  x terminate  ·  r rename ",
    on_confirm = function(item)
      actions.restore({ id = item.id })
    end,
  })

  if not ui or not ui.buf then
    return
  end

  local function selected_item()
    local index = ui.state and ui.state:get("selection") or 1
    return items[index]
  end

  local map_opts = { buffer = ui.buf, silent = true, nowait = true }

  vim.keymap.set("n", "d", function()
    local item = selected_item()
    if item then
      actions.remove(item.id)
      refresh()
    end
  end, map_opts)

  vim.keymap.set("n", "x", function()
    local item = selected_item()
    if item then
      actions.terminate(item.id)
      refresh()
    end
  end, map_opts)

  vim.keymap.set("n", "r", function()
    local item = selected_item()
    if not item then
      return
    end
    -- Close first: vim.ui.input may itself be a float, and stacking it over the
    -- picker leaves the picker behind it.
    if ui.close then
      pcall(ui.close)
    end
    vim.ui.input({ prompt = 'Rename "' .. item.label .. '" to: ', default = item.label }, function(name)
      if name and name ~= "" then
        actions.rename(item.id, name)
      end
      vim.schedule(function()
        M.open()
      end)
    end)
  end, map_opts)
end

return M
