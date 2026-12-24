-- =============================================================================
--  plugins/color-highlight.lua  ·  nvim-highlight-colors (nhc-forked)
--
--  Renders inline colour swatches for hex codes, rgb(), named colours,
--  and Tailwind classes. Also used by blink.cmp for colour-kind items.
-- =============================================================================

vim.pack.add({ { src = "https://github.com/geo-afk/nhc-forked" } })

local ok, nhc = pcall(require, "nvim-highlight-colors")
if not ok then
  return
end

-- The plugin scans the screen on every scroll event, before the screen may
-- move, and adds its highlights again without removing the ones there: 8-20 ms
-- a line, more the longer a file is scrolled.  Its autocmds are replaced with
-- one that waits for the scrolling to pause and then draws the screen once.
do
  local EVENTS = {
    "TextChanged", "InsertLeave", "TextChangedP", "LspAttach", "BufEnter", "VimResized", "WinScrolled",
  }
  local redraw = nil -- the plugin's "clear, then highlight what is visible"
  for _, au in ipairs(vim.api.nvim_get_autocmds({ event = EVENTS })) do
    local source = type(au.callback) == "function" and debug.getinfo(au.callback, "S").source or ""
    if source:gsub("\\", "/"):find("nvim%-highlight%-colors/init%.lua") then
      if au.event == "TextChanged" then
        redraw = au.callback
      end
      pcall(vim.api.nvim_del_autocmd, au.id)
    end
  end

  if redraw then
    local draw = require("ui.debounce")(120, function(buf)
      if vim.api.nvim_buf_is_valid(buf) and #vim.fn.win_findbuf(buf) > 0 then
        redraw({ buf = buf })
      end
    end)
    vim.api.nvim_create_autocmd(EVENTS, {
      group = vim.api.nvim_create_augroup("ColorHighlightDebounced", { clear = true }),
      callback = function(ev)
        if vim.bo[ev.buf].buftype == "" then
          -- For WinScrolled the event's buffer is the window's.
          draw(ev.buf)
        end
      end,
    })
  end
end

nhc.setup({
  render = "background",
  enable_virtual_text = true,
  enable_named_colors = true,
  enable_tailwind = true,
  virtual_symbol = "󱓻 ",
  virtual_symbol_prefix = "",
  virtual_symbol_suffix = "",
  -- "inline" mimics VS Code style; "eol" = end of line; "eow" = end of word
  virtual_symbol_position = "inline",
})
