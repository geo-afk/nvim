-- custom/explorer/move.lua
--
-- Folder picker for moving items (actions.move), built on picker.lua.
--
--   ╭ Move to: lua/custom ─────────────────────╮
--   │  ▏                              4 items │
--   ├──────────────────────────────────────────┤
--   │ 󰄬 Move here                              │  ← moves into the shown folder
--   │ 󰁝 ..                                     │  ← parent
--   │ 󰉋 autoclose                              │
--   │ 󰉋 explorer                               │
--   ╰─── ⏎ open · <C-y> move here · <BS> up ───╯
--
-- <CR> on a folder enters it, on "Move here" confirms.  <C-y> confirms the
-- shown folder from anywhere; <BS> on an empty query goes up.

local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local tree = require("custom.explorer.tree")

local api = vim.api
local fn = vim.fn

local M = {}

local current -- the open picker, if any

local function relative_to_root(path)
  if not path or path == "" then
    return ""
  end
  if path == S.root then
    return "."
  end
  local prefix = (S.root or "") .. "/"
  if vim.startswith(path, prefix) then
    return path:sub(#prefix + 1)
  end
  return fn.fnamemodify(path, ":~")
end

---Sub-directories of `dir` (links to directories included), sorted.
local function scan_dirs(dir)
  local handle = vim.uv.fs_scandir(dir)
  local out = {}
  if not handle then
    return out
  end
  local show_hidden = cfg.get().show_hidden
  while true do
    local name, t = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local path = tree.join(dir, name)
    local is_dir = t == "directory"
    if t == "link" then
      local stat = vim.uv.fs_stat(path)
      is_dir = stat ~= nil and stat.type == "directory"
    end
    if is_dir and (show_hidden or name:sub(1, 1) ~= ".") then
      out[#out + 1] = { name = name, path = path }
    end
  end
  table.sort(out, function(a, b)
    return a.name:lower() < b.name:lower()
  end)
  return out
end

local function items_for(dir)
  local items = {
    { text = "Move here", icon = "󰄬", icon_hl = "ExplorerGitAdded", hl = "ExplorerFileAccent", kind = "here" },
  }
  if dir ~= tree.parent(dir) then
    items[#items + 1] = { text = "..", icon = "󰁝", icon_hl = "ExplorerIconDir", hl = "ExplorerDirectory", kind = "up" }
  end
  for _, d in ipairs(scan_dirs(dir)) do
    items[#items + 1] = {
      text = d.name,
      icon = "󰉋",
      icon_hl = "ExplorerIconDir",
      hl = "ExplorerDirectory",
      kind = "dir",
      path = d.path,
    }
  end
  return items
end

---"Move here" and ".." stay on top and are never filtered away.
local function filter(items, query)
  if query == "" then
    return items, {}
  end
  local fixed, dirs = {}, {}
  for _, item in ipairs(items) do
    if item.kind == "dir" then
      dirs[#dirs + 1] = item
    else
      fixed[#fixed + 1] = item
    end
  end
  local keyed = {}
  for i, d in ipairs(dirs) do
    keyed[i] = { text = d.text, idx = i }
  end
  local res = vim.fn.matchfuzzypos(keyed, query, { key = "text" })
  local positions = {}
  for i, m in ipairs(res[1]) do
    fixed[#fixed + 1] = dirs[m.idx]
    positions[dirs[m.idx]] = res[2][i]
  end
  return fixed, positions
end

function M.close()
  if current then
    local p = current
    current = nil
    p:close()
  end
end

---@param opts {start_dir?: string, on_confirm: fun(dest_dir: string)}
function M.open(opts)
  opts = opts or {}
  M.close()
  local dir = tree.norm(opts.start_dir or S.root)
  local picker

  local function show(new_dir)
    dir = new_dir
    picker:set_title(" Move to: " .. relative_to_root(dir) .. " ")
    picker.items = items_for(dir)
    picker:set_query("")
  end

  local function confirm()
    local target = dir
    M.close()
    if opts.on_confirm then
      vim.schedule(function()
        opts.on_confirm(target)
      end)
    end
  end

  picker = require("custom.explorer.picker").open({
    title = " Move to: " .. relative_to_root(dir) .. " ",
    footer = " ⏎ open · <C-y> move here · <BS> up · Esc ",
    placeholder = "filter folders…",
    empty_text = "No folders",
    items = items_for(dir),
    filter = filter,
    on_select = function(item)
      if item.kind == "here" then
        confirm()
      elseif item.kind == "up" then
        show(tree.parent(dir))
      elseif item.kind == "dir" then
        show(item.path)
      end
    end,
    keys = {
      ["<C-y>"] = function()
        confirm()
      end,
      ["<BS>"] = function(_, p)
        if p.query == "" then
          if dir ~= tree.parent(dir) then
            show(tree.parent(dir))
          end
        else
          api.nvim_feedkeys(api.nvim_replace_termcodes("<BS>", true, false, true), "n", false)
        end
      end,
    },
    on_close = function(p)
      if current == p then
        current = nil
      end
    end,
  })
  current = picker
  -- Return to the explorer (not whatever had focus before) on close.
  if S.win and api.nvim_win_is_valid(S.win) then
    picker.prev_win = S.win
  end
end

return M
