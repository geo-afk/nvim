# Eval: `lua/custom/cmdline` — 2026-12-17 — Verdict: **Rework**

Scope: Core (PSP) + Interface (AUD, adapted for a TUI) + Seam · Commit: `4753213` (main, dirty)
Subject: 13 modules, 4,778 LOC · Neovim v0.12.6 · Unverified items: 3 (noted inline)

> **Version correction (2026-12-17):** this machine runs **Neovim v0.13.0**, not 0.12.6.
> The 0.12.6 reading was taken before an upgrade during the session, and the same wrong
> string reached the Phase 0/2/4 commit messages. Every finding here was re-confirmed on
> 0.13.0 — `vim._core.ui2.cmdline` and the completion costs are unchanged — so only the
> version string was wrong. See `docs/line-eval.md`.

> Rubric note: this scorecard comes from `principled-plan-and-eval`, which is built for
> production systems with CI. It weights test-first development at 20% and only awards
> 4/4 when a criterion is enforced automatically. A personal editor config scores low on
> process criteria by construction. Read the **Findings** section, not the number.

---

## Status

**Phase 0 landed 2026-12-17.** Gate G0 is green: `tests/cmdline_spec.lua` is wired into
`tests/run.ps1` and the whole suite passes (`lightbulb_spec` fails, but it fails at `HEAD`
too — an unrelated `vim.lsp._capability` break on 0.12.6).

Closed in Phase 0: F1, F2, F9, F10, F11, F12, and F23 (found while fixing F9).

**Phase 1 landed 2026-12-17.** Gate G1 is green; the suite still passes apart from the
pre-existing `lightbulb_spec` failure. Closed: F4, F5, F6, F14, F15, F17, F22.

- **F4** — the window is now 2 text rows when a hint is drawn, since `virt_lines` are not
  rendered at height 1, and `get_target_row()` shifts up to match so the float still ends
  just above the cmdline. `wants_hint()` is the single predicate the height and the
  renderer both read. Verified: height 2, virt_line attached, text visible inside the
  border; `show_hint = false` collapses back to 1 row.
- **F5** — candidate source and insertion rule are now a per-mode `completion_source`, and
  the completion keymaps are registered for search modes too. `<Tab>` in search mode opens
  a buffer-word popup and inserts from it (`conf` → `confetti`, 3 items). The auto-open
  path and the `<Tab>` path share one source, so the popup you see is always one you can
  operate.
- **F6** — `<C-w>`/`<C-u>` act on the text before the cursor, as `c_CTRL-W`/`c_CTRL-U` do.
  `delete_word_before` / `delete_before` live in `context.lua` and are property-tested
  including clamped out-of-range columns.
- **F14** — defaults, validation and the user-facing → runtime key mapping now live in
  `config.lua`. `init.lua` lost its duplicate `DEFAULTS` and `validate_opts` (186 → 104
  lines), and `ui.lua`'s `M.config` is derived from the same table. The spec asserts the
  two cannot drift again.
- **F15** — blink.cmp's prior state is read before suppression and restored on close, so
  closing the cmdline no longer switches blink on for a user who had it off.
- **F17** — `log.lua` records what used to vanish into bare `pcall`s; the decoration paths
  (badge, counter, hint, title) report through it and `:NvimCmdlineErrors` shows the log.
  The other 28 `pcall`s in `ui.lua` are untouched for now.
- **F22** — removed the always-zero `PROMPT_LEN`/`gutter` parameters, and with them a
  `render_prompt_hl` extmark that had been painting a zero-width span.

**Remaining items closed 2026-12-18.** F7, F13, F16, F18, F19, F20, F21.

- **F7** — `execute()` closed with the slide-out still running and then scheduled the
  command, so it ran against a prompt that was still open and focused, and the deferred
  `stopinsert` landed ~52 ms later, possibly in the user's buffer. `close()` now takes
  `immediate`, which `execute()` passes, and `stopinsert` is guarded to fire only while the
  prompt buffer is still current — so `:startinsert`, `:normal! A` and snippets survive.
- **F13** — the range preview reused one buffer instead of creating and destroying a float
  per keystroke; it is discarded on close, not per keypress.
