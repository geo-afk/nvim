-- custom/explorer/gutter.lua
--
-- The right-hand gutter: one right-aligned virtual-text extmark per row,
-- composed in a fixed order so indicators never fight over space:
--
--     render.lua                 +40 -8  M  ●
--     ╰ name                     diag  stat git mark
--
--   diagnostics   highest severity below a folder (folders only, by choice:
--                 see diagnostics.lua)
--   diff stat     +added -removed (files with changes)
--   git           status glyph (folders show their highest child status)
--   size / age    while sorting by size or modified
--   nested        ▸2 when files are folded under this one
--   unsaved       [+] when a buffer has changes not written yet
--   clipboard     cut or copied, waiting to be pasted
--   mark          ● when marked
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

  local clipboard = require("custom.explorer.clipboard")
  local sort = require("custom.explorer.tree").sort_mode()
  local now = os.time()
  local unsaved = {}
  for _, b in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(b) and vim.bo[b].modified and vim.bo[b].buftype == "" then
      unsaved[require("custom.explorer.tree").norm(api.nvim_buf_get_name(b))] = true
    end
  end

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

    if item._nested then
      add((item._nest_open and "▾" or "▸") .. item._nested, "ExplorerHiddenCount")
    end
    if unsaved[path] then
      add("[+]", "ExplorerGitModified")
    end
    if S.compare_path == path then
      add("󰕛", "ExplorerMark")
    end

    local held = clipboard.mode_of(path)
    if held then
      add(clipboard.GLYPH[held], "ExplorerMark")
    end

    if marks[path] then
      add("●", "ExplorerMark")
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
