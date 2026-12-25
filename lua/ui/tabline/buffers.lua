-- tabline/buffers.lua
-- Owns all buffer-related state:
--   • A custom-ordered list of buffer numbers
--   • Version-based O(1) buffer list caching
--   • Utility functions: sync, move, close, deduplicated display names

local M = {}

--- Internal mutable state.
local state = {
  order = {},          ---@type integer[]  ordered list of bufnrs
  cached_bufs = nil,   ---@type integer[]|nil cached listed buffer sequence
  version = 1,         ---@type integer incremented on list changes
  cached_version = 0,  ---@type integer synced version
  pinned = {},         ---@type table<integer, boolean>
  last = nil,          ---@type integer|nil the listed buffer last worked in
  last_in = {},        ---@type table<string, integer> the same, by project
  grouped = false,     ---@type boolean whether the files of a project stand together
  groups = {},         ---@type TablineGroup[] the projects on the bar, when grouped
}

-- ─── helpers ──────────────────────────────────────────────────────────────

local function normalize_path(path)
  return vim.fs.normalize(path or "", { expand_env = false })
end

local function is_listed(b)
  return vim.api.nvim_get_option_value("buflisted", { buf = b })
end

local function is_valid_listed(b)
  return vim.api.nvim_buf_is_valid(b) and is_listed(b)
end

---@class TablineGroup
---@field project ui.Project  its root is "" for what is in no project
---@field bufs integer[]

--- The project a buffer stands under. Terminals and unnamed buffers have none:
--- the path of a terminal is an address.
---@return ui.Project
local function project_of(b)
  if vim.bo[b].buftype == "terminal" or vim.api.nvim_buf_get_name(b) == "" then
    return require("ui.project").of(-1)
  end
  return require("ui.project").of(b)
end

local function same_project(a, b)
  return project_of(a).root == project_of(b).root
end

--- Whether two buffers can change places: neither leaves its project or the pins.
local function same_part(a, b)
  return M.is_pinned(a) == M.is_pinned(b)
    and (not state.grouped or same_project(a, b))
end

-- ─── core ─────────────────────────────────────────────────────────────────

--- Invalidate the internal sync cache, forcing a scan on the next lookup.
function M.invalidate_cache()
  state.version = state.version + 1
end

