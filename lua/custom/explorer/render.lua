-- custom/explorer/render.lua
--
-- Buffer layout: S.items[i] is buffer line i.  Each row is
--
--     ▍│ │  render.lua ▸ spec                +40 -8  M  󰣕
--     │└┬┘└┬┘└──┬───┘                       └──── gutter.lua ────┘
--     │ │  │    name, then the files folded under it (gutter.lua)
--     │ │  icon + space
--     │ indent guides (2 columns per level, config.tree)
--     1-column pad; the active file shows an accent bar here
--
-- After the items come at most one informational line (empty state or the
-- hidden-files footer); the cursor is kept off it.
--
-- Highlighting of the tree text (guides, icon, name, active file, matched
-- characters) is done by a decoration provider for the rows being drawn, so
-- painting never creates per-row extmarks for them.  Persistent extmarks are
-- only used for the right-hand gutter and the footer.

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local tree = require("custom.explorer.tree")
local icons = require("custom.explorer.icons")
local search_ui = require("custom.explorer.search_ui")

local api = vim.api
local M = {}

local PROVIDER_NS = api.nvim_create_namespace("explorer_tree_provider")
local FOOTER_NS = api.nvim_create_namespace("explorer_footer")

local PAD = " " -- left padding column (accent bar of the active file)
local ACTIVE_BAR = "▍"
local HIDDEN_ICON = "󰘓 "

M.ICON_PREFIX = search_ui.INPUT_PREFIX

local function set_modifiable(buf, value)
  api.nvim_set_option_value("modifiable", value, { buf = buf })
end

-- ── Decoration provider ───────────────────────────────────────────────────

local function draw_row(buf, row)
  local item = S.items[row + 1]
  if not (item and item._hl) then
    return
  end
  local function hl(col, end_col, group, priority)
    pcall(api.nvim_buf_set_extmark, buf, PROVIDER_NS, row, col, {
      end_col = end_col,
      hl_group = group,
      ephemeral = true,
      priority = priority or 10,
    })
  end

  -- A later segment goes over an earlier one.
  for i, seg in ipairs(item._hl) do
    hl(seg[1], seg[2], seg[3], math.min(9 + i, 11))
  end

  if item.path == S.active_buf_path then
    hl(item._col_name, item._col_name_end, "ExplorerActiveFile", 12)
    pcall(api.nvim_buf_set_extmark, buf, PROVIDER_NS, row, 0, {
      virt_text = { { ACTIVE_BAR, "ExplorerActiveMark" } },
      virt_text_pos = "overlay",
      hl_mode = "combine",
      ephemeral = true,
      priority = 12,
    })
  end

  if S.filter and S.filter ~= "" and item._match_positions then
    local name = item.name
    for _, byte_pos in ipairs(item._match_positions) do
      -- Cover the whole character (positions are its first byte).
      local ok, extra = pcall(vim.str_utf_end, name, byte_pos)
      local col = item._col_name + byte_pos - 1
      hl(col, col + 1 + (ok and extra or 0), "ExplorerSearchMatch", 14)
    end
  end
end

api.nvim_set_decoration_provider(PROVIDER_NS, {
  on_win = function(_, _, bufnr)
    -- In edit mode rows move as you type; plain text is safer than stale
    -- highlight positions.
    return bufnr == S.buf and not S.edit_mode
  end,
  on_line = function(_, _, bufnr, row)
    draw_row(bufnr, row)
  end,
})

---Ask Neovim to redraw the explorer rows (provider output depends on state
---such as the active file that does not change the buffer).
local function redraw_tree()
  if S.win and api.nvim_win_is_valid(S.win) then
    pcall(api.nvim__redraw, { win = S.win, valid = false, flush = false })
  end
end

-- ── Row construction ──────────────────────────────────────────────────────

---The colour of level `n` (1 = directly under the root).
local function level_hl(kind, n)
  return "Explorer" .. kind .. ((n - 1) % 3 + 1)
end

local guide_cache = {} ---@type table<string, table[]>

