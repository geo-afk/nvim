--- The impure boundary: turn a rendered canvas into a real window.
---
--- Everything above this file is data. This is the only place that creates
--- buffers, opens windows and sets extmarks, which keeps the interesting parts
--- testable and leaves one small, boring module holding the editor state.
-- Every panel wears the `Ui*` groups, so they exist before the first one opens.
require('ui.highlights')
local canvas = require('ui.canvas')
local chrome = require('ui.chrome')
local geometry = require('ui.geometry')
local glyphs = require('ui.glyphs')
local layers = require('ui.layers')
local navigate = require('ui.navigate')
local text = require('ui.text')

local M = {}

local namespace = vim.api.nvim_create_namespace('UiCanvas')

--- Every window this module has open, keyed by window id, so a caller can ask
--- what is on screen without tracking handles itself.
local open_windows = {}

-- ---------------------------------------------------------------------------
-- Pastes
-- ---------------------------------------------------------------------------

--- The buffers that read typing themselves, and what a paste into each does.
--- Such a buffer is unmodifiable and its keys are mappings, so a terminal's
--- bracketed paste — which arrives as `nvim_paste`, not as keys — would go to
--- `nvim_put` and stop at E21.
local pasters = {}
--- A streamed paste's text so far: it is handed over once, when it ends.
local pending = nil

--- `vim.paste` for every buffer: one that asked for pastes gets the text,
--- whole; any other gets what it always got. Wrapped once, however many
--- times this module is loaded (`:LiveUpdate` reloads it).
local function install_paste()
  if rawget(vim, '_ui_paste_original') then return end
  local original = vim.paste
  vim._ui_paste_original = original
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.paste = function(lines, phase)
    local handler = require('ui.window')._paster(vim.api.nvim_get_current_buf())
    if not handler then
      pending = nil
      return vim._ui_paste_original(lines, phase)
    end
    local chunk = table.concat(lines, '\n')
    if phase == -1 then
      handler(chunk)
    elseif phase == 1 then
      pending = chunk
    else
      pending = (pending or '') .. chunk
      if phase == 3 then
        local text = pending
        pending = nil
        handler(text)
      end
    end
    return true
  end
end

--- @param buffer integer
--- @return fun(text: string)|nil
function M._paster(buffer) return pasters[buffer] end

--- Send pastes into `buffer` to `handler(text)` instead of the buffer; nil
--- gives them back. Forgotten when the buffer goes.
--- @param buffer integer
--- @param handler fun(text: string)|nil
function M.on_paste(buffer, handler)
  install_paste()
  if handler and not pasters[buffer] then
    vim.api.nvim_create_autocmd('BufWipeout', {
      buffer = buffer, once = true,
      callback = function() pasters[buffer] = nil end,
    })
  end
  pasters[buffer] = handler
end

local typed_namespace = vim.api.nvim_create_namespace('UiTyped')

--- Hand `buffer`'s pastes handler the characters no key is mapped to: an
--- accent, a CJK character, whatever an input method commits. The mappings a
--- typing panel binds are the ASCII ones, and normal mode threw the rest away.
--- Watches keys only while such a panel exists.
local function read_unmapped()
  vim.on_key(function(_, typed)
    if next(pasters) == nil then
      -- Later, and answering nothing: what this returns is taken as what to do
      -- with the key, and anything but nil or '' is an error that loses it.
      vim.schedule(function()
        if next(pasters) == nil then vim.on_key(nil, typed_namespace) end
      end)
      return
    end
    if not typed or not typed:find('^[\194-\244][\128-\191]') then return end
    local handler = pasters[vim.api.nvim_get_current_buf()]
    if not handler or vim.api.nvim_get_mode().mode ~= 'n' then return end
    handler(typed)
    return ''
  end, typed_namespace)
end

-- ---------------------------------------------------------------------------
-- Buffers
-- ---------------------------------------------------------------------------