--- Synchronise state.order with the live buffer list.
--- Uses a version counter to ensure this is an O(1) return during hot redraw frames.
---@return integer[]
function M.sync()
  if state.cached_bufs and state.version == state.cached_version then
    return state.cached_bufs
  end

  local all = vim.api.nvim_list_bufs()
  local live_set = {}
  local live_list = {}
  for _, b in ipairs(all) do
    if is_valid_listed(b) then
      live_set[b] = true
      live_list[#live_list + 1] = b
    end
  end

  -- Keep existing order but prune dead buffers
  local new_order = {}
  local in_order = {}
  for _, b in ipairs(state.order) do
    if live_set[b] then
      new_order[#new_order + 1] = b
      in_order[b] = true
    end
  end

  -- Append any buffers not yet tracked (typically just-opened)
  for _, b in ipairs(live_list) do
    if not in_order[b] then
      new_order[#new_order + 1] = b
    end
  end

  for b in pairs(state.pinned) do
    if not live_set[b] then
      state.pinned[b] = nil
    end
  end

  -- The projects in the order they were opened, or everything as one.
  local groups, by_root = {}, {}
  for _, b in ipairs(new_order) do
    local project = state.grouped and project_of(b) or nil
    local root = project and project.root or ""
    if not by_root[root] then
      by_root[root] = { project = project, pinned = {}, rest = {} }
      groups[#groups + 1] = by_root[root]
    end
    local group = by_root[root]
    local part = state.pinned[b] and group.pinned or group.rest
    part[#part + 1] = b
  end
  -- Pinned ones first, each part in its own order.
  new_order, state.groups = {}, {}
  for _, group in ipairs(groups) do
    local bufs = vim.list_extend(group.pinned, group.rest)
    vim.list_extend(new_order, bufs)
    if state.grouped then
      table.insert(state.groups, { project = group.project, bufs = bufs })
    end
  end

  state.order = new_order
  state.cached_bufs = new_order
  state.cached_version = state.version

  return new_order
end

--- Return the ordered list of listed buffers (syncs first).
---@return integer[]
function M.get_buffers()
  return M.sync()
end

--- Return the 1-based position of bufnr in the ordered list, or nil.
---@param bufnr integer
---@return integer|nil
function M.get_index(bufnr)
  -- Ensure state is synced
  local bufs = M.sync()
  for i, b in ipairs(bufs) do
    if b == bufnr then
      return i
    end
  end
  return nil
end

--- The buffer the bar shows as active: the current one, or, from a panel that
--- is not on the bar (the explorer, the terminal), the one last worked in.
---@return integer|nil
function M.active()
  local current = vim.api.nvim_get_current_buf()
  if is_listed(current) then
    state.last = current
    if state.grouped then
      state.last_in[project_of(current).root] = current
    end
  end
  return state.last and is_valid_listed(state.last) and state.last or nil
end

-- ─── projects ─────────────────────────────────────────────────────────────

--- Whether the files of a project stand together on the bar.
---@param grouped boolean
function M.set_grouped(grouped)
  state.grouped = grouped
  M.invalidate_cache()
end

--- The projects on the bar, in order; none unless grouped.
---@return TablineGroup[]
function M.groups()
  M.sync()
  return state.groups
end

--- The file of a project last worked in, else its first.
---@param group TablineGroup
---@return integer
function M.last_in(group)
  local last = state.last_in[group.project.root]
  return vim.list_contains(group.bufs, last) and last or group.bufs[1]
end

-- ─── pins ─────────────────────────────────────────────────────────────────

---@param bufnr integer
---@return boolean
function M.is_pinned(bufnr)
  return state.pinned[bufnr] == true
end

---@param bufnr integer
---@return boolean|nil pinned nil when it is not on the bar
function M.toggle_pin(bufnr)
  if not M.get_index(bufnr) then
    return nil
  end
  state.pinned[bufnr] = not state.pinned[bufnr] or nil
  M.invalidate_cache()
  return M.is_pinned(bufnr)
end

--- The bar as a session keeps it: files, in order, and which are pinned.
---@return { order: string[], pinned: string[] }
function M.snapshot()
  local order, pinned = {}, {}
  for _, b in ipairs(M.sync()) do
    local name = vim.api.nvim_buf_get_name(b)
    if name ~= "" and vim.bo[b].buftype == "" then
      name = normalize_path(name)
      order[#order + 1] = name
      if state.pinned[b] then
        pinned[#pinned + 1] = name
      end
    end
  end
  return { order = order, pinned = pinned }
end

---@param saved { order: string[]|nil, pinned: string[]|nil }
function M.restore(saved)
  local is_pinned = {}
  for _, path in ipairs(saved.pinned or {}) do
    is_pinned[normalize_path(path)] = true
  end
  for _, b in ipairs(M.sync()) do
    state.pinned[b] = is_pinned[normalize_path(vim.api.nvim_buf_get_name(b))]
  end
  M.invalidate_cache()
  M.restore_order(saved.order or {})
end

-- ─── reorder ──────────────────────────────────────────────────────────────

--- Rebuild the custom buffer order from a list of file paths.
--- Any listed buffers not present in `paths` are appended.
---@param paths string[]
---@return integer[]
function M.restore_order(paths)
  local live = M.sync()
  if type(paths) ~= "table" or #paths == 0 then
    return live
  end

  local by_name = {}
  for _, bufnr in ipairs(live) do
    local name = normalize_path(vim.api.nvim_buf_get_name(bufnr))
    if name ~= "" then
      by_name[name] = by_name[name] or {}
      by_name[name][#by_name[name] + 1] = bufnr
    end
  end

  local reordered = {}
  local seen = {}

  for _, path in ipairs(paths) do
    local key = normalize_path(path)
    for _, bufnr in ipairs(by_name[key] or {}) do
      if not seen[bufnr] and is_valid_listed(bufnr) then
        seen[bufnr] = true
        reordered[#reordered + 1] = bufnr
      end
    end
  end

  for _, bufnr in ipairs(live) do
    if not seen[bufnr] and is_valid_listed(bufnr) then
      reordered[#reordered + 1] = bufnr
    end
  end

  state.order = reordered
  state.cached_bufs = reordered
  M.invalidate_cache()
  return reordered
end

--- Swap bufnr one position to the left.
---@param bufnr integer
function M.move_left(bufnr)
  local bufs = M.sync()
  local idx = M.get_index(bufnr)
  if idx and idx > 1 and same_part(bufnr, bufs[idx - 1]) then
    bufs[idx], bufs[idx - 1] = bufs[idx - 1], bufs[idx]
    state.order = bufs
    state.cached_bufs = bufs
    M.invalidate_cache()
  end
end

--- Swap bufnr one position to the right.
---@param bufnr integer
function M.move_right(bufnr)
  local bufs = M.sync()
  local idx = M.get_index(bufnr)
  if idx and idx < #bufs and same_part(bufnr, bufs[idx + 1]) then
    bufs[idx], bufs[idx + 1] = bufs[idx + 1], bufs[idx]
    state.order = bufs
    state.cached_bufs = bufs
    M.invalidate_cache()
  end
end

-- ─── close ────────────────────────────────────────────────────────────────

--- Determine which buffer to focus after closing `bufnr`.
---@param bufnr   integer
---@param bufs    integer[]
---@param focus   string    "left"|"right"|"previous"
---@return integer|nil
local function pick_focus_target(bufnr, bufs, focus)
  local idx = M.get_index(bufnr)
  if not idx or #bufs <= 1 then
    return nil
  end

  if focus == "right" then
    if idx < #bufs then
      return bufs[idx + 1]
    end
    return bufs[idx - 1]
  elseif focus == "previous" then
    local alt = vim.fn.bufnr("#")
    if alt ~= -1 and alt ~= bufnr and is_valid_listed(alt) then
      return alt
    end
    -- fall through to "left"
  end

  -- Default / "left", but not out of a project that has more to show.
  if idx > 1 and state.grouped and not same_project(bufnr, bufs[idx - 1]) then
    local right = bufs[idx + 1]
    if right and same_project(bufnr, right) then
      return right
    end
  end
  if idx > 1 then
    return bufs[idx - 1]
  end
  return bufs[2] -- was first; go to what becomes the new first
end

--- Safely delete a buffer via the Neovim API.
---@param bufnr integer
local function delete_buf(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local ok, err = pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  if not ok then
    vim.notify("tabline: could not delete buffer " .. bufnr .. ": " .. tostring(err), vim.log.levels.WARN)
  end
  M.invalidate_cache()
end

--- Close bufnr, switching away all windows that currently show it.
---@param bufnr  integer
---@param focus  string  "left"|"right"|"previous"
function M.close(bufnr, focus)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  local bufs = M.sync()
  if #bufs == 0 then
    return
  end

  -- If this is the last listed buffer, open a blank buffer first
  if #bufs == 1 then
    local replacement = require("ui.buffer").create_raw(true, false)
    if not replacement or not vim.api.nvim_buf_is_valid(replacement) then
      vim.notify("tabline: could not create replacement buffer", vim.log.levels.WARN)
      return
    end

    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == bufnr then
        pcall(vim.api.nvim_win_set_buf, win, replacement)
      end
    end

    delete_buf(bufnr)
    return
  end

  local target = pick_focus_target(bufnr, bufs, focus or "left")

  if target then
    -- Redirect every window in all tabpages showing this buffer
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == bufnr then
        pcall(vim.api.nvim_win_set_buf, win, target)
      end
    end
  end

  delete_buf(bufnr)
end

-- ─── display names ────────────────────────────────────────────────────────

---@class TablineLabel
---@field name string
---@field dir string|nil  the folders that tell it from another of its name

---@param b integer
---@return TablineLabel
function M.terminal_label(b)
  local title = vim.b[b].term_title or ""
  title = title:match("^%d+: (.+)$") or title
  -- Until the shell names itself the title is the whole term:// address.
  title = title:match("^term://.*[/\\:]([^/\\:]+)$") or title
  return { name = title ~= "" and title or "terminal" }
end

--- The last `depth` folders of a file, "" when it has none.
local function folders(path, depth)
  local parts = vim.split(path, "/", { plain = true, trimempty = true })
  return table.concat(parts, "/", math.max(1, #parts - depth), #parts - 1)
end

--- A name for each buffer: its file's, with as many folders as it takes to
--- tell it from the others of that name.
---@param bufs integer[]
---@return table<integer, TablineLabel>
function M.get_display_names(bufs)
  local names, by_tail = {}, {}
  for _, b in ipairs(bufs) do
    local path = vim.api.nvim_buf_get_name(b)
    if vim.bo[b].buftype == "terminal" then
      names[b] = M.terminal_label(b)
    elseif path == "" then
      names[b] = { name = "[No Name]" }
    else
      path = normalize_path(path)
      local tail = vim.fs.basename(path)
      tail = tail ~= "" and tail or path
      names[b] = { name = tail }
      by_tail[tail] = by_tail[tail] or {}
      table.insert(by_tail[tail], { buf = b, path = path })
    end
  end

  for _, same in pairs(by_tail) do
    local open, depth = #same > 1 and same or {}, 1
    -- Eight folders up is as far as a label can go and still be one.
    while #open > 0 and depth <= 8 do
      local by_dir = {}
      for _, entry in ipairs(open) do
        local dir = folders(entry.path, depth)
        names[entry.buf].dir = dir ~= "" and dir or nil
        by_dir[dir] = by_dir[dir] or {}
        table.insert(by_dir[dir], entry)
      end
      open = {}
      for _, entries in pairs(by_dir) do
        if #entries > 1 then
          vim.list_extend(open, entries)
        end
      end
      depth = depth + 1
    end
  end
  return names
end

return M
