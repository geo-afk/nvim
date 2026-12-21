--- image/init.lua
--- Open a picture and see it: an image file's buffer shows the image, drawn
--- by the terminal, in every window that shows the buffer.
---
--- Pipeline:
---   BufReadCmd(*.png, *.jpg, …) → sniff (format, size, EXIF orientation)
---     → card (the buffer's text: what the picture is, in words)
---     → convert (anything but an upright PNG becomes one, cached)
---     → per window: view.layout (fit + placeholder text)
---         → nvim_ui_send(kitty transmit + virtual placement)
---         → a virt_lines mark, scoped to that window, of U+10EEEE cells
---
--- `nvim_ui_send` is the RPC route to the terminal: the TUI is a separate
--- process attached to this server over msgpack-RPC, and it writes what it is
--- sent to its terminal. `io.stdout` here is not that terminal. A UI attached
--- without a terminal (a GUI, `--headless`) never receives it, and the card
--- says why there is no picture.
---
--- Each window has its own image id and its own namespace, scoped to that
--- window (`nvim__ns_set`), because two windows of different sizes need two
--- placements and the buffer's text is shared. The cost is one transmission
--- per window, said in the README.
---
--- The pure work is in `sniff`, `fit`, `orient`, `kitty`, `placeholder`,
--- `ids`, `caps`, `card`, `view` and `blocks`; this file only gathers facts
--- and applies what those return.
---
--- A terminal that draws no kitty placeholders (Windows Terminal, tmux in
--- front of one) gets the picture in text instead (`image/blocks.lua`):
--- ffmpeg scales it to two pixels per cell, and the same `virt_lines` mark
--- holds U+2580 cells coloured with them. Nothing is sent to the terminal.
---
--- A terminal that draws sixel (Windows Terminal, foot, WezTerm, tmux with
--- sixel) gets it instead of text, when the cell size is known
--- (`image/sixel.lua`): the mark holds blank rows, and the sixel is painted
--- over them at their screen position after Neovim has drawn. It is pixels
--- over the grid, not text in it, so it is painted again whenever Neovim may
--- have drawn over it — a float closed, a window moved — and `:mode` first
--- wipes it when it moved or went (`repaint`). Not `redraw!`: that redraws
--- only the cells that changed, and blank under blank is not one of them.
local safe = require("ported.core.safe")
local viewer = require("ported.image.viewer")
local uf = require("ported.utils.file")

local M = {}

--- The extensions opened as images. `.tif`/`.heif` are spellings of the
--- formats `image.sniff` knows; content decides, the name only routes.
M.EXTENSIONS = { "png", "jpg", "jpeg", "gif", "bmp", "webp", "tif", "tiff", "heic", "heif", "avif" }

--- buf → { path, info, size, bytes, png, state, message, zoom }
local images = {}
--- win → { buf, id, ns, layout }
local views = {}
--- How many ids this editor has handed out.
local counter = 0
--- The terminal facts and protocol, found once and on `:ImageRedraw`.
local terminal = nil
--- The highlight groups made for image ids: group → colour.
local id_groups = {}
--- The highlight groups made for text pixels: group → { fg = c } | { bg = c }.
local px_groups = {}
--- Text pixels read by ffmpeg, newest last: { key, data }.
local pixel_cache = {}
--- Sixel pictures encoded, newest last: { key, sixel }.
local sixel_cache = {}
--- What the sixel views need: nil, "paint" (Neovim drew over some of them)
--- or "clear" (one moved or went: its old pixels are wiped by clearing the
--- screen, then every one is painted).
local repaint_pending = nil
local repaint_scheduled = false
--- Whether the screen has focus, and whether anything was sent to tmux
--- while it had not (see `send`).
local focus = { has = true, missed = false }
--- Other viewers drawing through this terminal (`pdf/`): name → { redraw, busy }.
--- `redraw` runs after the terminal is found again; `busy` says whether it
--- has anything on screen.
local listeners = {}

M._keep = { "images", "views", "counter", "terminal", "id_groups", "px_groups", "pixel_cache", "sixel_cache", "focus",
  "listeners" }

-- ---------------------------------------------------------------------------
-- The terminal
-- ---------------------------------------------------------------------------

local function tmux_facts()
  local pane = vim.env.TMUX_PANE
  local target = pane and { "-t", pane } or {}
  local display = vim.system(vim.list_extend({ "tmux", "display", "-p" },
    vim.list_extend(vim.deepcopy(target),
      { "#{client_termname}\t#{client_cell_width}\t#{client_cell_height}\t#{client_termfeatures}" })),
    { text = true }):wait(2000)
  local show = vim.system(vim.list_extend({ "tmux", "show", "-Apv" },
    vim.list_extend(vim.deepcopy(target), { "allow-passthrough" })), { text = true }):wait(2000)
  local term, cw, ch, features = (display.stdout or ""):match("^([^\t]*)\t(%d*)\t(%d*)\t?([^\n]*)")
  return {
    tmux_term = term,
    tmux_features = features,
    passthrough = vim.trim(show.stdout or ""),
    cell = tonumber(cw) and tonumber(ch) and { width = tonumber(cw), height = tonumber(ch) } or nil,
  }
end

--- `g:image_cell`, `{ width, height }` in pixels, when it is set.
local function configured_cell()
  local cell = vim.g.image_cell
  if type(cell) == "table" and tonumber(cell[1]) and tonumber(cell[2]) then
    return { width = tonumber(cell[1]), height = tonumber(cell[2]) }
  end
end

--- The terminal the screen is in, from this editor's environment: what
--- `image.caps` needs of it and the cell size, with $COLORTERM. A remote
--- editor has none of it in its own — it was started over `ssh -T` — so
--- home sends these on attach (lua/remote/session.lua).
--- @return table
function M.terminal_facts()
  local facts = {
    term = vim.env.TERM,
    term_program = vim.env.TERM_PROGRAM,
    colorterm = vim.env.COLORTERM,
    tmux = vim.env.TMUX ~= nil and vim.env.TMUX ~= "",
    wt_session = (vim.env.WT_SESSION or "") ~= "",
  }
  if facts.tmux and vim.fn.executable("tmux") == 1 then
    facts = vim.tbl_extend("force", facts, tmux_facts())
  end
  facts.cell = configured_cell() or facts.cell
  return facts
end

--- The facts `image.caps` decides from. The terminal's are
--- `g:image_terminal` when another editor named them (a remote editor's
--- home), this editor's own otherwise.
function M.facts()
  local ui_tty = false
  for _, ui in ipairs(vim.api.nvim_list_uis()) do
    if ui.stdout_tty then ui_tty = true end
  end
  local named = vim.g.image_terminal
  local facts = type(named) == "table" and vim.deepcopy(named)
    or (ui_tty and M.terminal_facts() or { term = vim.env.TERM, term_program = vim.env.TERM_PROGRAM })
  facts.ui_tty = ui_tty
  facts.cell = configured_cell() or facts.cell
  facts.termguicolors = vim.o.termguicolors
  facts.override = vim.g.image_protocol
  -- This editor's own, wherever the screen is: it is what reads the pixels.
  facts.ffmpeg = vim.fn.executable("ffmpeg") == 1
  return facts
end

local function detect()
  if not terminal then
    local facts = M.facts()
    local found = require("ported.image.caps").detect(facts)
    terminal = { protocol = found.protocol, reason = found.reason, cell = facts.cell, facts = facts }
  end
  return terminal
end

--- What the terminal can do, as `:ImageInfo` shows it.
function M.terminal()
  return detect()
end

local function send(commands)
  local t = detect()
  if t.protocol == "none" or t.protocol == "blocks" then return end
  local kitty = require("ported.image.kitty")
  local out = {}
  for index, command in ipairs(commands) do
    out[index] = t.protocol == "kitty-tmux" and kitty.tmux(command) or command
  end
  -- tmux's `allow-passthrough on` passes a command only while its pane is
  -- visible; one sent from a hidden pane is dropped, and coming back shows
  -- placeholders over nothing. Out of focus is as near as the editor can
  -- tell, so what is sent then is sent again when focus returns (`all`
  -- passes everything and needs nothing again).
  if t.protocol == "kitty-tmux" and not focus.has and (t.facts or {}).passthrough ~= "all" then
    focus.missed = true
  end
  vim.api.nvim_ui_send(table.concat(out))
end

-- ---------------------------------------------------------------------------
-- Highlights
-- ---------------------------------------------------------------------------

--- The group whose foreground names image `id`.
local function id_group(id)
  local group = ("ImageId%d"):format(id)
  if not id_groups[group] then
    id_groups[group] = require("ported.image.placeholder").colour(id)
    vim.api.nvim_set_hl(0, group, { fg = id_groups[group] })
  end
  return group
end

--- The group that paints `colour` as a text pixel's foreground or background.
local function px_group(colour, role)
  local group = require("ported.image.blocks").group(colour, role)
  if not px_groups[group] then
    px_groups[group] = { [role] = colour }
    vim.api.nvim_set_hl(0, group, px_groups[group])
  end
  return group
end

local function restore_id_groups()
  for group, colour in pairs(id_groups) do vim.api.nvim_set_hl(0, group, { fg = colour }) end
  for group, spec in pairs(px_groups) do vim.api.nvim_set_hl(0, group, spec) end
end

-- ---------------------------------------------------------------------------
-- The card
-- ---------------------------------------------------------------------------

local card_ns = vim.api.nvim_create_namespace("image.card")

local function paint(buf)
  local image = images[buf]
  if not (image and vim.api.nvim_buf_is_valid(buf)) then return end
  local t = detect()
  local rendered = require("ported.image.card").render({
    name = vim.fn.fnamemodify(image.path, ":t"),
    path = vim.fn.fnamemodify(image.path, ":~"),
    info = image.info,
    bytes = image.bytes,
    state = image.state,
    message = image.message,
    protocol = t.protocol,
    reason = t.reason,
    tool = image.tool,
  })
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, rendered.lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  vim.api.nvim_buf_clear_namespace(buf, card_ns, 0, -1)
  for _, mark in ipairs(rendered.marks) do
    vim.api.nvim_buf_set_extmark(buf, card_ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
end

-- ---------------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------------

--- Defined with the sixel views, below.
local repaint

local function remove(win)
  local view = views[win]
  if not view then return end
  if view.sixel then repaint("clear") end
  views[win] = nil
  if vim.api.nvim_buf_is_valid(view.buf) then vim.api.nvim_buf_clear_namespace(view.buf, view.ns, 0, -1) end
  -- A picture drawn in text has no id: there is nothing in the terminal to delete.
  if view.id then send({ require("ported.image.kitty").delete(view.id) }) end
end

local function transmit(view, png)
  local data = uf.bytes(png)
  if not data then return false end
  send(require("ported.image.kitty").transmit(view.id, vim.base64.encode(data)))
  return true
end

local function create(win, buf)
  counter = counter + 1
  local view = { buf = buf, id = require("ported.image.ids").make(vim.uv.os_getpid(), counter - 1), ns = viewer.ns("image", win) }
  local protocol = detect().protocol
  if protocol == "blocks" or protocol == "sixel" then
    view.id = nil -- nothing is placed in the terminal's image store
    view.sixel = protocol == "sixel"
  elseif not transmit(view, images[buf].png) then
    return nil
  end
  views[win] = view
  return view
end

--- How many sets of text pixels are kept: a few windows' worth, and the
--- size each had before the last resize or zoom.
M.PIXEL_CACHE = 8

--- Call `done(rgba)` — or `done(nil, reason)` — with `png` as
--- `width`×`height` RGBA bytes.
--- `opts.cache = false` for a sixel's pixels: megabytes, and the sixel
--- made from them is what is kept.
local function pixels(png, width, height, done, opts)
  local key = ("%s\0%dx%d"):format(png, width, height)
  for index, entry in ipairs(pixel_cache) do
    if entry[1] == key then
      table.insert(pixel_cache, table.remove(pixel_cache, index))
      return done(entry[2])
    end
  end
  vim.system(require("ported.image.blocks").command(png, width, height), { text = false }, vim.schedule_wrap(function(result)
    local data = result.stdout or ""
    if result.code ~= 0 or #data ~= width * height * 4 then
      local reason = vim.trim(result.stderr or ""):gsub("\n.*", "")
      return done(nil, "ffmpeg could not read it" .. (reason ~= "" and (": " .. reason) or ""))
    end
    if not (opts and opts.cache == false) then
      pixel_cache[#pixel_cache + 1] = { key, data }
      if #pixel_cache > M.PIXEL_CACHE then table.remove(pixel_cache, 1) end
    end
    done(data)
  end))
end

--- The window's background, which a transparent pixel shows.
local function background()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  return normal.bg or 0
end

--- Draw `layout` in text for `view`. The old mark stays until the new one
--- replaces it, so a resize never shows an empty window while ffmpeg runs.
local function place_text(win, view, layout)
  local image = images[view.buf]
  pixels(image.png, layout.cols, layout.rows * 2, function(data, reason)
    if views[win] ~= view or view.layout ~= layout or not vim.api.nvim_buf_is_valid(view.buf) then return end
    local pad = { string.rep(" ", layout.pad) }
    local virt_lines = {}
    if not data then
      virt_lines[1] = { pad, { reason, "ImageMuted" } }
    else
      for index, runs in ipairs(require("ported.image.blocks").rows(data, layout.cols, layout.rows * 2, { background = background() })) do
        local line = { pad }
        for _, run in ipairs(runs) do
          local bg = px_group(run[3], "bg")
          line[#line + 1] = { run[1], run[2] and { px_group(run[2], "fg"), bg } or bg }
        end
        virt_lines[index] = line
      end
    end
    vim.api.nvim_buf_clear_namespace(view.buf, view.ns, 0, -1)
    vim.api.nvim_buf_set_extmark(view.buf, view.ns, 0, 0, {
      virt_lines = virt_lines,
      virt_text = { { "  " .. layout.zoom .. "  text", "ImageMuted" } },
      virt_text_pos = "eol",
    })
  end)
end

-- ---------------------------------------------------------------------------
-- Sixel views
-- ---------------------------------------------------------------------------

M.SIXEL_CACHE = 4

--- Encode on a worker thread: a window of pixels is ~150 ms of Lua per
--- megapixel, which the editor must not stop for. The thread has no
--- runtimepath, so it is told where `image/` is.
local LUA_ROOT = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

--- Runs in the worker's own Lua state: primitives in, primitives out.
local function encode_worker(path, pixels, w, h, b)
  package.path = path .. ";" .. package.path
  local ok, result = pcall(function() return require("ported.image.sixel").encode(pixels, w, h, { background = b }) end)
  return ok, result
end

local function encode(data, width, height, bg, done)
  local work = vim.uv.new_work(encode_worker,
    vim.schedule_wrap(function(ok, result) done(ok and result or nil, not ok and result or nil) end))
  work:queue(LUA_ROOT .. "/?.lua;" .. LUA_ROOT .. "/?/init.lua", data, width, height, bg)
end

local function paint_sixel(win, view)
  if not (view.data and view.layout and vim.api.nvim_win_is_valid(win)) then return end
  local info = vim.fn.getwininfo(win)[1]
  local origin = require("ported.image.view").sixel_origin(vim.fn.screenpos(win, 1, 1).row, info, view.layout)
  if not origin then return end
  -- The cursor is saved and restored around it: the TUI believes the
  -- cursor is where it left it.
  send({ ("\0277\27[%d;%dH"):format(origin.row, origin.col) .. view.data .. "\0278" })
end

--- Paint every sixel view again, once, after Neovim has drawn; "clear"
--- clears and redraws the whole screen first. Not in the command line or at a
--- hit-enter prompt: CmdlineLeave comes back for it.
repaint = function(how)
  if repaint_pending ~= "clear" then repaint_pending = how end
  if repaint_scheduled then return end
  repaint_scheduled = true
  vim.schedule(function()
    repaint_scheduled = false
    local mode = vim.api.nvim_get_mode().mode
    if not repaint_pending or mode:find("^[cr]") then return end
    local clear = repaint_pending == "clear"
    repaint_pending = nil
    local any = false
    for _, view in pairs(views) do any = any or view.sixel == true end
    if not any and not clear then return end
    -- Grid first, picture second: what Neovim has yet to draw would draw
    -- over a picture sent before it.
    if clear then vim.cmd("mode") end
    vim.cmd("redraw")
    for win, view in pairs(views) do
      if view.sixel then paint_sixel(win, view) end
    end
  end)
end

--- Whether any window shows a sixel.
local function sixel_shown()
  for _, view in pairs(views) do
    if view.sixel then return true end
  end
  return false
end

--- Hold `layout`'s rows blank for `view`, and paint the sixel over them
--- once it is encoded.
local function place_sixel(win, view, layout)
  local image = images[view.buf]
  local cell = detect().cell
  local width, height = layout.cols * cell.width, layout.rows * cell.height
  local blank, virt_lines = string.rep(" ", layout.pad + layout.cols), {}
  for index = 1, layout.rows do virt_lines[index] = { { blank } } end
  vim.api.nvim_buf_clear_namespace(view.buf, view.ns, 0, -1)
  vim.api.nvim_buf_set_extmark(view.buf, view.ns, 0, 0, {
    virt_lines = virt_lines,
    virt_text = { { "  " .. layout.zoom .. "  sixel", "ImageMuted" } },
    virt_text_pos = "eol",
  })
  view.data = nil
  repaint("clear") -- the picture before this one may have been larger
  local bg = background()
  local key = ("%s\0%dx%d\0%06x"):format(image.png, width, height, bg)
  local function show(data)
    if views[win] ~= view or view.layout ~= layout then return end
    view.data = data
    repaint("paint")
  end
  for index, entry in ipairs(sixel_cache) do
    if entry[1] == key then
      table.insert(sixel_cache, table.remove(sixel_cache, index))
      return show(entry[2])
    end
  end
  pixels(image.png, width, height, function(data, reason)
    if views[win] ~= view or view.layout ~= layout then return end
    if not data then
      image.message = reason
      return
    end
    encode(data, width, height, bg, function(sixel, err)
      if not sixel then
        require("ported.errors").report("Image", "sixel: " .. tostring(err), vim.log.levels.WARN)
        return
      end
      sixel_cache[#sixel_cache + 1] = { key, sixel }
      if #sixel_cache > M.SIXEL_CACHE then table.remove(sixel_cache, 1) end
      show(sixel)
    end)
  end, { cache = false })
end

--- Place `view` for its window's size now, and draw its cells.
local function place(win, view)
  local image = images[view.buf]
  local info = vim.fn.getwininfo(win)[1]
  local box = require("ported.image.view").box(info.width, info.height, info.textoff)
  local layout = require("ported.image.view").layout(view.id, image.size, detect().cell, box, image.zoom)
  if not require("ported.image.view").changed(view, layout) then return end
  view.layout = layout
  if layout and view.sixel then return place_sixel(win, view, layout) end
  if layout and not view.id then return place_text(win, view, layout) end
  vim.api.nvim_buf_clear_namespace(view.buf, view.ns, 0, -1)
  if view.sixel then
    view.data = nil
    repaint("clear")
  end
  if not layout then return end
  send({ require("ported.image.kitty").place(view.id, layout.cols, layout.rows) })
  local group, pad = id_group(view.id), string.rep(" ", layout.pad)
  local virt_lines = {}
  for index, line in ipairs(layout.lines) do virt_lines[index] = { { pad }, { line, group } } end
  vim.api.nvim_buf_set_extmark(view.buf, view.ns, 0, 0, {
    virt_lines = virt_lines,
    virt_text = { { "  " .. layout.zoom, "ImageMuted" } },
    virt_text_pos = "eol",
  })
end

--- How a window showing an image is dressed: no gutter (the picture is
--- centred in the text area, and a line number beside it means nothing),
--- no wrapping of the hint line, nothing drawn over the card.
M.WINDOW_OPTIONS = {
  number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", statuscolumn = "",
  list = false, spell = false, wrap = false, cursorline = false, colorcolumn = "",
}

--- Make what is on screen match what windows show: delete images no window
--- shows any more, send the ones newly shown, re-place the ones resized.
function M.reconcile()
  if next(images) == nil and next(views) == nil then return end
  local shown, drawing = {}, detect().protocol ~= "none"
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    local image = images[buf]
    if image then
      viewer.dress(win, buf, "image_buffer", M.WINDOW_OPTIONS)
      if drawing and image.state == "ready" then shown[win] = buf end
    elseif vim.w[win].image_buffer then
      vim.w[win].image_buffer = nil
    end
  end
  local plan = require("ported.image.view").reconcile(views, shown)
  for _, win in ipairs(plan.remove) do remove(win) end
  for _, win in ipairs(plan.create) do
    local view = create(win, shown[win])
    if view then place(win, view) end
  end
  for _, win in ipairs(plan.keep) do place(win, views[win]) end
end

local schedule_reconcile = viewer.coalesce("image: redraw failed", function() M.reconcile() end)

--- Defined with `convert`, below.
local sharpen

--- Send every shown image again: after the terminal changed under a running
--- editor (tmux attached from another terminal, `:restart`).
function M.redraw()
  terminal = nil
  for win in pairs(views) do remove(win) end
  for buf in pairs(images) do paint(buf) end
  sharpen()
  M.reconcile()
  for name, listener in pairs(listeners) do safe.call(name .. ": redraw failed", listener.redraw) end
end

--- Whether anything is on screen: an image, or another viewer's pages.
local function busy()
  if next(images) then return true end
  for _, listener in pairs(listeners) do
    if listener.busy() then return true end
  end
  return false
end

--- Draw through this terminal from another viewer (`pdf/`): the same
--- detection, the same send (tmux wrapping, focus), one id space and one set
--- of colour groups, which a colour scheme puts back for both.
--- `hooks.redraw` runs whenever images are sent again; `hooks.busy` says
--- whether the viewer has anything shown.
--- @param name string
--- @param hooks { redraw: fun(), busy: fun(): boolean }
function M.listen(name, hooks)
  listeners[name] = hooks
end

--- What another viewer draws with.
M.surface = {
  send = function(commands) send(commands) end,
  id_group = function(id) return id_group(id) end,
  px_group = function(colour, role) return px_group(colour, role) end,
  pixels = function(png, width, height, done) pixels(png, width, height, done) end,
  background = function() return background() end,
  --- A fresh image id, from the counter image views take theirs from.
  next_id = function()
    counter = counter + 1
    return require("ported.image.ids").make(vim.uv.os_getpid(), counter - 1)
  end,
}

-- ---------------------------------------------------------------------------
-- Opening
-- ---------------------------------------------------------------------------

local forget

local read_head = require("ported.utils.file").read_head

--- The longest edge worth sending for this image on this screen, or nil
--- for all of it (`image.convert.target`).
local function target_for(image)
  local info = image.info
  if not (info.width and info.height) then return nil end
  local width, height = require("ported.image.orient").displayed(info.width, info.height, info.orientation)
  local oversample = tonumber(vim.g.image_oversample)
  return require("ported.image.convert").target({ width = width, height = height }, detect().cell,
    { cols = vim.o.columns, rows = vim.o.lines }, oversample)
end

local function convert(buf)
  local image = images[buf]
  local target = target_for(image)
  image.target = target
  image.tool = require("ported.image.convert").as_is(image.info, target) and nil or require("ported.image.convert").tool()
  require("ported.image.convert").png(image.path, image.info, function(png, reason)
    if images[buf] ~= image then return end -- reopened or wiped meanwhile
    if not png then
      image.state, image.message = "error", reason
    else
      local size = require("ported.image.sniff").dimensions(read_head(png, 64) or "")
      if size and size.width then
        image.png, image.state = png, "ready"
        image.sent = { width = size.width, height = size.height }
        -- Zoom counts the picture's own pixels, not the copy's: "100%" is
        -- the photo at actual size, however small the copy sent for it.
        local width, height = size.width, size.height
        if target and image.info.width then
          width, height = require("ported.image.orient").displayed(image.info.width, image.info.height, image.info.orientation)
        end
        image.size = { width = width, height = height }
        -- A copy made for a smaller screen is replaced, not stretched.
        for win, view in pairs(views) do
          if view.buf == buf then remove(win) end
        end
      else
        image.state, image.message = "error", "the converted file is not a PNG"
      end
    end
    paint(buf)
    M.reconcile()
  end, { target = target })
end

--- Convert again each ready image whose copy is smaller than the screen
--- now wants: a bigger window, font or terminal. A screen that shrank
--- keeps the larger copy, which the terminal scales down.
sharpen = function()
  for buf, image in pairs(images) do
    if image.state == "ready" and image.target then
      local want = target_for(image)
      if want == nil or want > image.target then convert(buf) end
    end
  end
end

local function zoom(buf, change)
  local image = images[buf]
  if not (image and image.size) then return end
  local fit = require("ported.image.fit")
  if change == "in" or change == "out" then
    local info = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
    local box = require("ported.image.view").box(info.width, info.height, info.textoff)
    if not box then return end
    local step = change == "in" and fit.zoom_in or fit.zoom_out
    image.zoom = step(image.zoom, image.size, detect().cell, box)
  else
    image.zoom = { mode = change }
  end
  M.reconcile()
end


local function bind(buf)
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, function() safe.call("image: " .. desc, rhs) end,
      { buffer = buf, nowait = true, silent = true, desc = "Image: " .. desc })
  end
  map("+", function() zoom(buf, "in") end, "zoom in")
  map("-", function() zoom(buf, "out") end, "zoom out")
  map("0", function() zoom(buf, "shrink") end, "fit (never enlarge)")
  map("=", function() zoom(buf, "fill") end, "fill the window")
  map("1", function() zoom(buf, "scale") end, "actual size")
  viewer.keys(map, buf, function() return images[buf].path end, function() M.redraw() end)
end

--- Show `path` in `buf` as an image.
--- @param buf integer
--- @param path string
function M.open(buf, path)
  if vim.fn.filereadable(path) == 0 then
    -- `:e new.png` on a file that is not there: an ordinary empty buffer,
    -- not an error — the same answer hexview gives.
    return
  end
  -- Read again (`:e!`): the old pictures go, the file may have changed.
  forget(buf)
  local stat = vim.uv.fs_stat(path)
  local info, reason = require("ported.image.sniff").dimensions(read_head(path, require("ported.image.sniff").HEAD_BYTES) or "")
  images[buf] = {
    path = path,
    info = info,
    bytes = stat and stat.size or nil,
    state = info and "loading" or "error",
    message = reason,
    zoom = { mode = "shrink" },
  }
  -- `acwrite` with a write command that refuses: the buffer's text is the
  -- card, and `:w` (or `:w!`) writing it over the picture is the one thing
  -- that must never happen. A `nofile` buffer would refuse too, but is left
  -- out of sessions, so the image would not come back after `:restart`.
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].swapfile = false
  vim.bo[buf].undolevels = -1
  vim.bo[buf].filetype = "image"
  viewer.read_only(buf, "ImageBuffer", "Image", "An image buffer shows the picture; there is nothing to write.")
  paint(buf)
  bind(buf)
  M.reconcile()
  if info then convert(buf) end
end

--- Whether `path` is opened as an image.
function M.matches_extension(path)
  local ext = type(path) == "string" and path:match("%.([%w]+)$")
  if not ext then return false end
  ext = ext:lower()
  for _, known in ipairs(M.EXTENSIONS) do
    if known == ext then return true end
  end
  return false
end

--- The image state of `buf`, for the specs and `:ImageInfo`.
function M.state(buf)
  return images[buf == 0 and vim.api.nvim_get_current_buf() or buf]
end

--- The drawn views, for the specs.
function M.views()
  return views
end

function forget(buf) viewer.forget(images, views, remove, buf, "ImageBuffer") end

-- ---------------------------------------------------------------------------
-- Setup
-- ---------------------------------------------------------------------------

function M.setup()
  require("ported.ui.highlights").register("image", require("ported.image.card").highlights)

  local group = vim.api.nvim_create_augroup("Image", { clear = true })
  local patterns = {}
  for _, ext in ipairs(M.EXTENSIONS) do
    patterns[#patterns + 1] = "*." .. ext
    patterns[#patterns + 1] = "*." .. ext:upper()
  end

  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    pattern = patterns,
    desc = "image: show the picture",
    callback = function(args)
      safe.call("image: opening failed", function()
        M.open(args.buf, vim.api.nvim_buf_get_name(args.buf))
      end)
    end,
  })

  vim.api.nvim_create_autocmd({ "BufWinEnter", "BufWinLeave", "WinClosed", "WinResized", "VimResized", "TabEnter", "WinNew" }, {
    group = group,
    desc = "image: keep each window's picture in step with the window",
    callback = schedule_reconcile,
  })

  vim.api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, {
    group = group,
    desc = "image: delete a closed buffer's pictures",
    callback = function(args) safe.call("image: closing failed", forget, args.buf) end,
  })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    desc = "image: the colours that name images survive a colour scheme",
    callback = function()
      restore_id_groups()
      -- Transparent text pixels show the old background until drawn again.
      local protocol = detect().protocol
      if (protocol == "blocks" or protocol == "sixel") and (next(views) or busy()) then vim.schedule(M.redraw) end
    end,
  })

  vim.api.nvim_create_autocmd({ "WinNew", "WinClosed", "CmdlineLeave", "CompleteDone" }, {
    group = group,
    desc = "image: a float or menu may have been drawn over a sixel; paint it again",
    callback = function() if sixel_shown() or repaint_pending then repaint("paint") end end,
  })

  vim.api.nvim_create_autocmd({ "WinScrolled", "WinResized", "VimResized", "TabEnter", "BufWinEnter", "BufWinLeave",
    "FocusGained", "VimResume" }, {
    group = group,
    desc = "image: a sixel may have moved, or the screen been redrawn; wipe and paint again",
    callback = function() if sixel_shown() then repaint("clear") end end,
  })

  vim.api.nvim_create_autocmd({ "UIEnter" }, {
    group = group,
    desc = "image: a terminal attached; send the pictures to it",
    callback = function() if busy() then vim.schedule(M.redraw) end end,
  })

  vim.api.nvim_create_autocmd("FocusLost", {
    group = group,
    desc = "image: out of sight, perhaps (tmux drops what a hidden pane sends)",
    callback = function() focus.has = false end,
  })

  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    desc = "image: back in sight; send again what tmux may have dropped",
    callback = function()
      focus.has = true
      if focus.missed then
        focus.missed = false
        vim.schedule(M.redraw)
      end
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    desc = "image: a larger screen gets a sharper copy",
    callback = function() if next(images) then vim.schedule(sharpen) end end,
  })

  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "termguicolors",
    desc = "image: the colours that name images came or went; decide again",
    callback = function() if busy() then vim.schedule(M.redraw) end end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    desc = "image: free the terminal's copies",
    callback = function()
      for win in pairs(views) do pcall(remove, win) end
    end,
  })

  vim.api.nvim_create_user_command("ImageView", function()
    safe.call("ImageView failed", function()
      local buf = vim.api.nvim_get_current_buf()
      M.open(buf, vim.api.nvim_buf_get_name(buf))
      M.reconcile()
    end)
  end, { desc = "Show the current buffer's file as an image" })

  vim.api.nvim_create_user_command("ImageRedraw", function()
    safe.call("ImageRedraw failed", M.redraw)
  end, { desc = "Find the terminal again and resend every shown image" })

  vim.api.nvim_create_user_command("ImageInfo", function()
    local t = detect()
    local lines = {
      "protocol: " .. t.protocol .. (t.reason and ("  (" .. t.reason .. ")") or ""),
      "cell: " .. (t.cell and (t.cell.width .. "×" .. t.cell.height .. " px") or "unknown, assumed 10×22"),
      "converter: " .. tostring(require("ported.image.convert").tool()),
    }
    local image = M.state(0)
    if image then
      lines[#lines + 1] = "state: " .. image.state .. (image.message and (" — " .. image.message) or "")
      if image.png then lines[#lines + 1] = "png: " .. image.png end
      if image.sent and image.size then
        lines[#lines + 1] = ("sent: %d×%d of %d×%d px%s"):format(image.sent.width, image.sent.height,
          image.size.width, image.size.height, image.target and "  (screen-sized; g:image_oversample for more)" or "")
      end
    end
    require("ported.ui.glyphs").echo({ { table.concat(lines, "\n") } }, true, {})
  end, { desc = "How images are shown here, and the current image's state" })
end

return M
