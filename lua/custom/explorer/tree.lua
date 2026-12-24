-- custom/explorer/tree.lua
-- Serial depth-first async tree builder with live-filter support.
--
-- Fixes applied vs original:
--
--  1. parents_last mutation bug — the shared table was mutated before recursing
--     and never restored, causing incorrect connector glyphs (│ vs blank) on any
--     directory that follows another directory at the same depth.
--     Fix: snapshot and restore parents_last[depth+1] around every recursive call.
--
--  2. Synchronous symlink resolution — uv.fs_stat(abs) was called without a
--     callback, blocking the main thread for every symlink encountered during a
--     scan.  Fix: async stat via uv.fs_stat(abs, cb); symlink entries are
--     resolved concurrently with a per-directory barrier before sort+callback.
--
--  3. Filter-mode concurrency cap — in filter mode walk() recurses into ALL
--     directories simultaneously, potentially opening thousands of uv.fs_scandir
--     handles at once in large repos.  Fix: a semaphore (_inflight / MAX_INFLIGHT)
--     gates new scandir calls; excess requests are retried after a short delay.
--
--  4. Pre-computed prefix strings — instead of storing parents_last as a table on
--     every item (forcing an unpack + loop in render.lua per render), the prefix
--     string is computed once during the walk and stored directly on the item.
--     render.lua reads item._prefix and skips the per-render assembly entirely.
--     (render.lua must be updated to use item._prefix — see render.lua fix.)

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local nesting = require("custom.explorer.nesting")

local M = {}
local uv = vim.uv

-- ── Path helpers ──────────────────────────────────────────────────────────

M.norm = function(p)
  p = p:gsub("\\", "/") -- normalise backslashes (Windows / WSL paths)
  p = p:gsub("//+", "/") -- collapse consecutive forward-slashes
  if p == "/" then
    return p
  end -- preserve filesystem root
  p = p:gsub("/$", "") -- strip trailing slash
  -- A bare "C:" is the current folder of that drive, not its root.
  return p:match("^%a:$") and p .. "/" or p
end
M.join = function(a, b)
  return M.norm(a .. "/" .. b)
end
M.parent = function(p)
  local up = p:match("^(.*)/[^/]+$")
  if not up then
    return p:match("^%a:/$") and p or "/"
  end
  if up == "" then
    return "/"
  end
  return up:match("^%a:$") and up .. "/" or up
end
---`dir` as the start of every path inside it ("C:/" and "/" already are).
M.prefix = function(dir)
  return dir:sub(-1) == "/" and dir or dir .. "/"
end
---Whether `path` is `dir` or inside it.
M.within = function(path, dir)
  return path == dir or vim.startswith(path, M.prefix(dir))
end
---A drive or filesystem root.
M.is_top = function(path)
  return M.parent(path) == path
end

-- ── Sort modes ────────────────────────────────────────────────────────────
--
-- Folders always come first.  "name" and "type" need only the directory
-- listing; "modified" and "size" stat each entry once per scan (the result
-- is cached with the listing).

M.SORT_MODES = { "name", "type", "modified", "size" }

function M.sort_mode()
  return S.sort_mode or cfg.get().sort or "name"
end

local function ext_of(name)
  return (name:match("%.([^.]+)$") or ""):lower()
end

local function sorter(mode)
  return function(a, b)
    local ad = a.type == "directory" and 0 or 1
    local bd = b.type == "directory" and 0 or 1
    if ad ~= bd then
      return ad < bd
    end
    if mode == "type" then
      local ae, be = ext_of(a.name), ext_of(b.name)
      if ae ~= be then
        return ae < be
      end
    elseif mode == "modified" then
      if (a.mtime or 0) ~= (b.mtime or 0) then
        return (a.mtime or 0) > (b.mtime or 0) -- newest first
      end
    elseif mode == "size" and ad == 1 then
      if (a.size or 0) ~= (b.size or 0) then
        return (a.size or 0) > (b.size or 0) -- largest first
      end
    end
    return a.name:lower() < b.name:lower()
  end
