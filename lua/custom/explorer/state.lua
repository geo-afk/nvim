-- custom/explorer/state.lua

local api = vim.api

local S = {
  buf = nil,
  win = nil,
  search_buf = nil,
  search_win = nil,
  closing = false,
  root = nil,
  -- The project the explorer was opened on.  "-" and "+" look around from
  -- there; actions.reset_view goes back to it.
  home_root = nil,
  prev_win = nil,

  -- true while the user is typing in the filter prompt
  search_active = false,
  -- Set true by <Esc> so InsertLeave knows to clear the filter
  _search_clear_on_leave = false,
  -- 1-based index into S.items of the "selected" result while searching
  _search_cursor = nil,
  -- 1-based buffer line to move to after search exits (set by <CR>)
  _post_search_row = nil,

  -- S.items[i] lives at buffer line i (1-based), row i-1 (0-based)
  items = {},
  open_dirs = {},

  -- git.lua: file path → git status character (M, A, D, R, ?, U, I)
  git = {},
  -- git.lua: directory path → highest-priority child status character.
  -- Pre-computed in git.fetch() to replace the O(n×m) loop in apply().
  git_dirs = {},
  -- git.lua: file path → { added = N, removed = M } from git diff --numstat.
  -- Only populated for tracked files with a diff (M, R, A staged).
  git_stats = {},

  -- git.lua: files and folders Git ignores; what is inside such a folder is
  -- not listed.
  ignored = {},

  filter = nil,
  marks = {},
  open_nests = {}, -- nesting.lua: files whose companions are unfolded
  no_nesting = false, -- edit mode lists every file in its folder
  compare_path = nil, -- first file picked to compare
  -- clipboard.lua: { mode, paths, lookup } while something is cut or copied
  clipboard = nil,
  recent_roots = {},

  -- Search result cursor (search.lua).  Tree text is highlighted by the
  -- decoration provider in render.lua; the gutter has its own namespace.
  match_ns = api.nvim_create_namespace("explorer_match"),

  icon_fn = nil,
  build_tok = 0,
  close_fn = nil,
  width_expanded = false,
  fitted_width = nil,
  last_measured_width = nil,

  -- Path to move the cursor to after the next build completes.
  -- Set by M.reveal(); consumed and cleared by render._reveal_cursor().
  _reveal_target = nil,

  -- Directory scan cache to avoid filesystem hits during search
  scan_cache = {},
}

return S
