-- tabline/init.lua
-- Public API, entry point, autocmd coordination, and debounced event queues.

local M = {}
local nvim_utils = require("utils.nvim")

local _config = nil ---@type TablineConfig|nil
local _buffers = nil ---@type table|nil
local _render = nil ---@type table|nil
local _highlights = nil ---@type table|nil

-- Debounce timer to prevent micro-stuttering
local redraw_timer = nil

local function debounced_redraw()
  if redraw_timer then
    return
  end
  redraw_timer = vim.uv.new_timer()
  redraw_timer:start(8, 0, vim.schedule_wrap(function()
    vim.cmd("redrawtabline")
    if redraw_timer then
      redraw_timer:close()
      redraw_timer = nil
    end
  end))
end

-- ─── tabline entry point ──────────────────────────────────────────────────

--- Called by Neovim on every tabline redraw
---@return string
function M.render()
  if not _render then
    return ""
  end
  -- Guarded, like the statusline's eval bridge.  This is wired as
  --   vim.o.tabline = "%!v:lua.require'ui.tabline'.render()"
  -- so an error in any component surfaces as E5108 on EVERY redraw, not once:
  -- the editor fills with errors until 'showtabline' is reset.  Degrade to a
  -- visible marker instead, the way statusline.eval() already does.
  local ok, result = pcall(_render.render)
  if ok and type(result) == "string" then
    return result
  end
  return "%#TabLineFill# [tabline error: " .. tostring(result):gsub("[\r\n]+", " "):sub(1, 60) .. "] "
end

-- ─── buffer navigation ────────────────────────────────────────────────────

