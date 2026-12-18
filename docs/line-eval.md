# Eval: `lua/custom/statusline` + `lua/custom/tabline` — 2026-12-17

Scope: 18 modules, 3,938 LOC · **Neovim v0.13.0** · Verdict: **Ship with fixes** (one was a live breakage, now fixed)

---

## Correction to the cmdline audit

`docs/cmdline-eval.md` says Neovim 0.12.6. **This machine runs v0.13.0.** The earlier reading
was taken before an upgrade during the session; every measurement in this document is from
0.13.0. The cmdline findings still hold — `vim._core.ui2.cmdline` and the completion costs
were re-confirmed — but the version string in that document and in the Phase 0/2/4 commit
messages is wrong.

---

## Headline: the tabline was half-initialised on every startup

`lua/custom/tabline/init.lua` registered an autocmd for **`BufModifiedSet`**, which does not
exist in Neovim 0.13 — of 150 events, none matches. `nvim_create_autocmd()` rejects it, and
`nvim_utils.autocmd()` (`lua/utils/nvim.lua:12-18`) does not `pcall`, so it threw.

`setup_autocmds()` was called *last* in `M.setup()`, so everything from that line onward was
lost:

| | Before | After |
|---|---|---|
| `tabline.setup()` | throws | completes |
| `:TablineNext` `:TablinePrev` `:TablineClose` `:TablineMoveLeft` `:TablineMoveRight` | **all missing** | registered |
| `ColorScheme` hook (re-applies tabline highlights) | **missing** → stale colours after `:colorscheme` | present |
| modified-indicator refresh | **missing** — the thing the event was for | `OptionSet` / `modified` |
| tabline renders | yes | yes |

The tabline still *drew*, which is why this was invisible. Verified by running `setup()` and
enumerating commands and autocmds before and after.

Fixed by using `OptionSet` with `pattern = "modified"` — strictly better than the old event,
since it also catches programmatic resets — and by moving `setup_commands()` **before**
`setup_autocmds()` so a rejected event can never again take the commands as collateral.

A scan of every autocmd this config registers found **one** invalid event in 46 distinct
names, and this was it. `tests/line_spec.lua` now validates all of them against the running
Neovim, which is the durable guard for the class: reintroducing `BufModifiedSet` fails the
spec (verified).

---

## Second finding: the tabline bridge was unguarded

`statusline.eval()` wraps the render in `pcall` and degrades to `" [statusline error: …] "`.
`tabline.render()` called `_render.render()` bare. Both are wired as expressions —
`vim.o.tabline = "%!v:lua.require'custom.tabline'.render()"` — so a throwing component does
not fail once, it fails on **every redraw**:

```
redrawtabline -> E5108: Lua: ... boom: a component blew up
```

Measured before and after; `redrawtabline` now returns cleanly with a visible marker instead.

---

## Performance: better than expected, and the caching optimises the wrong half

Measured on 0.13.0, 160 columns, a 400-line Lua buffer.

| | Cost |
|---|---:|
| statusline render, all components cached | 0.206 ms |
| statusline render, all components dirty | 0.194 ms |
| tabline render (flat from 1 to 80 buffers) | 0.87–1.05 ms |
| `statusline.eval()` (the bridge) | 0.100 ms |
| per-component when dirty | 0.094–0.173 ms |

Three things worth knowing:

- **No blocking subprocess calls anywhere.** No `vim.fn.system`, no `io.popen`, no
  `systemlist` in either subsystem — the git component is already async with a TTL cache.
  That is the single most common statusline defect and this config does not have it. The
  spec now asserts it stays that way.
- **The dirty-flag cache buys almost nothing.** Cached (0.206 ms) is not faster than fully
  dirty (0.194 ms), because the components are already cheap; the fixed cost is the layout
  pass (`build_items` → `fit` → `join_items`), which runs unconditionally. `init.lua` carries
  a 32-line header explaining the partial-update design, and `builder.lua` a cost table — the
  machinery is sound and correct, it just optimises the half that was not expensive. Worth
  knowing before adding more of it.