end

-- ── Concurrency gate ──────────────────────────────────────────────────────
--
-- Prevents opening too many simultaneous uv.fs_scandir handles, which in
-- filter mode on a large repo would queue thousands of schedule_wrap callbacks
-- and stall the event loop.  Excess requests are retried after 4 ms.

local _inflight = 0
local MAX_INFLIGHT = 16

-- ── Async directory scan ──────────────────────────────────────────────────
--
-- All symlinks are resolved asynchronously (uv.fs_stat with callback) before
-- the entry list is sorted and handed to the callback.  A pending counter
-- (`unresolved`) tracks in-flight stat calls; the sort+callback fires only
-- when all have returned.

local function scan(path, show_hidden, cb)
  local cache_key = path .. ":" .. tostring(show_hidden)
  local cached = S.scan_cache and S.scan_cache[cache_key]
  if cached then
    S.hidden_count = S.hidden_count + (cached.hidden_count or 0)
    cb(cached.entries or {})
    return
  end

  -- Gate: defer when too many handles are open
  if _inflight >= MAX_INFLIGHT then
    vim.defer_fn(function()
      scan(path, show_hidden, cb)
    end, 4)
    return
  end

  _inflight = _inflight + 1
  uv.fs_scandir(
    path,
    vim.schedule_wrap(function(err, handle)
      _inflight = _inflight - 1

      if err or not handle then
        local empty = {}
        if S.scan_cache then
          S.scan_cache[cache_key] = { entries = empty, hidden_count = 0 }
        end
        cb(empty)
        return
      end

      -- Collect raw entries first (synchronous iteration over the open handle is fine)
      local raw = {}
      local hidden_count = 0
      while true do
        local name, t = uv.fs_scandir_next(handle)
        if not name then
          break
        end
        if show_hidden or name:sub(1, 1) ~= "." then
          raw[#raw + 1] = { name = name, type = t, path = M.join(path, name), is_link = (t == "link") }
        else
          -- Count entries skipped because show_hidden is false
          hidden_count = hidden_count + 1
        end
      end
      S.hidden_count = S.hidden_count + hidden_count

      -- Count how many symlinks need async resolution
      local unresolved = 0
      for _, e in ipairs(raw) do
        if e.is_link then
          unresolved = unresolved + 1
        end
      end

      local function maybe_done()
        if unresolved ~= 0 then
          return
        end
        -- Sort: directories first, then by name (case-insensitive)
        local entries = {}
        local mode = M.sort_mode()
        local need_stat = mode == "modified" or mode == "size"
        for _, e in ipairs(raw) do
          if need_stat then
            local st = uv.fs_stat(e.path)
            e.mtime = st and st.mtime and st.mtime.sec or 0
            e.size = st and st.size or 0
          end
          entries[#entries + 1] = e
        end
        table.sort(entries, sorter(mode))
        if S.scan_cache then
          S.scan_cache[cache_key] = { entries = entries, hidden_count = hidden_count }
        end
        cb(entries)
      end

      if unresolved == 0 then
        maybe_done()
        return
      end

      -- Async symlink resolution: uv.fs_stat follows the link to get the target type
      for _, e in ipairs(raw) do
        if e.is_link then
          uv.fs_stat(
            e.path,
            vim.schedule_wrap(function(stat_err, stat)
              e.type = (stat and stat.type) or "link"
              unresolved = unresolved - 1
              maybe_done()
            end)
          )
        end
      end
    end)
  )
end

---Drop the cached listing of one directory (both hidden modes).
function M.invalidate_dir(path)
  if S.scan_cache then
    S.scan_cache[path .. ":true"] = nil
    S.scan_cache[path .. ":false"] = nil
  end
end

-- ── Filter helper ─────────────────────────────────────────────────────────

local function matches(name, filter)
  if not filter or filter == "" then
    return true
  end
  return #vim.fn.matchfuzzy({ name }, filter) > 0
end

-- ── Prefix string builder ─────────────────────────────────────────────────
--
-- Computes the tree-connector prefix string for a node directly during the
-- walk rather than storing a parents_last table and rebuilding it in render.
-- This eliminates a per-item table allocation and the per-render unpack loop.
--
-- `parents_last` is the SHARED mutable table passed through the walk.
-- It is read here (up to `depth` entries) and the resulting string is stored
-- on the item as `item._prefix`.  The `is_last` entry at index `depth+1` is
-- written BEFORE calling this function (as part of the descent bookkeeping).

local function build_prefix(parents_last, depth, is_last, tc)
  local parts = {}
  -- Ancestor connectors (depth entries from the shared table)
  for d = 1, depth do
    parts[d] = parents_last[d] and tc.blank or tc.vert
  end
  -- This node's own connector
  parts[depth + 1] = is_last and tc.last or tc.branch
  return table.concat(parts)
end

-- ── Compact folders ───────────────────────────────────────────────────────
--
-- An open folder holding nothing but one folder shares its row with it, as
-- far down as that goes: "src/main/java".  The row then stands for the
-- deepest folder (new files go there, a rename renames it), and `_chain`
-- lists the folders it runs through, first to last, so the row can be
-- closed as a whole (see M.set_open).

local function follow_chain(item, tok, done)
  if not cfg.get().compact_folders then
    done()
    return
  end
  local hidden = S.hidden_count
  scan(item.path, cfg.get().show_hidden, function(entries)
    S.hidden_count = hidden -- walk() scans the last folder again and counts it
    if S.build_tok ~= tok then
      return
    end
    local only = #entries == 1 and entries[1] or nil
    -- Not through links: they can lead back to where they are.
    if not (only and only.type == "directory" and not only.is_link) then
      done()
      return
    end
    item._chain = item._chain or { item.path }
    item._chain[#item._chain + 1] = only.path
    item.path = only.path
    item.name = item.name .. "/" .. only.name
    S.open_dirs[only.path] = true -- it is on screen, open: watch it
    follow_chain(item, tok, done)
  end)
end

---Open or close the folder of a row, with every folder the row runs through.
---@param item table
---@param open boolean
function M.set_open(item, open)
  for _, path in ipairs(item._chain or { item.path }) do
    S.open_dirs[path] = open or nil
  end
end

-- ── DFS walk ─────────────────────────────────────────────────────────────
-- Normal mode: only recurse into open dirs.
-- Filter mode: recurse into ALL dirs; only show dirs with matching descendants.
--
-- parents_last — shared mutable table used to build connector prefixes.
--                Each entry is true (is_last) or false for that depth.
--                MUST be snapshot+restored around every recursive call to
--                avoid corrupting sibling branch prefixes.

local function walk(path, depth, parents_last, tok, result, filter, tc, on_done)
  vim.schedule(function()
    if S.build_tok ~= tok then
      return
    end

    scan(path, cfg.get().show_hidden, function(entries)
      if S.build_tok ~= tok then
        return
      end

      local nest = cfg.get().file_nesting
      if nest and nest.enabled and not S.no_nesting and not (filter and filter ~= "") then
        entries = nesting.apply(entries, nest.patterns)
      end

      local n = #entries
      local function process(i)
        if S.build_tok ~= tok then
          return
        end
        if i > n then
          on_done()
          return
        end

        local e = entries[i]
        local is_last = (i == n)
        local is_open = S.open_dirs[e.path] == true
        local filtering = filter and filter ~= ""

        if e.type == "directory" then
          -- ── Snapshot before mutation ───────────────────────────────────
          -- Write the current node's is_last at depth+1 so child nodes can
          -- read the full parents_last chain when computing their prefixes.
          local snapshot = parents_last[depth + 1]
          parents_last[depth + 1] = is_last

          local prefix = build_prefix(parents_last, depth, is_last, tc)

          if filtering then
            -- Collect children first; only include the dir if descendants match
            local sub = {}
            local dir_entry = {
              path = e.path,
              name = e.name,
              depth = depth,
              is_dir = true,
              is_open = true,
              is_last = is_last,
              is_link = e.is_link,
              _prefix = prefix,
            }
            walk(e.path, depth + 1, parents_last, tok, sub, filter, tc, function()
              -- ── Restore after async return ─────────────────────────────
              parents_last[depth + 1] = snapshot
              if S.build_tok ~= tok then
                return
              end
              if #sub > 0 or matches(e.name, filter) then
                result[#result + 1] = dir_entry
                for _, child in ipairs(sub) do
                  result[#result + 1] = child
                end
              end
              process(i + 1)
            end)
            return
          else
            -- Normal mode: always show dir; recurse only if open
            local item = {
              path = e.path,
              name = e.name,
              depth = depth,
              is_dir = true,
              is_open = is_open,
              is_last = is_last,
              is_link = e.is_link,
              mtime = e.mtime,
              _prefix = prefix,
            }
            result[#result + 1] = item
            if is_open then
              follow_chain(item, tok, function()
                walk(item.path, depth + 1, parents_last, tok, result, filter, tc, function()
                  -- ── Restore after async return ───────────────────────
                  parents_last[depth + 1] = snapshot
                  process(i + 1)
                end)
              end)
              return
            end
            -- Not open: restore immediately before processing next sibling
            parents_last[depth + 1] = snapshot
          end
        else
          -- File: show if no filter or name matches
          if not filtering or matches(e.name, filter) then
            -- Files are leaves; build_prefix uses the current parents_last state
            -- (the parent directory has already written its is_last at depth).
            local prefix = build_prefix(parents_last, depth, is_last, tc)
            result[#result + 1] = {
              path = e.path,
              name = e.name,
              depth = depth,
              is_dir = false,
              is_open = false,
              is_last = is_last,
              is_link = e.is_link,
              mtime = e.mtime,
              size = e.size,
              _prefix = prefix,
              _nested = e.nested and #e.nested or nil,
              _companions = e.nested and vim.tbl_map(function(child)
                return { path = child.path, label = nesting.label(e.name, child.name) }
              end, e.nested) or nil,
            }
            if e.nested and nesting.is_open(e) then
              result[#result]._nest_open = true
              local snapshot = parents_last[depth + 1]
              parents_last[depth + 1] = is_last
              local stem = nesting.stem(e.name)
              for k, child in ipairs(e.nested) do
                local last = k == #e.nested
                result[#result + 1] = {
                  path = child.path,
                  name = child.name,
                  depth = depth + 1,
                  is_dir = false,
                  is_open = false,
                  is_last = last,
                  is_link = child.is_link,
                  mtime = child.mtime,
                  size = child.size,
                  _nest_parent = e.path,
                  _stem = vim.startswith(child.name, stem) and #stem or 0,
                  -- Indent guides alone look like a folder's content: hang
                  -- these from the file they belong to.
                  _prefix = tc.branch == "" and prefix .. (last and "╰ " or "├ ")
                    or build_prefix(parents_last, depth + 1, last, tc),
                }
              end
              parents_last[depth + 1] = snapshot
            end
          end
        end

        process(i + 1)
      end

      process(1)
    end)
  end)
end

-- ── Filtered build from the file index ────────────────────────────────────
--
-- Matches the query against the cached file list with matchfuzzypos (C,
-- fzy-style scoring) and rebuilds just the matching branches.  Queries
-- containing "/" match the whole relative path ("exp/ren" finds
-- explorer/render.lua); plain queries match file names, like before.

-- Cap on matches turned into tree rows; keeps huge repos responsive.
local MAX_MATCHES = 2000

---Convert 0-based character positions in `text` into 1-based byte positions
---within its trailing `name` (positions before the name are dropped).
local function name_positions(text, name, char_positions)
  local offset = #text - #name
  local out = {}
  for _, ci in ipairs(char_positions) do
    local ok, byte = pcall(vim.str_byteindex, text, "utf-32", ci, false)
    if ok and byte and byte >= offset then
      out[#out + 1] = byte - offset + 1
    end
  end
  return out
end

local function sort_children(children)
  table.sort(children, function(a, b)
    if a.is_dir ~= b.is_dir then
      return a.is_dir
    end
    return a.name:lower() < b.name:lower()
  end)
end

---@param files string[] relative paths
---@return table[]|nil items, integer total matched
local function build_from_index(files, filter, tc)
  local by_path = filter:find("[/\\]") ~= nil
  local query = by_path and filter:gsub("\\", "/") or filter
  local entries = {}
  for i, rel in ipairs(files) do
    entries[i] = { rel = rel, name = rel:match("([^/]+)$") or rel }
  end

  local matched, positions, scores
  if query == "" then
    -- No query (changes view): every path, unscored.
    matched, positions, scores = entries, {}, {}
  else
    local res = vim.fn.matchfuzzypos(entries, query, { key = by_path and "rel" or "name", limit = MAX_MATCHES })
    matched, positions, scores = res[1], res[2], res[3]
  end

  -- Build a nested tree of the matches.
  local root_node = { children = {}, by_name = {} }
  for i, e in ipairs(matched) do
    local node = root_node
    local acc = M.prefix(S.root):sub(1, -2)
    local parts = vim.split(e.rel, "/", { plain = true })
    for d = 1, #parts - 1 do
      acc = acc .. "/" .. parts[d]
      local child = node.by_name[parts[d]]
      if not child then
        child = { name = parts[d], path = acc, is_dir = true, children = {}, by_name = {} }
        node.by_name[parts[d]] = child
        node.children[#node.children + 1] = child
      end
      node = child
    end
    local key_text = by_path and e.rel or e.name
    node.children[#node.children + 1] = {
      name = e.name,
      path = acc .. "/" .. e.name,
      is_dir = false,
      _match_score = scores[i],
      _match_positions = positions[i] and name_positions(key_text, e.name, positions[i]) or nil,
    }
  end

  -- Flatten depth-first with the same connector prefixes as walk().
  local items = {}
  local parents_last = {}
  local function flatten(node, depth)
    sort_children(node.children)
    local n = #node.children
    for i, child in ipairs(node.children) do
      local is_last = i == n
      parents_last[depth + 1] = is_last
      items[#items + 1] = {
        path = child.path,
        name = child.name,
        depth = depth,
        is_dir = child.is_dir,
        is_open = child.is_dir,
        is_last = is_last,
        is_link = false,
        _prefix = build_prefix(parents_last, depth, is_last, tc),
        _match_score = child._match_score,
        _match_positions = child._match_positions,
      }
      if child.is_dir then
        flatten(child, depth + 1)
      end
      parents_last[depth + 1] = nil
    end
  end
  flatten(root_node, 0)
  return items, #matched
end

-- ── Public ────────────────────────────────────────────────────────────────

function M.build(tok, filter, done)
  -- Resolve tree connector style once per build so the walk closure has it.
  local tc = cfg.get().tree

  -- Reset the hidden-entry counter.  scan() increments it whenever a dotfile
  -- is skipped because show_hidden is false.
  S.hidden_count = 0

  local function walk_build()
    local result = {}
    walk(S.root, 0, {}, tok, result, filter, tc, function()
      if S.build_tok == tok then
        done(result)
      end
    end)
  end

  -- Changes view: only files git reports, as a fully expanded tree.
  if S.view == "changes" then
    local prefix = M.prefix(S.root)
    local rels = {}
    for path in pairs(S.git or {}) do
      if vim.startswith(path, prefix) then
        rels[#rels + 1] = path:sub(#prefix + 1)
      end
    end
    table.sort(rels)
    done((build_from_index(rels, filter or "", tc)))
    return
  end

  if not filter or filter == "" then
    walk_build()
    return
  end

  -- Filtering: use the cached file index when a lister is available.
  require("custom.explorer.index").get(S.root, cfg.get().show_hidden == true, function(files)
    if S.build_tok ~= tok then
      return
    end
    if not files then
      walk_build() -- no rg/fd/git: fall back to the directory walk
      return
    end
    local items = build_from_index(files, filter, tc)
    done(items)
  end)
end

return M
