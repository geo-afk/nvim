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

print("cmdline_spec: ok")