--- A throwaway buffer that will never be written, listed or swapped.
function M.scratch(name, filetype)
  local buffer = vim.api.nvim_create_buf(false, true)
  vim.bo[buffer].buftype = 'nofile'
  vim.bo[buffer].bufhidden = 'wipe'
  vim.bo[buffer].swapfile = false
  vim.bo[buffer].undolevels = -1
  if filetype then vim.bo[buffer].filetype = filetype end
  if name then pcall(vim.api.nvim_buf_set_name, buffer, name) end
  return buffer
end

--- Write a rendered canvas into a buffer, replacing whatever was there.
--- The buffer is left unmodifiable: these are views, not documents.
function M.paint(buffer, rendered)
  if not vim.api.nvim_buf_is_valid(buffer) then return end
  vim.bo[buffer].modifiable = true
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, rendered.lines)
  vim.api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)

  for _, mark in ipairs(rendered.marks) do
    -- A mark whose byte range has drifted past the end of its line would throw
    -- and take the whole panel down with it; clamping keeps a rendering bug
    -- cosmetic instead of fatal.
    local line = rendered.lines[mark.row + 1]
    if line then
      pcall(vim.api.nvim_buf_set_extmark, buffer, namespace, mark.row, math.min(mark.start_col, #line), {
        end_col = math.min(mark.end_col, #line),
        hl_group = mark.group,
      })
    end
  end

  vim.bo[buffer].modifiable = false
  vim.bo[buffer].modified = false
end

--- Replace one painted row, leaving every other line and mark as it is.
---
--- For the row that changes on a timer. Painting is the whole buffer and
--- every highlight in it, which is right when the content changed and is
--- five thousand lines of work to turn a spinner.
--- @param handle table  as `M.panel` returns
--- @param index number  the row, counted from zero
--- @param row table  a canvas row
--- @return boolean  whether there was such a row to replace
function M.patch(handle, index, row)
  if not handle or not vim.api.nvim_buf_is_valid(handle.buffer) then return false end
  local buffer = handle.buffer
  if index < 0 or index >= vim.api.nvim_buf_line_count(buffer) then return false end

  local rendered = canvas.render({ row })
  local line = rendered.lines[1]
  vim.bo[buffer].modifiable = true
  vim.api.nvim_buf_clear_namespace(buffer, namespace, index, index + 1)
  vim.api.nvim_buf_set_lines(buffer, index, index + 1, false, { line })
  for _, mark in ipairs(rendered.marks) do
    pcall(vim.api.nvim_buf_set_extmark, buffer, namespace, index, math.min(mark.start_col, #line), {
      end_col = math.min(mark.end_col, #line),
      hl_group = mark.group,
    })
  end
  vim.bo[buffer].modifiable = false
  vim.bo[buffer].modified = false

  if handle.rows then handle.rows[index + 1] = row end
  return true
end

-- ---------------------------------------------------------------------------
-- Windows
-- ---------------------------------------------------------------------------

-- The chrome is ui.chrome's, and stays reachable from here: a panel asks the
-- module it opens windows with how to label them.
M.hints = chrome.hints
M.hint_rows = chrome.hint_rows
M.title_chunks = chrome.title_chunks
M.hint_chunks = chrome.hint_chunks

--- How a panel moves when its share of the screen changes. See `M.place`.
---
--- The least first, because it is the one that decides whether anything is
--- animated at all: two cells, so a panel re-placed at the same size by a
--- cell of rounding does not slide. 110 ms is the trail's length rather than
--- the scroll's — a panel moving is something the reader did not ask for, so
--- it has to be over before it becomes a thing being waited for — and the
--- ease-out is the same one everything else here moves on.
M.SLIDE_LEAST = 2
M.SLIDE_DURATION = 110
M.SLIDE_CURVE = 'out_cubic'

--- A float's colours, as `'winhighlight'`.
---
--- A float with a cursor line draws it in `UiSelected`. The theme's
--- `CursorLine` is solved against the editor's background, and on a panel it
--- came to 1.01:1 on every preset: every picker, the runner, the git panel,
--- the messages and the keys lists showed no row as the one selected. The
--- file tree and the outline already mapped it by hand; this is that, for
--- every panel.
--- @param cursorline boolean|nil
--- @return string
function M.float_highlight(cursorline)
  local groups = 'Normal:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle,FloatFooter:UiMuted'
  if cursorline then groups = groups .. ',CursorLine:UiSelected' end
  return groups
end

--- `nvim_open_win`, for a feature that lays its windows out itself (the
--- terminal panel, the explorer's popups, the command line).
--- @param buffer integer
--- @param enter boolean
--- @param config table
--- @return integer window
function M.open_raw(buffer, enter, config)
  return vim.api.nvim_open_win(buffer, enter, config)
end

--- Open a floating window over `rect`.
--- `opts.layer` is a name in ui.layers.
--- opts: { title, border, focusable, enter, layer, winhighlight, cursorline }
function M.float(buffer, rect, opts)
  opts = opts or {}
  rect = geometry.clamp(rect, geometry.screen())

  local window = vim.api.nvim_open_win(buffer, opts.enter ~= false, {
    relative = 'editor',
    col = rect.col,
    row = rect.row,
    width = math.max(1, rect.width),
    height = math.max(1, rect.height),
    style = 'minimal',
    -- The vocabulary's border rather than a literal: box characters at the
    -- ascii tier were a box nobody could draw, and read aloud they were
    -- spoken as "box drawings" all the way round.
    border = opts.border or glyphs.border(),
    -- Fitted here, where the width is known: Neovim cuts chrome wider than
    -- its window from the left, which loses a name's start and a footer's
    -- first key.
    title = chrome.fit_chunks(M.title_chunks(opts.title), math.max(1, rect.width)),
    title_pos = opts.title and (opts.title_pos or 'center') or nil,
    footer = opts.footer and M.hint_chunks(chrome.fit_hints(opts.footer, math.max(1, rect.width))) or nil,
    footer_pos = opts.footer and (opts.footer_pos or 'right') or nil,
    focusable = opts.focusable ~= false,
    zindex = layers.of(opts.layer, vim.api.nvim_win_get_config(0).zindex),
    noautocmd = true,
  })

  M.options(window, {
    winhighlight = opts.winhighlight or M.float_highlight(opts.cursorline),
  })
  M.options(window, {
    wrap = opts.wrap or false,
    cursorline = opts.cursorline or false,
    signcolumn = 'no',
  })
  return window
end

--- Make `window` the current one. Safe on a window that has been closed, so a
--- caller does not have to re-check between deciding to focus and focusing.
function M.focus(window)
  if window and vim.api.nvim_win_is_valid(window) then
    pcall(vim.api.nvim_set_current_win, window)
  end
end

--- True when `window`'s cursor sits on the last line of its buffer.
---
--- This is the "am I still following the output" test: a panel whose content
--- is replaced as a job runs should keep the newest line in view, but only
--- while the reader has not scrolled back to look at something.
function M.at_end(window)
  if not window or not vim.api.nvim_win_is_valid(window) then return false end
  local buffer = vim.api.nvim_win_get_buf(window)
  return vim.api.nvim_win_get_cursor(window)[1] >= vim.api.nvim_buf_line_count(buffer)
end

--- Put the cursor on the last line of `window`'s buffer.
function M.to_end(window)
  if not window or not vim.api.nvim_win_is_valid(window) then return end
  local buffer = vim.api.nvim_win_get_buf(window)
  pcall(vim.api.nvim_win_set_cursor, window, { vim.api.nvim_buf_line_count(buffer), 0 })
end

--- Close a window and forget it. Safe to call twice.
function M.close(window)
  if window and vim.api.nvim_win_is_valid(window) then
    pcall(vim.api.nvim_win_close, window, true)
  end
  open_windows[window] = nil
end

--- Bind the usual dismissal keys, plus any extra ones, to a panel's buffer.
--- `keys` maps a key to a function receiving the handle.
---
--- `dismiss = false` leaves `q` alone. A panel that reads typing — a picker
--- with a live query — needs every printable key to mean the letter on it,
--- and a `q` that closed the window mid-word would make half the alphabet
--- unusable. Escape still closes: it is not a letter.
function M.bind(handle, keys, opts)
  opts = opts or {}
  local function map(lhs, callback, desc)
    vim.keymap.set('n', lhs, function() callback(handle) end,
      { buffer = handle.buffer, nowait = true, silent = true, desc = desc })
  end
  -- The movement keys come and go with the panel's own: a search typed into
  -- it binds `dismiss = false`, and a `gg` left bound would move instead of
  -- being typed.
  for _, lhs in ipairs(handle.moving or {}) do pcall(vim.keymap.del, 'n', lhs, { buffer = handle.buffer }) end
  handle.moving = nil
  if opts.dismiss ~= false and handle.navigate then
    handle.moving = navigate.bind(handle.buffer, vim.tbl_extend('force', handle.navigate, {
      window = function() return handle.window end,
      taken = keys,
    }))
  end
  if opts.dismiss ~= false then
    map('q', function(h) M.close(h.window) end, 'Close panel')
  end
  map('<Esc>', function(h) M.close(h.window) end, 'Close panel')
  map('<C-c>', function(h) M.close(h.window) end, 'Close panel')
  for lhs, action in pairs(keys or {}) do
    if type(action) == 'table' then
      map(lhs, action[1], action[2])
    else
      map(lhs, action, 'Panel action')
    end
  end
end

-- ---------------------------------------------------------------------------
-- Panels
-- ---------------------------------------------------------------------------

--- Size a panel to its content, within the bounds and the caller's maximums.
---
--- `width` and `height` are fractions of the screen and mean *exactly* that
--- fraction: the size a panel sharing a band with another one has to be,
--- whatever it holds. `max_width` and `max_height` are ceilings on the
--- content size, and `min_width` a floor under it — which is what a panel
--- that is the only thing on the screen wants: as tall as what it lists
--- until that would take over the screen, and no narrower than its columns
--- need.
---
--- The difference is not hypothetical. Three callers wanted the second and
--- only the first existed, so each grew its own: `dep_size` and `complexity`
--- held the same thirty-one lines of `math.min(#lines, 0.7 * screen.height)`
--- and a `MIN_WIDTH` floor, and `increment` asked for `height = 0.7` and got
--- a two-thirds-empty float for a ten-line table.
local function size_for(rendered, opts, bounds)
  local width = rendered.width
  local height = rendered.height
  if opts.width then
    width = geometry.scale(bounds, opts.width, 1).width
  end
  if opts.height then
    height = geometry.scale(bounds, 1, opts.height).height
  end
  if opts.max_width then
    width = math.min(width, geometry.scale(bounds, opts.max_width, 1).width)
  end
  if opts.max_height then
    height = math.min(height, geometry.scale(bounds, 1, opts.max_height).height)
  end
  if opts.min_width then
    width = math.max(width, opts.min_width)
  end
  -- The border carries the title and the footer; a panel narrower than
  -- either cuts its own name or its key hints in half.
  local function chrome(s) return type(s) == 'string' and text.width(s) or 0 end
  width = math.max(width, chrome(opts.title), chrome(opts.footer))
  -- Leave room for the border the float itself draws.
  return geometry.rect(0, 0,
    math.min(width, bounds.width - 4),
    math.min(height, bounds.height - 4))
end

--- Where a panel sized to its content goes: with its corner at `opts.at`
--- ({ row, col }, as a menu opens at the pointer) and moved to stay on the
--- screen, or against the edges `opts.anchor` names, or in the middle.
local function fitted(rendered, opts, bounds)
  local box = size_for(rendered, opts, bounds)
  if not opts.at then return geometry.anchor(box, bounds, opts.anchor or geometry.NONE) end
  -- The border is drawn outside the box, so it is counted here.
  local outer = geometry.clamp(geometry.rect(opts.at.col, opts.at.row, box.width + 2, box.height + 2), bounds)
  return geometry.rect(outer.col, outer.row, box.width, box.height)
end

--- The window a jump out of a panel should land in: the first one that is
--- not floating and can be given a buffer.
---
--- Closing the panel makes *some* window current, and which one is not this
--- function's to assume. If it is another panel, pushing a file into it both
--- loses that panel's content and wipes the buffer holding it, because a
--- scratch panel's buffer is wiped when it is hidden. Both summary panels
--- did exactly that, and it took leaving two panels open in a specification
--- to see it — with one panel on the screen the window underneath is the
--- editor's own, which is the case anyone would try by hand.
---
--- Nor one fixed to its buffer ('winfixbuf'), which is what the file tree
--- is: with the cursor in it, a buffer given to "the current window" was
--- E1513 — `:Dashboard` failed outright.
local function editor_window()
  local function takes_a_buffer(candidate)
    return vim.api.nvim_win_get_config(candidate).relative == ''
      and not vim.wo[candidate].winfixbuf
  end
  local current = vim.api.nvim_get_current_win()
  if takes_a_buffer(current) then return current end
  for _, candidate in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if takes_a_buffer(candidate) then return candidate end
  end
  for _, candidate in ipairs(vim.api.nvim_list_wins()) do
    if takes_a_buffer(candidate) then return candidate end
  end
  return current
end
M.editor_window = editor_window

--- Put the cursor in `editor_window()` and answer it: the step before any
--- `:edit` or buffer swap that starts from wherever the cursor happens to be,
--- which may be the file tree.
function M.focus_editor()
  local target = editor_window()
  if target ~= vim.api.nvim_get_current_win() then vim.api.nvim_set_current_win(target) end
  return target
end

--- The <CR> that takes you to the line a row is about: close the panel, show
--- the file it was measured from, put the cursor on the line.
---
--- `rows` must be in the order the lines were rendered in, and
--- `header_lines` is how many lines come before the first of them, so a
--- cursor row maps back to a result. A cursor on the header points at
--- nothing and does nothing.
--- @param opts { rows:table[], buffer:number, header_lines:number, hint:string }
--- @return table  a binding in ui.window.bind's shape
function M.jump_to_line(opts)
  return { function()
    local row = vim.api.nvim_win_get_cursor(0)[1]
    local entry = opts.rows[row - opts.header_lines]
    if entry then M.jump_to(opts.buffer, entry.lnum) end
  end, opts.hint }
end

--- Close the panel the cursor is in and put the cursor on `lnum` of `buffer`
--- in the editor: where a results panel's row, chosen from the whole list or
--- from a search of it, goes.
function M.jump_to(buffer, lnum)
  if not vim.api.nvim_buf_is_valid(buffer) then return end
  M.close(vim.api.nvim_get_current_win())
  vim.api.nvim_set_current_win(editor_window())
  vim.api.nvim_set_current_buf(buffer)
  -- The file may have been edited since it was measured, so the line this
  -- row was about may no longer exist; the last line is the nearest honest
  -- answer and does not raise.
  local last = vim.api.nvim_buf_line_count(buffer)
  vim.api.nvim_win_set_cursor(0, { math.min(lnum, last), 0 })
end

--- Open `path` at `lnum` and the 1-based byte `col`, from a list of found
--- places: a mark in the jump list first (so <C-o> comes back), the buffer
--- made current, then the cursor set in window 0 — window_manager's file
--- arrangement may move the file to another window as it opens — clamped,
--- since the file may have changed since the place was found.
--- @param path string
--- @param lnum integer
--- @param col integer|nil
function M.open_place(path, lnum, col)
  vim.cmd("normal! m'")
  local buffer = vim.fn.bufadd(path)
  vim.bo[buffer].buflisted = true
  vim.api.nvim_set_current_buf(buffer)
  local last = vim.api.nvim_buf_line_count(0)
  lnum = math.max(1, math.min(lnum, last))
  local text = vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ""
  vim.api.nvim_win_set_cursor(0, { lnum, math.max(0, math.min((col or 1) - 1, #text)) })
end

--- Build, open and paint a panel in one call.
---
--- `rows` is a list of canvas rows; everything else is placement. Returns a
--- handle with the buffer, the window and the rows it was built from, so a
--- caller can re-render without rebuilding the window.
function M.panel(rows, opts)
  opts = opts or {}
  -- A panel's keys are normal-mode mappings over an unmodifiable buffer.
  -- Opened while inserting, every key would stop at E21 instead.
  if opts.enter ~= false and vim.api.nvim_get_mode().mode:find('^[iRt]') then vim.cmd.stopinsert() end
  -- `footer = false` is a panel saying it lists its own keys somewhere better:
  -- a border holds one line, which is no use to a panel with eighteen keys.
  if opts.footer == nil then
    opts = vim.tbl_extend('force', opts, { footer = M.hints(opts.keys, { dismiss = opts.dismiss }) })
  end

  local rendered = canvas.render(rows)
  local bounds = geometry.screen()
  -- `rect` is a caller that has already decided where this goes, and ui.dock
  -- decides it for every surface of the development cycle. Sizing to the
  -- content is for a panel that is the only thing on the screen; a panel
  -- sharing a band with another one has to be the size of its share of it,
  -- whatever it holds.
  local placed = opts.rect
    and geometry.clamp(opts.rect, bounds)
    or fitted(rendered, opts, bounds)

  local buffer = M.scratch(opts.name, opts.filetype)
  M.paint(buffer, rendered)
  local window = M.float(buffer, placed, opts)

  local handle = { buffer = buffer, window = window, rows = rows, opts = opts }
  open_windows[window] = handle
  -- A cursor line is a selection, so it moves as every selection does.
  -- `navigate` says where it may stop, or `false` that the keys are in `keys`.
  if opts.navigate ~= false and (opts.navigate or opts.cursorline) then handle.navigate = opts.navigate or {} end
  M.bind(handle, opts.keys, { dismiss = opts.dismiss })
  -- `paste` is a panel that reads typing saying what a paste types.
  if opts.paste then
    M.on_paste(buffer, function(pasted) opts.paste(pasted, handle) end)
    read_unmapped()
  end

  if opts.on_close then
    vim.api.nvim_create_autocmd('WinClosed', {
      pattern = tostring(window),
      once = true,
      callback = function()
        open_windows[window] = nil
        opts.on_close(handle)
      end,
    })
  end
  return handle
end

--- Replace a panel's content in place, resizing it to fit.
---
--- `opts.title` re-titles the float as well, for a panel whose chrome carries
--- a detail that changes — where the runner is running, what a picker has
--- narrowed to. Left out, the title stays as it was.
---
--- `opts.animate` slides the panel to its new placement rather than putting
--- it there, and it is *off* by default — the opposite of `M.place`, where it
--- is on. The two defaults are not an inconsistency; they are the difference
--- between the two functions. A panel is re-placed by `M.place` when
--- something else on the screen moved it, which is rare and unasked for. It
--- is updated here on every keystroke a picker narrows by and every chunk of
--- output a build prints, and a panel that eased its way to a new height
--- four times a second would be a panel that is never the right size.
---
--- The one caller that asks for it is the runner re-dividing the dock, where
--- the output panel has to be *re-rendered* at its new width rather than
--- merely moved — how much of a compiler's line fits before it wraps is a
--- property of how wide the panel is — while the program's terminal beside
--- it goes through `M.place`. Without this the two halves of one band moved
--- in different ways.
function M.update(handle, rows, opts)
  if not handle or not vim.api.nvim_buf_is_valid(handle.buffer) then return end
  opts = opts or {}
  local rendered = canvas.render(rows)
  handle.rows = rows
  M.paint(handle.buffer, rendered)

  if opts.title then handle.opts = vim.tbl_extend('force', handle.opts or {}, { title = opts.title }) end

  if opts.rect then handle.opts = vim.tbl_extend('force', handle.opts or {}, { rect = opts.rect }) end

  if vim.api.nvim_win_is_valid(handle.window) then
    local bounds = geometry.screen()
    local settled = (handle.opts or {}).rect
    local placed = settled and geometry.clamp(settled, bounds)
      or geometry.clamp(fitted(rendered, handle.opts or {}, bounds), bounds)

    -- The title first and on its own, because the placement may be animated
    -- from here: a title set in the same call as the first frame of a slide
    -- would be set again by every frame after it.
    if opts.title then
      local chrome_only = vim.api.nvim_win_get_config(handle.window)
      chrome_only.title = chrome.fit_chunks(M.title_chunks(opts.title), math.max(1, placed.width))
      chrome_only.title_pos = (handle.opts or {}).title_pos or 'center'
      pcall(vim.api.nvim_win_set_config, handle.window, chrome_only)
    end

    M.place(handle, placed, { animate = opts.animate == true })
    -- `place` records where it put a panel, so a panel *moved* there is
    -- updated in place. A panel sized to its content was only re-fitted,
    -- and recording that pinned it: every update after the first kept the
    -- first one's size, and a narrowed picker kept the height of its list.
    if not settled then handle.opts.rect = nil end
  end
  return handle
end

--- Set window-local options on `window`, and only there.
---
--- `vim.wo[win].number = false` reads as "that window's number column", and
--- it is not: for a window-local option it behaves like `:set` rather than
--- `:setlocal`, so it also writes the value every *new* window starts from.
--- Opening one panel therefore left the *editor* with no line numbers, no
--- sign column and no whitespace marks — for the next tab page, and for
--- anything else built from the defaults — which is a panel reaching outside
--- its own window to change how files are drawn.
---
--- Measured on 0.12.5: `vim.wo[win].x = v` and `nvim_set_option_value(x, v,
--- { win = w })` both write the global slot; `scope = "local"`, `:setlocal`
--- and `vim.opt_local` do not. `ui_window_spec` holds the rule, because the
--- wrong spelling reads better than the right one and will be reached for
--- again.
---
--- `pcall` per option, so a name this Neovim does not have — `winfixbuf` is
--- the one here — is one option not set rather than a panel that fails to
--- open.
--- @param window integer
--- @param values table  option name -> value
function M.options(window, values)
  for name, value in pairs(values or {}) do
    pcall(vim.api.nvim_set_option_value, name, value, { scope = 'local', win = window })
  end
end

--- Move an open window to `rect`, leaving what is in it alone.
---
--- For a surface whose share of the screen has changed rather than whose
--- content has: the dock's other half opening or closing beside it, or a
--- notification above this one being dismissed.
---
--- Animated, and that is what `M.place` is *for* as against
--- `nvim_win_set_config`. A panel that jumps from one share of the screen to
--- another is a panel the eye has to find again — the same problem the
--- cursor's trail and the smooth scroll solve, in the same way. The two
--- cases it was written for are both ones where nobody asked for the move at
--- all: the dock re-dividing because a *different* surface opened, and the
--- notification stack closing up over a toast that expired on a timer. A
--- window appearing somewhere unasked is the one that most needs to show
--- where it came from.
---
--- `handle.opts.rect` is the destination from the first moment, not the frame
--- on screen. It is what the next `place` measures against and what
--- `M.update` re-places from, and a half-finished animation is not a
--- placement anybody should read.
---
--- `animate = false` for a caller that needs the window there *now*: a
--- `VimResized` handler re-placing every panel at once, where eight panels
--- sliding to their new shares is a second of the whole screen moving.
--- @param handle table  { window, opts }
--- @param rect table
--- @param opts? table  { animate }
function M.place(handle, rect, opts)
  if not handle or not rect then return end
  if not handle.window or not vim.api.nvim_win_is_valid(handle.window) then return end
  opts = opts or {}

  local window = handle.window
  local placed = geometry.clamp(rect, geometry.screen())
  local config = vim.api.nvim_win_get_config(window)
  -- Where it is now, as a rectangle: a float's own config, in the same
  -- coordinates `placed` is in.
  local from = config.relative ~= '' and geometry.rect(config.col, config.row, config.width, config.height) or nil

  local function put(destination)
    local settled = vim.api.nvim_win_get_config(window)
    settled.relative = 'editor'
    settled.col, settled.row = destination.col, destination.row
    settled.width, settled.height = math.max(1, destination.width), math.max(1, destination.height)
    pcall(vim.api.nvim_win_set_config, window, settled)
  end

  -- The destination, before a frame of it is drawn: see above.
  handle.opts = vim.tbl_extend('force', handle.opts or {}, { rect = placed })
  return put(placed)
end

--- Every panel this module currently has open.
function M.visible()
  local handles = {}
  for window, handle in pairs(open_windows) do
    if vim.api.nvim_win_is_valid(window) then handles[#handles + 1] = handle end
  end
  return handles
end

return M
