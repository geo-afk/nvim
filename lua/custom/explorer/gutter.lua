-- custom/explorer/gutter.lua
--
-- The right-hand gutter: one right-aligned virtual-text extmark per row,
-- composed in a fixed order so indicators never fight over space:
--
--     render.lua                 +40 -8  M  󰣕
--     ╰ name                     diag  stat git mark
--
--   diagnostics   highest severity below a folder (folders only, by choice:
--                 see diagnostics.lua)
--   diff stat     +added -removed (files with changes)
--   git           status glyph (folders show their highest child status)
--   size / age    while sorting by size or modified
--   clipboard     cut or copied, waiting to be pasted
--   mark          ✓ when marked
--   unsaved       󰣕 in the last column: a buffer has changes not written yet
--                 (a closed folder: how many, "2󰣕")
--
-- After the name come the files folded under it, by what tells them apart:
--
--     list.component.ts ▸ html spec
--
-- and "▾" when they are listed below.  One with changes says so there.  When
-- the row has no room the names shrink to a count.
--
-- git.lua, marks.lua and diagnostics.lua only update their data in S and
-- call paint().

local S = require("custom.explorer.state")

local api = vim.api
local M = {}

local NS = api.nvim_create_namespace("explorer_gutter")
M.NS = NS

---"812B", "3.4K", "12M": a size in at most five cells.
local function short_size(bytes)
  local units, i = { "B", "K", "M", "G", "T" }, 1
  while bytes >= 1024 and i < #units do
    bytes, i = bytes / 1024, i + 1
  end
  return ((i > 1 and bytes < 10) and "%.1f%s" or "%d%s"):format(i > 1 and bytes < 10 and bytes or math.floor(bytes), units[i])
end

---"now", "5m", "3h", "2d", "4mo", "1y".
local function short_age(seconds)
  if seconds < 60 then
    return "now"
  end
  for _, unit in ipairs({ { 31536000, "y" }, { 2592000, "mo" }, { 86400, "d" }, { 3600, "h" }, { 60, "m" } }) do
    if seconds >= unit[1] then
      return math.floor(seconds / unit[1]) .. unit[2]
    end
  end
end

local function unsaved_icon()
  return require("custom.explorer.unsaved").icon()
end

local function cells(chunks)
  local n = 0
  for _, chunk in ipairs(chunks) do
    n = n + api.nvim_strwidth(chunk[1])
  end
  return n
end