- **F16** — found the actual collision: ui2 assigns its message windows
  `cfg.zindex = 201 - i` (`vim/_core/ui2.lua:98`), i.e. 197–200, and the cmdline float used
  **200** — an exact tie, so stacking between a message and the prompt was undefined. The
  output float at 150 sat *below* every ui2 window. All of these now come from one
  documented band in `config.lua` (`output 210 < range_preview 215 < input 220 <
  completion 230 < prompt 250`), entirely above ui2's.
- **F18** — nine hard-coded hex fallbacks in `vim_ui.lua` and one in `project.lua` replaced
  by the palette. No colour literals remain outside `colors.lua`.
- **F19** — `trunc`/`pad_to` (completion) and `truncate_label` (ui) merged into
  `core/text.lua`. They were not equivalent: `truncate_label` counted **bytes**, so labels
  of multi-byte glyphs were cut far too early.
- **F20** — `vim.g.nvim_cmdline_no_animation` disables the slide without editing config.
- **F21** — completion kind icons were always Nerd Font glyphs; `use_nerd_font()` gated only
  the prompt badge, so without a Nerd Font every row showed a replacement box. ASCII
  fallbacks added.

Still open, and deliberately so: **F3**, **Phase 3** and **Phase 5** are blocked — they
delete or rewire things only the native engine can replace, and `'inccommand'` / `'incsearch'`
do not fire while `:` is remapped. **F8** is moot: it dissolves if the native engine is
adopted and is unfixable if it is not.

Two findings were **corrected** while implementing:

- **F9 as originally written was wrong.** "Filter `nil` scores" would have returned *zero*
  items for shell completion. The real defect was upstream: `get_completions` derived its
  query with `text:match("[^%s=]+$")`, so `:!g` asked for `"!g"` while the candidates are
  `"gettext.exe"` — every score was `nil` and the `or 0` fallback hid it by keeping the
  whole unranked list. Fixed by sharing one token splitter with `ui.lua` and adding `!` to
  the boundary class; only then is filtering `nil` safe.
- **F11 was imprecise.** The two `getcompletion` calls query *different* strings, so they
  are not redundant. The real cost is that an identical query repeats across the debounced
  handler and `<Tab>`, and Neovim does not cache it. Addressed with a per-session memo.
- **F1's suggested fix did not apply.** `getcmdcompltype()` returns `""` here, because the
  real cmdline is never active. Gating is done on the input prefix instead.

### F23 (new, High) — accepting a shell completion dropped the `!`

`apply_completion_selection` could not re-attach the `!`, so completing `:!g` → `gettext.exe`
produced **`:gettext.exe`** (E492: not an editor command). Verified before and after; the
boundary fix corrects it, and `tests/cmdline_spec.lua` pins it.

### Measured effect of Phase 0

| Path | Before | After |
|---|---:|---:|
| `:!` keystroke | 691 ms, 6911 items | **0.0 ms**, gated |
| `:!g` keystroke | 31 ms | **0.0 ms**, gated |
| `:!gi` keystroke | 16 ms | 16.8 ms (unchanged, under budget) |
| `:terminal ` keystroke | 592 ms | **0.0 ms**, gated |
| `:!` via `<Tab>` (explicit) | 691 ms | 614 ms cold, **0.0 ms** warm |
| `:!gi` ranking | unranked | ranked (`gitk`, `git.exe`, …) |
| accepting `:!gi` → `gitk` | `:gitk` (broken) | `:!gitk` |
| highlights per `:` press | 148 × 3 | 0 |

---

## Headline

**Neovim 0.12.6 already ships a complete, event-driven cmdline renderer, and this config
already has it enabled — then bypasses it.**

- `lua/config/ui.lua:528` calls `ui2.enable({...})`.
- `vim._core.ui2.cmdline` exists and exports `cmdline_show`, `cmdline_pos`, `cmdline_hide`,
  `cmdline_block_show`, `cmdline_block_append`, `cmdline_block_hide`,
  `cmdline_special_char`, `prompt`, `expand`, `dialog`, `wmnumode`.
- It draws into `ui.wins.cmd` — a normal window, stylable with `nvim_win_set_config` and
  `winhighlight`, which is exactly what `config/ui.lua:style_win` already does for the
  message targets.
- `custom/cmdline` instead remaps `:` `/` `?` (`init.lua:139-160`) to a 1-line scratch
  buffer and re-implements the cmdline from scratch.

Roughly 60% of the subsystem re-implements things 0.12 does natively and more correctly:
`preview.lua` duplicates `'inccommand'`, `search.lua` duplicates `'incsearch'` +
`searchcount()`, `history.lua` wraps `histget()`, and `completion.lua` re-implements the
wildmenu on top of `getcompletion()`.

