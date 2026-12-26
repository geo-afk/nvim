-- custom/explorer/projects.lua
-- Project switcher, built on picker.lua.
--
--   ╭ Projects ────────────────────────────────╮
--   │  nv▏                           3 / 12   │
--   ├──────────────────────────────────────────┤
--   │ 󰊢 󰐃 nvim             ~/AppData/Local/nvim │  pinned, git
--   │ 󰊢   api              ~/dev/api · 2h ago   │  recent
--   ╰──── ⏎ open · <C-p> pin · <C-x> forget ────╯
--
-- Sources: pinned (config.projects.dirs + store), recent (store) and folders
-- found one level under config.projects.roots.

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local store = require("custom.explorer.project_store")
local api = vim.api
local fn = vim.fn
local uv = vim.uv

local M = {}

local EMPTY_GUIDE = "No projects yet. Pin one with P in the explorer, or set projects.dirs / projects.roots."

local current -- the open picker, if any

local function fmt_relative_time(ts)
  if not ts or ts == 0 then
    return ""
  end
  local diff = os.time() - ts
  if diff < 60 then
    return "just now"
  elseif diff < 3600 then
    return math.floor(diff / 60) .. "m ago"
  elseif diff < 86400 then
    return math.floor(diff / 3600) .. "h ago"
  elseif diff < 604800 then
    return math.floor(diff / 86400) .. "d ago"
  else
    return os.date("%b %d", ts)
  end
end

local SOURCE_PRIORITY = {
  pinned = 1,
  recent = 2,
  discovered = 3,
}

local function project_source_label(p)
  if p.path == S.root then
    return "current"
  end
  if p.pinned then
    return "pinned"
  end
  if p.recent then
    return "recent"
  end
  return "found"
end

