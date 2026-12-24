-- tests/responsiveness_spec.lua
-- What must not run for every line scrolled or key typed.  Counts calls
-- rather than time, so a slow machine does not fail it.

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(("%s\n  expected %s\n  got      %s"):format(message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

-- ── Matching brackets ───────────────────────────────────────────────────────
do
  local found, removed = 0, 0
  local matchparen = {
    highlight_matching_pair = function() found = found + 1 end,
    remove_matches = function() removed = removed + 1 end,
  }
  package.loaded["nvim.matchparen"] = matchparen
  require("config.autocmds")
  vim.wait(50)
  for _ = 1, 40 do matchparen.highlight_matching_pair() end
  eq({ found, removed }, { 0, 40 }, "moving on takes the old match away and looks for none")
  vim.wait(500, function() return found > 0 end)
  vim.wait(100)
  eq(found, 1, "the match is looked for once, when the cursor rests")
end

-- ── The HTML-in-template helper ─────────────────────────────────────────────
do
  local parses, whole = 0, 0
  vim.treesitter.get_parser = function()
    return { parse = function(_, range)
      parses = parses + 1
      if range == true then whole = whole + 1 end
    end }
  end
  require("custom.template").setup()
  vim.bo.filetype = "typescript"
  for _ = 1, 40 do vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 }) end
  eq(parses, 0, "nothing is parsed while the cursor moves")
  vim.wait(500, function() return parses > 0 end)
  vim.wait(120)
  eq({ parses, whole }, { 1, 0 }, "once when it rests, and never with every embedded language")
end

-- ── Diagnostics do not redraw the window by themselves ──────────────────────
do
  vim.api.nvim_create_augroup("nvim.diagnostic.status", { clear = false })
  require("ui.statusline").setup()
  eq(pcall(vim.api.nvim_get_autocmds, { group = "nvim.diagnostic.status" }), false, "Neovim's own diagnostics item is off")
end

print("responsiveness_spec: ok")
