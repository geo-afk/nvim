-- =============================================================================
--  plugins/rainbow.lua  ·  rainbow-delimiters.nvim
-- =============================================================================
vim.pack.add({ { src = "https://github.com/HiPhish/rainbow-delimiters.nvim" } })

local ok, rainbow = pcall(require, "rainbow-delimiters.setup")
if not ok then
  return
end

rainbow.setup({
  highlight = {
    "RainbowDelimiterRed",
    "RainbowDelimiterYellow",
    "RainbowDelimiterBlue",
    "RainbowDelimiterOrange",
    "RainbowDelimiterGreen",
    "RainbowDelimiterViolet",
    "RainbowDelimiterCyan",
  },
})

-- The plugin's query for Vim script names a node, "dictionnary", that newer
-- parsers spell right: an error on every piece of Vim script, those in Lua
-- strings included.  Given in the new spelling where the old one fails.
do
  local query = vim.treesitter.query
  if not pcall(query.get, "vim", "rainbow-delimiters") then
    local text = {}
    for _, file in ipairs(query.get_files("vim", "rainbow-delimiters")) do
      vim.list_extend(text, vim.fn.readfile(file))
    end
    local fixed = table.concat(text, "\n"):gsub("dictionnary", "dictionary")
    if not pcall(query.set, "vim", "rainbow-delimiters", fixed) then
      pcall(query.set, "vim", "rainbow-delimiters", "")
    end
  end
end
