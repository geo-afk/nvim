--- Asking a question, and offering a choice. Replaces snacks.input and the
--- picker's `vim.ui.select`.
---
--- Two things in this configuration ask for a line of text — the file tree's
--- `a`, `r`, `m` and `c` — and everything in the editor that wants a choice
--- goes through `vim.ui.select`: a code action, which language server to use,
--- which of three definitions to jump to. Both were snacks'.
---
--- The half that has to be right is the line editor, and it is pure: a value
--- and a cursor in, a value and a cursor out. The reason it is written rather
--- than borrowed from `input()` is that a float in normal mode has no command
--- line of its own, so every key is a transformation this module performs —
--- and the transformation that is wrong in every hand-rolled prompt is the
--- one that treats a character as a byte. `é` is two bytes and `→` is three;
--- rubbing out one byte of either leaves a value that is not text, in the
--- place where paths and filenames are typed.
---
--- The list is `ui.picker`'s, which already ranks, lights what a query hit
--- and knows how to close itself before a selection runs.
local canvas = require("ui.canvas")
local geometry = require("ui.geometry")
local picker = require("ui.picker")
local text = require("ui.text")
local window = require("ui.window")

local M = {}
--- `resize` that is 0.13's nvim_win_resize, or the setters before it.
local polyfill = require("ported.core.polyfill")

--- The block that stands in for a cursor. `UiSelected` is the interface's own
--- selection colour, which is what a cursor in a panel is.
M.CURSOR_GROUP = "UiSelected"

--- How wide a prompt is: enough for a path, and never more than this much of
--- the screen.
M.WIDTH = 0.5
M.MIN_WIDTH = 42

-- ---------------------------------------------------------------------------
-- The line editor
-- ---------------------------------------------------------------------------

