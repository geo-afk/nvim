-- custom/explorer/edit.lua
--
-- Edit-to-operate mode (keymaps.edit_mode, "ge"): the tree becomes editable
-- text and `:w` applies the difference to the filesystem after a review.
--
--   rename   change a name in place
--   delete   delete its line (goes to the trash)
--   create   add a line; end the name with "/" for a folder; "a/b.lua"
--            creates nested paths
--   move     cut a line (dd) and paste it elsewhere (p)
--   copy     yank a line (yy) and paste it, keeping the original
--   nest     indentation decides the parent folder: >> / << shift a line
--            one level in or out
--
-- Every existing row starts with a concealed id ("/12 ").  A pasted row
-- keeps its id, so it is recognised as the same file (a move, or a copy if
-- the original row is still there).  Rows without an id are new entries and
-- go into the folder of the row above (inside it if that row is an open
-- folder).
--
-- Applying runs: copies → moves/renames (shallow first) → deletes →
-- creates, translating paths through earlier moves.  Everything is checked
-- for conflicts before anything touches the disk.  Successful operations
-- are pushed as one undo entry (deletes excepted: they are in the trash).

local S = require("custom.explorer.state")
local tree = require("custom.explorer.tree")

local api = vim.api
local fn = vim.fn

local M = {}

local INDENT = 2 -- columns per tree level (matches the indent guides)

local snapshot = nil -- id → original item
local group = nil

local function rel(path)
  if path == S.root then
    return "."
  end
  local prefix = tree.prefix(S.root)
  return vim.startswith(path, prefix) and path:sub(#prefix + 1) or fn.fnamemodify(path, ":~")
end

local function is_under(path, parent)
  return tree.within(path, parent)
end

function M.active()
  return S.edit_mode == true
end

-- ── Enter / leave ─────────────────────────────────────────────────────────

local function remove_tree_keymaps(buf)
  local win_mod = require("custom.explorer.win")
  for _, spec in ipairs(win_mod.keymap_spec()) do
    for _, key in ipairs(win_mod.keys_for(spec.key)) do
      pcall(vim.keymap.del, "n", key, { buffer = buf })
    end
  end
end

---Rewrite buffer text without leaving an undo step (so `u` can never bring
---back id-less text, which would read as "delete everything").
local function set_lines_no_undo(buf, lines)
  local ul = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].undolevels = ul
end

function M.enter()
  local buf = S.buf
  if not (buf and api.nvim_buf_is_valid(buf) and S.win and api.nvim_win_is_valid(S.win)) then
    return
  end
  if S.edit_mode then
    return
  end
  if S.search_active or (S.filter and S.filter ~= "") or S.view == "changes" then
    vim.notify("[explorer] edit mode works on the plain tree: clear the filter / changes view first", vim.log.levels.WARN)
    return
  end

  -- Every file must be a line of its own, in its folder: list them that way
  -- first, then start.
  if not S.no_nesting then
    for _, item in ipairs(S.items) do
      if item._nested then
        S.no_nesting = true
        S._after_build = M.enter
        require("custom.explorer.render").render()
        return
      end
    end
  end

  snapshot = {}
  local shown = api.nvim_buf_get_lines(buf, 0, #S.items, false)
  local lines = {}
  for i, item in ipairs(S.items) do
    snapshot[i] = {
      path = item.path,
      name = item.name,
      is_dir = item.is_dir,
      is_open = item.is_open,
      depth = item.depth,
      icon = (shown[i] or ""):sub((item._hl and item._hl[2][1] or 0) + 1, item._col_name or 0),
    }
    lines[i] = ("/%d %s"):format(i, shown[i] or item.name)
  end

  S.edit_mode = true
  remove_tree_keymaps(buf)
  require("custom.explorer.preview").close()
  api.nvim_buf_clear_namespace(buf, require("custom.explorer.gutter").NS, 0, -1)
  vim.bo[buf].buftype = "acwrite"
  -- One >> / << = one tree level (guides are 2 columns), whatever the
  -- user's global shiftwidth.
  vim.bo[buf].shiftwidth = INDENT
  vim.bo[buf].expandtab = true
  set_lines_no_undo(buf, lines)
  vim.bo[buf].modified = false

  api.nvim_buf_call(buf, function()
    vim.cmd([[syntax match ExplorerEditId /^\s*\/\d\+ / conceal]])
  end)
  vim.wo[S.win].conceallevel = 3
  vim.wo[S.win].concealcursor = "nvic"

  group = api.nvim_create_augroup("ExplorerEdit", { clear = true })
  api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    buffer = buf,
    callback = function()
      -- Windows cannot be opened while the write command is running; show
      -- the review right after it.
      vim.schedule(M.apply)
    end,
  })
  local km = require("custom.explorer.config").get().keymaps.edit_mode
  if km and km ~= "" then
    vim.keymap.set("n", km, M.cancel, { buffer = buf, silent = true, desc = "Explorer: cancel edit mode" })
  end
  require("custom.explorer.win").render_winbar()
  vim.notify("[explorer] edit mode: :w to review and apply, " .. (km or "ge") .. " to cancel", vim.log.levels.INFO)
