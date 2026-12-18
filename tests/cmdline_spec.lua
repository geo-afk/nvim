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

print("cmdline_spec: ok")