The code itself is carefully written — pre-computed icon widths, a reused debounce timer,
a bounded subtype cache, honest comments recording past bugs. The problem is the
architecture it is carefully written on top of.

---

## Scores

| Track | Score | Notes |
|---|---:|---|
| Core (PSP) | 13 | No tests; no budgets; a re-implementation with no differential test |
| Interface (AUD, adapted) | 36 | Real palette and layout work, but two features do not function |
| Seam | 42 | Clean-ish module split; command-execution policy sits inside the UI module |
| **Overall** | **29** | |

**Verdict: Rework** — below 70 *and* a hard-gate failure.

---

## Hard gates

| Gate | Result | Evidence |
|---|---|---|
| Any failing test | **N/A** | No tests exist for this subsystem (see S1) |
| Optimized/re-implemented code with no reference or differential test | **FAIL** | `preview.lua:172-240` re-implements `'inccommand'`; no test compares it to the native oracle |
| Sanitizer UB | N/A | Lua |
| Float `==` in float math | N/A | None |
| Automated WCAG violation on main flow | N/A | TUI; no automated checker applies |
| Keyboard trap / unreachable control | **FAIL** | Search-mode completion popup opens but cannot be navigated or accepted (F5) |
| Body text below 4.5:1 | **Unverified** | No contrast validation over `colors.lua`'s palette pairs |
| Destructive action without confirmation or undo | PASS | `Esc`/`C-c` cancel; `search.cancel` restores `/` and `hlsearch` |

---

## Criteria

| ID | Score | Evidence | Finding |
|---|---:|---|---|
| S1 Test-first / edge coverage | 0/4 | `tests/run.ps1` lists 17 suites; none is a cmdline spec. `tests/audit_architecture_spec.lua` has zero `cmdline` matches | 4,778 LOC with no test, in a repo that has a working harness |
| S2 Functional core purity | 1/4 | Pure logic exists (`modes.detect_cmd`, `fuzzy_score`, `get_completion_context`, `parse_substitute`) but is embedded in UI modules; no `core/` boundary | Pure parts are untestable in isolation |
| S3 Procedural shell | 1/4 | `ui.lua` is 1,310 lines holding state, layout, keymaps, autocmds, execution, animation and range preview; `M.open` is 130 lines (`ui.lua:1177-1308`) | No thin shell |
| S4 Bitwise | N/A | — | — |
| S5 Bit hacks | N/A | — | — |
| S6 Matrix | N/A | — | — |
| S7 Performance evidence | 1/4 | Perf-conscious comments (`completion.lua:42-46`, `debounce.lua:4-7`) but no budget, no benchmark. Measured 668–904 ms stall (F1) proves none was ever checked | Ad hoc optimization without measurement |
| S8 Differential testing | 0/4 | `preview.lua` vs native `'inccommand'`: no comparison | Hard gate |
| U1 Tokens | 2/4 | `colors.lua` is a real role-named palette re-applied on `ColorScheme` (`init.lua:130`), but `vim_ui.lua:120-128` hard-codes 9 colours, `project.lua:36` hard-codes `#58a6ff`, and `zindex`/`winblend` are scattered literals (150/190/200/210/250) | No contrast validation, no motion token |
| U2 Hierarchy integrity | 2/4 | Layering is mostly one-way, but `ui.lua` ↔ `completion.lua` couple through `lock()`/`unlock()`, and dead params (`gutter`, `PROMPT_LEN`, always 0) thread through `completion.open` | Leaky seams |
| U3 Atoms | 2/4 | `trunc`/`pad_to` (`completion.lua:341,356`) duplicate `truncate_label` (`ui.lua:202`) | Duplication |
| U4 Molecules | 2/4 | Badge, counter, title, footer render correctly; the hint molecule does not (F4) | One of four is dead |
| U5 Organisms | 1/4 | Completion popup unusable in search mode (F5); hint invisible (F4); no reduced-motion path | Two features do not work |
| U6 Templates | 2/4 | Adaptive width ratio (`ui.lua:179-192`) is good; `get_target_row()` subtracts `cmdheight`, which is 0 here (`config/options.lua:5`), placing the float where ui2's `cmd` window also draws | Collision risk |
| U7 Pages stress-tested | 0/4 | `:!` was never exercised (F1); 6,909-item popups were never exercised | Not stress-tested |
| U8 Verification performed | 0/4 | No evidence of any automated check | — |
| X1 Separation | 2/4 | `modes`/`search`/`preview`/`project` are separable; `execute()` (`ui.lua:779-839`) holds command-execution policy inside the UI module | Policy in the view |
| X2 Contracts | 2/4 | `validate_opts` (`init.lua:56-92`) is genuinely good; but 33 bare `pcall`s in `ui.lua` discard every error | Silent failure |
| X3 Budgets cover core and UI | 0/4 | None | — |

