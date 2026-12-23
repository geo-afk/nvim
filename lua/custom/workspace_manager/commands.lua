--------------------------------------------------------------------------------
-- custom/workspace_manager/commands.lua
-- Global keymaps + :Workspace* user commands.
--------------------------------------------------------------------------------
local M = {}

-- ── Id arguments ──────────────────────────────────────────────────────────────
-- Every :Workspace* verb used to act on the MRU top only, leaving the whole id
-- system reachable from Lua and the picker but not the command line.

--- Completion over stashed items, offered as `<id>:<label>` so the list is
--- readable; only the leading id is parsed back.
local function complete_ids(arg_lead)
  local state = require("custom.workspace_manager.state")
  local out = {}
  for _, item in ipairs(state.list()) do
    local candidate = item.id .. ":" .. item.label:gsub("%s+", "-")
    if candidate:sub(1, #arg_lead) == arg_lead then
      out[#out + 1] = candidate
    end
  end
  return out
end

--- nil when no id was given, which every action reads as "the most recent".
local function parse_id(args)
  if not args or args == "" then
    return nil
  end
  return tonumber(args:match("^(%d+)"))
end

function M.setup()
  local actions = require("custom.workspace_manager.actions")
  local picker = require("custom.workspace_manager.picker")

  -- ── Keymaps ──────────────────────────────────────────────────────────────────
  vim.keymap.set("n", "<leader>vs", function()
    actions.stash()
  end, { desc = "workspace: stash current window" })

  vim.keymap.set("n", "<leader>vr", function()
    actions.restore()
  end, { desc = "workspace: restore most recent" })

  vim.keymap.set("n", "<leader>vt", function()
    actions.toggle()
  end, { desc = "workspace: toggle stash / restore" })

  vim.keymap.set("n", "<leader>vp", function()
    picker.open()
  end, { desc = "workspace: stashed windows picker" })

  -- ── Commands ─────────────────────────────────────────────────────────────────
  vim.api.nvim_create_user_command("WorkspaceStash", function()
    actions.stash()
  end, { desc = "Stash the current window (hide, don't destroy)" })

  vim.api.nvim_create_user_command("WorkspaceRestore", function(cmd_opts)
    actions.restore({ id = parse_id(cmd_opts.args) })
  end, {
    nargs = "?",
    complete = complete_ids,
    desc = "Restore a stashed window by id (default: most recent)",
  })

  vim.api.nvim_create_user_command("WorkspaceToggle", function()
    actions.toggle()
  end, { desc = "Stash the current window, or restore the most recent" })

  -- :WorkspaceList lists; :WorkspacePick opens the picker. These used to be the
  -- same command, whose name disagreed with what it did.
  vim.api.nvim_create_user_command("WorkspaceList", function()
    local state = require("custom.workspace_manager.state")
    local items = state.list()
    if #items == 0 then
      vim.notify("Workspace: nothing stashed", vim.log.levels.INFO)
      return
    end
    local lines = { "Stashed windows (most recent first):" }
    for _, item in ipairs(items) do
      lines[#lines + 1] = string.format(
        "  %3d  %-28s %-18s %s",
        item.id,
        item.label,
        "[" .. item.provider .. "]",
        picker.relative_age(item.stashed_at)
      )
    end
    vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO)
  end, { desc = "List every stashed item with its id" })

  vim.api.nvim_create_user_command("WorkspacePick", function()
    picker.open()
  end, { desc = "Open the stashed-windows picker" })

  vim.api.nvim_create_user_command("WorkspaceRename", function(cmd_opts)
    local state = require("custom.workspace_manager.state")
    local item = state.peek()
    if not item then
      vim.notify("Workspace: nothing stashed to rename", vim.log.levels.INFO)
      return
    end
    if cmd_opts.args ~= "" then
      actions.rename(item.id, cmd_opts.args)
      return
    end
    vim.ui.input({ prompt = 'Rename "' .. item.label .. '" to: ', default = item.label }, function(name)
      if name and name ~= "" then
        actions.rename(item.id, name)
      end
    end)
  end, { nargs = "?", desc = "Rename the most recently stashed item" })

  vim.api.nvim_create_user_command("WorkspaceTerminate", function(cmd_opts)
    actions.confirm_terminate(parse_id(cmd_opts.args))
  end, {
    nargs = "?",
    complete = complete_ids,
    desc = "Terminate the process/session behind a stashed item by id (default: most recent)",
  })

  vim.api.nvim_create_user_command("WorkspaceRemove", function(cmd_opts)
    actions.remove(parse_id(cmd_opts.args))
  end, {
    nargs = "?",
    complete = complete_ids,
    desc = "Drop a stashed item from the registry by id (leaves it hidden, not restored)",
  })

  vim.api.nvim_create_user_command("WorkspaceClear", function(cmd_opts)
    local n = actions.clear({ terminate = cmd_opts.bang })
    if n == 0 then
      vim.notify("Workspace: nothing stashed", vim.log.levels.INFO)
      return
    end
    if cmd_opts.bang then
      vim.notify(
        string.format("Workspace: cleared and terminated %d stashed item(s)", n),
        vim.log.levels.WARN
      )
      return
    end
    -- Plain :WorkspaceClear only forgets them. Their windows stay hidden and
    -- anything running keeps running, so say how to get back to it instead of
    -- leaving an orphaned `npm run dev` with no route back through this module.
    vim.notify(
      string.format(
        "Workspace: forgot %d stashed item(s). Their windows are still hidden and any "
          .. "processes are still running — find the buffers with :ls! and reopen one with "
          .. ":sbuffer <n>. Use :WorkspaceClear! to terminate them instead.",
        n
      ),
      vim.log.levels.WARN
    )
  end, {
    bang = true,
    desc = "Drop every stashed item from the registry (with !: also terminate them)",
  })
end

return M
