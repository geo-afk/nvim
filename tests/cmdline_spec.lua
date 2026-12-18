-- tests/cmdline_spec.lua
-- Gate G0 for the custom cmdline (see docs/cmdline-eval.md).
--
-- Covers the three measured Phase 0 defects plus the completion ranking
-- contract.  Everything here exercises the pure layer (custom.cmdline.context)
-- or a single pure function, so no window is opened.

local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed", 2)
  end
end

local function assert_eq(got, want, message)
  if got ~= want then
    error(
      ("%s\n  expected: %s\n  got:      %s"):format(message or "values differ", vim.inspect(want), vim.inspect(got)),
      2
    )
  end
end

local context = require("custom.cmdline.context")

-- ---------------------------------------------------------------------------
-- F1 — shell-command completion must not run on the keystroke path
--
-- getcompletion("!", "cmdline") walks every directory on $PATH: measured
-- 6911 items in 691 ms on a 71-entry PATH.  It is synchronous, so letting it
-- run per keystroke froze the editor for ~0.7 s.
-- ---------------------------------------------------------------------------

assert_ok(context.is_expensive("!"), ":! with no fragment must be gated")
assert_ok(context.is_expensive("!g"), ":!g (1 char) must still be gated")
assert_ok(not context.is_expensive("!gi"), ":!gi (2 chars) is cheap enough to run")
assert_ok(not context.is_expensive("!git"), ":!git must not be gated")

assert_ok(context.is_expensive("terminal "), ":terminal with no fragment must be gated")
assert_ok(context.is_expensive("term g"), ":term g (1 char) must still be gated")
assert_ok(not context.is_expensive("term gi"), ":term gi (2 chars) is cheap enough")

-- Ordinary commands are never gated.
for _, input in ipairs({ "e ", "e in", "set nu", "h buf", "lua vim.ap", "w", "colorscheme ha" }) do
  assert_ok(not context.is_expensive(input), ("%q must not be gated"):format(input))
end

