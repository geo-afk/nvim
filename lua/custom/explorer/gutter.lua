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
--   mark          ● when marked
--
-- git.lua, marks.lua and diagnostics.lua only update their data in S and
-- call paint().

local S = require("custom.explorer.state")

local api = vim.api
local M = {}

local NS = api.nvim_create_namespace("explorer_gutter")
M.NS = NS

function M.paint()
  local buf = S.buf
  if not (buf and api.nvim_buf_is_valid(buf)) then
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
  local set = require("custom.ui.render").set_extmark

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

  -- The winbar shows the number of changed files.
  require("custom.explorer.win").render_winbar()
end

return M