end

local function leave()
  local buf = S.buf
  S.edit_mode = false
  S.no_nesting = false
  snapshot = nil
  if group then
    pcall(api.nvim_del_augroup_by_id, group)
    group = nil
  end
  if buf and api.nvim_buf_is_valid(buf) then
    local km = require("custom.explorer.config").get().keymaps.edit_mode
    if km and km ~= "" then
      pcall(vim.keymap.del, "n", km, { buffer = buf })
    end
    api.nvim_buf_call(buf, function()
      pcall(vim.cmd, "syntax clear ExplorerEditId")
    end)
    vim.bo[buf].modified = false
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].modifiable = false
    require("custom.explorer.win").setup_keymaps(buf)
  end
  if S.win and api.nvim_win_is_valid(S.win) then
    vim.wo[S.win].conceallevel = 0
  end
  if api.nvim_get_mode().mode:sub(1, 1) == "i" then
    vim.cmd("stopinsert")
  end
  require("custom.explorer.actions").refresh()
end

---Discard edits and restore the tree.
function M.cancel()
  if S.edit_mode then
    leave()
  end
end

-- ── Parse ─────────────────────────────────────────────────────────────────

---@return table[]? entries, string? err
local function parse()
  local lines = api.nvim_buf_get_lines(S.buf, 0, -1, false)
  local entries = {}
  local by_depth = {} -- depth → last entry at that depth
  local prev = nil

  for lnum, line in ipairs(lines) do
    if not line:match("^%s*$") then
      local lead, id, rest = line:match("^(%s*)/(%d+) (.*)$")
      local orig = id and snapshot[tonumber(id)] or nil
      local e = { lnum = lnum }

      if orig then
        -- Depth from indentation: leading whitespace (>> adds shiftwidth)
        -- plus the 2-column guide units we rendered after the pad column.
        local body = rest:gsub("^ ", "", 1)
        local units = 0
        while true do
          local unit = body:match("^│ ") or body:match("^  ")
          if not unit then
            break
          end
          body = body:sub(#unit + 1)
          units = units + 1
        end
        e.depth = math.floor(#lead:gsub("\t", (" "):rep(INDENT)) / INDENT) + units
        if orig.icon ~= "" and body:sub(1, #orig.icon) == orig.icon then
          body = body:sub(#orig.icon + 1)
        end
        e.id = tonumber(id)
        e.orig = orig
        e.name = vim.trim(body):gsub("/$", "")
        e.is_dir = orig.is_dir
        e.open = orig.is_dir and orig.is_open
        local parent = e.depth > 0 and by_depth[e.depth - 1] or nil
        if e.depth > 0 and not (parent and parent.is_dir) then
          return nil, ("line %d: no folder above at that indent"):format(lnum)
        end
        e.parent = parent
      else
        -- New row: name only; placement from the row above.
        local text = vim.trim((line:gsub("^%s*/%d+ ", ""):gsub("^[%s│]+", "")))
        e.new = true
        e.is_dir = text:sub(-1) == "/"
        e.name = (text:gsub("/+$", ""))
        if prev and prev.is_dir and prev.open then
          e.parent, e.depth = prev, prev.depth + 1
        else
          e.parent, e.depth = prev and prev.parent or nil, prev and prev.depth or 0
        end
      end

      if e.name == "" then
        return nil, ("line %d: empty name"):format(lnum)
      end
      if e.name:find("\\", 1, true) or e.name:match("^%.%.?$") or e.name:find("/%.%.?/") then
        return nil, ("line %d: invalid name %q"):format(lnum, e.name)
      end

      e.final = tree.norm((e.parent and e.parent.final or S.root) .. "/" .. e.name)
      for d in pairs(by_depth) do
        if d > e.depth then
          by_depth[d] = nil
        end
      end
      by_depth[e.depth] = e
      entries[#entries + 1] = e
      prev = e
    end
  end
  return entries
end

-- ── Plan ──────────────────────────────────────────────────────────────────

---@return table? plan, string? err
local function plan(entries)
  local occ = {}
  local finals = {}
  for _, e in ipairs(entries) do
    if finals[e.final] then
      return nil, ("two entries would be %s (lines %d and %d)"):format(rel(e.final), finals[e.final].lnum, e.lnum)
    end
    finals[e.final] = e
    if e.id then
      occ[e.id] = occ[e.id] or {}
      table.insert(occ[e.id], e)
    end
  end

  local p = { copies = {}, moves = {}, deletes = {}, creates = {} }
  for id, orig in pairs(snapshot) do
    local list = occ[id]
    if not list then
      p.deletes[#p.deletes + 1] = { path = orig.path, is_dir = orig.is_dir }
    else
      local keeper = list[1]
      for _, e in ipairs(list) do
        if e.final == orig.path then
          keeper = e
        end
      end
      if keeper.final ~= orig.path then
        p.moves[#p.moves + 1] = { from = orig.path, to = keeper.final, is_dir = orig.is_dir }
      end
      for _, e in ipairs(list) do
        if e ~= keeper then
          p.copies[#p.copies + 1] = { from = orig.path, to = e.final, is_dir = orig.is_dir }
        end
      end
    end
  end
  for _, e in ipairs(entries) do
    if e.new then
      p.creates[#p.creates + 1] = { path = e.final, is_dir = e.is_dir }
    end
  end

  -- Moves implied by a moved ancestor (children of a renamed folder) are
  -- not separate operations.
  local function implied(m)
    for _, a in ipairs(p.moves) do
      if a ~= m and is_under(m.from, a.from) and m.from ~= a.from then
        if m.to == a.to .. m.from:sub(#a.from + 1) then
          return true
        end
      end
    end
    return false
  end
  local moves = {}
  for _, m in ipairs(p.moves) do
    if not implied(m) then
      moves[#moves + 1] = m
    end
  end
  table.sort(moves, function(a, b)
    local da, db = select(2, a.from:gsub("/", "")), select(2, b.from:gsub("/", ""))
    if da ~= db then
      return da < db
    end
    return a.from < b.from
  end)
  p.moves = moves

  -- Deletes inside a deleted folder are covered by the folder.
  local deletes = {}
  for _, d in ipairs(p.deletes) do
    local nested = false
    for _, o in ipairs(p.deletes) do
      if o ~= d and is_under(d.path, o.path) and d.path ~= o.path then
        nested = true
      end
    end
    if not nested then
      deletes[#deletes + 1] = d
    end
  end
  p.deletes = deletes

  -- Conflicts with the disk: a target may exist only if it is being moved
  -- away or deleted first.
  local vacated = {}
  for _, m in ipairs(p.moves) do
    vacated[m.from] = true
  end
  for _, d in ipairs(p.deletes) do
    vacated[d.path] = true
  end
  local function check(target, what)
    if vim.uv.fs_stat(target) and not vacated[target] then
      return ("%s: %s already exists"):format(what, rel(target))
    end
  end
  for _, m in ipairs(p.moves) do
    if m.is_dir and is_under(m.to, m.from) then
      return nil, "cannot move a folder into itself: " .. rel(m.from)
    end
    local err = check(m.to, "move")
    if err then
      return nil, err
    end
  end
  for _, c in ipairs(p.copies) do
    local err = check(c.to, "copy")
    if err then
      return nil, err
    end
  end
  for _, c in ipairs(p.creates) do
    local err = check(c.path, "create")
    if err then
      return nil, err
    end
  end
  return p
end

local function review_rows(p)
  local rows = {}
  for _, c in ipairs(p.copies) do
    rows[#rows + 1] = { kind = "COPY", text = rel(c.from) .. " → " .. rel(c.to), hl = "ExplorerGitAdded" }
  end
  for _, m in ipairs(p.moves) do
    local same_parent = tree.parent(m.from) == tree.parent(m.to)
    rows[#rows + 1] = {
      kind = same_parent and "RENAME" or "MOVE",
      text = rel(m.from) .. " → " .. rel(m.to),
      hl = "ExplorerGitModified",
    }
  end
  for _, d in ipairs(p.deletes) do
    rows[#rows + 1] = {
      kind = "DELETE",
      text = rel(d.path) .. (d.is_dir and "/  (folder and contents)" or "") .. "  → trash",
      hl = "ExplorerGitDeleted",
    }
  end
  for _, c in ipairs(p.creates) do
    rows[#rows + 1] = { kind = "CREATE", text = rel(c.path) .. (c.is_dir and "/" or ""), hl = "ExplorerGitUntracked" }
  end
  return rows
end

-- ── Execute ───────────────────────────────────────────────────────────────

local function execute(p, done)
  local ops = require("custom.explorer.actions")._ops
  local fileops = require("custom.explorer.fileops")
  local errors, applied = {}, {}
  local undo_moves, undo_trash = {}, {}

  local function translate(path)
    for _, a in ipairs(applied) do
      if is_under(path, a.from) then
        path = a.to .. path:sub(#a.from + 1)
      end
    end
    return path
  end

  ops.run_sequence(p.copies, function(c, cb)
    ops.copy(c.from, c.to, function(ok, err)
      if ok then
        undo_trash[#undo_trash + 1] = c.to
      end
      cb(ok, err)
    end)
  end, function(copy_errors)
    vim.list_extend(errors, copy_errors)

    for _, m in ipairs(p.moves) do
      local src = translate(m.from)
      if src ~= m.to then
        local ok, err = ops.rename(src, m.to)
        if ok then
          applied[#applied + 1] = { from = src, to = m.to }
          undo_moves[#undo_moves + 1] = { old = src, new = m.to }
        else
          errors[#errors + 1] = err
        end
      end
    end

    local del_paths = {}
    for _, d in ipairs(p.deletes) do
      del_paths[#del_paths + 1] = translate(d.path)
    end
    if #del_paths > 0 then
      fileops.will_delete(del_paths)
      fileops.close_buffers(del_paths)
    end
    ops.delete_all(del_paths, function(_, del_errors)
      vim.list_extend(errors, del_errors)
      if #del_paths > 0 then
        local gone = {}
        for i, path in ipairs(del_paths) do
          if not vim.uv.fs_stat(path) then
            gone[#gone + 1] = { path = path, is_dir = p.deletes[i].is_dir }
          end
        end
        fileops.did_delete(gone)
      end

      fileops.will_create(p.creates)
      for _, c in ipairs(p.creates) do
        if c.is_dir then
          if fn.mkdir(c.path, "p") == 0 then
            errors[#errors + 1] = "failed to create " .. rel(c.path)
          else
            undo_trash[#undo_trash + 1] = c.path
          end
        else
          fn.mkdir(tree.parent(c.path), "p")
          local f = not vim.uv.fs_stat(c.path) and io.open(c.path, "w")
          if f then
            f:close()
            undo_trash[#undo_trash + 1] = c.path
          else
            errors[#errors + 1] = "failed to create " .. rel(c.path)
          end
        end
      end

      fileops.did_create(vim.tbl_filter(function(c)
        return vim.uv.fs_stat(c.path) ~= nil
      end, p.creates))

      -- One undo entry for the whole batch (deletes are in the trash).
      if #undo_moves + #undo_trash > 0 then
        require("custom.explorer.undo").push({
          label = ("edit-mode changes (%d)"):format(#undo_moves + #undo_trash),
          revert = function(cb)
            local errs = {}
            for i = #undo_moves, 1, -1 do
              local m = undo_moves[i]
              local ok, err = ops.rename(m.new, m.old)
              if not ok then
                errs[#errs + 1] = err
              end
            end
            fileops.close_buffers(undo_trash)
            ops.delete_all(undo_trash, function(_, trash_errs)
              vim.list_extend(errs, trash_errs)
              cb(#errs == 0, table.concat(errs, "\n"))
            end)
          end,
        })
      end
      done(errors)
    end)
  end)
end

---Parse the buffer, show the review, apply on "y".
function M.apply()
  if not S.edit_mode then
    return
  end
  local entries, perr = parse()
  if not entries then
    vim.notify("[explorer] " .. perr, vim.log.levels.ERROR)
    return
  end
  local p, err = plan(entries)
  if not p then
    vim.notify("[explorer] " .. err, vim.log.levels.ERROR)
    return
  end
  local rows = review_rows(p)
  if #rows == 0 then
    vim.notify("[explorer] no changes", vim.log.levels.INFO)
    leave()
    return
  end
  require("custom.explorer.ui").review({ rows = rows }, function(choice)
    if choice == "apply" then
      execute(p, function(errors)
        if #errors > 0 then
          vim.notify("[explorer] some changes failed:\n" .. table.concat(errors, "\n"), vim.log.levels.ERROR)
        else
          vim.notify(("[explorer] applied %d change%s"):format(#rows, #rows == 1 and "" or "s"), vim.log.levels.INFO)
        end
        leave()
      end)
    elseif choice == "discard" then
      leave()
    elseif S.win and api.nvim_win_is_valid(S.win) then
      api.nvim_set_current_win(S.win) -- back to editing
    end
  end)
end

M._parse = parse
M._plan = plan
M._execute = execute

return M