---

## Findings, ranked

| # | Severity | Finding | Evidence | Fix | Effort |
|---|---|---|---|---|---|
| F1 | **Blocker** | Typing `:!` freezes Neovim for ~0.7–0.9 s, and every subsequent keystroke for ~50 ms. `do_update` calls `getcompletion(input,"cmdline")` synchronously on the main thread after a 35 ms debounce; for `!` that is shell-command completion over `$PATH`. | `ui.lua:1071` → `completion.lua:634`. Measured under `nvim --clean -u NONE`, 71 `PATH` entries: `getcompletion("!")` → 6,909 items in **668.4 ms**, repeat **903.8 ms**; `"!g"` → 156 items in **42.9/51.1 ms**. Not cached. | Gate completion on `getcmdcompltype()` (skip `shellcmd`, as `mini.cmdline`'s `autocomplete.predicate` does), cap results, and raise the floor for `min_length`. Better: stop calling `getcompletion` and consume `popupmenu_show`. | S |
| F2 | **Blocker** | Substitute preview silently corrupts the replacement it shows. The matched text is passed as `gsub`'s *replacement* argument, so `%` in it is interpreted. | `preview.lua:208`. Measured: match `50%`, replacement `X\0Y` → **`X50`** — `%Y` silently dropped. A match containing `%1` would splice in a capture. | Escape with `matched:gsub("%%","%%%%")`, or pass a function replacement. Or delete in favour of `'inccommand'`. | S |
| F3 | **Blocker** | `preview.lua` re-implements `'inccommand'` in ~70 lines of `vim.regex` scanning, handling only `\0` and `&` — not `~`, `\u`, `\U`, `\1`–`\9`, or `\=`. No differential test against the native oracle. (Hard gate.) | `preview.lua:172-240`; `:set inccommand=split` does this natively and correctly. | Delete `preview.lua`; set `'inccommand'`. | S |
| F4 | High | The hint line never renders. `render_hint` attaches `virt_lines` to a float whose height is 1, and `virt_lines` are not drawn in a 1-row window. Every `MODE_INFO.hint` table, the `show_hint` option, and the `NvimCmdlineHint*` groups are dead. | `ui.lua:470-504`, window `height = 1` at `ui.lua:1245`. Verified directly: with `height=1` the virt_line is absent from the screen; after `nvim_win_set_config{height=2}` it appears on the row below. | Either grow the window to 2 rows while a hint is shown, or move the hint into the border `footer` (already used at `ui.lua:1250`). | S |
| F5 | High | In search mode a completion popup opens that cannot be used: `Tab`/`S-Tab` are only mapped when `mode == "cmd"`. | Popup opened at `ui.lua:1084-1089`; mappings guarded by `if mode == "cmd"` at `ui.lua:895`. | Map completion keys in search mode too, or stop opening the popup there. | S |
| F6 | High | `<C-w>` and `<C-u>` ignore the cursor. `<C-w>` always deletes the *last* word on the line; `<C-u>` always clears the whole line. Native cmdline deletes only before the cursor. | `ui.lua:992-1007` (`read_input(buf):gsub("[^%s]+%s*$","")`). | Split the line at the cursor column and operate on the left half. | S |
| F7 | High | Execute/close race. `execute()` calls `M.close(true)` then `vim.schedule`s the command, but `M.close` runs a ~52 ms slide-out and defers `stopinsert` into the animation callback. The command therefore runs mid-animation, and the deferred `stopinsert` can land in the user's buffer afterwards — cancelling insert mode for `:startinsert`, `:normal! A`, and similar. | `ui.lua:782` and `ui.lua:412-421`, `ui.lua:757-761`. **Unverified** by reproduction; read from the code. | Close synchronously before executing; animate only the window teardown, and never `stopinsert` outside the prompt buffer. | M |
| F8 | High | Native cmdline features silently missing: `c_CTRL-R` (insert register), `c_CTRL-R_=`, `c_CTRL-F` (cmdline-window), cmdline-block continuation (`:function`, `:if`, `:for`), `c_CTRL-V` literal insert, `:s///c` confirm, and `<Right>`/`<C-b>`/`<C-f>` parity. Also `vim.fn.execute()` runs commands with `silent`, so `:!cmd` output is captured rather than shown interactively, and `:redir` is rejected. | `ui.lua:808`; `setup_keymaps` (`ui.lua:879-1043`) maps 12 keys; a `ModeChanged *:n` autocmd (`ui.lua:1139`) forces insert mode permanently, so normal-mode editing of the prompt is impossible. | Each is free under `ext_cmdline`, because Neovim still runs the cmdline and you only draw it. | L (or free — see Plan) |
| F9 | Medium | Non-matching completions are kept. The first branch scores with `fuzzy_score(item, word) or 0`, retaining items that failed to match; the fallback branch at `:661` filters them. | `completion.lua:642` vs `completion.lua:661-667`. | Filter on `nil` in both branches. | S |
| F10 | Medium | Unstable sort: ties compare on score alone, so equal-scoring items reorder arbitrarily and the list visibly jitters between keystrokes. | `completion.lua:644`. | Add a deterministic tiebreak (length, then lexical). | S |
| F11 | Medium | `getcompletion` can run twice per keystroke in the fallback path. | `completion.lua:634` and `completion.lua:655`. | Reuse the first result. | S |
| F12 | Medium | 148 `nvim_set_hl` calls on every `:` press, three times over: `M.open` calls `setup_highlights()`, then `setup_preview_highlights()`, then `update_accent()` — which calls `setup_highlights()` again. | `ui.lua:1191-1200`; `colors.lua:90-95`; 148 `hl(` calls in `colors.lua`. Measured 0.56 ms per 148 `nvim_set_hl`. | Highlights only change on `ColorScheme` (already hooked, `init.lua:130`) and on accent change. Make `update_accent` a no-op when the colour is unchanged; drop the other two calls. | S |
| F13 | Medium | The range preview creates and destroys a float on every keystroke. | `ui.lua:1131` → `show_range_preview` (`ui.lua:225-658`). Measured 0.26 ms per create+close. | Reuse one window; only update its contents. | S |
| F14 | Medium | Two sources of truth for config, already drifted: `min_width` 46 vs 52, `completion.debounce_ms` 35 vs 80, `animation.duration_ms` 75 vs 72. The header comment at `init.lua:36-38` records a past bug of exactly this class (`border_cmd` vs `border`). | `init.lua:27-54` vs `ui.lua:59-93`. | One defaults table, in one module. | S |
| F15 | Medium | Closing the cmdline re-enables `blink.cmp` even if the user had deliberately disabled it — the prior state is never read. | `ui.lua:333-362`. | Read blink's actual state before disabling. | S |
| F16 | Medium | `get_target_row()` subtracts `cmdheight`, which is 0 in this config, placing the float at `lines-3` — where ui2's `cmd` window also draws. The float is `zindex=200`; ui2's windows use their own. | `ui.lua:198-200`, `output.lua:331`, `config/options.lua:5`, `config/ui.lua:528-565`. **Unverified** by reproduction. | Reserve the row, or converge on ui2 (see Plan). | M |
| F17 | Medium | 33 `pcall`s in `ui.lua` discard every error, so breakage is invisible — F4 is a hint-shaped example of a failure nobody saw. | `grep -c 'pcall(' ui.lua` → 33. | Route them through one `try()` helper that records to a debug log. | S |
| F18 | Low | Hard-coded colours bypass the palette. | `vim_ui.lua:120-128`, `project.lua:36`. | Pull from `colors.get_palette()`. | S |
| F19 | Low | Duplicated string helpers. | `completion.lua:341,356` vs `ui.lua:202`. | One `text.lua`. | S |
| F20 | Low | No reduced-motion escape hatch beyond the config table; animation is on by default. | `init.lua:44`. | Honour a `vim.g` flag. | S |
| F21 | Low | Nerd-font fallback covers the badge but not the completion `KINDS` icons, which are always glyphs. | `ui.lua:166-171` vs `completion.lua:23-39`. | Route `KINDS` through `use_nerd_font()`. | S |
| F22 | Low | Dead parameters threaded through the public API (`gutter`, `PROMPT_LEN`, both always 0). | `ui.lua:99`, `completion.lua:763-765`. | Remove. | S |

---

## Re-plan: phased roadmap with gates

The recommendation is **converge on ui2, do not rewrite**. `config/ui.lua` already overrides
`vim._core.ui2.messages` (`msgs.set_pos`, `msgs.show_msg`, `msgs.msg_show`); the same
pattern applies to `vim._core.ui2.cmdline`. That keeps every native cmdline semantic (F8)
and lets the good parts of this subsystem survive as *styling*, not as a reimplementation.

| Phase | Work | Done when | Gate |
|---|---|---|---|
| **0 Stop the bleeding** | F1, F2, F9, F10, F11, F12. No architecture change. | `:!g` responds in <100 ms; preview never corrupts text | G0: a `tests/cmdline_spec.lua` in `tests/run.ps1` asserting (a) `getcompletion` is not called for `shellcmd`, (b) the F2 replacement round-trips `%`, (c) non-matching items are filtered |
| **1 Make the existing UI honest** | F4, F5, F6, F14, F15, F17, F22. Fix or delete every feature that does not work. | No dead feature remains; one defaults table | G1: spec covers hint visibility and `<C-w>`/`<C-u>` cursor semantics |
| **2 Extract the pure core** | Move `fuzzy_score`, `get_completion_context`, `apply_completion_selection`, `modes.detect_cmd`, `parse_substitute`, `parse_global`, `counter_label` into `cmdline/core/`. No behaviour change. | Every one is callable and tested without opening a window | G2: core spec green, property tests for `apply_completion_selection` round-trip |
| **3 Delete the duplicates** | Remove `preview.lua` (set `'inccommand'`), `search.lua`'s incsearch half, `history.lua`. Keep `counter_label` as presentation. | F3 hard gate cleared | G3: `:s` preview matches native `inccommand` on a fixture set |
| **4 Converge on ui2** | Wrap `vim._core.ui2.cmdline`'s `cmdline_show`/`cmdline_pos`/`cmdline_hide` the way `config/ui.lua` wraps the message module. Style `ui.wins.cmd` with the existing `colors.lua` palette, badge, subtype detection and footer. Drop the `:` `/` `?` remaps. | Native cmdline renders in the custom style | G4: `c_CTRL-R`, `c_CTRL-F`, `:function` blocks, `:s///c` and `:!ls` all work (they are native again) |
| **5 Completion from events** | Drive the popup from `popupmenu_show`/`popupmenu_select`/`popupmenu_hide` instead of `getcompletion`, with `wildoptions=pum,fuzzy` and `wildtrigger()`. Keep the renderer; replace only the data source. | F1 impossible by construction | G5: no synchronous `getcompletion` on the keystroke path |
| **6 Budgets** | Record keystroke→render p50/p99 in the spec; fail CI above 100 ms. | Budgets measured, not asserted | G6: full re-eval |

### Risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| ui2 is `vim._core.*` — private and experimental; event details may change | High | High | This config already depends on it (`config/ui.lua:5`), so the exposure exists today. Pin the Neovim version; keep the wrappers in one file |
| Attaching a second `vim.ui_attach` alongside ui2 duplicates or competes for cmdline/popupmenu/message events | Medium | High | Do **not** add a second attach. Wrap ui2's own handlers, which is the pattern already in use |
| Phase 4 loses visual identity | Medium | Medium | Phase 2 extracts the palette and badge first, so styling is portable before the swap |
| Deleting `preview.lua` loses the `:g`/`:v` and `:d`/`:y` range previews, which `'inccommand'` does not cover | High | Low | Keep only those two parsers; drop the substitute half |

### First three tasks

1. Gate completion on `getcmdcompltype()` so `shellcmd` is never expanded on the keystroke path (F1) — one guard in `ui.lua:1063`.
2. Escape `%` in the substitute-preview replacement (F2) — one line, `preview.lua:208`.
3. Add `tests/cmdline_spec.lua` to `tests/run.ps1` covering both, following the `tests/loader_spec.lua` convention.

---

## Not checked

- Screen-reader behaviour (not applicable to a TUI in any automated sense).
- Contrast ratios across `colors.lua`'s palette pairs — no validator exists.
- F7 (execute/close race) and F16 (ui2 row collision) are read from the code, not reproduced.
- Behaviour on a non-Nerd-Font terminal, and at `columns < 40`.
