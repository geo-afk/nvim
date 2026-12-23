-- Provider + action behaviour that was either a real bug or easy to regress.
-- Every section drives the SHIPPED actions/providers, not a reproduction.
local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed")
  end
end

local actions = require("custom.workspace_manager.actions")
local state = require("custom.workspace_manager.state")
local providers = require("custom.workspace_manager.providers")
local picker = require("custom.workspace_manager.picker")

local function reset()
  for i = #state.stack, 1, -1 do
    table.remove(state.stack, i)
  end
  state.next_id = 1
end

-- :only refuses to leave a floating window as the last one, so drop floats first.
local function only_one_window()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(win).relative ~= "" then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  pcall(vim.cmd, "silent only")
end

local function scratch_split()
  vim.cmd("split")
  vim.bo.buftype = "nofile"
  return vim.api.nvim_get_current_win()
end

-- ── Location lists are window-local ──────────────────────────────────────────
-- Regression: restore ran ":lopen" in whatever window stash left focused, whose
-- own loclist is empty -> E776, which escaped as a traceback AND skipped the
-- state.pop, wedging the item in the registry forever.
do
  reset()
  only_one_window()
  vim.cmd("vsplit")
  local wins = vim.api.nvim_tabpage_list_wins(0)
  vim.api.nvim_set_current_win(wins[1])
  vim.fn.setloclist(0, {
    { filename = "alpha.txt", lnum = 1, text = "first hit" },
    { filename = "beta.txt", lnum = 7, text = "second hit" },
  })
  vim.cmd("lopen")
  local lwin = vim.api.nvim_get_current_win()

  local id = actions.stash({ win = lwin, notify = false })
  assert_ok(id ~= nil, "a location-list window should be stashable")
  local item = state.get(id)
  assert_ok(item.provider == "quickfix", "a loclist window should match the quickfix provider")
  assert_ok(item.meta.loclist == true, "capture should record that this was a loclist, not a quickfix")
  assert_ok(item.meta.list and #item.meta.list.items == 2, "capture should snapshot the list itself")

  -- Reproduce the exact failure condition: focus a window with NO loclist.
  local other
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= lwin then
      other = w
    end
  end
  assert_ok(other ~= nil, "test setup should leave another window to focus")
  vim.api.nvim_set_current_win(other)
  assert_ok(#vim.fn.getloclist(0) == 0, "precondition: the focused window should have no loclist")

  local ok, restored = pcall(actions.restore, { id = id, notify = false })
  assert_ok(ok, "restore must not raise (E776 used to escape as a traceback)")
  assert_ok(restored == true, "restore should succeed by re-seeding the list")
  assert_ok(state.count() == 0, "a restored item must leave the registry, not wedge in it")
  assert_ok(vim.bo.buftype == "quickfix", "restore should land in a quickfix-type window")
  assert_ok(#vim.fn.getloclist(0) == 2, "the location list entries should come back")
  vim.cmd("lclose")
end

-- ── The quickfix list is global and must NOT be re-seeded ───────────────────
do
  reset()
  only_one_window()
  vim.fn.setqflist({ { filename = "q.txt", lnum = 3, text = "qf hit" } })
  vim.cmd("copen")
  local id = actions.stash({ win = vim.api.nvim_get_current_win(), notify = false })
  assert_ok(id ~= nil, "a quickfix window should be stashable")
  local item = state.get(id)
  assert_ok(item.meta.loclist == false, "a quickfix window is not a loclist")
  assert_ok(item.meta.list == nil, "the global quickfix list must not be snapshotted")
  assert_ok(actions.restore({ id = id, notify = false }), "quickfix restore should succeed")
  assert_ok(#vim.fn.getqflist() == 1, "the quickfix list should still hold its entry")
  vim.cmd("cclose")
end

-- ── A throwing provider must read as failure, never a traceback ─────────────
-- `generic` is the catch-all and therefore the provider a scratch window
-- resolves to, so patch IT rather than registering a competing provider that
-- match() would never reach.
do
  reset()
  only_one_window()
  local generic = providers.get("generic")
  assert_ok(generic ~= nil, "the generic provider should be registered")

  local real_capture, real_hide, real_restore = generic.capture, generic.hide, generic.restore

  local win = scratch_split()
  generic.capture = function()
    error("boom: capture failed")
  end
  local ok, id = pcall(actions.stash, { win = win, notify = false })
  assert_ok(ok, "a throwing capture must not escape as a traceback")
  assert_ok(id == nil, "a throwing capture should report failure")
  assert_ok(vim.api.nvim_win_is_valid(win), "a failed capture must not hide the window")
  assert_ok(state.count() == 0, "a failed capture must not touch the registry")

  generic.capture = real_capture
  generic.hide = function()
    error("boom: hide failed")
  end
  local ok2, id2 = pcall(actions.stash, { win = win, notify = false })
  assert_ok(ok2, "a throwing hide must not escape as a traceback")
  assert_ok(id2 == nil, "a throwing hide should report failure")
  assert_ok(state.count() == 0, "a failed hide must not touch the registry")

  generic.hide = real_hide
  local good = actions.stash({ win = win, notify = false })
  assert_ok(good ~= nil, "the normal stash path should still work after the patched failures")

  generic.restore = function()
    error("boom: restore failed")
  end
  local ok3, res3 = pcall(actions.restore, { id = good, notify = false })
  assert_ok(ok3, "a throwing restore must not escape as a traceback")
  assert_ok(res3 == false, "a throwing restore should report failure")
  assert_ok(state.count() == 0, "a throwing restore must still pop the item, or it wedges forever")
  generic.restore = real_restore
end

-- ── Window-local options survive a hide ─────────────────────────────────────
do
  reset()
  only_one_window()
  local win = scratch_split()
  vim.api.nvim_set_option_value("winblend", 23, { win = win })
  vim.api.nvim_set_option_value("number", true, { win = win })
  vim.api.nvim_set_option_value("winbar", "MYBAR", { win = win })
  vim.api.nvim_set_option_value("wrap", false, { win = win })

  local id = actions.stash({ win = win, notify = false })
  assert_ok(id ~= nil, "stash should succeed")
  assert_ok(actions.restore({ id = id, notify = false }), "restore should succeed")
  local rw = vim.api.nvim_get_current_win()
  assert_ok(vim.api.nvim_get_option_value("winblend", { win = rw }) == 23, "winblend should be restored")
  assert_ok(vim.api.nvim_get_option_value("number", { win = rw }) == true, "number should be restored")
  assert_ok(vim.api.nvim_get_option_value("winbar", { win = rw }) == "MYBAR", "winbar should be restored")
  assert_ok(vim.api.nvim_get_option_value("wrap", { win = rw }) == false, "wrap should be restored")
end

-- ── A float re-anchors when its host window is gone ─────────────────────────
do
  reset()
  only_one_window()
  vim.cmd("vsplit")
  local host = vim.api.nvim_get_current_win()
  local fbuf = vim.api.nvim_create_buf(false, true)
  local fwin = vim.api.nvim_open_win(fbuf, true, {
    relative = "win",
    win = host,
    row = 3,
    col = 4,
    width = 18,
    height = 4,
    style = "minimal",
  })

  local id = actions.stash({ win = fwin, notify = false })
  assert_ok(id ~= nil, "a float should be stashable")
  local meta = state.get(id).meta
  assert_ok(meta.win_config.win == host, "capture should record the float's anchor window")
  assert_ok(meta.screen_pos ~= nil, "capture should record the float's screen position")

  vim.api.nvim_win_close(host, true) -- the anchor disappears while hidden
  assert_ok(actions.restore({ id = id, notify = false }), "restore should survive a dead anchor window")
  local cfg = vim.api.nvim_win_get_config(vim.api.nvim_get_current_win())
  assert_ok(cfg.relative == "editor", "a float with a dead anchor should fall back to editor-relative")
  assert_ok(cfg.style == "minimal", "style = minimal should survive the round-trip")
  only_one_window()
end

-- ── A window-local cwd comes back ───────────────────────────────────────────
do
  reset()
  only_one_window()
  -- Real paths: the temp folder may be given by its short name (RUNNER~1).
  local tmp = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h"))
  assert_ok(vim.fn.isdirectory(tmp) == 1, "precondition: need a real directory to lcd into")
  local win = scratch_split()
  vim.cmd("lcd " .. vim.fn.fnameescape(tmp))

  local id = actions.stash({ win = win, notify = false })
  assert_ok(state.get(id).meta.cwd ~= "", "capture should record the window's cwd")
  assert_ok(actions.restore({ id = id, notify = false }), "restore should succeed")
  local restored_cwd = vim.uv.fs_realpath(vim.fn.getcwd(vim.api.nvim_get_current_win()))
  assert_ok(restored_cwd == tmp, "the window-local cwd should be re-applied, got: " .. restored_cwd)
  vim.cmd("lcd " .. vim.fn.fnameescape(vim.fn.getcwd(-1, -1)))
end

-- ── Restore returns to the tabpage the item was stashed in ──────────────────
do
  reset()
  vim.cmd("tabnew")
  local origin_tab = vim.api.nvim_get_current_tabpage()
  local win = scratch_split()
  local id = actions.stash({ win = win, notify = false })
  assert_ok(state.get(id).tabpage == origin_tab, "stash should record the item's tabpage")

  vim.cmd("tabnew")
  local other_tab = vim.api.nvim_get_current_tabpage()
  assert_ok(other_tab ~= origin_tab, "precondition: we should be in a different tabpage")

  assert_ok(actions.restore({ id = id, notify = false }), "restore should succeed")
  assert_ok(
    vim.api.nvim_get_current_tabpage() == origin_tab,
    "restore should return to the tabpage the item came from, not the current one"
  )
  vim.cmd("tabonly")
  only_one_window()
end

-- ── A provider that claims success without opening anything ─────────────────
-- Panel providers answer `true` for "I opened myself"; without verification a
-- silent no-op was reported as "Restored" with nothing on screen.
do
  reset()
  only_one_window()
  local phantom_visible = false
  providers.register({
    name = "wm_spec_phantom",
    detect = function(_win, buf)
      return phantom_visible and vim.bo[buf].filetype == "wm_spec_phantom_ft"
    end,
    capture = function()
      return {}
    end,
    label = function()
      return "Phantom panel"
    end,
    hide = function()
      return true
    end,
    restore = function()
      return true -- lies: opens nothing
    end,
  })

  local ghost = state.push({ provider = "wm_spec_phantom", label = "Phantom panel", meta = {} })
  local res = actions.restore({ id = ghost.id, notify = false })
  assert_ok(res == false, "restore should fail when the provider opened nothing")
  assert_ok(state.count() == 0, "a failed restore should still drop the item")

  -- And when a matching window really is present, verification passes.
  local ghost2 = state.push({ provider = "wm_spec_phantom", label = "Phantom panel", meta = {} })
  phantom_visible = true
  scratch_split()
  vim.bo.filetype = "wm_spec_phantom_ft"
  assert_ok(
    actions.restore({ id = ghost2.id, notify = false }) == true,
    "restore should succeed when a window the provider recognises exists"
  )
  only_one_window()
end

-- ── clear() forgets; clear{ terminate } also kills ──────────────────────────
do
  reset()
  local terminated = 0
  providers.register({
    name = "wm_spec_counter",
    detect = function()
      return false -- never auto-matches; pushed directly below
    end,
    capture = function()
      return {}
    end,
    label = function()
      return "Counted"
    end,
    hide = function()
      return true
    end,
    restore = function()
      return true
    end,
    terminate = function()
      terminated = terminated + 1
      return true
    end,
  })

  for _ = 1, 3 do
    state.push({ provider = "wm_spec_counter", label = "Counted", meta = {} })
  end
  assert_ok(actions.clear() == 3, "clear() should report how many it dropped")
  assert_ok(terminated == 0, "plain clear() must not terminate anything")
  assert_ok(state.count() == 0, "clear() should empty the registry")

  for _ = 1, 3 do
    state.push({ provider = "wm_spec_counter", label = "Counted", meta = {} })
  end
  assert_ok(actions.clear({ terminate = true }) == 3, "clear{terminate} should report its count too")
  assert_ok(terminated == 3, "clear{terminate} should terminate every item")
  assert_ok(state.count() == 0, "clear{terminate} should empty the registry")
end

-- ── The cleanup augroup lives beside the flag that says it exists ───────────
do
  local first = state.ensure_cleanup_augroup()
  assert_ok(type(first) == "number", "ensure_cleanup_augroup should return an augroup id")
  assert_ok(state.autocmds_ready == true, "ensure_cleanup_augroup should set the ready flag")
  assert_ok(state.ensure_cleanup_augroup() == first, "ensure_cleanup_augroup should be idempotent")
  -- The failure mode it guards: a reload that clears the id but not the flag
  -- used to hand `group = nil` to every later cleanup autocmd.
  state.cleanup_augroup = nil
  assert_ok(type(state.ensure_cleanup_augroup()) == "number", "a lost id should be recreated, not left nil")
end

-- ── Age column formatting (shared by the picker and :WorkspaceList) ─────────
do
  local now = os.time()
  assert_ok(picker.relative_age(now) == "just now", "sub-minute ages should read 'just now'")
  assert_ok(picker.relative_age(now - 300) == "5m ago", "minute ages should read like '5m ago'")
  assert_ok(picker.relative_age(now - 3 * 3600) == "3h ago", "hour ages should read like '3h ago'")
  assert_ok(picker.relative_age(now - 2 * 86400) == "2d ago", "day ages should read like '2d ago'")
  assert_ok(picker.relative_age(nil) == "", "a missing timestamp should render empty")
end

-- ── Commands take ids, and completion offers them ──────────────────────────
do
  reset()
  only_one_window()
  require("custom.workspace_manager.commands").setup()

  for i = 1, 3 do
    actions.stash({ win = scratch_split(), notify = false, label = "item" .. i })
  end
  assert_ok(state.count() == 3, "three items should be stashed")

  local cmds = vim.api.nvim_get_commands({})
  assert_ok(cmds.WorkspaceList ~= nil, ":WorkspaceList should exist")
  assert_ok(cmds.WorkspacePick ~= nil, ":WorkspacePick should exist (the picker moved off :WorkspaceList)")
  assert_ok(cmds.WorkspaceRestore.nargs == "?", ":WorkspaceRestore should accept an optional id")
  assert_ok(cmds.WorkspaceRemove.nargs == "?", ":WorkspaceRemove should accept an optional id")
  assert_ok(cmds.WorkspaceTerminate.nargs == "?", ":WorkspaceTerminate should accept an optional id")
  assert_ok(cmds.WorkspaceClear.bang == true, ":WorkspaceClear should take a bang")

  local all = vim.fn.getcompletion("WorkspaceRemove ", "cmdline")
  assert_ok(#all == 3, "completion should offer every stashed item, got " .. #all)
  assert_ok(all[1]:match("^3:"), "completion should be most-recent-first, got " .. all[1])
  local filtered = vim.fn.getcompletion("WorkspaceRemove 2", "cmdline")
  assert_ok(#filtered == 1 and filtered[1]:match("^2:"), "completion should filter on the id lead")

  -- Targeting an id must remove THAT item, not the MRU top.
  vim.cmd("WorkspaceRemove 2")
  assert_ok(state.get(2) == nil, ":WorkspaceRemove <id> should remove that item")
  assert_ok(state.get(3) ~= nil, ":WorkspaceRemove <id> must not touch the most recent")
  -- Bare still means "most recent".
  vim.cmd("WorkspaceRemove")
  assert_ok(state.get(3) == nil, "bare :WorkspaceRemove should drop the most recent")
  assert_ok(state.get(1) ~= nil, "bare :WorkspaceRemove should leave older items alone")

  reset()
  only_one_window()
end

print("workspace_manager provider/action tests passed!")