--- The byte offsets every character of `value` begins at, plus its length, so
--- a cursor can be moved by character while being stored in bytes.
local function boundaries(value)
  local out = { 0 }
  for _, span in ipairs(text.characters(value)) do out[#out + 1] = span[2] end
  return out
end

--- The offset of the character before `cursor`, and the one after it.
local function around(value, cursor)
  local marks = boundaries(value)
  local previous, next_one = 0, #value
  for index, offset in ipairs(marks) do
    if offset >= cursor then
      next_one = offset > cursor and offset or (marks[index + 1] or #value)
      break
    end
    previous = offset
  end
  return previous, next_one
end

--- Where the word before `cursor` begins: the run of separators immediately
--- behind it, and then the run of non-separators behind that. A path typed
--- into a prompt is edited by its components, so `/` is a separator like a
--- space.
local function word_start(value, cursor)
  local head = value:sub(1, cursor)
  head = head:gsub("[%s/%.%-_]+$", "")
  local start = head:match(".*[%s/%.%-_]()")
  return start and (start - 1) or 0
end

--- What a paste types into a one-line prompt: its first line with words in
--- it, trimmed — a URL copied with its newline, or a line picked out of a
--- block, is the answer and not the line break around it.
--- @param text string
--- @return string
function M.pasted(text)
  for line in (text or ""):gmatch("[^\r\n]+") do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then return trimmed end
  end
  return ""
end

--- Apply one action to `state`, returning a new one.
---
--- A new one, not the same one edited: the caller redraws from what comes
--- back, and a transform that mutated its argument would redraw whatever the
--- last keystroke happened to leave behind.
--- @param state table  { value, cursor }
--- @param action string
--- @param payload string|nil  the text, for `insert`
--- @return table  { value, cursor }
function M.apply(state, action, payload)
  local value = tostring((state or {}).value or "")
  local cursor = math.max(0, math.min(tonumber((state or {}).cursor) or #value, #value))
  local previous, next_one = around(value, cursor)

  if action == "insert" then
    local added = tostring(payload or "")
    return { value = value:sub(1, cursor) .. added .. value:sub(cursor + 1), cursor = cursor + #added }
  elseif action == "backspace" then
    return { value = value:sub(1, previous) .. value:sub(cursor + 1), cursor = previous }
  elseif action == "delete" then
    return { value = value:sub(1, cursor) .. value:sub(next_one + 1), cursor = cursor }
  elseif action == "left" then
    return { value = value, cursor = previous }
  elseif action == "right" then
    return { value = value, cursor = next_one }
  elseif action == "home" then
    return { value = value, cursor = 0 }
  elseif action == "finish" then
    return { value = value, cursor = #value }
  elseif action == "kill_word" then
    local start = word_start(value, cursor)
    return { value = value:sub(1, start) .. value:sub(cursor + 1), cursor = start }
  elseif action == "kill_to_start" then
    return { value = value:sub(cursor + 1), cursor = 0 }
  elseif action == "kill_to_end" then
    return { value = value:sub(1, cursor), cursor = cursor }
  elseif action == "clear" then
    return { value = "", cursor = 0 }
  end
  return { value = value, cursor = cursor }
end

-- ---------------------------------------------------------------------------
-- The drawing
-- ---------------------------------------------------------------------------

--- The prompt as one row: what has been typed, and a block where the next
--- character will go.
---
--- The question itself is not in the row. It is the float's title, where
--- every other panel in this configuration says what it is — and a question
--- asked in the border *and* again in the line reads as two questions, which
--- is what the first drawing of this did.
---
--- The *end* of a long value is what is kept when it does not fit, because
--- the end is where the cursor is and the cursor is what is being typed at. A
--- prompt that truncated the tail would hide the thing it is asking about.
--- @param state table  { value, cursor }
--- @param width number
--- @return table[]  canvas rows
function M.rows(state, width)
  width = math.max(12, math.floor(tonumber(width) or 40))

  local value = tostring((state or {}).value or "")
  local cursor = math.max(0, math.min(tonumber((state or {}).cursor) or #value, #value))
  local _, next_one = around(value, cursor)

  local lead = { { "\u{276f} ", "UiAccent" } }

  local before = value:sub(1, cursor)
  local at = value:sub(cursor + 1, next_one)
  local after = value:sub(next_one + 1)

  local used = 0
  for _, segment in ipairs(lead) do used = used + text.width(segment[1]) end
  -- The room the value has, with a cell kept for the cursor block when it is
  -- sitting past the last character.
  local room = math.max(4, width - used - 1)
  if text.width(before) > room then
    -- Keep the tail: `…` then the last `room - 1` cells of what was typed.
    local keep = before
    while text.width(keep) > room - 1 do keep = keep:sub(2) end
    before = "\u{2026}" .. keep
    after = ""
  end

  local segments = {}
  for _, segment in ipairs(lead) do segments[#segments + 1] = segment end
  segments[#segments + 1] = { before, "UiText" }
  -- At the end of the line there is no character to reverse, so the block is
  -- drawn as a space in the cursor's colour.
  segments[#segments + 1] = { at ~= "" and at or " ", M.CURSOR_GROUP }
  if after ~= "" then segments[#segments + 1] = { after, "UiText" } end

  return { canvas.fit(segments, width) }
end

-- ---------------------------------------------------------------------------
-- The boundary
-- ---------------------------------------------------------------------------

--- Every key that means "the character on it", as the picker binds them and
--- for the same reason: in a float in normal mode, typing is a mapping.
local printable = picker.typing_keys

--- The actions the editing keys stand for, which is also what the prompt can
--- do: one table, so the keys and the editor cannot disagree.
M.KEYS = {
  ["<BS>"] = "backspace",
  ["<Del>"] = "delete",
  ["<Left>"] = "left",
  ["<Right>"] = "right",
  ["<Home>"] = "home",
  ["<End>"] = "finish",
  ["<C-a>"] = "home",
  ["<C-e>"] = "finish",
  ["<C-b>"] = "left",
  ["<C-f>"] = "right",
  ["<C-w>"] = "kill_word",
  ["<C-u>"] = "kill_to_start",
  ["<C-k>"] = "kill_to_end",
}

--- A question as a title: its trailing colon (either width) dropped, and its
--- case kept. Unlike a panel's name it quotes things — `Rename "README.md" to` —
--- that would be wrong in lowercase.
--- @param prompt any
--- @param fallback string
--- @return string
function M.question(prompt, fallback)
  local asked = vim.trim(tostring(prompt or "")):gsub("%s*:$", ""):gsub("%s*\u{ff1a}$", "")
  return " " .. (asked ~= "" and asked or fallback) .. " "
end

--- Ask for a line of text.
---
--- `on_confirm` is called exactly once, with the value or with nil — the
--- contract `vim.ui.input` has, and the reason it is worth being careful
--- about: a caller that is never told the prompt went away waits forever,
--- and a caller told twice does the thing twice.
--- @param opts table|nil  { prompt, default }
--- @param on_confirm fun(value: string|nil)
function M.open(opts, on_confirm)
  opts = opts or {}
  on_confirm = on_confirm or function() end

  local state = { value = tostring(opts.default or ""), cursor = #tostring(opts.default or "") }
  local screen = geometry.screen()
  -- Sized to the question rather than to the screen: a one-line prompt as
  -- wide as half a 200-column terminal is a lot of panel around four words.
  -- Room for the answer to grow past the default, and for the title, which
  -- the border holds.
  local asked = text.width(tostring(opts.prompt or "")) + 6
  local wanted = math.max(M.MIN_WIDTH, asked, text.width(state.value) + 16)
  local width = math.min(wanted, math.floor(screen.width * M.WIDTH), screen.width - 8)

  local handle
  local answered = false
  local function finish(value)
    if answered then return end
    answered = true
    window.close(handle.window)
    -- Scheduled, so the float is gone before whatever the answer starts —
    -- almost every answer opens a window, writes a file or moves the cursor.
    vim.schedule(function() on_confirm(value) end)
  end

  local function draw()
    window.update(handle, canvas.pad(M.rows(state, width - 2), 1))
  end

  -- Two shapes, both of which `ui.window` takes: a bare function, or a
  -- function with the name the key hint shows beside it.
  --- @type table<string, function|{[1]:function, [2]:string}>
  local keys = {
    ["<CR>"] = { function() finish(state.value) end, "accept" },
  }
  for lhs, action in pairs(M.KEYS) do
    keys[lhs] = function()
      state = M.apply(state, action)
      draw()
    end
  end
  for _, entry in ipairs(printable()) do
    keys[entry.lhs] = function()
      state = M.apply(state, "insert", entry.char)
      draw()
    end
  end
  -- The clipboard, because a path is pasted into a prompt as often as it is
  -- typed into one.
  local function paste(pasted)
    state = M.apply(state, "insert", M.pasted(pasted))
    draw()
  end
  for _, lhs in ipairs({ "<C-r>", "<C-v>", "<S-Insert>" }) do
    keys[lhs] = function() paste(vim.fn.getreg("+")) end
  end

  handle = window.panel(M.rows(state, width - 2), {
    name = "Prompt",
    title = M.question(opts.prompt, "input"),
    layer = "prompt",
    filetype = "uiprompt",
    width = nil,
    keys = keys,
    dismiss = false,
    footer = false,
    -- And a paste the terminal sends rather than <C-r>: the float is
    -- unmodifiable, so without this it stopped at E21.
    paste = paste,
    -- Whatever closes it — Escape, a `:q`, the window manager folding it
    -- away — is an answer of nil rather than a caller left waiting.
    on_close = function() finish(nil) end,
  })
  polyfill.resize(handle.window, width, nil)
  draw()
  return handle
end

--- `vim.ui.input`'s own signature.
function M.input(opts, on_confirm)
  return M.open({
    prompt = (opts or {}).prompt,
    default = (opts or {}).default,
  }, on_confirm)
end

--- `vim.ui.select`'s own signature, over `ui.picker`.
---
--- The *item* comes back rather than its label, which is what every caller
--- means: a code action is a table, and what it is called is only how it was
--- drawn.
--- @param items any[]
--- @param opts table|nil  { prompt, format_item, kind }
--- @param on_choice fun(item: any|nil, index: number|nil)
function M.select(items, opts, on_choice)
  opts = opts or {}
  on_choice = on_choice or function() end
  local format_item = opts.format_item or tostring

  -- The first nine rows are a digit away, drawn beside them the way the
  -- window picker draws its letters: a choice of code action is `2`, not
  -- `j<CR>`. Past nine there is no single key left to give.
  local rows = {}
  for index, item in ipairs(items or {}) do
    local key = index <= 9 and tostring(index) or nil
    rows[index] = { label = tostring(format_item(item)), item = item, key = key, icon = key or "", icon_group = "UiKey" }
  end

  local answered = false
  local function answer(item, index)
    if answered then return end
    answered = true
    vim.schedule(function() on_choice(item, index) end)
  end

  local handle = picker.open(rows, {
    name = "Select",
    title = M.question(opts.prompt, "select"),
    layer = "prompt",
    empty = "nothing to choose from",
    select_hint = "choose",
    on_select = function(row, index) answer(row.item, index) end,
  })
  -- A panel closed without a selection is a declined choice, and the caller
  -- is told so: `vim.ui.select`'s contract is one call, always.
  --
  -- Scheduled, because the picker closes its window *before* it runs the
  -- selection — so `WinClosed` arrives first on the way out of a `<CR>` as
  -- well as on the way out of a `q`, and answering nil from inside it would
  -- turn every choice into a decline. By the next tick the selection has
  -- been made if there was one, and this finds the question already answered.
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(handle.window),
    once = true,
    callback = function()
      vim.schedule(function() answer(nil, nil) end)
    end,
  })
  return handle
end

--- From here on, this is how the editor asks.
function M.setup()
  vim.ui.input = M.input
  vim.ui.select = M.select
end

return M