-- And the gate is actually honoured by get_completions(): implicit calls return
-- nothing, explicit ones (<Tab>/<C-d>) accept the cost.
local completion = require("custom.cmdline.completion")
assert_eq(#completion.get_completions("!"), 0, "implicit :! completion must return nothing")

-- ---------------------------------------------------------------------------
-- F9/F10 — the query word must be the token being completed
--
-- get_completions() used to derive the word as text:match("[^%s=]+$"), giving
-- "!g" for ":!g" while the candidates are "gettext.exe" — so every candidate
-- scored nil and the `or 0` fallback kept the whole unranked list.
-- ---------------------------------------------------------------------------

assert_eq(context.get_context("!g").fragment, "g", "':!g' completes the token 'g', not '!g'")
assert_eq(context.get_context("!g").head, "!", "the '!' must stay in the head")
assert_eq(context.get_context("lua vim.ap").fragment, "ap", "qualified Lua token")
assert_eq(context.get_context("lua vim.ap").qualifier, "vim.", "qualifier is kept separately")
assert_eq(context.get_context("e in").fragment, "in", "plain file token")
assert_eq(context.get_context("set nu").fragment, "nu", "plain option token")

-- Accepting a shell completion must keep the "!".  This produced
-- ":gettext.exe" (E492) before the boundary fix.
assert_eq(context.apply_selection("!g", "gettext.exe"), "!gettext.exe", "':!g' + 'gettext.exe'")
assert_eq(context.apply_selection("lua vim.ap", "api"), "lua vim.api", "qualified Lua completion")
assert_eq(context.apply_selection("e in", "init.lua"), "e init.lua", "file completion")
assert_eq(context.apply_selection("set nu", "number"), "set number", "option completion")
assert_eq(context.apply_selection("h buf", ":bufdo"), "h :bufdo", "help-tag completion")

-- fuzzy_score returns nil for a non-match; callers must drop it, not coerce
-- it to 0.  (Coercing is what hid the bug above.)
assert_eq(context.fuzzy_score("gettext.exe", "!g"), nil, "non-subsequence scores nil")
assert_ok(context.fuzzy_score("gettext.exe", "g") ~= nil, "subsequence scores a number")
assert_eq(context.fuzzy_score("delegating", "git"), nil, "'git' is not a subsequence of 'delegating'")
assert_ok(
  context.fuzzy_score("git", "git") > context.fuzzy_score("gnuplot_init_tool", "git"),
  "an exact prefix match must outrank a scattered subsequence"
)
assert_ok(
  context.fuzzy_score("git", "git") > context.fuzzy_score("legit", "git"),
  "a prefix match must outrank a mid-string match"
)

-- rank() drops non-matches.
assert_eq(#context.rank({ "alpha", "beta", "gamma" }, "zzz"), 0, "rank drops every non-match")
assert_eq(#context.rank({ "alpha", "beta", "gamma" }, "a"), 3, "rank keeps every match")

-- rank() is deterministic: equal scores must not reorder between calls, or the
-- popup visibly jitters as the user types.
do
  local items = {}
  for i = 1, 40 do
    items[i] = ("tie%02d"):format(i)
  end
  local first = table.concat(context.rank(items, "tie"), ",")
  for _ = 1, 20 do
    assert_eq(table.concat(context.rank(items, "tie"), ","), first, "rank must be a stable total order")
  end
end

-- ---------------------------------------------------------------------------
-- F2 — the substitute preview must not interpret "%" in the matched text
--
-- preview.lua feeds the matched text in as gsub()'s replacement argument,
-- where "%" is a capture reference.  Unescaped, matching "50%" with the
-- replacement "X\0Y" produced "X50" and silently lost "%Y".
-- ---------------------------------------------------------------------------

do
  -- Mirrors the escaped expression in preview.lua:apply_substitute_preview.
  local function expand(replacement, raw_match)
    local matched = raw_match:gsub("%%", "%%%%")
    return (replacement:gsub("\\0", matched):gsub("&", matched))
  end

  assert_eq(expand("X\\0Y", "50%"), "X50%Y", "'%' in the match must survive \\0 expansion")
  assert_eq(expand("[&]", "50%"), "[50%]", "'%' in the match must survive & expansion")
  assert_eq(expand("X\\0Y", "%1"), "X%1Y", "'%1' in the match must not splice in a capture")
  assert_eq(expand("<&>", "a%b%c"), "<a%b%c>", "multiple '%' in the match")
  -- Unaffected cases still behave.
  assert_eq(expand("X\\0Y", "abc"), "XabcY", "plain \\0 expansion")
  assert_eq(expand("[&]", "abc"), "[abc]", "plain & expansion")
end

-- ---------------------------------------------------------------------------
-- F12 — highlights must not be redefined on every ":" press
-- ---------------------------------------------------------------------------

do
  local colors = require("custom.cmdline.colors")
  colors.setup_highlights()

  local calls = 0
  local real = vim.api.nvim_set_hl
  vim.api.nvim_set_hl = function(...)
    calls = calls + 1
    return real(...)
  end

  local accent = colors.get_palette().accent
  colors.update_accent(accent)
  assert_eq(calls, 0, "update_accent with an unchanged accent must issue no nvim_set_hl calls")

  colors.update_accent(nil)
  assert_eq(calls, 0, "update_accent(nil) must issue no nvim_set_hl calls")

  colors.update_accent("#123456")
  assert_ok(calls > 0, "update_accent with a NEW accent must re-apply the groups")

  vim.api.nvim_set_hl = real
  colors.update_accent(accent)
end

-- ---------------------------------------------------------------------------
-- F14 — one source of truth for defaults
--
-- init.lua and ui.lua each had their own DEFAULTS table and had already
-- drifted: min_width 46/52, debounce_ms 35/80, duration_ms 75/72.
-- ---------------------------------------------------------------------------

do
  local cfg = require("custom.cmdline.config")
  local ui = require("custom.cmdline.ui")

  -- ui.lua's runtime view must be derived from config.lua, not re-declared.
  local flat = cfg.to_ui_config(cfg.defaults)
  for _, key in ipairs({ "min_width", "max_width", "width_ratio", "show_hint" }) do
    assert_eq(ui.config[key], flat[key], ("ui.config." .. key .. " must come from config.defaults"))
  end
  assert_eq(ui.config.completion.debounce_ms, cfg.defaults.completion.debounce_ms, "debounce_ms")
  assert_eq(ui.config.animation.duration_ms, cfg.defaults.animation.duration_ms, "duration_ms")

  -- Every key the runtime reads must survive the mapping.
  for _, key in ipairs({
    "width_ratio", "max_width", "min_width", "border_cmd", "border_search", "show_hint",
    "border", "animation", "completion", "syntax", "output", "range_preview",
    "live_preview", "keymaps",
  }) do
    assert_ok(flat[key] ~= nil, ("to_ui_config must map " .. key))
  end

  -- resolve() merges over defaults rather than replacing wholesale.
  local merged = cfg.resolve({ ui = { min_width = 11 } })
  assert_eq(merged.ui.min_width, 11, "user value wins")
  assert_eq(merged.ui.max_width, cfg.defaults.ui.max_width, "unspecified keys keep their default")
  assert_eq(merged.completion.debounce_ms, cfg.defaults.completion.debounce_ms, "other sections untouched")

  -- and still validates
  local ok = pcall(cfg.resolve, { ui = { min_width = "wide" } })
  assert_ok(not ok, "resolve must reject a wrongly-typed option")
end

-- ---------------------------------------------------------------------------
-- F6 — <C-w> / <C-u> must respect the cursor
--
-- These operated on the whole line: <C-w> always deleted the LAST word and
-- <C-u> always cleared everything, whatever column the cursor was in.
-- ---------------------------------------------------------------------------

do
  local function word(line, col)
    local t, c = context.delete_word_before(line, col)
    return t, c
  end

  -- cursor at end: same as the old behaviour
  assert_eq(select(1, word("set number", 10)), "set ", "<C-w> at end deletes the last word")
  assert_eq(select(2, word("set number", 10)), 4, "cursor follows the deletion")

  -- cursor in the middle: the OLD code deleted "number" here, which is wrong
  assert_eq(select(1, word("set number", 4)), "number", "<C-w> mid-line deletes the word before the cursor")
  assert_eq(select(2, word("set number", 4)), 0, "cursor moves to the new boundary")

  -- trailing whitespace before the cursor goes first, like c_CTRL-W
  assert_eq(select(1, word("set   ", 6)), "", "<C-w> eats trailing whitespace then the word")
  -- text after the cursor is preserved: "a bb |ccc" -> "a |ccc"
  assert_eq(select(1, word("a bb ccc", 5)), "a ccc", "<C-w> keeps the text after the cursor")
  assert_eq(select(2, word("a bb ccc", 5)), 2, "cursor lands where the deleted word began")

  -- boundaries
  assert_eq(select(1, word("abc", 0)), "abc", "<C-w> at col 0 deletes nothing")
  assert_eq(select(2, word("abc", 0)), 0, "cursor stays at 0")
  assert_eq(select(1, word("", 0)), "", "<C-w> on an empty line")

  -- <C-u>
  assert_eq(select(1, context.delete_before("set number", 4)), "number", "<C-u> keeps text after the cursor")
  assert_eq(select(2, context.delete_before("set number", 4)), 0, "<C-u> puts the cursor at 0")
  assert_eq(select(1, context.delete_before("set number", 10)), "", "<C-u> at end clears the line")
  assert_eq(select(1, context.delete_before("abc", 0)), "abc", "<C-u> at col 0 deletes nothing")

  -- out-of-range columns are clamped, not an error
  assert_eq(select(1, context.delete_before("abc", 99)), "", "<C-u> past the end clamps")
  assert_eq(select(1, word("abc", -5)), "abc", "<C-w> before the start clamps")
end

-- ---------------------------------------------------------------------------
-- F4 — the hint row must actually render
--
-- render_hint() attaches virt_lines, which are NOT drawn in a window of
-- height 1.  The window was always height 1, so the hint, the show_hint
-- option and every NvimCmdlineHint* group were dead.
-- ---------------------------------------------------------------------------

do
  local ui = require("custom.cmdline.ui")
  require("custom.cmdline.colors").setup_highlights()
  local saved_anim = ui.config.animation.enabled
  local saved_hint = ui.config.show_hint
  ui.config.animation.enabled = false

  local function open_and_measure(mode)
    local win = ui.open(mode)
    local cfg = vim.api.nvim_win_get_config(win)
    local buf = vim.api.nvim_win_get_buf(win)
    local virt = 0
    for _, ns in pairs(vim.api.nvim_get_namespaces()) do
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        if m[4] and m[4].virt_lines then
          virt = virt + #m[4].virt_lines
        end
      end
    end
    ui.close(true)
    return cfg, virt
  end

  ui.config.show_hint = true
  for _, mode in ipairs({ "cmd", "search_fwd", "search_bwd" }) do
    local cfg, virt = open_and_measure(mode)
    assert_ok(virt > 0, ("%s must attach a hint virt_line"):format(mode))
    assert_ok(cfg.height >= 2, ("%s window must be tall enough to render it (got %d)"):format(mode, cfg.height))
    -- the float must still fit on screen: border + height + border
    assert_ok(
      cfg.row + cfg.height + 2 <= vim.o.lines,
      ("%s float must not overflow the screen (row %d + height %d)"):format(mode, cfg.row, cfg.height)
    )
  end

  ui.config.show_hint = false
  local cfg = open_and_measure("cmd")
  assert_eq(cfg.height, 1, "show_hint=false must collapse the window back to one row")

  ui.config.show_hint = saved_hint
  ui.config.animation.enabled = saved_anim
end

-- ---------------------------------------------------------------------------
-- F5 — the search-mode completion popup must be operable
--
-- setup_autocmds() opened a buffer-word popup in search mode while the
-- completion keymaps were registered only for mode == "cmd", so <Tab> could
-- not navigate it and nothing could accept it.
-- ---------------------------------------------------------------------------

do
  local ui = require("custom.cmdline.ui")
  local saved = ui.config.animation.enabled
  ui.config.animation.enabled = false

  local kc = ui.config.keymaps
  -- nvim_buf_get_keymap() normalises "<C-d>" to "<C-D>", so compare upper-cased.
  local function mapped(buf, lhs)
    local want = lhs:upper()
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "i")) do
      if m.lhs:upper() == want or m.lhs == vim.keycode(lhs) then
        return true
      end
    end
    return false
  end

  for _, mode in ipairs({ "cmd", "search_fwd", "search_bwd" }) do
    local win = ui.open(mode)
    local buf = vim.api.nvim_win_get_buf(win)
    for _, lhs in ipairs({ kc.complete, kc.complete_prev, kc.complete_show }) do
      assert_ok(mapped(buf, lhs), ("%s must map %s"):format(mode, lhs))
    end
    ui.close(true)
  end

  ui.config.animation.enabled = saved
end

-- ---------------------------------------------------------------------------
-- Phase 2 — the pure core, exercised without opening a window
-- ---------------------------------------------------------------------------

do
  local parse = require("custom.cmdline.core.parse")

  local sub = parse.parse_substitute("10,20s#x#y#gc")
  assert_ok(sub ~= nil, "parse_substitute accepts a non-/ delimiter")
  assert_eq(sub.range, "10,20", "range")
  assert_eq(sub.pattern, "x", "pattern")
  assert_eq(sub.replacement, "y", "replacement")
  assert_eq(sub.flags, "gc", "flags")
  assert_eq(sub.delimiter, "#", "delimiter")

  local partial = parse.parse_substitute("s/only")
  assert_ok(partial ~= nil, "a half-typed :s must still parse (the preview runs as you type)")
  assert_eq(partial.pattern, "only", "partial pattern")
  assert_eq(partial.replacement, "", "partial replacement is empty, not nil")

  assert_eq(parse.parse_substitute("set number"), nil, ":set is not a substitute")
  assert_eq(parse.parse_substitute(nil), nil, "non-string input is rejected")

  local g = parse.parse_global("%g/TODO/d")
  assert_eq(g.pattern, "TODO", ":g pattern")
  assert_eq(g.invert, false, ":g is not inverted")
  assert_eq(parse.parse_global("v/keep/d").invert, true, ":v is inverted")

  assert_eq(parse.parse_delete_yank("1,5d").verb, "d", ":d verb")
  assert_eq(parse.parse_delete_yank("%y").verb, "y", ":y verb")
  assert_eq(parse.parse_delete_yank("10,20delete").range, "10,20", "spelled-out :delete")
  assert_eq(parse.parse_delete_yank("1,5s/a/b/"), nil, ":s is not a delete/yank")
end

do
  local modes = require("custom.cmdline.modes")
  local cases = {
    { "= 1 + 1", "Expression" },
    { "lua = vim.o.lines", "Lua eval" },
    { "lua print(1)", "Lua" },
    { "term bash", "Terminal" },
    { "h buffers", "Help" },
    { "set number", "Options" },
    { "%s/a/b/", "Substitute" },
    { "g/x/d", "Filter" },
    { "w file.txt", "File" },
    { "!ls", "Shell" },
    { "write", "Command" },
  }
  for _, c in ipairs(cases) do
    local got = vim.trim(modes.detect_cmd(c[1]).title)
    assert_ok(got:find(c[2], 1, true) ~= nil, ("detect_cmd(%q) -> %q, expected to contain %q"):format(c[1], got, c[2]))
  end
  -- F24: a leading ex range must not hide the subtype.  These all reported
  -- "Command" before, including "'<,'>s/" -- the text the visual-mode ":"
  -- handler inserts -- while core/parse.lua parsed them correctly.
  local ranged = {
    { "%s/a/b/", "Substitute" },
    { "1,5s/a/b/", "Substitute" },
    { "'<,'>s/a/b/", "Substitute" },
    { ".,$s/a/b/", "Substitute" },
    { "%g/TODO/d", "Filter" },
    { "%v/x/d", "Filter" },
    { "%!sort", "Shell" },
    { "1,5!sort", "Shell" },
    { "0r file", "File" },
    { "1,5w out", "File" },
  }
  for _, c in ipairs(ranged) do
    local got = vim.trim(modes.detect_cmd(c[1]).title)
    assert_ok(got:find(c[2], 1, true) ~= nil, ("detect_cmd(%q) -> %q, expected %q"):format(c[1], got, c[2]))
  end

  -- detect_cmd and the preview parsers must agree about what a command is.
  local parse = require("custom.cmdline.core.parse")
  for _, input in ipairs({ "s/a/b/", "%s/a/b/", "1,5s/a/b/", "'<,'>s/a/b/" }) do
    assert_ok(parse.parse_substitute(input) ~= nil, ("parse sees %q as a substitute"):format(input))
    assert_ok(
      vim.trim(modes.detect_cmd(input).title):find("Substitute", 1, true) ~= nil,
      ("detect_cmd must agree with parse about %q"):format(input)
    )
  end

  -- The range prefix must not widen the command-letter match.  An earlier
  -- attempt used "[rw]%a*%s+" and "[gv]%a*/", which swallowed :redraw,
  -- :registers, :wincmd, :wq and :grep/.
  for _, input in ipairs({ "redraw ", "registers ", "wincmd l", "wq ", "grep/x" }) do
    assert_ok(
      vim.trim(modes.detect_cmd(input).title):find("Command", 1, true) ~= nil,
      ("%q must stay a plain Command, not be captured by the range patterns"):format(input)
    )
  end

  -- commands that take no range must not gain one
  assert_ok(vim.trim(modes.detect_cmd("set number").title):find("Options", 1, true) ~= nil, ":set unaffected")
  assert_ok(vim.trim(modes.detect_cmd("h buffers").title):find("Help", 1, true) ~= nil, ":help unaffected")
  assert_ok(vim.trim(modes.detect_cmd("write").title):find("Command", 1, true) ~= nil, "bare :write is a Command")

  -- the cache must not change the answer
  assert_eq(modes.detect_cmd("set number").title, modes.detect_cmd("set number").title, "cached result is stable")
  assert_eq(modes.detect_cmd(nil).lang, "vim", "nil input falls back to the default subtype")
end

do
  local search = require("custom.cmdline.search")
  local label, hl = search.counter_label({ current = 3, total = 20, incomplete = false })
  assert_ok(label:find("3/20", 1, true) ~= nil, "counter shows current/total")
  assert_eq(hl, "NvimCmdlineCounter", "match highlight")
  assert_ok(search.counter_label({ current = 1, total = 5, incomplete = true }):find("+", 1, true) ~= nil,
    "incomplete counts are marked with +")
  local none, none_hl = search.counter_label({ current = 0, total = 0, incomplete = false })
  assert_ok(none:find("no match", 1, true) ~= nil, "zero matches reads 'no match'")
  assert_eq(none_hl, "NvimCmdlineCounterNone", "no-match highlight")
  assert_ok(search.counter_label(nil):find("?", 1, true) ~= nil, "nil count degrades to '?'")
end

-- ---------------------------------------------------------------------------
-- Phase 4 — the native engine's decoration layer
--
-- NOTE ON COVERAGE: the end-to-end path cannot be driven here.  ui2.enable()
-- returns early when no UI is attached (vim/_core/ui2.lua), so ui.wins.cmd is
-- never created and cmdline_show never fires in a headless run.  What follows
-- tests the part this config owns -- payload decoding and decoration -- against
-- a window the test creates.  The wiring to ui2 itself is exercised only by
-- running Neovim interactively with engine = "native".
-- ---------------------------------------------------------------------------

do
  local native = require("custom.cmdline.native")
  local I = native._internal

  -- payload decoding
  assert_eq(I.content_text({ { 0, "set " }, { 0, "number" } }), "set number", "chunks are concatenated")
  assert_eq(I.content_text({}), "", "empty content")
  assert_eq(I.content_text(nil), "", "nil content")
  assert_eq(I.content_text({ { 0, "a", 1 }, { 0, "b", 2 } }), "ab", "3-element chunks are accepted")

  assert_eq(I.mode_of(":"), "cmd", "':' is ex mode")
  assert_eq(I.mode_of("/"), "search_fwd", "'/' is forward search")
  assert_eq(I.mode_of("?"), "search_bwd", "'?' is backward search")
  assert_eq(I.mode_of("="), "cmd", "c_CTRL-R_= falls back to cmd styling")
  assert_eq(I.mode_of(""), "cmd", "empty firstc falls back to cmd")

  -- border/title highlight selection
  local b1 = I.mode_highlights("cmd")
  local b2 = I.mode_highlights("search_fwd")
  assert_ok(b1 ~= b2, "search must not reuse the cmd border highlight")

  -- title chunks carry the subtype through
  local modes = require("custom.cmdline.modes")
  local chunks = I.title_chunks("cmd", modes.detect_cmd("%s/a/b/"))
  local joined = ""
  for _, c in ipairs(chunks) do
    joined = joined .. c[1]
  end
  assert_ok(joined:find("CMD", 1, true) ~= nil, "cmd title carries the CMD badge")
  assert_ok(joined:find("Substitute", 1, true) ~= nil, "title reflects the detected subtype (F24)")
  local sj = ""
  for _, c in ipairs(I.title_chunks("search_fwd", modes.detect_search("search_fwd"))) do
    sj = sj .. c[1]
  end
  assert_ok(sj:find("FIND", 1, true) ~= nil, "search title carries the FIND badge")

  -- decoration against a real window, with ui2 stood in for
  require("custom.cmdline.colors").setup_highlights()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { ":%s/a/b/" })
  local win = vim.api.nvim_open_win(buf, false, {
    relative = "editor", row = 1, col = 1, width = 60, height = 1,
    style = "minimal", border = "rounded",
  })
  native._set_ui({ wins = { cmd = win }, bufs = { cmd = buf } }, { srow = 0 })

  I.decorate("%s/a/b/", ":")
  local marks = vim.api.nvim_buf_get_extmarks(buf, I.ns, 0, -1, { details = true })
  assert_eq(#marks, 1, "decorate attaches exactly one badge extmark")
  assert_eq(marks[1][4].virt_text_pos, "inline", "badge is inline, so it sits before the ':'")
  local wh = vim.api.nvim_get_option_value("winhighlight", { win = win })
  assert_ok(wh:find("NvimCmdlineNormal", 1, true) ~= nil, "window picks up the cmdline Normal group")
  assert_ok(wh:find("NvimCmdlineBorder", 1, true) ~= nil, "cmd mode uses the cmd border group")

  I.decorate("pattern", "/")
  wh = vim.api.nvim_get_option_value("winhighlight", { win = win })
  assert_ok(wh:find("NvimCmdlineSearchBorder", 1, true) ~= nil, "search mode switches the border group")
  assert_eq(#vim.api.nvim_buf_get_extmarks(buf, I.ns, 0, -1, {}), 1, "re-decorating does not stack extmarks")

  I.undecorate()
  assert_eq(#vim.api.nvim_buf_get_extmarks(buf, I.ns, 0, -1, {}), 0, "undecorate clears the badge")

  -- must not throw when ui2 has no window yet (the headless / pre-attach case)
  native._set_ui(nil, nil)
  I.decorate("set nu", ":")
  native._set_ui({ wins = { cmd = -1 }, bufs = { cmd = -1 } }, { srow = 0 })
  I.decorate("set nu", ":")

  vim.api.nvim_win_close(win, true)
  native._set_ui(nil, nil)

  -- availability is a real check, not a guess
  local ok_native = native.available()
  assert_ok(type(ok_native) == "boolean", "available() returns a boolean")
end

do
  -- the engine switch must be validated and must default to the float engine
  local cfg = require("custom.cmdline.config")
  assert_eq(cfg.defaults.engine, "float", "default engine stays float, so nothing changes unasked")
  assert_ok(pcall(cfg.resolve, { engine = "native" }), "engine = native is accepted")
  assert_ok(pcall(cfg.resolve, { engine = "float" }), "engine = float is accepted")
  assert_ok(not pcall(cfg.resolve, { engine = "nope" }), "an unknown engine is rejected")
end

-- ---------------------------------------------------------------------------
-- Phase 6 — keystroke latency budget
--
-- The audit's headline defect was a 691 ms stall on ":!" that nothing caught,
-- because nothing measured.  These assert the budget rather than describe it.
-- Thresholds are generous so the gate flags regressions, not slow CI.
-- ---------------------------------------------------------------------------

do
  local completion = require("custom.cmdline.completion")
  local BUDGET_MS = 100 -- keystroke -> candidates

  local function ms(fn)
    local t0 = vim.uv.hrtime()
    local r = fn()
    return (vim.uv.hrtime() - t0) / 1e6, r
  end

  -- The implicit path is what runs per keystroke.  ":!" and ":terminal " walk
  -- $PATH, so they must be gated to ~0 rather than merely "fast enough".
  for _, input in ipairs({ "!", "!g", "terminal ", "term g" }) do
    completion.reset_cache()
    local took, items = ms(function()
      return completion.get_completions(input)
    end)
    assert_eq(#items, 0, ("%q must be gated off the keystroke path"):format(input))
    assert_ok(took < BUDGET_MS, ("%q took %.1f ms on the keystroke path"):format(input, took))
  end

  -- Ordinary completions must stay inside the budget too.
  for _, input in ipairs({ "e ", "e in", "set nu", "h buf", "lua vim.ap", "colorscheme " }) do
    completion.reset_cache()
    local took = ms(function()
      return completion.get_completions(input)
    end)
    assert_ok(took < BUDGET_MS, ("%q took %.1f ms, over the %d ms budget"):format(input, took, BUDGET_MS))
  end

  -- The memo must make a repeat free, so <Tab> after typing never re-pays.
  completion.reset_cache()
  local cold = ms(function()
    return completion.get_completions("h buf", { explicit = true })
  end)
  local warm = ms(function()
    return completion.get_completions("h buf", { explicit = true })
  end)
  assert_ok(warm <= cold, ("a memoised repeat must not be slower (cold %.2f ms, warm %.2f ms)"):format(cold, warm))
  assert_ok(warm < BUDGET_MS, ("memoised repeat took %.2f ms"):format(warm))

  -- Ranking a large candidate set is part of the keystroke path.
  local pool = {}
  for i = 1, 7000 do
    pool[i] = ("candidate_%04d_name"):format(i)
  end
  local ranked_ms = ms(function()
    return context.rank(pool, "c4n")
  end)
  assert_ok(ranked_ms < BUDGET_MS, ("ranking 7000 candidates took %.1f ms"):format(ranked_ms))

  -- Opening the prompt must not redefine every highlight group (F12).
  do
    local ui = require("custom.cmdline.ui")
    local saved = ui.config.animation.enabled
    ui.config.animation.enabled = false
    local calls = 0
    local real = vim.api.nvim_set_hl
    vim.api.nvim_set_hl = function(...)
      calls = calls + 1
      return real(...)
    end
    ui.open("cmd")
    ui.close(true)
    vim.api.nvim_set_hl = real
    ui.config.animation.enabled = saved
    assert_ok(calls == 0, ("opening the cmdline issued %d nvim_set_hl calls; expected 0"):format(calls))
  end
end

-- ---------------------------------------------------------------------------
-- The hint must survive editing, not just opening
--
-- write_input() replaces line 0 with nvim_buf_set_lines(buf, 0, 1, ...).  With
-- default gravity that pushes a row-0 extmark to row 1 -- past the only line --
-- so the virt_line stops being drawn.  The badge survived because every handler
-- re-rendered it; none re-rendered the hint, so it vanished on <Up>, <Down>,
-- <Tab> and plain typing.  Only visible once Phase 1 made the hint render at all.
-- ---------------------------------------------------------------------------

do
  local ui = require("custom.cmdline.ui")
  require("custom.cmdline.colors").setup_highlights()
  local saved_anim, saved_hint = ui.config.animation.enabled, ui.config.show_hint
  ui.config.animation.enabled = false
  ui.config.show_hint = true

  local function hint_rows(buf)
    local n = 0
    for _, ns in pairs(vim.api.nvim_get_namespaces()) do
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        -- Only a mark still ON a real line is drawn.
        if m[4] and m[4].virt_lines and m[2] < vim.api.nvim_buf_line_count(buf) then
          n = n + #m[4].virt_lines
        end
      end
    end
    return n
  end

  local function callback_for(buf, lhs)
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "i")) do
      if m.lhs:upper() == lhs then
        return m.callback
      end
    end
  end

  vim.fn.histadd(":", "set number")
  vim.fn.histadd(":", "write")

  -- plain typing (a raw line replacement) must not strand the mark
  local win = ui.open("cmd")
  local buf = vim.api.nvim_win_get_buf(win)
  assert_ok(hint_rows(buf) > 0, "hint must be drawable on open")
  vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "colorsch" })
  assert_ok(hint_rows(buf) > 0, "hint must survive a line replacement (needs right_gravity = false)")
  ui.close(true)

  -- history
  win = ui.open("cmd")
  buf = vim.api.nvim_win_get_buf(win)
  local up = callback_for(buf, "<UP>")
  assert_ok(up ~= nil, "<Up> must be mapped")
  up()
  assert_ok(hint_rows(buf) > 0, "hint must survive <Up> (history)")
  local down = callback_for(buf, "<DOWN>")
  if down then
    down()
    assert_ok(hint_rows(buf) > 0, "hint must survive <Down> (history)")
  end
  ui.close(true)

  -- completion
  win = ui.open("cmd")
  buf = vim.api.nvim_win_get_buf(win)
  vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "colorsch" })
  vim.api.nvim_win_set_cursor(win, { 1, 8 })
  local tab = callback_for(buf, "<TAB>")
  assert_ok(tab ~= nil, "<Tab> must be mapped")
  tab()
  assert_ok(hint_rows(buf) > 0, "hint must survive <Tab> (completion)")
  ui.close(true)

  -- line editing
  for _, key in ipairs({ "<C-W>", "<C-U>" }) do
    win = ui.open("cmd")
    buf = vim.api.nvim_win_get_buf(win)
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "set number" })
    vim.api.nvim_win_set_cursor(win, { 1, 10 })
    local fn = callback_for(buf, key)
    if fn then
      fn()
      assert_ok(hint_rows(buf) > 0, ("hint must survive %s"):format(key))
    end
    ui.close(true)
  end

  ui.config.show_hint = saved_hint
  ui.config.animation.enabled = saved_anim
end

print("cmdline_spec: ok")