local function ensure_project(out, seen, path, source, metadata)
  -- The store keeps OS-native paths ("C:\\x\\proj\\"); the explorer uses
  -- "/" without a trailing slash.  Normalise so names, de-duplication and
  -- the "current" marker (p.path == S.root) all work.
  path = require("custom.explorer.tree").norm(fn.fnamemodify(path, ":p"))
  local item = seen[path]
  if item then
    if source == "pinned" then
      item.pinned = true
    elseif source == "recent" then
      item.recent = true
      item.visited = math.max(item.visited or 0, (metadata and metadata.visited) or 0)
    elseif source == "discovered" then
      item.discovered = true
    end
    return item
  end

  item = {
    path = path,
    name = vim.fs.basename(path),
    is_git = false,
    pinned = source == "pinned",
    recent = source == "recent",
    discovered = source == "discovered",
    missing = not store.exists(path),
    visited = (metadata and metadata.visited) or 0,
  }
  seen[path] = item
  out[#out + 1] = item
  return item
end

local function project_base_rank(p)
  if p.path == S.root then
    return 0
  end
  if p.pinned then
    return SOURCE_PRIORITY.pinned
  end
  if p.recent then
    return SOURCE_PRIORITY.recent
  end
  return SOURCE_PRIORITY.discovered
end

local function compare_projects(a, b)
  local ar, br = project_base_rank(a), project_base_rank(b)
  if ar ~= br then
    return ar < br
  end
  if a.visited ~= b.visited then
    return (a.visited or 0) > (b.visited or 0)
  end
  local an, bn = a.name:lower(), b.name:lower()
  if an ~= bn then
    return an < bn
  end
  return a.path:lower() < b.path:lower()
end

-- Built-in fuzzy scorer (same algorithm as the explorer filter).
-- Returns nil when `query` does not match `text`.
local function fuzzy_score(text, query)
  if query == "" then
    return 1
  end
  local res = vim.fn.matchfuzzypos({ text }, query)
  if #res[1] == 0 then
    return nil
  end
  return math.max(res[3][1], 1)
end

local function match_project(p, filter_text)
  local q = vim.trim(filter_text:lower())
  if q == "" then
    return true, 0
  end

  local name = p.name:lower()
  local path = p.path:lower()
  local score = 0

  if name == q then
    score = score + 180
  elseif name:find(q, 1, true) == 1 then
    score = score + 120
  elseif name:find(q, 1, true) then
    score = score + 80
  end

  if path:find(q, 1, true) then
    score = score + 30
  end

  for token in q:gmatch("%S+") do
    if name:find(token, 1, true) then
      score = score + 25
    elseif path:find(token, 1, true) then
      score = score + 12
    else
      local name_fuzzy = fuzzy_score(name, token)
      local path_fuzzy = fuzzy_score(path, token)
      local best = math.max(name_fuzzy or -1, path_fuzzy or -1)
      if best < 0 then
        return false, 0
      end
      score = score + best
    end
  end

  if p.path == S.root then
    score = score + 40
  end
  if p.pinned then
    score = score + 18
  end
  if p.visited and p.visited > 0 then
    score = score + 10
  end

  return true, score
end

-- ── Project discovery ─────────────────────────────────────────────────────
--- Scan `root_dir` one level deep for subdirectories and append to `out`.
--- Calls `done()` when finished (async via uv.fs_scandir).
local function scan_root(root_dir, out, seen, done)
  uv.fs_scandir(
    root_dir,
    vim.schedule_wrap(function(err, handle)
      if err or not handle then
        done()
        return
      end

      local candidates = {}
      local unresolved = 0

      while true do
        local name, t = uv.fs_scandir_next(handle)
        if not name then
          break
        end
        if name:sub(1, 1) ~= "." then
          local abs = root_dir .. "/" .. name
          if t == "directory" then
            candidates[#candidates + 1] = { path = abs, is_dir = true }
          elseif t == "link" or not t then
            unresolved = unresolved + 1
            candidates[#candidates + 1] = { path = abs, is_dir = false, check_link = true }
          end
        end
      end

      local function maybe_done()
        if unresolved ~= 0 then
          return
        end
        for _, c in ipairs(candidates) do
          if c.is_dir then
            ensure_project(out, seen, c.path, "discovered")
          end
        end
        done()
      end

      if unresolved == 0 then
        maybe_done()
        return
      end

      for _, c in ipairs(candidates) do
        if c.check_link then
          uv.fs_stat(c.path, vim.schedule_wrap(function(stat_err, stat)
            c.is_dir = not stat_err and stat and stat.type == "directory"
            unresolved = unresolved - 1
            maybe_done()
          end))
        end
      end
    end)
  )
end

--- Collect all configured projects then call on_done(list).
local function collect_projects(on_done)
  local pc = (cfg.current or cfg.defaults).projects or {}
  local out = {}
  local seen = {}

  -- 1. Persisted pinned + explicit dirs (highest priority, always shown first)
  local pinned = vim.list_extend(store.get_pinned(), pc.dirs or {})
  for _, raw in ipairs(pinned) do
    local p = fn.expand(raw)
    if not seen[p] then
      ensure_project(out, seen, p, "pinned")
    end
  end

  -- 2. Recent projects from store
  local recent = store.get_recent()
  for _, item in ipairs(recent) do
    ensure_project(out, seen, item.path, "recent", item)
  end

  local function resolve_git_and_done()
    local pending_git = #out
    if pending_git == 0 then
      table.sort(out, compare_projects)
      on_done(out)
      return
    end

    local function check_done()
      pending_git = pending_git - 1
      if pending_git == 0 then
        table.sort(out, compare_projects)
        on_done(out)
      end
    end

    for _, p in ipairs(out) do
      uv.fs_stat(p.path .. "/.git", vim.schedule_wrap(function(err, stat)
        p.is_git = not err and stat ~= nil
        check_done()
      end))
    end
  end

  -- 3. Scan configured root directories (one level deep, async)
  local roots = pc.roots or {}
  local pending_scan = #roots
  if pending_scan == 0 then
    resolve_git_and_done()
    return
  end

  for _, raw in ipairs(roots) do
    scan_root(fn.expand(raw), out, seen, function()
      pending_scan = pending_scan - 1
      if pending_scan == 0 then
        resolve_git_and_done()
      end
    end)
  end
end

-- ── Picker ────────────────────────────────────────────────────────────────

local function to_item(p)
  local hint = fn.fnamemodify(p.path, ":~")
  local when = fmt_relative_time(p.visited)
  if p.path == S.root then
    hint = hint .. " · current"
  elseif when ~= "" then
    hint = hint .. " · " .. when
  end
  return {
    text = p.name,
    icon = (p.is_git and "󰊢" or "󰉋") .. (p.pinned and " 󰐃" or "  "),
    icon_hl = p.pinned and "ExplorerActiveFile" or (p.is_git and "ExplorerGitAdded" or "ExplorerIconDir"),
    hl = p.missing and "ExplorerEmpty" or (p.path == S.root and "ExplorerFileAccent" or "ExplorerDirectory"),
    hint = hint,
    hint_hl = "Comment",
    project = p,
  }
end

---Project ranking (name, path, pinned/recent/current boosts) from
---match_project; best first, then the usual source order.
local function filter(items, query)
  if query == "" then
    return items, {}
  end
  local scored = {}
  for _, item in ipairs(items) do
    local ok, score = match_project(item.project, query)
    if ok then
      item._score = score
      scored[#scored + 1] = item
    end
  end
  table.sort(scored, function(a, b)
    if a._score ~= b._score then
      return a._score > b._score
    end
    return compare_projects(a.project, b.project)
  end)
  return scored, {}
end

local function load(picker)
  collect_projects(function(list)
    if picker.closed then
      return
    end
    local items = {}
    for _, p in ipairs(list) do
      items[#items + 1] = to_item(p)
    end
    picker:set_items(items)
  end)
end

function M.close()
  if current then
    local p = current
    current = nil
    p:close()
  end
end

function M.open()
  if current and not current.closed and api.nvim_win_is_valid(current.prompt_win) then
    api.nvim_set_current_win(current.prompt_win)
    return
  end

  local pin_key = cfg.get().keymaps.projects_toggle_pin or "<C-p>"
  local picker
  picker = require("custom.explorer.picker").open({
    title = " Projects ",
    footer = (" ⏎ open · %s pin · <C-x> forget · Esc "):format(pin_key),
    placeholder = "jump to project…",
    empty_text = EMPTY_GUIDE,
    items = {},
    filter = filter,
    on_select = function(item)
      local p = item.project
      M.close()
      store.push_recent(fn.getcwd())
      vim.schedule(function()
        pcall(api.nvim_set_current_dir, p.path)
        require("custom.explorer").open({ root = p.path, remember = true })
      end)
    end,
    keys = {
      [pin_key] = function(item, p)
        if not item then
          return
        end
        local pinned = store.toggle_pinned(item.project.path)
        vim.notify(
          ("[explorer] %s project: %s"):format(pinned and "pinned" or "unpinned", fn.fnamemodify(item.project.path, ":~")),
          vim.log.levels.INFO
        )
        load(p)
      end,
      ["<C-x>"] = function(item, p)
        if not item then
          return
        end
        store.remove(item.project.path)
        vim.notify("[explorer] removed project entry: " .. fn.fnamemodify(item.project.path, ":~"), vim.log.levels.INFO)
        load(p)
      end,
    },
    on_close = function(p)
      if current == p then
        current = nil
      end
    end,
  })
  current = picker
  load(picker)
end

return M
