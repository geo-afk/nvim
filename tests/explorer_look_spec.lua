-- tests/explorer_look_spec.lua
-- Colours by level, what Git ignores, and the folders pinned while scrolling.
-- Runs git for real, in a folder of its own.

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

vim.opt.swapfile = false
vim.opt.shadafile = "NONE"
local root = vim.fn.tempname():gsub("\\", "/")
local function write(rel, text)
  vim.fn.mkdir(vim.fs.dirname(root .. "/" .. rel), "p")
  vim.fn.writefile(vim.split(text or "", "\n"), root .. "/" .. rel)
end
write(".gitignore", "dist/\n*.log")
write("dist/lib/out.js")
write("notes.log")
write("top.txt")
write("web/app/deep/readme.md")
for i = 1, 60 do
  write(("web/app/deep/f%02d.txt"):format(i))
end
write("web/last.txt")
write("web/list.component.ts")
write("web/list.component.html")
write("web/list.component.css")
vim.system({ "git", "init", "-q", root }):wait()
root = vim.uv.fs_realpath(root):gsub("\\", "/")
vim.cmd("cd " .. vim.fn.fnameescape(root))
vim.o.lines, vim.o.columns = 32, 100

local explorer = require("custom.explorer")
local S = require("custom.explorer.state")
local sticky = require("custom.explorer.sticky")
explorer.setup({ compact_folders = false, projects = { store_path = root .. "/.git/projects.json" } })
explorer.open({ root = root })

local function wait_for(message, check)
  if not vim.wait(8000, check, 20) then
    error(message .. "\n" .. vim.inspect(vim.tbl_map(function(i) return i.name end, S.items)), 2)
  end
end
local function find(name)
  for i, item in ipairs(S.items) do
    if item.name == name then
      return item, i
    end
  end
end
--- The highlight of the last segment over byte `col` of a row's text.
local function group_at(item, col)
  local group
  for _, seg in ipairs(item._hl) do
    if col >= seg[1] and col < seg[2] then
      group = seg[3]
    end
  end
  return group
end

local ok, err = xpcall(function()
  wait_for("the tree is there", function() return find("top.txt") end)
  for _, rel in ipairs({ "dist", "dist/lib", "web", "web/app", "web/app/deep" }) do
    S.open_dirs[root .. "/" .. rel] = true
  end
  require("custom.explorer.render").render()
  wait_for("and unfolded", function() return find("f60.txt") and find("out.js") end)

  -- ── Colours ──────────────────────────────────────────────────────────────
  for name, level in pairs({ web = 1, app = 2, deep = 3 }) do
    local item = find(name)
    eq(group_at(item, item._col_name), "ExplorerLevel" .. level, name .. " has the colour of its level")
    eq(group_at(item, item._hl[2][1]), "ExplorerLevel" .. level, "and its icon too")
  end
  local file = find("f01.txt")
  local bar = #"│ "
  eq({ group_at(file, 1), group_at(file, 1 + bar), group_at(file, 1 + 2 * bar) },
    { "ExplorerGuide1", "ExplorerGuide2", "ExplorerGuide3" }, "each line has the colour of the folder it hangs from")
  eq(group_at(file, file._col_name), "ExplorerFile", "a file keeps its own")

  -- A file's companions hang from it the way a folder's files do.
  local parent, row = find("list.component.ts")
  local function arrow()
    require("custom.explorer.gutter").paint()
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(S.buf, require("custom.explorer.gutter").NS, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
      if mark[4].virt_text_pos == "eol" then
        return mark[4].virt_text[1]
      end
    end
  end
  eq(arrow(), { "▸", "ExplorerGuide2" }, "the arrow has the colour of the next level")
  S.open_nests[parent.path] = true
  require("custom.explorer.render").render()
  wait_for("the companions are listed", function() return find("list.component.html") end)
  parent, row = find("list.component.ts")
  for _, name in ipairs({ "list.component.html", "list.component.css" }) do
    local item = find(name)
    eq({ group_at(item, 1), group_at(item, 1 + bar) }, { "ExplorerGuide1", "ExplorerGuide2" }, name .. ": and so does the line")
  end
  eq(arrow(), { "▾", "ExplorerGuide2" }, "unfolded as well")

  -- ── What Git ignores ─────────────────────────────────────────────────────
  wait_for("git answers", function() return next(S.ignored) ~= nil end)
  local function dim(name)
    local item = find(name)
    return group_at(item, item._col_name) == "ExplorerGitIgnored"
  end
  eq({ dim("dist"), dim("lib"), dim("out.js"), dim("notes.log"), dim("web"), dim("top.txt") },
    { true, true, true, true, false, false }, "ignored files are dim, with all that is in an ignored folder")

  -- ── Pinned folders ───────────────────────────────────────────────────────
  local function pinned()
    vim.cmd("redraw")
    sticky.update()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local config = vim.api.nvim_win_get_config(win)
      if config.relative == "win" and config.win == S.win and config.zindex == 40 then
        local out = {}
        for _, line in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)) do
          out[#out + 1] = line:match("(%S+)$")
        end
        return out, win
      end
    end
    return {}
  end
  local function top_at(name)
    local _, index = find(name)
    vim.api.nvim_win_call(S.win, function()
      vim.fn.winrestview({ topline = index, lnum = index + 10 })
    end)
  end
  eq(pinned(), {}, "nothing is pinned at the top")
  top_at("f20.txt")
  local names, win = pinned()
  eq(names, { "web", "app", "deep" }, "inside, the folders it is in are")
  assert(vim.wo[S.win].scrolloff >= #names, "and the cursor stays below them")
  top_at("f21.txt")
  local _, same = pinned()
  eq(same, win, "scrolling on keeps the same window")

  -- Every row the pinned ones cover belongs to them.
  for top = 1, #S.items do
    local rows = sticky.rows_for(S.items, top, 5)
    local below = S.items[top + #rows]
    if below then
      eq(#rows >= below.depth, true, "row " .. top .. ": every folder of the first row in view is named")
    end
    for depth, index in ipairs(rows) do
      eq(S.items[index].depth, depth - 1, "row " .. top .. ": from the outside in")
    end
  end

  top_at("f20.txt")
  require("custom.explorer.search").activate()
  eq(pinned(), {}, "not while searching")
  require("custom.explorer.search").clear()
  vim.api.nvim_set_current_win(S.win)
  vim.wait(300)
  top_at("f20.txt")
  eq(#pinned(), 3, "and again afterwards")
  explorer.close()
  eq(pinned(), {}, "closing the explorer takes them along")
end, debug.traceback)

pcall(explorer.close, { wipe = true })
vim.cmd("cd " .. vim.fn.fnameescape(vim.fs.dirname(root)))
vim.fn.delete(root, "rf")
if not ok then
  error(err)
end
print("explorer_look_spec: ok")
