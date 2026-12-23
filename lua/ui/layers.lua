--- Which float is drawn over which.
---
--- One list, low to high. Each number used to be written where its window
--- was opened, so whether a question covered the form that asked it was
--- something no file could answer.
---
--- Pure.
local M = {}

M.LAYERS = {
  trail = 45,    -- the cursor's: under every panel
  panel = 50,    -- Neovim's own default
  form = 60,
  toast = 80,
  cmdline = 250,
  prompt = 250,  -- a question: over whatever float asked it
  label = 250,    -- the window picker's letters
  menu = 251,    -- the command line's completions
  notice = 252,  -- what the command line has to say
}

--- The layer of `name`, for a float opened while the cursor is in one at
--- `current`: never under it. A question a form asks would otherwise open
--- behind the form. Never above the toasts because of it, though.
--- @param name string|nil
--- @param current integer|nil
--- @return integer
function M.of(name, current)
  local own = M.LAYERS[name or "panel"]
  if not own then error(("unknown window layer %q"):format(tostring(name))) end
  if own >= M.LAYERS.toast then return own end
  return math.max(own, math.min(current or 0, M.LAYERS.toast - 1))
end

return M