- **Tabline costs ~4× the statusline and does not scale with buffer count** (0.9 ms at 1
  buffer, 0.98 ms at 80). Name lookups are cached per buffer; the 259 `fnamemodify` calls in
  a first measurement were a cold-cache artifact, not a leak. At 20 buffers a render makes
  21 `nvim_get_option_value`, 50 `nvim_buf_is_valid` and 10 `nvim_buf_get_name` calls. ~1 ms
  on every redraw is acceptable but is the largest single item in the redraw path.

A suspicion that did **not** survive measurement: `file.lua:206,290` call `vim.fn.getfsize()`,
which looked like a filesystem stat on the render path. Instrumented, it is called **zero**
times, including on a dirty `file` render — the variant holding it is not selected at normal
widths. Not a finding.

---

## Remaining findings

| # | Severity | Finding | Evidence | Fix |
|---|---|---|---|---|
| L1 | **Fixed** | `BufModifiedSet` aborted `tabline.setup()`, losing 5 commands and the ColorScheme hook | `tabline/init.lua:180`; 0 of 150 events match | `OptionSet`/`modified`; commands registered first |
| L2 | **Fixed** | Unguarded tabline eval bridge → `E5108` every redraw | `tabline/init.lua:34-39` vs `statusline/init.lua:101-108` | `pcall`, degrade to a marker |
| L3 | High | No tests for 3,938 LOC, in a repo with a harness and now 19 suites | `tests/run.ps1` | `tests/line_spec.lua` added (this change) |
| L4 | **Withdrawn** | The LSP spinner runs a 150 ms `uv` timer that calls `redrawstatus` while any progress token is live. Upstream advises `vim.lsp.status()` is cheap and `redrawstatus` on `LspProgress` is the supported hook; a self-driven timer redraws even when nothing changed | `statusline/components/lsp.lua:79-106` | Drive off `LspProgress` and keep the timer only for the spinner glyph |
| L5 | **Fixed** | `pulse_redraw()` fired `steps` redraws at `interval` ms on every `ModeChanged` and `BufEnter`, regardless of change. Nothing interpolates between frames, so four of five renders were byte-identical. Now stops as soon as two consecutive renders agree: **measured 7 → 3** `redrawstatus` calls per `ModeChanged` | `statusline/init.lua:74-96` | done |
| L6 | Medium | The dirty-flag cache does not pay for itself (above). The layout pass is the fixed cost | measurements above | Cache the laid-out string keyed on (width, bufnr, active) rather than per component |
| L7 | **Fixed** | augroup renamed `TablinePlugin` → `CustomTabline` | `tabline/init.lua:158` | done |
| L8 | Low | Mixed abstraction in `components/file.lua` (351 lines): path shortening, icon lookup, size formatting and variant assembly in one module | — | Split the pure formatters out, as `cmdline/core/` now does |

---

## L4 withdrawn on re-examination

L4 claimed the LSP spinner's 150 ms timer redraws "even when nothing changed". Reading it
again: the timer self-stops when the last progress token clears, each tick genuinely
advances the spinner glyph, and `redraw_fn` is the 16 ms-gated `schedule_redraw`. A redraw
per frame is what an animated spinner requires. The upstream advice about `LspProgress` +
`redrawstatus` concerns progress *messages*, which is a different mechanism. There is no
defect here and no change was made.

## A guard for the second 0.13 class

The autocmd-event check caught `BufModifiedSet`. Nothing would have caught the removed ui2
config keys, which were the more damaging of the two. `tests/line_spec.lua` now extracts the
`ui2.enable()` argument from `lua/config/ui.lua`, re-applies it, and requires that it not
raise; it also checks the `'messagesopt'` value is accepted. Reintroducing
`msg.msg.timeout` fails the spec (verified).

## What was not checked

- Visual correctness at narrow widths (the `< 42`, `< 50`, `< 56`, `< 74` tiers) — the width
  tiers are exercised only for cost, not appearance.
- Behaviour with no Nerd Font.
- The mouse handlers in `tabline/mouse.lua` (81 lines) — click regions were not exercised.
- Contrast of the statusline/tabline highlight pairs; there is still no validator (same gap
  as the cmdline audit).
