-- =============================================================================
--  plugins/smear.lua  ·  smear-cursor.nvim  (animated cursor trail)
-- =============================================================================

vim.pack.add({ { src = "https://github.com/sphamba/smear-cursor.nvim" } })

local ok, smear = pcall(require, "smear_cursor")
if not ok then
  return
end

smear.setup({
  stiffness = 0.4,
  trailing_stiffness = 0.2,
  trailing_exponent = 5,
  matrix_pixel_threshold = 0.5,
  gamma = 1,
  cursor_color = "#7aa2f7",
  legacy_computing_symbols_support = false,
  transparent_bg_fallback_color = "#303030",
  hide_target_hack = true,
})

-- While a scroll key is held the trail has nothing to show -- the text moves,
-- not the cursor -- but it was still worked out for every line: about 5 ms
-- each.  It rests from the second scroll in quick succession until they stop.
-- A single jump (<C-d>, G) keeps its trail.
do
  local QUICK_MS = 120
  local last, paused = 0, false
  local resume = require("ui.debounce")(QUICK_MS, function()
    if paused then
      paused = false
      smear.enabled = true
    end
  end)
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = vim.api.nvim_create_augroup("SmearCursorPause", { clear = true }),
    callback = function()
      local now = vim.uv.now()
      if not paused and smear.enabled and now - last < QUICK_MS then
        paused = true
        smear.enabled = false
      end
      last = now
      if paused then
        resume()
      end
    end,
  })
end
