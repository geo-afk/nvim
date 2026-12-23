--- One way to move in every list: panels, selects, pickers, the dashboard.
---
--- The keys are here and nowhere else. A caller says which rows the cursor
--- may stop on, and what changing tab or scrolling its preview means; a key
--- it uses for something else is left to it.
local M = {}

--- Motion → its keys, the one a hint names first.
M.KEYS = {
  next = { "j", "<Down>", "<C-n>" },
  prev = { "k", "<Up>", "<C-p>" },
  first = { "gg", "<Home>" },
  last = { "G", "<End>" },
  half_down = { "<C-d>" },
  half_up = { "<C-u>" },
  page_down = { "<PageDown>", "<C-f>" },
  page_up = { "<PageUp>", "<C-b>" },
  tab_next = { "<Tab>", "]" },
  tab_prev = { "<S-Tab>", "[" },
  scroll_down = { "J" },
  scroll_up = { "K" },
}

--- The same while letters are typed. <C-u> clears what was typed, and
--- <C-f>/<C-b> scroll the preview.
M.TYPING = {
  next = { "<Down>", "<C-n>" },
  prev = { "<Up>", "<C-p>" },
  first = { "<Home>" },
  last = { "<End>" },
  page_down = { "<PageDown>" },
  page_up = { "<PageUp>" },
  scroll_down = { "<C-f>" },
  scroll_up = { "<C-b>" },
}

--- The row `motion` goes to from `row`. Pure.
--- @param stops integer[]  the rows the cursor may be on, lowest first
--- @param row integer
--- @param motion string
--- @param count integer  0 when none was typed
--- @param page integer  how many stops a page is
--- @param blocks boolean|nil  a stop is the first row of several
--- @return integer
function M.target(stops, row, motion, count, page, blocks)
  local total = #stops
  if total == 0 then return row end
  -- `below`: how many stops are above `row`; `upto`: those and one on it.
  local below, upto = 0, 0
  for index, stop in ipairs(stops) do
    if stop < row then below = index end
    if stop <= row then upto = index end
  end
  if motion == "first" or motion == "last" then
    local index = count > 0 and math.min(count, total) or (motion == "first" and 1 or total)
    return stops[index]
  end
  local steps = math.max(count, 1)
  if motion == "half_down" or motion == "half_up" then steps = steps * math.max(1, math.floor(page / 2)) end
  if motion == "page_down" or motion == "page_up" then steps = steps * math.max(1, page) end
  if motion == "next" or motion == "half_down" or motion == "page_down" then
    return upto < total and stops[math.min(total, upto + steps)] or (upto > 0 and row or stops[1])
  end
  local from = blocks and upto or below + 1
  if from <= 1 then return row end
  return stops[math.max(1, from - steps)]
end

--- `count` rows from `first`, as the stops of a list.
--- @param first integer
--- @param count integer
--- @return integer[]
function M.span(first, count)
  local stops = {}
  for index = 1, count do stops[index] = first + index - 1 end
  return stops
end

local function go(spec, motion)
  local window = spec.window and spec.window() or vim.api.nvim_get_current_win()
  if not window or not vim.api.nvim_win_is_valid(window) then return end
  local lines = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(window))
  local row = vim.api.nvim_win_get_cursor(window)[1]
  local page = vim.api.nvim_win_get_height(window)
  local stops = spec.stops and spec.stops()
  if not stops then
    stops = {}
    for index = 1, lines do stops[index] = index end
  end
  local target = M.target(stops, row, motion, vim.v.count, page, spec.blocks)
  pcall(vim.api.nvim_win_set_cursor, window, { math.max(1, math.min(target, lines)), 0 })
  -- The heading over the first row is part of the top of the list.
  if motion == "first" and target < page then
    vim.api.nvim_win_call(window, function() vim.fn.winrestview({ topline = 1 }) end)
  end
  if spec.moved then spec.moved() end
end

--- `lhs` as the bytes it is typed as, so two spellings of a key are one.
local function bytes(lhs) return vim.keycode(lhs) end

local function clashes(lhs, taken)
  local own = bytes(lhs)
  for _, other in ipairs(taken) do
    if own:sub(1, #other) == other or other:sub(1, #own) == own then return true end
  end
  return false
end

--- The keys for a list, as `ui.window` takes them. opts:
---   stops()      the rows the cursor may be on, lowest first; every row
---   window()     the list's window; the current one
---   moved()      after each move
---   tab(step)    to the next tab (1) or the one before (-1)
---   scroll(dir)  the preview, down (1) or up (-1)
---   hints        { tab, scroll }: what a footer calls those two
---   typing       letters are typed here, so none is a motion
---   blocks       a stop is the first row of an entry of several
---   taken        the list's own keys (lhs → anything), which win
---   letters      `false` leaves the letters to the list's buffer
--- @param opts table
--- @return table<string, function|table>
function M.keys(opts)
  local taken = {}
  for lhs in pairs(opts.taken or {}) do taken[#taken + 1] = bytes(lhs) end
  local hints = opts.hints or {}
  local hinted = { tab_next = hints.tab, scroll_down = hints.scroll }
  local keys = {}
  for motion, list in pairs(opts.typing and M.TYPING or M.KEYS) do
    local act
    if motion == "tab_next" or motion == "tab_prev" then
      act = opts.tab and function() opts.tab(motion == "tab_next" and 1 or -1) end
    elseif motion == "scroll_down" or motion == "scroll_up" then
      act = opts.scroll and function() opts.scroll(motion == "scroll_down" and 1 or -1) end
    else
      act = function() go(opts, motion) end
    end
    local named = hinted[motion]
    for _, lhs in ipairs(act and list or {}) do
      local wanted = opts.letters ~= false or lhs:find("^<") ~= nil
      if wanted and not clashes(lhs, taken) then
        keys[lhs] = named and { act, named } or act
        named = nil
      end
    end
  end
  return keys
end

--- Bind them in `buffer`, for a list that is not a `ui.window` panel.
--- @param buffer integer
--- @param opts table  as `M.keys`
--- @return string[] lhs  what was bound
function M.bind(buffer, opts)
  local bound = {}
  for lhs, action in pairs(M.keys(opts)) do
    local act = type(action) == "table" and action[1] or action
    vim.keymap.set("n", lhs, function() act() end, { buffer = buffer, nowait = true, silent = true, desc = "Move" })
    bound[#bound + 1] = lhs
  end
  return bound
end

return M
