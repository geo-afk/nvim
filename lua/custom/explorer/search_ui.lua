-- custom/explorer/search_ui.lua
--
-- Row helpers for the tree buffer, and painting of the filter prompt.
--
-- The tree buffer holds only items: S.items[i] is buffer line i (row i-1).
-- There is no reserved header; the root and any kept filter are
-- shown in the winbar (win.lua).  While a search is being typed, a framed
-- prompt sits at the bottom of the sidebar (layout.lua owns the frame):
--
--      ╭─ 󰍉 Search ─────────────────╮
--      │ ❯ wor▏               12/340│
--      ╰──── ⏎ keep · ^n/^p · esc ──╯
--
-- The frame colour, caret and badge all report the same state: accent while
-- the query is empty, dimmed accent once it matches, danger when it matches
-- nothing (M.state()).

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local layout = require("custom.explorer.layout")

local api = vim.api

local M = {}

-- A caret, not a magnifier: the frame's title already says "Search", and a
-- prompt caret reads as somewhere to type (matches picker.lua's idiom).
local PROMPT_CARET = "❯ "
local PROMPT_NS = api.nvim_create_namespace("explorer_prompt")

-- ── Row helpers (kept as functions so callers stay layout-agnostic) ──────

M.HEADER_LINES = 0
M.ITEM_ROW_OFFSET = 0

-- The prompt buffer holds the query alone on its single line.
M.INPUT_ROW = 0
M.INPUT_LNUM = 1
M.INPUT_PREFIX = ""
M.INPUT_PREFIX_BYTES = 0

function M.line_for_item(index)
  return index
end

function M.row_for_item(index)
  return index - 1
end

function M.item_index_from_line(line)
  return line >= 1 and line or nil
end

function M.spacer_lines()
  return {}
end

---Keep the cursor on an item row (not on the empty-state / hidden footer).
function M.lock_tree_view()
  if not (S.win and api.nvim_win_is_valid(S.win)) then
    return
  end
  local n = #S.items
  if n == 0 then
    return
  end
  local line = api.nvim_win_get_cursor(S.win)[1]
  if line > n then
    pcall(api.nvim_win_set_cursor, S.win, { n, 0 })
  end
end

-- ── Prompt text ───────────────────────────────────────────────────────────

function M.line_text(filter)
  return filter or ""
end

function M.header_lines(filter)
  return { M.line_text(filter) }
end

function M.strip_prefix(raw)
  return raw
end

function M.placeholder_text()
  return cfg.get().search_placeholder or "Filter files"
end

-- ── Prompt window ─────────────────────────────────────────────────────────

function M.ensure_buf()
  return layout.ensure_buf()
end

function M.ensure_window()
  return layout.open(M.state())
end

function M.close()
  layout.close()
end

---Number of matching files (folders are only shown as their parents).
function M.match_count()
  local n = 0
  for _, item in ipairs(S.items) do
    if not item.is_dir then
      n = n + 1
    end
  end
  return n
end

---Total files the index has already listed for this root, if any.  Never
---kicks off a scan — the badge degrades to a bare match count instead.
local function indexed_total()
  local ok, index = pcall(require, "custom.explorer.index")
  if not ok or not S.root then
    return nil
  end
  local ok_count, total = pcall(index.cached_count, S.root, cfg.get().show_hidden == true)
  return ok_count and total or nil
end

---"`matched`/`total`" when the total is known, so the badge says how much of
---the tree the query cut away rather than just how much is left.
local function count_label(matched, total)
  if matched == 0 then
    return " 󰅖 no match "
  end
  if total and total > matched then
    return (" %d/%d "):format(matched, total)
  end
  return (" %d %s "):format(matched, matched == 1 and "file" or "files")
end

---Which visual state the field is in; drives the frame colour and badge.
---@return "active"|"filter"|"empty"
function M.state()
  if not (S.filter and S.filter ~= "") then
    return "active"
  end
  return M.match_count() == 0 and "empty" or "filter"
end

---Paint the prompt (when open) and the winbar.  Safe to call any time.
function M.paint()
  require("custom.explorer.win").render_winbar()

  if not S.search_active then
    if S.search_win and api.nvim_win_is_valid(S.search_win) then
      layout.close()
    end
    return
  end

  local state = M.state()
  layout.sync(state)
  local buf = S.search_buf
  if not (buf and api.nvim_buf_is_valid(buf)) then
    return
  end
  api.nvim_buf_clear_namespace(buf, PROMPT_NS, 0, -1)

  local set = require("custom.ui.render").set_extmark
  -- Caret as inline virtual text: the query is the whole buffer line, so
  -- there is no prefix to protect from <BS> or cursor movement.
  pcall(set, buf, PROMPT_NS, 0, 0, {
    virt_text = { { PROMPT_CARET, state == "empty" and "ExplorerSearchCountEmpty" or "ExplorerSearchIconActive" } },
    virt_text_pos = "inline",
    right_gravity = false,
    priority = 20,
  })

  if state == "active" then
    pcall(set, buf, PROMPT_NS, 0, 0, {
      virt_text = { { M.placeholder_text(), "ExplorerSearchPlaceholder" } },
      virt_text_pos = "eol",
      priority = 25,
    })
  elseif cfg.get().search_count then
    local matched = M.match_count()
    pcall(set, buf, PROMPT_NS, 0, 0, {
      virt_text = {
        {
          count_label(matched, indexed_total()),
          state == "empty" and "ExplorerSearchCountEmpty" or "ExplorerSearchCountActive",
        },
      },
      virt_text_pos = "right_align",
      priority = 30,
    })
  end
end

return M