---Segments of a row's guides, each line in the colour of the folder it hangs
---from.  Few prefixes exist, so each is worked out once.
---@return table[] { start, end, group } byte offsets into the prefix
local function guide_segments(prefix, item, tc)
  if prefix == "" then
    return {}
  end
  -- With connectors, a row's own comes in the last column; with plain guides
  -- there is none, and column n belongs to the folder on level n.
  local own = tc.branch ~= "" and 1 or 0
  -- A file folded under another hangs from a file.
  local plain = item._nest_parent and own == 0 and item.depth or 0
  local key = own .. "|" .. plain .. "|" .. prefix
  local segs = guide_cache[key]
  if not segs then
    segs = {}
    local width = math.max(1, api.nvim_strwidth(tc.vert))
    local cell, byte = 0, 0
    for _, char in ipairs(vim.fn.split(prefix, "\\zs")) do
      if char ~= " " then
        local column = math.floor(cell / width) + 1
        local level = column - own
        local group = (level < 1 or column == plain) and "ExplorerConnector" or level_hl("Guide", level)
        segs[#segs + 1] = { byte, byte + #char, group }
      end
      cell, byte = cell + api.nvim_strwidth(char), byte + #char
    end
    guide_cache[key] = segs
  end
  return segs
end

---Whether Git ignores `path` or a folder it is in.
local function ignored(path, seen)
  if seen[path] == nil then
    if S.ignored[path] then
      seen[path] = true
    else
      local up = tree.parent(path)
      seen[path] = up ~= path and #up > #(S.root or "") and ignored(up, seen) or false
    end
  end
  return seen[path]
end

local function build_item_lines()
  local ifn = S.icon_fn or icons.resolve()
  local lines = {}
  local c = cfg.get()
  local dim = c.dim_ignored and next(S.ignored) ~= nil and {} or nil
  local open_at = {} -- level → index of the row it hangs from (sticky.lua)

  for index, item in ipairs(S.items) do
    item._up = open_at[item.depth]
    open_at[item.depth + 1] = index
    local prefix = item._prefix or ""
    local icon, icon_hl
    if item.is_dir then
      icon = item.is_open and icons.DIR_OPEN or icons.DIR_CLOSED
      icon_hl = c.level_colors and level_hl("Level", item.depth + 1)
        or item.is_open and "ExplorerIconDirOpen"
        or "ExplorerIconDir"
    else
      icon, icon_hl = ifn(item.path, false, item.is_link)
    end
    icon = icon .. " "

    local c_prefix = #PAD
    local c_icon = c_prefix + #prefix
    local c_name = c_icon + #icon
    lines[#lines + 1] = PAD .. prefix .. icon .. item.name

    item._col_name = c_name
    item._col_name_end = c_name + #item.name
    item._hl = {
      { c_prefix, c_icon, "ExplorerConnector" },
      { c_icon, c_name, icon_hl or "ExplorerIconDefault" },
      {
        c_name,
        item._col_name_end,
        not item.is_dir and "ExplorerFile" or c.level_colors and icon_hl or "ExplorerDirectory",
      },
    }
    if dim and ignored(item.path, dim) then
      item._hl[2][3], item._hl[3][3] = "ExplorerGitIgnored", "ExplorerGitIgnored"
    end
    -- Under its parent, what a companion's name adds is what matters.
    if (item._stem or 0) > 0 then
      item._hl[3][1] = c_name + item._stem
      item._hl[4] = { c_name, c_name + item._stem, "ExplorerNestStem" }
    end
    if c.level_colors then
      for _, seg in ipairs(guide_segments(prefix, item, c.tree)) do
        item._hl[#item._hl + 1] = { c_prefix + seg[1], c_prefix + seg[2], seg[3] }
      end
    end
  end

  return lines
end

---Informational line after the items: empty state or hidden-files footer.
---@return string? text, string? hl
local function footer_line()
  local c = cfg.get()
  if #S.items == 0 then
    if S.view == "changes" then
      return PAD .. "  " .. (c.empty_changes_label or "No changes"), "ExplorerEmpty"
    end
    if S.filter and S.filter ~= "" then
      return PAD .. "󰱼  " .. (c.empty_search_label or "No matching files"), "ExplorerEmpty"
    end
    return PAD .. "󰉖  " .. (c.empty_folder_label or "Empty folder"), "ExplorerEmpty"
  end
  local n = S.hidden_count or 0
  if not c.show_hidden and n > 0 and not (S.filter and S.filter ~= "") then
    local key = c.keymaps.toggle_hidden
    key = type(key) == "table" and key[1] or key
    return ("%s%s%d hidden · %s to show"):format(PAD, HIDDEN_ICON, n, key or "."), "ExplorerHiddenCount"
  end
end

-- ── Paint ─────────────────────────────────────────────────────────────────

---Write the rows (and footer) into the tree buffer.
---@param restore_cursor boolean keep the cursor on the same path
local function write_rows(restore_cursor)
  local buf = S.buf
  if not (buf and api.nvim_buf_is_valid(buf)) or S.edit_mode then
    return -- never overwrite text being edited
  end

  local cursor_path
  if restore_cursor and S.win and api.nvim_win_is_valid(S.win) then
    -- After a rebuild the rows on screen still show the previous list.
    local shown = S.items_prev or S.items
    local idx = search_ui.item_index_from_line(api.nvim_win_get_cursor(S.win)[1])
    cursor_path = idx and shown[idx] and shown[idx].path
  end
  S.items_prev = nil

  local lines = build_item_lines()
  require("custom.explorer.win").update_auto_width(lines)
  local footer, footer_hl = footer_line()
  if footer then
    lines[#lines + 1] = footer
  end

  set_modifiable(buf, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  set_modifiable(buf, false)

  api.nvim_buf_clear_namespace(buf, FOOTER_NS, 0, -1)
  if footer then
    pcall(api.nvim_buf_set_extmark, buf, FOOTER_NS, #lines - 1, 0, {
      end_col = #footer,
      hl_group = footer_hl,
      priority = 10,
    })
  end

  if S.win and api.nvim_win_is_valid(S.win) then
    vim.wo[S.win].cursorline = #S.items > 0
  end

  require("custom.explorer.diagnostics").compute()
  require("custom.explorer.gutter").paint()
  search_ui.paint()
  -- Per-directory file watching (platforms without recursive watching)
  -- follows the folders that are open now.
  require("custom.explorer")._sync_watchers()

  if restore_cursor and S.win and api.nvim_win_is_valid(S.win) and #S.items > 0 then
    local target
    if cursor_path then
      for i, item in ipairs(S.items) do
        if item.path == cursor_path then
          target = search_ui.line_for_item(i)
          break
        end
      end
    end
    local cur = api.nvim_win_get_cursor(S.win)[1]
    local line = target or math.max(1, math.min(cur, #S.items))
    pcall(api.nvim_win_set_cursor, S.win, { line, 0 })
  end
  search_ui.lock_tree_view()
  require("custom.explorer.sticky").update(true)
end

---Full repaint after a rebuild (not while typing a search).
function M._paint()
  if S.search_active then
    return
  end
  write_rows(true)
end

---Repaint while a search is being typed (the cursor is in the prompt).
function M._paint_items_only()
  write_rows(false)
end

function M.paint_header()
  search_ui.paint()
end

function M.fit_width(shrink)
  require("custom.explorer.win").fit_to_content(build_item_lines(), { shrink = shrink == true })
end

---The active file changed: only the provider output changes.
function M.apply_active_indicator()
  redraw_tree()
  require("custom.explorer.sticky").update(true)
end

function M._reveal_cursor(path)
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return
  end
  for i, it in ipairs(S.items) do
    if it.path == path then
      pcall(api.nvim_win_set_cursor, S.win, { search_ui.line_for_item(i), 0 })
      pcall(api.nvim_win_call, S.win, function()
        vim.cmd("normal! zz")
      end)
      return
    end
  end
end

-- ── Debounced full render ─────────────────────────────────────────────────

local _scheduled = false

function M.render()
  if _scheduled or S.edit_mode then
    return
  end
  _scheduled = true
  S.build_tok = S.build_tok + 1
  local tok = S.build_tok

  vim.schedule(function()
    _scheduled = false
    if not (S.buf and api.nvim_buf_is_valid(S.buf)) then
      return
    end
    tree.build(
      tok,
      S.filter,
      vim.schedule_wrap(function(items)
        if S.build_tok ~= tok then
          return
        end
        -- Rows still on screen belong to the previous list; keep it so the
        -- cursor can be restored by path.
        S.items_prev = S.items
        S.items = items
        if S.search_active then
          require("custom.explorer.search").on_items_updated()
        else
          M._paint()
        end
        local target = S._reveal_target
        if target then
          S._reveal_target = nil
          M._reveal_cursor(target)
        end
        local after = S._after_build
        if after then
          S._after_build = nil
          after()
        end
      end)
    )
  end)
end

return M
