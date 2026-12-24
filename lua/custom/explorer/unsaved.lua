-- custom/explorer/unsaved.lua
--
-- Files with changes that are not on the disk yet: which they are, what the
-- changes are, and saving or discarding them.  "Compare with saved" and the
-- Save All dialog of VS Code, in one list.

local api = vim.api
local M = {}

---@class ExplorerUnsaved
---@field buf integer
---@field path string normalized

---The mark of a file with unsaved changes.
---@return string
function M.icon()
  local c = require("custom.explorer.config").get()
  return c.use_git_icons and c.unsaved_icon or "●"
end

---@return ExplorerUnsaved[]
function M.list()
  local norm = require("custom.explorer.tree").norm
  local out = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified and vim.bo[buf].buftype == "" then
      local name = api.nvim_buf_get_name(buf)
      if name ~= "" then
        out[#out + 1] = { buf = buf, path = norm(name) }
      end
    end
  end
  return out
end

---The file as it is on the disk, in the lines a buffer would show.
---@param file ExplorerUnsaved
---@return string[]|nil lines nil when there is no such file yet
local function saved_lines(file)
  local ok, lines = pcall(vim.fn.readfile, file.path)
  if not ok then
    return nil
  end
  local bo = vim.bo[file.buf]
  local encoding = bo.fileencoding
  if lines[1] then
    lines[1] = lines[1]:gsub("^\239\187\191", "")
  end
  for i, line in ipairs(lines) do
    if bo.fileformat == "dos" then
      line = line:gsub("\r$", "")
    end
    if encoding ~= "" and encoding ~= "utf-8" then
      line = vim.fn.iconv(line, encoding, "utf-8")
    end
    lines[i] = line
  end
  return lines
end

local function join(lines)
  return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
end

---What saving would change.
---@param file ExplorerUnsaved
---@return { lines: string[], added: integer, removed: integer, first: integer, new: boolean }
function M.changes(file)
  local before = saved_lines(file)
  local now = api.nvim_buf_get_lines(file.buf, 0, -1, false)
  local a, b = join(before or {}), join(now)
  local hunks = vim.text.diff(a, b, { result_type = "indices" }) --[[@as integer[][] ]]
  local added, removed = 0, 0
  for _, hunk in ipairs(hunks) do
    removed, added = removed + hunk[2], added + hunk[4]
  end
  local text = vim.text.diff(a, b, { result_type = "unified", ctxlen = 3 }) --[[@as string]]
  local lines = vim.split(text, "\n", { plain = true, trimempty = true })
  if #hunks == 0 then
    -- Typed and taken back, or only the line endings or encoding differ.
    lines = { "The text is the same as on the disk." }
  end
  return {
    lines = lines,
    added = added,
    removed = removed,
    first = hunks[1] and math.max(1, hunks[1][3]) or 1,
    new = before == nil,
  }
end

local function notify(message, level)
  vim.notify("[explorer] " .. message, level or vim.log.levels.INFO)
end

---Show `buf` in an editing window, never in the explorer's.
local function show(buf)
  local win = require("custom.explorer.actions").target_win()
  if win then
    api.nvim_set_current_win(win)
  else
    vim.cmd("belowright vsplit")
  end
  api.nvim_win_set_buf(0, buf)
end

local function save(file)
  local ok, err = pcall(api.nvim_buf_call, file.buf, function()
    vim.cmd("write")
  end)
  if not ok then
    notify("not saved: " .. tostring(err):gsub("^.-(E%d+:)", "%1"), vim.log.levels.ERROR)
  end
  return ok
end

---Back to what is on the disk. Written as an edit, so `u` undoes it, and
---without :edit!, which would run in a stand-in window for a hidden buffer.
local function discard(file)
  local bo = vim.bo[file.buf]
  if not bo.modifiable then
    notify(vim.fs.basename(file.path) .. " cannot be changed", vim.log.levels.WARN)
    return
  end
  bo.undolevels = bo.undolevels -- an undo step of its own
  api.nvim_buf_set_lines(file.buf, 0, -1, false, saved_lines(file) or {})
  bo.modified = false
  notify("discarded the changes to " .. vim.fs.basename(file.path) .. " (u in the file brings them back)")
end

---The saved file and the buffer beside each other, in a tab of their own.
local function side_by_side(file)
  local ft = vim.bo[file.buf].filetype
  show(file.buf)
  vim.cmd("tab split")
  vim.cmd("diffthis")
  local right = api.nvim_get_current_win()
  vim.cmd("leftabove vnew")
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, saved_lines(file) or {})
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  pcall(api.nvim_buf_set_name, buf, ("saved %d: %s"):format(buf, vim.fs.basename(file.path)))
  local lang = vim.treesitter.language.get_lang(ft)
  if not (lang and pcall(vim.treesitter.start, buf, lang)) then
    vim.bo[buf].syntax = ft
  end
  vim.cmd("diffthis")
  api.nvim_set_current_win(right)
end

---List the files with unsaved changes, each with what changed beside it.
---@param at string|string[]|nil files or folders: what is there comes first
function M.open(at)
  local tree = require("custom.explorer.tree")
  local files = M.list()
  if #files == 0 then
    notify("everything is saved")
    return
  end
  local places = type(at) == "table" and at or { at }
  local function near(file)
    for _, place in ipairs(places) do
      place = place ~= "" and tree.norm(place) or nil
      if place and (file.path == place or tree.within(file.path, place)) then
        return true
      end
    end
    return false
  end
  table.sort(files, function(a, b)
    if near(a) ~= near(b) then
      return near(a)
    end
    return a.path < b.path
  end)

  local root = require("custom.explorer.state").root
  local items = vim.tbl_map(function(file)
    local change = M.changes(file)
    local dir = vim.fs.dirname(file.path)
    if root and dir == root then
      dir = ""
    elseif root and tree.within(dir, root) then
      dir = dir:sub(#tree.prefix(root) + 1)
    else
      dir = vim.fn.fnamemodify(dir, ":~")
    end
    local count = change.new and "new file" or ("+%d -%d"):format(change.added, change.removed)
    return {
      label = vim.fs.basename(file.path),
      detail = dir ~= "" and count .. "  " .. dir or count,
      icon = M.icon(),
      icon_group = "ExplorerUnsaved",
      file = file,
      change = change,
    }
  end, files)

  -- After saving or discarding one, on to the others.
  local function continue()
    vim.schedule(function()
      if #M.list() > 0 then
        M.open(at)
      end
    end)
  end

  require("ui.picker").open(items, {
    filter = true,
    name = "explorer-unsaved",
    title = (" Unsaved changes (%d) "):format(#items),
    preview_title = " saved → now · <C-x> discard · <C-v> side by side ",
    select_hint = "open",
    preview = function(item)
      return item and { lines = item.change.lines, filetype = "diff", key = "unsaved:" .. item.file.buf }
    end,
    on_select = function(item)
      show(item.file.buf)
      pcall(api.nvim_win_set_cursor, 0, { item.change.first, 0 })
      vim.cmd("normal! zvzz")
    end,
    actions = {
      ["<C-s>"] = {
        function(item)
          if save(item.file) then
            continue()
          end
        end,
        "save",
      },
      ["<C-x>"] = {
        function(item)
          require("custom.explorer.ui").confirm({
            title = " Discard changes ",
            prompt = "Discard the changes to " .. item.label .. "?",
            danger = true,
          }, function(yes)
            if yes then
              discard(item.file)
            end
            continue()
          end)
        end,
        "discard",
      },
      ["<C-v>"] = {
        function(item)
          side_by_side(item.file)
        end,
        "side by side",
      },
    },
  })
end

return M
