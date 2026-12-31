-- =============================================================================
-- lua/custom/fold_imports.lua
-- Folds a file's import block when it is opened.
--
-- The imports come from the Treesitter tree, not from the language server:
-- vim.lsp.foldclose("imports") needs 'foldexpr' on every window, waits for the
-- server, and only works where the server labels its ranges.  Here they are
-- ordinary manual folds, so zo / zc / za / zR work on them and nothing else in
-- the file is folded.  A window with another 'foldmethod' (diff, expr, …) is
-- left alone.
--
-- A fold you opened stays open.  One that is still closed is widened on save
-- when imports were added next to it.
--
-- To add a language, name its top-level import nodes in M.config.languages
-- (:InspectTree shows them).
-- =============================================================================

local nvim = require("utils.nvim")
local api = vim.api

local M = {}

-- `local x = require("x")`, `const { a, b } = require("x")`
local REQUIRE = "^%l+%s+[^=]+=%s*require%s*[%(\"']"

local js = { import_statement = true, lexical_declaration = REQUIRE, variable_declaration = REQUIRE }
local c = { preproc_include = true }

M.config = {
  auto = true, -- fold when a file is opened
  min_lines = 3, -- shorter blocks are left as they are
  key = "<leader>ui", -- toggle; false for none
  -- Treesitter language -> node type -> true, or a pattern the (single-line)
  -- node's text has to match.
  languages = {
    c = c,
    cpp = c,
    css = { import_statement = true },
    go = { import_declaration = true },
    groovy = { groovy_import = true },
    java = { import_declaration = true },
    javascript = js,
    lua = { variable_declaration = REQUIRE },
    python = { import_statement = true, import_from_statement = true, future_import_statement = true },
    scss = { import_statement = true, use_statement = true, forward_statement = true },
    tsx = js,
    typescript = js,
  },
}

-- ── Finding the imports ──────────────────────────────────────────────────────

