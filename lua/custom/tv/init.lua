-- =============================================================================
--  custom/tv/init.lua  ·  Television fuzzy finder integration for Neovim 0.12
-- =============================================================================
--
--  Architecture
--  ────────────
--  Television (tv) is an external terminal UI process. Because Neovim cannot
--  capture interactive TUI output directly via vim.system(), the standard
--  integration technique is:
--
--    1. Redirect tv's stdout, where it prints what was chosen, to a temp file.
--    2. Open tv in a full-screen floating terminal (using ui.terminal).
--    3. On process exit, read the temp file, pass entries to the channel action.
--    4. Clean up the temp file.
--
--  Channel Picker
--  ──────────────
--  `M.open_picker()` renders a ui.picker floating window listing all
--  registered channels. Selecting one launches `M.open(channel_name)`.
--
--  Public API
--  ──────────
--    M.setup(opts)           Configure keybindings and global options.
--    M.open(channel, opts)   Launch tv for the given channel name.
--    M.open_picker()         Open the channel picker UI.
--    M.actions               Re-export of custom.tv.actions for user config.
--    M.channels              Re-export of custom.tv.channels table.
--
--  User Configuration (opts to M.setup)
--  ──────────────────────────────────────
--    tv_binary       string    Path/name of the tv binary (default: "tv")
--    keybindings     bool      Register default per-channel keybindings (default: true)
--    picker_key      string    Key to open the channel picker (default: "<leader>tv")
--    window          table     Overrides for the floating terminal dimensions:
--      width_ratio   number    0-1 fraction of editor width  (default: 0.92)
--      height_ratio  number    0-1 fraction of editor height (default: 0.92)
--    channels        table?    Per-channel overrides, keyed by channel name:
--                              { action = fn, keybinding = string }
-- =============================================================================

local M = {}

-- ─── Lazy-loaded dependencies ─────────────────────────────────────────────────

local function get_term()
  local ok, term = pcall(require, "ui.terminal")
  if not ok then
    error("[tv] ui.terminal is required but not found")
  end
  return term
end

-- ─── Module state ─────────────────────────────────────────────────────────────

---@type table<string, TvChannel>
local channel_map = {}

local config = {
  tv_binary = "tv",
  keybindings = true,
  picker_key = "<leader>tv",
  window = {
    width_ratio = 0.92,
    height_ratio = 0.92,
  },
  channels = {},
}

-- ─── Internal helpers ─────────────────────────────────────────────────────────

