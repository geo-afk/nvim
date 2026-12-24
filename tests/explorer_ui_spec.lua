local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed")
  end
end

local function assert_eq(actual, expected, message)
  if actual ~= expected then
    error(
      (message or "values differ") .. "\nexpected: " .. vim.inspect(expected) .. "\nactual: " .. vim.inspect(actual)
    )
  end
end

local root = vim.fn.tempname():gsub("\\", "/")
vim.fn.mkdir(root, "p")
vim.opt.swapfile = false
vim.opt.shadafile = "NONE"

local original_system = vim.system
vim.system = function(_, _, on_exit)
  local result = { code = 1, stdout = "", stderr = "" }
  if on_exit then
    vim.schedule(function()
      on_exit(result)
    end)
  end
  return {
    wait = function()
      return result
    end,
  }
end

local function path(...)
  local parts = { root }
  for _, piece in ipairs({ ... }) do
    parts[#parts + 1] = piece
  end
  return table.concat(parts, "/")
end

local function write_file(file, text)
  vim.fn.mkdir(vim.fn.fnamemodify(file, ":h"), "p")
  local fd = assert(io.open(file, "wb"))
  fd:write(text or "")
  fd:close()
end

local function wait_for(message, predicate)
  local ok = vim.wait(2000, predicate, 20)
  assert_ok(ok, message)
end

local file_main = path("alpha.txt")
local file_other = path("beta.txt")
local folder_one = path("one")
local folder_two = path("two")
write_file(file_main, "alpha")
write_file(file_other, "beta")
vim.fn.mkdir(folder_one, "p")
vim.fn.mkdir(folder_two, "p")
write_file(path("one", "nested.txt"), "nested")

vim.cmd("cd " .. vim.fn.fnameescape(root))
vim.cmd("edit " .. vim.fn.fnameescape(file_main))

local ok_explorer, explorer = pcall(require, "custom.explorer")
assert_ok(ok_explorer, explorer)
local ok_state, S = pcall(require, "custom.explorer.state")
assert_ok(ok_state, S)
local ok_actions, actions = pcall(require, "custom.explorer.actions")
assert_ok(ok_actions, actions)
local ok_search, search = pcall(require, "custom.explorer.search")
assert_ok(ok_search, search)
local ok_move, move = pcall(require, "custom.explorer.move")
assert_ok(ok_move, move)
local ok_search_ui, search_ui = pcall(require, "custom.explorer.search_ui")
assert_ok(ok_search_ui, search_ui)
local ok_win, explorer_win = pcall(require, "custom.explorer.win")
assert_ok(ok_win, explorer_win)

explorer.setup({
  follow_file = true,
  width = 60,
  projects = {
    store_path = path("projects.json"),
  },
})

local function cleanup()
  vim.system = original_system
  pcall(explorer.close, { wipe = true })
  vim.cmd("silent! only")
  vim.cmd("silent! enew")
  vim.fn.delete(root, "rf")
end

local function run()
  explorer.open({ root = root })

  wait_for("explorer should populate items", function()
    return S.win and vim.api.nvim_win_is_valid(S.win) and #S.items >= 4
  end)

  local other_buf = vim.fn.bufadd(file_other)
  vim.fn.bufload(other_buf)
  require("ui.tabline").switch_to_buffer(other_buf)
  wait_for("tabline buffer selection should synchronize the explorer", function()
    return S.active_buf_path == file_other
  end)
  assert_ok(vim.api.nvim_get_current_win() ~= S.win, "automatic synchronization must not steal editor focus")
  vim.api.nvim_set_current_win(S.win)

  -- ── Sidebar: no overlay, items from line 1, status in the winbar ───────
  assert_eq(S.search_win, nil, "no prompt window should exist until a search starts")
  assert_ok(vim.wo[S.win].winbar:find(vim.fn.fnamemodify(root, ":t"), 1, true), "winbar should show the root name")
  local first_line = vim.api.nvim_buf_get_lines(S.buf, 0, 1, false)[1]
  assert_ok(first_line:find(S.items[1].name, 1, true), "the first buffer line should be the first item")
  assert_eq(search_ui.line_for_item(1), 1, "items should start at buffer line 1")

  S.open_dirs[folder_one] = true
  require("custom.explorer.render").render()
  wait_for("nested rows should render with an indent guide", function()
    for i, item in ipairs(S.items) do
      if item.name == "nested.txt" then
        local line = vim.api.nvim_buf_get_lines(S.buf, i - 1, i, false)[1] or ""
        return line:find("│ ", 1, true) ~= nil
      end
    end
    return false
  end)

  -- Reproduce an explorer action prompt closing after Insert mode. The global
  -- InsertLeave handler must not apply editor line-number settings to the
  -- explorer window that becomes current when the prompt disappears.
  require("config.autocmds")
  vim.api.nvim_set_current_win(S.win)
  local prompt_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[prompt_buf].buftype = "prompt"
  local prompt_win = vim.api.nvim_open_win(prompt_buf, true, {
    relative = "editor",
    row = 1,
    col = 1,
    width = 20,
    height = 1,
    style = "minimal",
  })
  vim.api.nvim_exec_autocmds("InsertEnter", { buffer = prompt_buf })
  vim.api.nvim_win_close(prompt_win, true)
  vim.api.nvim_set_current_win(S.win)
  vim.api.nvim_exec_autocmds("InsertLeave", { buffer = prompt_buf })
  assert_eq(vim.wo[S.win].number, false, "action prompt close must not enable absolute explorer numbers")
  assert_eq(vim.wo[S.win].relativenumber, false, "action prompt close must not enable relative explorer numbers")
  assert_eq(vim.wo[S.win].statuscolumn, "", "action prompt close must keep the explorer gutter empty")

  assert_eq(explorer_win.measure_lines({ "ascii", "界.lua" }), 24, "minimum width should be respected")
  assert_eq(
    explorer_win.measure_lines({ string.rep("x", 100) }),
    math.min(72, vim.o.columns - 20),
    "configured and screen maximum widths should be respected"
  )

  -- ── Width beside windows that keep theirs ────────────────────────────────
  local editor
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].buftype == "" then
      editor = win
    end
  end
  local function reopened_width()
    explorer.close()
    vim.api.nvim_set_current_win(editor)
    explorer.open({ root = root })
    wait_for("the explorer is back", function()
      return S.win and vim.api.nvim_win_is_valid(S.win) and #S.items >= 4
    end)
    return vim.api.nvim_win_get_width(S.win)
  end
  local usual = reopened_width()
  assert_ok(usual > 20, "the explorer has its width: " .. usual)
  vim.wo[editor].winfixwidth = true
  assert_eq(reopened_width(), usual, "an editor window marked fixed does not squeeze the explorer")
  vim.wo[editor].winfixwidth = false
  explorer.close()
  vim.api.nvim_set_current_win(editor)
  vim.cmd("botright 5new")
  local below = vim.api.nvim_get_current_win()
  vim.bo.buftype = "nofile"
  vim.wo[below].winfixwidth = true
  assert_eq(reopened_width(), usual, "nor does a fixed panel along the bottom")
  vim.api.nvim_win_close(below, true)
  vim.api.nvim_set_current_win(S.win)

  -- ── Search box: top of the sidebar, only while searching ─────────
  search.activate()
  assert_eq(vim.api.nvim_get_current_win(), S.search_win, "search should focus the prompt")
  local prompt_config = vim.api.nvim_win_get_config(S.search_win)
  assert_eq(prompt_config.relative, "win", "prompt should be anchored to the sidebar")
  assert_eq(prompt_config.win, S.win, "prompt should be anchored to the sidebar window")
  -- The frame (config `search_border`) adds a column on each side.
  local explorer_layout = require("custom.explorer.layout")
  local sidebar_w = vim.api.nvim_win_get_width(S.win)
  local sidebar_h = vim.api.nvim_win_get_height(S.win)
  assert_eq(prompt_config.width + 2, sidebar_w, "prompt plus its frame should span the sidebar")
  assert_eq(prompt_config.row, 0, "prompt should start at the sidebar's top")
  assert_eq(prompt_config.col, 0, "and at its left edge")
  local function background(group)
    return vim.api.nvim_get_hl(0, { name = group, link = false }).bg
  end
  assert_eq(background("ExplorerSearchBgActive"), background("ExplorerNormal"), "only the frame sets the box apart")
  assert_eq(background("ExplorerSearchIconActive"), nil, "and the icon adds no background")
  local footprint = explorer_layout.footprint()
  assert_ok(footprint >= prompt_config.height, "footprint should count the frame rows")
  assert_ok(footprint <= sidebar_h, "the prompt frame must fit inside the sidebar")
  vim.cmd("redraw")
  local function screen_row(lnum)
    return vim.fn.screenpos(S.win, lnum, 1).row
  end
  local box_end = vim.api.nvim_win_get_position(S.win)[1] + 1 + footprint -- the winbar, then the box
  assert_eq(screen_row(1), box_end + 1, "the first result is right below the box")
  explorer_layout.make_room(2)
  vim.cmd("redraw")
  assert_eq(screen_row(2), box_end + 1, "also when the first is scrolled past")
  explorer_layout.make_room(1)
  local has_placeholder = false
  for _, ns in pairs(vim.api.nvim_get_namespaces()) do
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(S.search_buf, ns, 0, -1, { details = true })) do
      for _, chunk in ipairs(mark[4].virt_text or {}) do
        has_placeholder = has_placeholder or chunk[1] == search_ui.placeholder_text()
      end
    end
  end
  assert_ok(has_placeholder, "empty prompt should show the placeholder")

  local width_before_long_query = vim.api.nvim_win_get_width(S.win)
  vim.api.nvim_buf_set_lines(S.search_buf, 0, -1, false, { string.rep("界", 80) })
  search_ui.paint()
  assert_eq(vim.api.nvim_win_get_width(S.win), width_before_long_query, "long query must not expand the explorer")
  vim.api.nvim_buf_set_lines(S.search_buf, 0, -1, false, { "" })

  wait_for("search should render its result list while active", function()
    local lines = vim.api.nvim_buf_get_lines(S.buf, 0, -1, false)
    return S.search_active and lines[1] ~= nil and lines[1] ~= ""
  end)

  search.clear()
  vim.api.nvim_set_current_win(S.win)
  wait_for("clearing should end the search and close the prompt", function()
    return not S.search_active
      and not (S.search_win and vim.api.nvim_win_is_valid(S.search_win))
      and vim.api.nvim_get_current_win() == S.win
  end)
  vim.cmd("doautocmd ColorScheme")
  assert_ok(
    vim.wo[S.win].winhighlight:find("Normal:ExplorerNormal", 1, true),
    "colorscheme refresh should preserve the explorer surface"
  )

  -- ── Inline input on the row; help from the keymap table ────────────────
  vim.api.nvim_win_set_cursor(S.win, { search_ui.line_for_item(1), 0 })
  actions.rename()
  wait_for("rename input should open anchored to the row", function()
    local cfg = vim.api.nvim_win_get_config(vim.api.nvim_get_current_win())
    return cfg.relative == "win" and cfg.win == S.win and cfg.bufpos and cfg.bufpos[1] == 0
  end)
  vim.cmd("stopinsert")
  vim.api.nvim_win_close(0, true)
  vim.api.nvim_set_current_win(S.win)

  actions.show_help()
  wait_for("help should open beside the sidebar", function()
    local cfg = vim.api.nvim_win_get_config(vim.api.nvim_get_current_win())
    return cfg.relative == "win" and cfg.win == S.win
  end)
  local help_text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  assert_ok(help_text:find("New file", 1, true) and help_text:find("Clear a kept filter", 1, true), "help should list the mappings")
  vim.api.nvim_win_close(0, true)
  vim.api.nvim_set_current_win(S.win)

  -- ── Preview beside the sidebar ─────────────────────────────────────────
  local preview = require("custom.explorer.preview")
  for i, item in ipairs(S.items) do
    if item.name == "alpha.txt" then
      vim.api.nvim_win_set_cursor(S.win, { i, 0 })
    end
  end
  preview.toggle()
  assert_ok(preview.is_open(), "preview should open")
  local preview_win
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local c = vim.api.nvim_win_get_config(w)
    if c.relative == "win" and c.win == S.win and c.focusable == false then
      preview_win = w
    end
  end
  assert_ok(preview_win, "preview should be a float attached to the sidebar")
  assert_eq(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(preview_win), 0, 1, false)[1], "alpha", "preview should show the file")
  assert_eq(vim.api.nvim_get_current_win(), S.win, "preview must not take focus")
  preview.toggle()
  assert_ok(not preview.is_open(), "preview should toggle off")

  -- ── Project switcher on the shared picker ──────────────────────────────
  local projects = require("custom.explorer.projects")
  projects.open()
  wait_for("project picker should focus its prompt", function()
    return vim.bo[vim.api.nvim_get_current_buf()].filetype == "explorer_picker_prompt"
  end)
  projects.close()
  wait_for("closing the project picker should restore the explorer", function()
    return vim.api.nvim_get_current_win() == S.win
  end)

  -- ── Move picker round trip ─────────────────────────────────────────────
  vim.api.nvim_win_set_cursor(S.win, { search_ui.line_for_item(1), 0 })
  actions.move()

  wait_for("move picker should open as a floating window", function()
    local current = vim.api.nvim_get_current_win()
    return current ~= S.win and vim.api.nvim_win_get_config(current).relative ~= ""
  end)

  move.close()

  wait_for("closing move picker should restore focus to explorer", function()
    return S.win and vim.api.nvim_win_is_valid(S.win) and vim.api.nvim_get_current_win() == S.win
  end)

  wait_for("closing move picker should leave explorer in normal mode", function()
    return vim.api.nvim_get_mode().mode == "n"
  end)

  vim.api.nvim_win_set_cursor(S.win, { search_ui.line_for_item(1), 0 })
  vim.cmd("normal! j")

  wait_for("explorer navigation should work after the move picker closes", function()
    return vim.api.nvim_win_get_cursor(S.win)[1] == search_ui.line_for_item(2)
  end)

  -- ── Empty folder ───────────────────────────────────────────────────────
  local empty_root = path("empty")
  vim.fn.mkdir(empty_root, "p")
  explorer.open({ root = empty_root })
  wait_for("empty directories should render a purposeful state", function()
    local line = vim.api.nvim_buf_get_lines(S.buf, 0, 1, false)[1]
    return #S.items == 0 and line and line:find("Empty folder", 1, true) ~= nil
  end)
  assert_eq(vim.wo[S.win].cursorline, false, "empty state should not look like a selectable file row")
  explorer.open({ root = root })
  wait_for("tree should recover after leaving an empty directory", function()
    return #S.items >= 4
  end)

  -- ── Close while the prompt is focused; reopen ──────────────────────────
  search.activate()
  local persistent_search_buf = S.search_buf
  vim.cmd("stopinsert")
  vim.api.nvim_set_current_win(S.search_win)
  explorer.close()
  wait_for("closing from the prompt should close the complete explorer", function()
    return not S.win and not S.search_win
  end)
  wait_for("closing should not orphan a visible prompt window", function()
    for _, winid in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_is_valid(winid) and vim.api.nvim_win_get_buf(winid) == persistent_search_buf then
        return false
      end
    end
    return true
  end)
  assert_ok(
    persistent_search_buf and vim.api.nvim_buf_is_valid(persistent_search_buf),
    "normal close should retain one reusable prompt buffer"
  )

  explorer.open({ root = root })
  wait_for("explorer should reopen", function()
    return S.win and vim.api.nvim_win_is_valid(S.win)
  end)
  assert_eq(S.search_win, nil, "reopen should not show the prompt")
  assert_eq(S.search_buf, persistent_search_buf, "reopen should reuse rather than leak prompt buffers")
  explorer.close()
  wait_for("closing from the tree API should close all explorer regions", function()
    return not S.win and not S.search_win
  end)
end

local success, err = xpcall(run, debug.traceback)
cleanup()
if not success then
  error(err)
end