---@return integer first, integer last 1-based lines of `node`
local function lines_of(node)
  local first, _, last, last_col = node:range()
  -- Some nodes (#include) take their line break with them.
  return first + 1, last_col == 0 and last or last + 1
end

local function is_import(node, buf, kinds)
  local rule = kinds[node:type()]
  if type(rule) ~= "string" then
    return rule == true
  end
  local first, last = lines_of(node)
  return first == last and vim.treesitter.get_node_text(node, buf):find(rule) ~= nil
end

---Blocks of imports among the children of `root`.  Blank lines and comments
---between two imports belong to the block, any other code ends it.
---@return [integer, integer][] ranges 1-based, inclusive
local function import_blocks(root, buf, kinds)
  local blocks, current = {}, nil
  for node in root:iter_children() do
    if is_import(node, buf, kinds) then
      local first, last = lines_of(node)
      if current then
        current[2] = last
      else
        current = { first, last }
        blocks[#blocks + 1] = current
      end
    elseif not node:type():find("comment", 1, true) then
      current = nil
    end
  end
  return vim.tbl_filter(function(block)
    return block[2] - block[1] + 1 >= M.config.min_lines
  end, blocks)
end

---Call `done` with the import blocks of `buf`; not at all when its language
---is not one of ours or has no parser.
local function with_blocks(buf, done)
  -- The tree the highlighter keeps is reused rather than parsed again.
  local highlighter = vim.treesitter.highlighter.active[buf]
  local ok, parser = true, highlighter and highlighter.tree
  if not parser then
    ok, parser = pcall(vim.treesitter.get_parser, buf)
  end
  local kinds = ok and parser and M.config.languages[parser:lang()]
  if not kinds then
    return
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  parser:parse(nil, function(err, trees)
    local tree = not err and trees and trees[1]
    if tree and api.nvim_buf_is_valid(buf) and api.nvim_buf_get_changedtick(buf) == tick then
      done(import_blocks(tree:root(), buf, kinds))
    end
  end)
end

-- ── Folding (all in the current window) ──────────────────────────────────────

---Lines where a closed fold inside the block starts.  `settled` when a closed
---fold already hides all of the block.
---@return integer[] starts, boolean settled
local function closed_folds(first, last)
  local starts, lnum = {}, first
  while lnum <= last do
    local from, to = vim.fn.foldclosed(lnum), vim.fn.foldclosedend(lnum)
    if from == -1 then
      lnum = lnum + 1
    elseif from <= first and to >= last then
      return {}, true
    else
      -- One that reaches out of the block is not ours to replace.
      if from >= first and to <= last then
        starts[#starts + 1] = from
      end
      lnum = to + 1
    end
  end
  return starts, false
end

local function fold(first, last)
  local starts, settled = closed_folds(first, last)
  if settled then
    return
  end
  for _, lnum in ipairs(starts) do
    vim.cmd(("%dnormal! zd"):format(lnum))
  end
  vim.cmd(("%d,%dfold"):format(first, last))
end

---Close the fold that is there, or make one.
local function close(first, last)
  if vim.fn.foldlevel(first) > 0 and vim.fn.foldclosed(first) == -1 then
    vim.cmd(first .. "foldclose")
    if vim.fn.foldclosed(first) < first or vim.fn.foldclosedend(first) > last then
      vim.cmd(first .. "foldopen") -- a larger fold around the imports
    end
  end
  fold(first, last)
end

---@type table<string, fun(blocks: [integer, integer][])>
local actions = {
  open = function(blocks)
    local cursor = api.nvim_win_get_cursor(0)
    for _, block in ipairs(blocks) do
      local first, last = block[1], block[2]
      -- Not over the line the file was opened at; line 1 is where every file
      -- opens.  A fold that is there (session, opened by hand) stays as it is.
      local inside = cursor[1] > 1 and cursor[1] >= first and cursor[1] <= last
      if not inside and vim.fn.foldlevel(first) == 0 then
        fold(first, last)
      end
    end
  end,

  save = function(blocks)
    for _, block in ipairs(blocks) do
      if #closed_folds(block[1], block[2]) > 0 then
        fold(block[1], block[2])
      end
    end
  end,

  toggle = function(blocks)
    local opened = false
    for _, block in ipairs(blocks) do
      if vim.fn.foldclosed(block[1]) ~= -1 then
        vim.cmd(block[1] .. "foldopen")
        opened = true
      end
    end
    if not opened then
      for _, block in ipairs(blocks) do
        close(block[1], block[2])
      end
    end
  end,
}

local function foldable(win, buf)
  return api.nvim_win_is_valid(win)
    and api.nvim_win_get_buf(win) == buf
    and vim.fn.win_gettype(win) == ""
    and vim.wo[win].foldmethod == "manual"
end

---@param action "open"|"save"|"toggle"
---@param buf integer
---@param wins integer[]
local function run(action, buf, wins)
  wins = vim.tbl_filter(function(win)
    return foldable(win, buf)
  end, wins)
  if #wins == 0 or vim.bo[buf].buftype ~= "" then
    return
  end
  with_blocks(buf, function(blocks)
    for _, win in ipairs(wins) do
      if #blocks > 0 and foldable(win, buf) then
        api.nvim_win_call(win, function()
          local view = vim.fn.winsaveview()
          actions[action](blocks)
          vim.fn.winrestview(view)
        end)
      end
    end
  end)
end

-- ── Public ───────────────────────────────────────────────────────────────────

---Open the imports of the current window if they are folded, else fold them.
function M.toggle()
  local win = api.nvim_get_current_win()
  if vim.wo[win].foldmethod ~= "manual" then
    vim.notify("Imports are only folded where 'foldmethod' is manual", vim.log.levels.WARN)
    return
  end
  run("toggle", api.nvim_win_get_buf(win), { win })
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})

  nvim.command("FoldImports", M.toggle, { desc = "Fold or unfold the imports" })
  nvim.map("n", M.config.key, M.toggle, { desc = "Toggle import folds" })

  local group = nvim.augroup("CustomFoldImports")
  if not M.config.auto then
    return
  end

  -- Once whatever opened the file has put the cursor where it wants it.
  local function opened(buf)
    vim.schedule(function()
      if api.nvim_buf_is_valid(buf) then
        run("open", buf, vim.fn.win_findbuf(buf))
      end
    end)
  end

  -- FileType as well: it can come after the window (:BigFileFull, :setfiletype).
  nvim.autocmd({ "BufWinEnter", "FileType" }, {
    group = group,
    desc = "Fold the imports",
    callback = function(ev)
      opened(ev.buf)
    end,
  })
  nvim.autocmd("BufWritePost", {
    group = group,
    desc = "Take added imports into their closed fold",
    callback = function(ev)
      run("save", ev.buf, vim.fn.win_findbuf(ev.buf))
    end,
  })

  -- Files that were on the screen before this was loaded.
  for _, win in ipairs(api.nvim_list_wins()) do
    opened(api.nvim_win_get_buf(win))
  end
end

return M
