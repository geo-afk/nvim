--- The pieces of a three-window panel with tabs: a list on the left, a
--- preview beside it that follows the cursor, a bar of keys under both, and
--- per-tab keys that change with the tab. The git panel and the Docker panel
--- are both one.
local geometry = require("ported.ui.geometry")

local M = {}

--- Three rectangles — the list, the preview, the keys bar — each the content
--- area, the float's border drawn outside it.
--- @param list_share number  the list's share of the width
--- @param bar_height integer
--- @return { list: table, preview: table, bar: table }
function M.layout(list_share, bar_height)
  local screen = geometry.screen()
  local outer = geometry.center_in(geometry.scale(screen, 0.94, 0.88), screen)
  local height = math.max(6, outer.height - 2 - bar_height)
  local list_width = math.max(30, math.floor((outer.width - 4) * list_share))
  local preview_width = math.max(20, outer.width - 4 - list_width)
  return {
    list = geometry.rect(outer.col, outer.row, list_width, height),
    preview = geometry.rect(outer.col + list_width + 2, outer.row, preview_width, height),
    bar = geometry.rect(outer.col, outer.row + height + 2, outer.width, bar_height),
  }
end

--- Bind `keys` (`{ lhs = { fn, desc } }`, or `{ lhs = fn }` for a key the
--- hint bar leaves out) in the list's buffer in place of the last tab's,
--- recording them on `p` as `bound` and `tab_keys`.
--- @param p { list: { buffer: integer }, bound: string[]|nil, tab_keys: table|nil }
--- @param keys table
function M.bind(p, keys)
  local buffer = p.list.buffer
  for _, lhs in ipairs(p.bound or {}) do pcall(vim.keymap.del, "n", lhs, { buffer = buffer }) end
  local bound = {}
  for lhs, action in pairs(keys or {}) do
    local fn, desc = action, nil
    if type(action) == "table" then fn, desc = action[1], action[2] end
    vim.keymap.set("n", lhs, fn, { buffer = buffer, nowait = true, silent = true, desc = desc })
    bound[#bound + 1] = lhs
  end
  p.bound, p.tab_keys = bound, keys or {}
end

--- The tab `step` along from `current`, round the end. Pure.
--- @param tabs string[]
--- @param current string
--- @param step integer
--- @return string
function M.next_tab(tabs, current, step)
  local at = 1
  for index, tab in ipairs(tabs) do
    if tab == current then at = index end
  end
  return tabs[(at - 1 + step) % #tabs + 1]
end

--- The row of tab names that opens a tabbed panel's list, `active` drawn as
--- the open one (`UiTabActive`: bold and underlined as well as coloured, so
--- it reads without colour). Pure.
--- @param tabs string[]
--- @param active string
--- @return table row
function M.tab_strip(tabs, active)
  local row = { { " " } }
  for index, tab in ipairs(tabs) do
    if index > 1 then row[#row + 1] = { "  " } end
    row[#row + 1] = { tab, tab == active and "UiTabActive" or "UiMuted" }
  end
  return require("ported.ui.canvas").row(row)
end

--- Run `fn` once `ms` have passed with no further call: the timer is made on
--- the first call and handed back to be passed in again.
--- @param timer uv.uv_timer_t|nil
--- @param ms integer
--- @param fn function
--- @return uv.uv_timer_t
function M.debounce(timer, ms, fn)
  timer = timer or assert(vim.uv.new_timer())
  timer:stop()
  timer:start(ms, 0, vim.schedule_wrap(fn))
  return timer
end

--- `/`: set the panel's filter to `value`, or ask for it. An empty answer
--- shows everything again. `panel_of()` is asked again when the answer
--- comes, since the panel may have closed while the question was open.
--- @param panel_of fun(): table|nil
--- @param value string|nil
--- @param render fun()
function M.filter(panel_of, value, render)
  local p = panel_of()
  if not p then return end
  local function with(v)
    local now = panel_of()
    if v == nil or not now then return end
    now.state.filter = vim.trim(v) ~= "" and vim.trim(v) or nil
    now.fresh_tab = true
    render()
  end
  if value then return with(value) end
  require("ported.ui.prompt").open({ prompt = "filter", default = p.state.filter or "" }, with)
end

--- The keys every tabbed panel shares: from item to item over headings and
--- gaps, `<Tab>` between tabs, `J`/`K` in the preview. Bound with the panel's
--- own, so the keys bar shows the named ones.
--- @param panel_of fun(): table|nil
--- @param opts { cycle: fun(step: integer), scroll: nil|fun(keys: string), preview: string|nil, tab_keys: table|nil, taken: table|nil }
--- @return table keys
function M.keys(panel_of, opts)
  local taken = vim.tbl_extend("force", {}, opts.taken or {})
  for _, keys in pairs(opts.tab_keys or {}) do
    for lhs in pairs(keys) do taken[lhs] = true end
  end
  return require("ported.ui.navigate").keys({
    window = function()
      local p = panel_of()
      return p and p.list.window
    end,
    stops = function()
      local p = panel_of()
      local rows = vim.tbl_keys(p and p.items or {})
      table.sort(rows)
      return rows
    end,
    tab = opts.cycle,
    scroll = opts.scroll and function(way) opts.scroll(way > 0 and "<C-d>" or "<C-u>") end or nil,
    hints = { tab = "next tab", scroll = opts.preview },
    taken = taken,
  })
end

--- A tabbed panel's list: the `head` rows, then the open tab's rows from
--- `body(state, width, rows, items)` (which records `items[row] = item`),
--- every row fitted to `width`. Pure.
--- @param head table[]
--- @param body fun(state: table, width: integer, rows: table[], items: table)
--- @param state table
--- @param width integer
--- @return table[] rows
--- @return table<integer, table> items
function M.list_rows(head, body, state, width)
  local items = {}
  body(state, width, head, items)
  local fitted = {}
  for index, row in ipairs(head) do fitted[index] = require("ported.ui.canvas").fit(row, width) end
  return fitted, items
end

--- `true`, having warned, when a plan refused (`{ refused = reason }`).
--- @param planned any
--- @param notify fun(message: string, level: integer)
--- @return boolean
function M.refused(planned, notify)
  if type(planned) == "table" and planned.refused then
    notify(planned.refused, vim.log.levels.WARN)
    return true
  end
  return false
end

local function valid(handle) return handle and vim.api.nvim_win_is_valid(handle.window) end

--- What every tabbed panel did the same way — and each wrote for itself,
--- four times, until the copies drifted. The panel itself stays the
--- caller's (a module local that live updates carry over), asked for
--- through `spec.panel()`; this holds no state.
---
--- `spec.view` is the panel's view: `TABS`, `rows(state, width, ...)` →
--- rows, items (row → item), `first(items)`. `spec.rows(p)` replaces the
--- call to `view.rows` when it needs more arguments. `spec.keys[tab]` are a
--- tab's keys (`spec.keys_of(tab)` when tabs share them); `identity(item)`
--- names an item across a redraw; `preview()` draws the item under the
--- cursor; `augroup` is deleted on close. `spec.title` draws `p.title`;
--- `spec.shown(tab)` runs after a tab is opened.
--- @param spec table
--- @return table controller
function M.controller(spec)
  local c = {}
  local view = spec.view
  local function window() return require("ported.ui.window") end
  local function rows_of(p)
    if spec.rows then return spec.rows(p) end
    return view.rows(p.state, p.rects.list.width)
  end

  --- The list's cursor row, or nil with no panel.
  function c.cursor_row()
    local p = spec.panel()
    if not (p and valid(p.list)) then return nil end
    return vim.api.nvim_win_get_cursor(p.list.window)[1]
  end

  --- The item under the cursor, or nil on a heading.
  function c.selected()
    local p, row = spec.panel(), c.cursor_row()
    return (p and row) and p.items[row] or nil
  end

  --- The keys bar's rows: the tab's keys, then the panel's.
  function c.bar_rows(p, width)
    return window().hint_rows(vim.tbl_extend("force", {}, p.tab_keys or {}, p.global_hints or {}), width)
  end

  --- Draw the list from the state, the cursor kept on the item it was on (a
  --- tab just opened starts on its first item). `opts.quiet` skips the
  --- preview unless the item under the cursor changed.
  function c.render(opts)
    local p = spec.panel()
    if not (p and valid(p.list)) then return end
    local keep = spec.identity(c.selected())
    local was = keep
    local rows, items = rows_of(p)
    p.items = items
    window().update(p.list, rows, spec.title and { title = p.title } or nil)
    local target
    if p.fresh_tab then
      p.fresh_tab, keep = nil, nil
      target = view.first(items)
    end
    if keep then
      for row, item in pairs(items) do
        if spec.identity(item) == keep then target = row end
      end
    end
    if not target then
      local row = c.cursor_row() or 1
      target = items[row] and row or view.first(items) or math.min(row, #rows)
    end
    -- Asked of the item, not the row: the repaint has already clamped a
    -- cursor below a shorter list, so its row says nothing moved.
    local moved = spec.identity(items[math.max(1, target)]) ~= was
    pcall(vim.api.nvim_win_set_cursor, p.list.window, { math.max(1, target), 0 })
    if valid(p.bar) then window().update(p.bar, c.bar_rows(p, p.rects.bar.width)) end
    if not (opts and opts.quiet) or moved then spec.preview() end
  end

  local function keys_of(tab)
    if spec.keys_of then return spec.keys_of(tab) end
    return spec.keys[tab]
  end

  --- Bind the open tab's keys in place of the last tab's.
  function c.bind_tab()
    local p = spec.panel()
    if not (p and valid(p.list)) then return end
    M.bind(p, keys_of(p.state.tab))
  end

  --- Open tab `name`: its keys, its list from the first item.
  function c.tab(name)
    local p = spec.panel()
    if not p or not vim.tbl_contains(view.TABS, name) then return end
    p.state.tab = name
    p.fresh_tab = true
    c.bind_tab()
    c.render()
    if spec.shown then spec.shown(name) end
  end

  --- The tab `step` along, round the end.
  function c.cycle(step)
    local p = spec.panel()
    if p then c.tab(M.next_tab(view.TABS, p.state.tab or view.TABS[1], step)) end
  end

  --- `/`: see `M.filter`.
  function c.filter(text) M.filter(spec.panel, text, c.render) end

  --- `J`/`K`: see `M.scroll`.
  function c.scroll(keys) M.scroll(spec.panel(), keys) end

  --- Shut `closing`'s windows and group, and stop the `...` timers (the
  --- preview's: one firing after the close drew into nothing). The caller
  --- has already let go of its panel.
  --- @param closing table
  function c.close(closing, ...)
    for index = 1, select("#", ...) do
      local timer = select(index, ...)
      if timer then timer:stop() end
    end
    pcall(vim.api.nvim_del_augroup_by_name, spec.augroup)
    for _, handle in ipairs({ closing.preview, closing.bar, closing.list }) do
      if valid(handle) then pcall(vim.api.nvim_win_close, handle.window, true) end
    end
  end

  return c
end

--- `J`/`K`: scroll the preview by `keys` (`<C-d>`, `<C-u>`) without
--- leaving the list.
--- @param p { preview: { window: integer } }|nil
--- @param keys string
function M.scroll(p, keys)
  if not (p and p.preview and vim.api.nvim_win_is_valid(p.preview.window)) then return end
  vim.api.nvim_win_call(p.preview.window, function()
    vim.cmd(("normal! %s"):format(vim.api.nvim_replace_termcodes(keys, true, false, true)))
  end)
end

--- Ask `question` with `yes` and "cancel" as the answers; `go()` on `yes`.
--- `opts.confirmed` is a command or a spec that has already asked.
--- @param question string
--- @param yes string
--- @param go fun()
--- @param opts { confirmed: boolean|nil }|nil
function M.confirm(question, yes, go, opts)
  if opts and opts.confirmed then return go() end
  require("ported.ui.prompt").select({ yes, "cancel" }, { prompt = question }, function(choice)
    if choice == yes then go() end
  end)
end

return M