---The files folded under `item`, in at most `room` cells.
---@return table[] chunks
---@return boolean hides_unsaved one left out has unsaved changes
local function companions(item, room, unsaved, git_files, git)
  -- The arrow has the colour of the line the companions hang from.
  local arrow_hl = require("custom.explorer.config").get().level_colors
      and require("custom.explorer.render").level_hl("Guide", item.depth + 1)
    or "ExplorerNest"
  if item._nest_open then
    return { { "▾", arrow_hl } }, false
  end
  -- The ones with something to say first, so they are not what is cut.
  local list = {}
  for i, c in ipairs(item._companions) do
    list[i] = { label = c.label, unsaved = unsaved[c.path], git = git_files[c.path], index = i }
  end
  local function rank(c)
    return c.unsaved and 0 or c.git and 1 or 2
  end
  table.sort(list, function(a, b)
    if rank(a) ~= rank(b) then
      return rank(a) < rank(b)
    end
    return a.index < b.index
  end)

  local chunks = { { "▸", arrow_hl } }
  for i, c in ipairs(list) do
    local text = " " .. (c.unsaved and unsaved_icon() .. " " or "") .. c.label .. (c.git and git.glyph(c.git) or "")
    -- Room for this one and, unless it is the last, for " +3".
    if cells(chunks) + api.nvim_strwidth(text) + (i < #list and 3 or 0) > room then
      local left, hidden = #list - i + 1, false
      for k = i, #list do
        hidden = hidden or list[k].unsaved == true
      end
      chunks[#chunks + 1] = { i == 1 and tostring(left) or " +" .. left, "ExplorerNest" }
      return chunks, hidden
    end
    chunks[#chunks + 1] =
      { text, c.unsaved and "ExplorerUnsaved" or c.git and git.SIGN_HL[c.git] or "ExplorerNest" }
  end
  return chunks, false
end

function M.paint()
  local buf = S.buf
  if not (buf and api.nvim_buf_is_valid(buf)) or S.edit_mode then
    return
  end
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)

  local git = require("custom.explorer.git")
  local diag = require("custom.explorer.diagnostics")
  local search_ui = require("custom.explorer.search_ui")
  local git_files = S.git or {}
  local git_dirs = S.git_dirs or {}
  local stats = S.git_stats or {}
  local diag_dir = S.diag_dir or {}
  local marks = S.marks or {}
  local set = require("ui.render").set_extmark
  local within = require("custom.explorer.tree").within

  local clipboard = require("custom.explorer.clipboard")
  local sort = require("custom.explorer.tree").sort_mode()
  local now = os.time()
  local unsaved, waiting = {}, require("custom.explorer.unsaved").list()
  for _, file in ipairs(waiting) do
    unsaved[file.path] = true
  end
  local width = S.win and api.nvim_win_is_valid(S.win) and api.nvim_win_get_width(S.win) or 0

  for i, item in ipairs(S.items) do
    local path = item.path
    local chunks = {}
    local function add(text, hl)
      if #chunks > 0 then
        chunks[#chunks + 1] = { " " }
      end
      chunks[#chunks + 1] = { text, hl }
    end

    local sev = item.is_dir and diag_dir[path] or nil
    if sev then
      add(diag.icon(sev), diag.hl(sev))
    end

    local ch = git_files[path] or (item.is_dir and git_dirs[path]) or nil
    if not item.is_dir and ch and ch ~= "D" then
      local st = stats[path]
      if st and (st.added > 0 or st.removed > 0) then
        if st.added > 0 then
          add("+" .. st.added, "ExplorerGitStatAdd")
        end
        if st.removed > 0 then
          add("-" .. st.removed, "ExplorerGitStatDel")
        end
      end
    end
    if ch then
      add(git.glyph(ch), git.SIGN_HL[ch] or "Comment")
    end

    -- What the tree is sorted by, when a name does not say it.
    if sort == "size" and item.size then
      add(short_size(item.size), "ExplorerHiddenCount")
    elseif sort == "modified" and item.mtime and item.mtime > 0 then
      add(short_age(now - item.mtime), "ExplorerHiddenCount")
    end

    if S.compare_path == path then
      add("󰕛", "ExplorerMark")
    end

    local held = clipboard.mode_of(path)
    if held then
      add(clipboard.GLYPH[held], "ExplorerMark")
    end

    if marks[path] then
      add("✓", "ExplorerMark")
    end

    local dot
    if item.is_dir and not item.is_open then
      local inside = 0
      for _, file in ipairs(waiting) do
        inside = inside + (within(file.path, path) and 1 or 0)
      end
      dot = inside > 1 and inside .. unsaved_icon() or inside == 1 and unsaved_icon() or nil
    elseif unsaved[path] then
      dot = unsaved_icon()
    end

    if item._companions then
      local row = search_ui.row_for_item(i)
      local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
      local room = width - api.nvim_strwidth(line) - cells(chunks) - (dot and 2 or 0) - 2
      local text, hides_unsaved = companions(item, room, unsaved, git_files, git)
      if hides_unsaved and not dot then
        dot = unsaved_icon()
      end
      pcall(set, buf, NS, row, 0, { virt_text = text, virt_text_pos = "eol", hl_mode = "combine", priority = 20 })
    end
    if dot then
      add(dot, "ExplorerUnsaved")
    end

    if #chunks > 0 then
      chunks[#chunks + 1] = { " " }
      pcall(set, buf, NS, search_ui.row_for_item(i), 0, {
        virt_text = chunks,
        virt_text_pos = "right_align",
        -- Blend with the row background so the cursor line stays intact.
        hl_mode = "combine",
        priority = 20,
      })
    end
  end

end

return M