--- Build the resolved channel list, applying any user overrides.
---@return TvChannel[]
local function resolved_channels()
  local defs = require("custom.tv.channels")
  local result = {}
  for _, ch in ipairs(defs) do
    local override = config.channels[ch.name] or {}
    result[#result + 1] = vim.tbl_extend("force", ch, override)
  end
  return result
end

--- Populate `channel_map` from resolved channel list.
local function build_channel_map()
  channel_map = {}
  for _, ch in ipairs(resolved_channels()) do
    channel_map[ch.name] = ch
  end
end

-- ─── Core: launch tv ─────────────────────────────────────────────────────────

--- With nothing matching, tv answers with the query itself, which a history
--- channel would then run.  Marked entries tell the two apart.
local MARK = "tv:"

--- `tv <channel>` with its answer in `output`.
---
--- tv draws on stderr and prints what was chosen on stdout, so redirecting
--- stdout leaves the interface in the terminal and only the answer in the file.
---@param binary string
---@param channel string
---@param output string
---@param mark boolean?  put MARK before each entry
---@return string[]
function M.command(binary, channel, output, mark)
  local tv = { binary, channel }
  if mark then
    vim.list_extend(tv, { "--source-output", MARK .. "{}" })
  end
  if vim.fn.has("win32") == 1 then
    -- In a terminal Neovim hands cmd its arguments as they are, so what may
    -- hold a space is quoted here.  `call`, because cmd drops the quotes of a
    -- line that starts with one.
    local function quoted(arg)
      return arg:find("[ &()^]") and ('"%s"'):format(arg) or arg
    end
    return vim.list_extend(vim.list_extend({ "cmd", "/c", "call" }, vim.tbl_map(quoted, tv)), { ">", quoted(output) })
  end
  return vim.list_extend({ "sh", "-c", 'out=$1; shift; exec "$@" >"$out"', "tv", output }, tv)
end

--- Launch the television TUI for the given channel, read its output, and
--- dispatch the appropriate action handler.
---
---@param channel_name string  TV channel identifier (e.g. "files", "git-branch")
---@param opts         table?  { action = fun(entries), title = string }
function M.open(channel_name, opts)
  opts = opts or {}

  if vim.fn.executable(config.tv_binary) == 0 then
    vim.notify(
      string.format("[tv] Binary '%s' not found in PATH. Install television first.", config.tv_binary),
      vim.log.levels.ERROR
    )
    return
  end

  local ch = channel_map[channel_name] or { name = channel_name }
  local action = opts.action or ch.action or function() end
  local title = opts.title or (ch.icon and (ch.icon .. "  " .. (ch.label or channel_name)) or channel_name)

  local output = vim.fn.tempname()
  local origin_win = vim.api.nvim_get_current_win()

  get_term().create_terminal(M.command(config.tv_binary, channel_name, output, ch.whole_entry), {
    title = title,
    width_ratio = config.window.width_ratio,
    height_ratio = config.window.height_ratio,
    zindex = 300,
    close_on_success = true,
    on_exit = function(exit_code)
      local entries = {}
      if exit_code == 0 and vim.fn.filereadable(output) == 1 then
        for _, line in ipairs(vim.fn.readfile(output)) do
          line = line:gsub("\r$", "")
          if ch.whole_entry then
            line = vim.startswith(line, MARK) and line:sub(#MARK + 1) or ""
          end
          if line ~= "" then
            entries[#entries + 1] = line
          end
        end
      end
      vim.fn.delete(output)

      if #entries == 0 then
        return -- cancelled, or it failed and says so in its window
      end
      if vim.api.nvim_win_is_valid(origin_win) then
        vim.api.nvim_set_current_win(origin_win)
      end
      local ok, err = pcall(action, entries)
      if not ok then
        vim.notify(("[tv] %s: %s"):format(channel_name, err), vim.log.levels.ERROR)
      end
    end,
  })
end

-- ─── Channel picker ───────────────────────────────────────────────────────────

--- Open a floating channel picker built with ui.picker.
--- Selecting a channel launches M.open() for that channel.
function M.open_picker()
  local channels = resolved_channels()

  local items = {}
  for i, ch in ipairs(channels) do
    items[i] = {
      label = ch.label or ch.name,
      detail = ch.desc,
      icon = ch.icon,
      icon_group = "Function",
      name = ch.name,
    }
  end

  require("ui").picker(items, {
    name = "Television",
    title = " television channels ",
    prompt = "channel",
    filter = true,
    select_hint = "open",
    on_select = function(item)
      M.open(item.name)
    end,
  })
end

-- ─── Setup ────────────────────────────────────────────────────────────────────

---@param opts table?  User configuration (see module header for schema)
function M.setup(opts)
  config = vim.tbl_deep_extend("force", config, opts or {})
  build_channel_map()

  -- Register picker keybinding.
  if config.picker_key and config.picker_key ~= "" then
    vim.keymap.set("n", config.picker_key, M.open_picker, {
      desc = "tv: channel picker",
      silent = true,
    })
  end

  -- Register per-channel keybindings when enabled.
  if config.keybindings then
    for _, ch in ipairs(resolved_channels()) do
      local key = (config.channels[ch.name] and config.channels[ch.name].keybinding) or ch.keybinding
      if key and key ~= "" then
        local ch_name = ch.name -- capture for closure
        vim.keymap.set("n", key, function()
          M.open(ch_name)
        end, {
          desc = "tv: " .. (ch.label or ch_name),
          silent = true,
        })
      end
    end
  end

  -- Register :Tv user command with channel tab-completion.
  vim.api.nvim_create_user_command("Tv", function(cmd_opts)
    local arg = vim.trim(cmd_opts.args)
    if arg == "" then
      M.open_picker()
    else
      M.open(arg)
    end
  end, {
    nargs = "?",
    desc = "Open television fuzzy finder (optionally with a channel name)",
    complete = function(arg_lead)
      local completions = {}
      for _, ch in ipairs(resolved_channels()) do
        if vim.startswith(ch.name, arg_lead) then
          completions[#completions + 1] = ch.name
        end
      end
      return completions
    end,
  })
end

-- ─── Public re-exports ────────────────────────────────────────────────────────

M.actions = require("custom.tv.actions")
M.channels = require("custom.tv.channels")

return M