--- Smartly switch to a buffer in a regular edit window.
--- If the current window is a sidebar (like explorer), it finds the best edit window.
---@param bufnr integer
function M.switch_to_buffer(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  local current_win = vim.api.nvim_get_current_win()
  local target_win = current_win

  -- Try to avoid switching in a sidebar/special window
  local ok_explorer, explorer = pcall(require, "custom.explorer")
  if ok_explorer and type(explorer.is_regular_edit_window) == "function" then
    if not explorer.is_regular_edit_window(current_win) then
      local edit_win = explorer.get_edit_win()
      if edit_win then
        target_win = edit_win
      elseif not vim.bo[vim.api.nvim_win_get_buf(current_win)].buflisted then
        -- Only panels here: a window of its own, not the panel's.
        vim.cmd("belowright vsplit")
        target_win = vim.api.nvim_get_current_win()
        vim.wo[target_win].winfixwidth = false
        vim.wo[target_win].winfixbuf = false
      end
    end
  end

  if target_win and vim.api.nvim_win_is_valid(target_win) then
    vim.api.nvim_win_set_buf(target_win, bufnr)
    vim.api.nvim_set_current_win(target_win)
  else
    vim.api.nvim_set_current_buf(bufnr)
  end
end

--- Go `delta` buffers along the bar, round its ends.
local function step(delta)
  local bufs = _buffers and _buffers.get_buffers() or {}
  if #bufs == 0 then
    return
  end
  local current = _buffers.active()
  -- With nothing active: next is the first, previous the last.
  local idx = current and _buffers.get_index(current) or (delta > 0 and 0 or 1)
  local target = bufs[(idx - 1 + delta) % #bufs + 1]
  if target and target ~= current then
    M.switch_to_buffer(target)
  end
end

function M.next_buffer()
  step(1)
end

function M.prev_buffer()
  step(-1)
end

--- To the file with number `n` on the bar: of this project in the styles that
--- number each project, else of the whole row.
---@param n integer
function M.go_to(n)
  if not _buffers or not _config then
    return
  end
  local list = _buffers.get_buffers()
  local style = require("ui.tabline.stage").STYLES[_config.style]
  if style and style.per_project then
    local active = _buffers.active()
    for i, group in ipairs(_buffers.groups()) do
      if vim.list_contains(group.bufs, active) or (not active and i == 1) then
        list = group.bufs
      end
    end
  end
  if list[n] then
    M.switch_to_buffer(list[n])
  end
end

--- `delta` projects along, to the file last worked in there.
---@param delta integer
function M.step_project(delta)
  local groups = _buffers and _buffers.groups() or {}
  local active = _buffers and _buffers.active()
  for i, group in ipairs(groups) do
    if vim.list_contains(group.bufs, active) then
      return M.switch_to_buffer(_buffers.last_in(groups[(i - 1 + delta) % #groups + 1]))
    end
  end
end

-- ─── buffer management ────────────────────────────────────────────────────

local function close_now(bufnr)
  _buffers.close(bufnr, _config.focus_on_close)
  M.invalidate_all_caches(bufnr)
  debounced_redraw()
end

--- What closing `bufnr` would lose: "changes", "process", or nil.
---@param bufnr integer
---@return string|nil
local function at_stake(bufnr)
  local bo = vim.bo[bufnr]
  if bo.buftype == "terminal" then
    local ok, state = pcall(vim.fn.jobwait, { bo.channel }, 0)
    return ok and state[1] == -1 and "process" or nil
  end
  return bo.modified and (bo.buftype == "" or bo.buftype == "acwrite") and "changes" or nil
end

---@param bufnr integer
---@return boolean saved
local function save(bufnr)
  local ok, err = pcall(vim.api.nvim_buf_call, bufnr, function()
    vim.cmd("silent write")
  end)
  if not ok or vim.bo[bufnr].modified then
    local reason = tostring(err or "still modified"):gsub("^.-(E%d+:)", "%1"):match("^[^\r\n]*")
    vim.notify("tabline: not saved, left open: " .. reason, vim.log.levels.ERROR)
    return false
  end
  return true
end

--- Close a buffer, asking first when that would lose something.
---@param bufnr integer|nil the current one by default
function M.close_buffer(bufnr)
  if not _buffers or not _config then
    return
  end
  local target = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(target) then
    return
  end
  local stake = at_stake(target)
  if not stake then
    return close_now(target)
  end

  local name = vim.fs.basename(vim.api.nvim_buf_get_name(target))
  name = name ~= "" and name or "[No Name]"
  local choices, prompt = { "Save", "Discard", "Cancel" }, ('Save the changes to "%s"?'):format(name)
  if stake == "process" then
    choices, prompt = { "End it", "Cancel" }, "This terminal is still running. End it?"
  end
  vim.ui.select(choices, { prompt = prompt }, function(choice)
    if not vim.api.nvim_buf_is_valid(target) then
      return
    end
    if choice == "Discard" or choice == "End it" or (choice == "Save" and save(target)) then
      close_now(target)
    end
  end)
end

--- Close every buffer but this one, the pinned, and those with something to lose.
---@param bufnr integer|nil the active one by default
function M.close_others(bufnr)
  if not _buffers or not _config then
    return
  end
  local target = bufnr or _buffers.active()
  if not target then
    return
  end
  local kept = 0
  for _, other in ipairs(vim.list_extend({}, _buffers.get_buffers())) do
    if other ~= target and vim.api.nvim_buf_is_valid(other) and not _buffers.is_pinned(other) then
      if at_stake(other) then
        kept = kept + 1
      else
        close_now(other)
      end
    end
  end
  if kept > 0 then
    vim.notify(("tabline: %d left open: unsaved or running"):format(kept), vim.log.levels.WARN)
  end
end

--- Pin a buffer, or let it go: pinned ones come first and always show.
---@param bufnr integer|nil the active one by default
function M.toggle_pin(bufnr)
  local target = _buffers and (bufnr or _buffers.active())
  if target then
    _buffers.toggle_pin(target)
    debounced_redraw()
  end
end

--- The order and the pins, for the session (plugins/auto-session.lua).
---@return string|nil
function M.save_session()
  return _buffers and vim.json.encode(_buffers.snapshot()) or nil
end

---@param data string
function M.restore_session(data)
  local ok, saved = pcall(vim.json.decode, data)
  if ok and type(saved) == "table" and _buffers then
    _buffers.restore(saved)
    debounced_redraw()
  end
end

function M.move_buffer_left(bufnr)
  if not _buffers then
    return
  end
  local target = bufnr or _buffers.active()
  _buffers.move_left(target)
  debounced_redraw()
end

function M.move_buffer_right(bufnr)
  if not _buffers then
    return
  end
  local target = bufnr or _buffers.active()
  _buffers.move_right(target)
  debounced_redraw()
end

-- ─── cache invalidation coordination ──────────────────────────────────────

--- Bust all caches for a specific buffer or the entire system
---@param bufnr integer|nil
function M.invalidate_all_caches(bufnr)
  -- 1. Invalidate buffer sync cache, and with it the names
  if _buffers then
    _buffers.invalidate_cache()
  end
  -- 2. Invalidate project detection cache
  require("ui.project").invalidate(bufnr)
end

-- ─── autocmds ─────────────────────────────────────────────────────────────

local function setup_autocmds()
  -- Matches the statusline's "CustomStatusline" convention (L7).
  local grp = nvim_utils.augroup("CustomTabline")

  -- Core buffer addition and deletion triggers cache busting
  nvim_utils.autocmd({
    "BufAdd",
    "BufDelete",
    "BufFilePost",
    "BufReadPost",
    "BufNewFile",
    "TabClosed",
    "TermOpen",
  }, {
    group = grp,
    callback = function(event)
      M.invalidate_all_caches(event.buf)
      if event.event == "BufDelete" then
        -- It is still listed while the event runs.
        vim.schedule(_buffers.invalidate_cache)
      end
      debounced_redraw()
    end,
  })

  -- Redraw visual states safely on user triggers.
  nvim_utils.autocmd({ "BufEnter", "WinEnter", "WinResized", "TabEnter", "DiagnosticChanged" }, {
    group = grp,
    callback = function()
      debounced_redraw()
    end,
  })

  -- The modified indicator.  This used to listen for "BufModifiedSet", which
  -- does not exist in Neovim 0.13 -- nvim_create_autocmd() rejects it and
  -- throws, so setup_autocmds() aborted here and took the ColorScheme hook and
  -- every :Tabline* command down with it.  'modified' is a buffer option, so
  -- OptionSet reports each flip, including programmatic resets that the old
  -- event missed.
  nvim_utils.autocmd("OptionSet", {
    group = grp,
    pattern = "modified",
    callback = function()
      debounced_redraw()
    end,
  })

  -- Re-apply highlights whenever the colorscheme changes
  nvim_utils.autocmd("ColorScheme", {
    group = grp,
    callback = function()
      if _highlights then
        _highlights.setup()
      end
      debounced_redraw()
    end,
  })
end

-- ─── user commands ────────────────────────────────────────────────────────

local function setup_commands()
  local opts = { force = true }

  nvim_utils.command("TablineNext", M.next_buffer, vim.tbl_extend("force", opts, { desc = "TabLine: next buffer" }))
  nvim_utils.command("TablinePrev", M.prev_buffer, vim.tbl_extend("force", opts, { desc = "TabLine: prev buffer" }))

  nvim_utils.command("TablineClose", function(o)
    M.close_buffer(o.args ~= "" and tonumber(o.args) or nil)
  end, vim.tbl_extend("force", opts, { nargs = "?", desc = "TabLine: close buffer" }))

  nvim_utils.command(
    "TablineMoveLeft",
    function()
      M.move_buffer_left()
    end,
    vim.tbl_extend("force", opts, { desc = "TabLine: move buffer left" })
  )
  nvim_utils.command(
    "TablineMoveRight",
    function()
      M.move_buffer_right()
    end,
    vim.tbl_extend("force", opts, { desc = "TabLine: move buffer right" })
  )
  nvim_utils.command("TablineStyle", function(o)
    if o.args == "" then
      vim.notify("tabline: " .. _config.style)
    else
      M.set_style(o.args)
    end
  end, vim.tbl_extend("force", opts, {
    nargs = "?",
    desc = "TabLine: show or change the style",
    complete = function(lead)
      return vim.tbl_filter(function(name)
        return vim.startswith(name, lead)
      end, require("ui.tabline.config").STYLES)
    end,
  }))
  nvim_utils.command("TablinePin", function()
    M.toggle_pin()
  end, vim.tbl_extend("force", opts, { desc = "TabLine: pin or unpin buffer" }))
  nvim_utils.command("TablineCloseOthers", function()
    M.close_others()
  end, vim.tbl_extend("force", opts, { desc = "TabLine: close the other buffers" }))
end

-- ─── style ────────────────────────────────────────────────────────────────

--- Change how the bar looks, until Neovim is closed; config.lua has the default.
---@param name string
---@return boolean
function M.set_style(name)
  local styles = require("ui.tabline.config").STYLES
  if not vim.list_contains(styles, name) then
    vim.notify(
      ("tabline: no style %q; there are %s"):format(tostring(name), table.concat(styles, ", ")),
      vim.log.levels.ERROR
    )
    return false
  end
  _config.style = name
  local centred = require("ui.tabline.stage").STYLES[name] ~= nil
  _buffers.set_grouped(centred)
  _highlights.setup(centred)
  debounced_redraw()
  return true
end

-- ─── setup ────────────────────────────────────────────────────────────────

---@param user_config table|nil
function M.setup(user_config)
  local config_mod = require("ui.tabline.config")
  _highlights = require("ui.tabline.highlights")
  _buffers = require("ui.tabline.buffers")
  _render = require("ui.tabline.render")
  require("ui.tabline.mouse")

  _config = config_mod.apply(user_config)

  _render.setup(_config)
  if not M.set_style(_config.style) then
    M.set_style(config_mod.defaults.style)
  end

  vim.o.showtabline = 2
  vim.o.tabline = "%!v:lua.require'ui.tabline'.render()"

  for key, action in pairs({
    next = { M.next_buffer, "next buffer" },
    prev = { M.prev_buffer, "prev buffer" },
    close = { M.close_buffer, "close buffer" },
    close_others = { M.close_others, "close the others" },
    pin = { M.toggle_pin, "pin or unpin" },
    move_left = { M.move_buffer_left, "move left" },
    move_right = { M.move_buffer_right, "move right" },
    next_project = {
      function()
        M.step_project(1)
      end,
      "next project",
    },
    prev_project = {
      function()
        M.step_project(-1)
      end,
      "prev project",
    },
  }) do
    nvim_utils.map("n", _config.keymaps[key], function()
      action[1]()
    end, { desc = "Tabline: " .. action[2] })
  end

  if _config.keymaps.go_to then
    for n = 1, 9 do
      nvim_utils.map("n", _config.keymaps.go_to:format(n), function()
        M.go_to(n)
      end, { desc = "Tabline: go to file " .. n })
    end
  end

  -- Commands first: they are independent of the autocmds, and registering them
  -- last meant a single rejected event name removed all five of them.
  setup_commands()
  setup_autocmds()
end

return M
