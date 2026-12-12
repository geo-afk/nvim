# Autoclose and Code Actions — Review and Improvement Plan

Scope: `lua/custom/autoclose/` (6 files, ~900 lines), `lua/custom/code_action/`
(5 files, ~2,200 lines) and the related `lua/custom/lightbulb.lua` (191 lines).
Every file was read. Behaviour was tested live with the real config by typing
through the actual mappings (headless, `nvim_feedkeys` with typed keys) and by
inspecting real LSP sessions (lua_ls, typos_lsp, codebook). Findings marked
**[confirmed]** were reproduced.

---

## 1. Summary

Both modules are ambitious and mostly well-structured: autoclose has treesitter
context checks, quote parity, tag closing and a surround toolkit; the code-action
picker groups actions by kind, shows per-server badges, supports
`codeAction/resolve`, filtering and a diff preview.

The main problems:

1. **Autoclose corrupts code in common cases.** The `>` tag-closer runs in every
   filetype, so C++/TypeScript/Rust/Java generics get bogus closing tags.
   Inserted pairs break undo and `.` repeat, `<CR>` leaves Insert mode, and
   pairing fires in prompt buffers.
2. **Code actions send the wrong context to servers.** Visual ranges are off by
   one column (and linewise selections are not expanded), and the per-client
   diagnostic filter never matches on 0.12, so every server receives every
   other server's diagnostics.
3. **The lightbulb is noisy and racy.** It sends Neovim-format diagnostics to
   servers, sends one client's position encoding to all clients, lets an empty
   reply from one server hide another's actions, and counts spelling-server
   actions (typos_lsp, codebook) that exist on almost every line.
4. **Duplication.** Code actions and the lightbulb each have their own request
   code; the code-action picker is a fourth hand-built floating picker
   alongside the explorer's shared `picker.lua`.

Recommended order: fix the autoclose correctness bugs first (small, independent),
then the code-action/lightbulb request layer (one shared module), then the UX
improvements.

---

## 2. Autoclose

### 2.1 How it works today

```
init.lua      global insert-mode expr maps for ( [ { " ' ` ) ] } > <BS> <CR>,
              surround maps (<leader>aa/ad/ar/an), :AutoCloseToggle
config.lua    pairs, closers, disabled filetypes, ignored TS node types
rules.lua     can_close(): enabled? filetype? TS comment/string? next char
              alnum? escaped? quote after word char? line balanced?
handlers.lua  quote / close skip-over, <BS> pair delete, <CR> expansion,
              > tag close
ts.lua        get_node / ancestor-type checks / pair-node heuristics
surround.lua  wrap word / visual / TS node, delete / replace nearest pair
```

### 2.2 Bugs

| # | Severity | Where | Problem |
|---|----------|-------|---------|
| A1 | High **[confirmed]** | `handlers.lua` `handle_tag_close`, `init.lua` global `>` map | Runs in **every** filetype and treats any `<word` before the cursor as an HTML tag. `std::vector<int>` became `std::vector<int></int>`; `Array<string>` became `Array<string></string>`. The same applies to Rust/Java/C#/Go generics, Lua/shell comparisons, etc. HTML/JSX/TSX already have `nvim-ts-autotag` (plugins/ts-autotag.lua), which does this with real treesitter context. Fix: delete the `>` mapping, or restrict it to markup filetypes that ts-autotag does not cover (xml?). |
| A2 | High **[confirmed]** | all handlers returning `<Left>` / `<Right>` | In Insert mode `<Left>`/`<Right>` start a new undo step and break `.`. Typing `foo(bar` then `u` left `foo()`; `.` on another line inserted only `bar`. Use `<C-g>U<Left>` / `<C-g>U<Right>`, which move without breaking the undo/redo sequence on the same line (what mini.pairs and nvim-autopairs do). |
| A3 | Medium **[confirmed]** | `handlers.lua` `handle_cr` | `"<CR><Esc>O"` leaves Insert mode: `InsertLeave` fired twice for one `{<CR>`. Everything hooked on InsertLeave runs (LuaSnip unlinks the snippet session in `plugins/snippets.lua`, the relative-number toggle, diagnostics refresh, blink closes). Use `"<CR><C-o>O"` (stays in Insert mode). |
| A4 | Medium **[confirmed]** | `rules.lua` / `handlers.lua` `is_active` | Only `filetype` is checked, not `buftype`. In the explorer's picker prompt, typing `(` produced `()`; the same happens in the explorer filter prompt, rename/new inputs, Telescope-less prompts and terminal-adjacent buffers. Skip buffers with `buftype` `prompt`/`nofile`/`terminal` (and the `explorer_*` filetypes) unless opted in. |
| A5 | Medium | `rules.lua` `is_balanced` | Counts the whole line, ignoring the cursor position and strings/comments on the line: `print("(")` then typing `(` elsewhere never pairs; an unrelated unmatched `)` later on the line also disables pairing. Count only around the cursor, and skip characters inside string/comment nodes (the TS node is already available). |
| A6 | Low | `rules.lua` `is_balanced` | `\\` handling skips the next character even outside strings (e.g. Windows paths, LaTeX), and does not treat `\\\\` correctly. |
| A7 | Low | `handlers.lua` `handle_backspace` | Deletes both characters whenever the char before is an opener and the next is its closer, even when the two were typed separately (e.g. `''` in `it''s` loses both quotes on one `<BS>`). Restrict the pair delete for quotes to positions where pairing would have been allowed. |
| A8 | Low | `ts.lua` `has_ancestor_type` | Uses `ntype:find(t)` with Lua patterns: config entries are treated as patterns, and `"string"` matches unrelated types such as `string_interpolation` children (inside `${ }` you *do* want pairs). Use exact names plus an explicit "string-like" list per language, and stop at interpolation nodes. |
| A9 | Low | `surround.lua` `visual_surround` | Blockwise (`<C-v>`) selections are treated as charwise; the end column is computed with `+1` byte, which splits multi-byte characters at the end of a selection; linewise selections include trailing whitespace. |
| A10 | Low | `surround.lua` delete/replace | `get_pair_node` matches node types by substring (`"element"`, `"template"`, `"string"`, `"body"`…). `"body"` makes a function body count as a pair; delete then removes the first and last child of the body (e.g. the first and last statement in some grammars). Use per-language delimiter checks: the first/last child must be a single delimiter token (`(`, `[`, `{`, quote, tag). |
| A11 | Low | `init.lua` | `<leader>an` is hard-coded (not in `config.keymaps`); `markdown_fence` in config is never used. |

### 2.3 Design gaps

- **Global insert maps for 12 keys.** Every `(`, `"`, `<BS>` and `<CR>` in every
  buffer runs Lua, and `can_close` calls `vim.treesitter.get_node()` (a parse
  check) per keystroke. Buffer-local maps attached on `BufEnter`/`FileType` for
  enabled buffers would make disabled buffers truly untouched and let filetypes
  have their own rules.
- **No per-filetype rules.** Lisp-like `'`, Rust lifetimes `'a`, OCaml/F#
  comments `(*`, Python triple quotes `"""`, Markdown `` ``` `` fences, Lua
  `[[ ]]`, Go raw strings and template literals all need small rules.
  nvim-autopairs solves this with a rule DSL; mini.pairs with per-buffer
  `neigh_pattern`s.
- **Surround is word-only in Normal mode.** No operator form (`ys{motion}`
  like mini.surround / nvim-surround), no `.` repeat, and the prompt is a
  `getcharstr()` echo rather than a visible hint.
- **Duplication with plugins already installed.** `nvim-ts-autotag` already
  closes/renames HTML/JSX tags; `blink.cmp` handles `<CR>` when its menu is
  open (autoclose checks this, good) and can add brackets after accepting a
  function completion (`completion.accept.auto_brackets`), which can double
  up with `(` pairing.

### 2.4 What other plugins do

| Plugin | Notes worth borrowing |
|--------|----------------------|
| **mini.pairs** | Tiny, fast; per-pair `neigh_pattern` regex for "pair only when neighbours match"; uses `<C-g>U` movement; `<CR>` = `<CR><C-o>O`; buffer-local overrides. |
| **nvim-autopairs** | Rule DSL (`Rule("$", "$", "tex")`), `check_ts` with per-language node lists, fast-wrap (`<M-e>` to wrap the next token), integrates with completion `<CR>`. |
| **blink.pairs** (Saghen) | Treesitter/parser-aware pairing with rainbow highlighting in one plugin; Rust core (prebuilt binary). |
| **mini.surround / nvim-surround** | Operator-pending surround (`sa{motion}`, `ds`, `cs`), dot-repeatable, tree-sitter text objects. |

### 2.5 Recommended changes

**Phase A — correctness (small, independent)**
1. Drop the global `>` tag-closer (A1); rely on nvim-ts-autotag.
2. `<C-g>U<Left>` / `<C-g>U<Right>` everywhere (A2).
3. `<CR><C-o>O` (A3).
4. Skip non-file buffers and explorer prompts (A4).
5. Cursor-aware, string/comment-aware balance check (A5, A6).

**Phase B — structure**
6. Buffer-local mappings set on `FileType` for enabled buffers; disabled
   filetypes and `:AutoCloseToggle` then simply remove them.
7. Small per-filetype rule table (lua `[[`, python `"""`, markdown fences,
   rust lifetimes, lisp quotes) with a `neigh_pattern`-style predicate.
8. Exact node-type lists per language (A8) and delimiter-token checks for
   surround delete/replace (A10).

**Phase C — features**
9. Operator surround (`<leader>as{motion}{char}`) with dot-repeat via
   `operatorfunc`; visible prompt (`vim.ui` / a small float showing choices).
10. Fast-wrap: after typing `(`, `<M-e>` wraps the next word/node.
11. Optional rainbow-delimiter integration is already there via
    `plugins/rainbow.lua`; nothing to add.

---

## 3. Code actions

### 3.1 How it works today

```
init.lua       config, M.open(): detect visual range, request, open window
lsp.lua        request(): one textDocument/codeAction per client, timeout,
               aggregate; apply(): resolve if needed, edit then command
kinds.lua      kind → icon / badge
highlight.lua  highlight groups, per-server colour badges
window.lua     grouped picker (quickfix / refactor / source / other), filter,
               preview (summary, unified diff, live buffer diff), keymaps
lightbulb.lua  separate CursorHold requester that shows a sign
```

### 3.2 Bugs

| # | Severity | Where | Problem |
|---|----------|-------|---------|
| C1 | High **[confirmed]** | `lsp.lua` `diagnostics_for_range` | Filters diagnostics by matching namespace names against `vim_lsp_(%d+)`. On 0.12 they are named `nvim.lsp.<server>.<id>` (seen: `nvim.lsp.lua_ls.6`, `nvim.lsp.typos_lsp.2`, `nvim.lsp.codebook.1`). The filter never matches, so each server receives **all** servers' diagnostics in `context.diagnostics`. Use `vim.lsp.diagnostic.get_namespace(client.id)` and `vim.diagnostic.get(bufnr, { namespace = ns })` (what `vim.lsp.buf.code_action` does). |
| C2 | High **[confirmed by API]** | `init.lua` `M.open` visual range | Builds `{row, col}` with **1-based** columns (`getpos("v")[3]`, `cursor + 1`), but `vim.lsp.util.make_given_range_params` expects mark-indexed positions (0-based columns, inclusive end; it adds 1 itself). The range is shifted one character right. Linewise `V` selections are sent as the cursor columns instead of whole lines. Use `vim.fn.getpos("v")`/`getpos(".")` → `{row, col - 1}`, and for `V` use `{start_row, 0}` / `{end_row, #line}`. |
| C3 | Medium | `window.lua` `build_rows` | Sorts actions alphabetically within each group (preferred first). Servers return actions in relevance order (gopls, vtsls, rust-analyzer put the likely fix first); alphabetical order hides it. Keep server order; preferred first. |
| C4 | Medium | `lsp.lua` `do_apply` | `exec_cmd(cmd, { bufnr = 0 })` uses whatever buffer is current when the command runs; pass the source buffer. A command-only action from a client that disconnected meanwhile silently falls back to "the first client of buffer 0". |
| C5 | Medium | `window.lua` module-level `is_open` + `:CodeActionMenuReset` | A single global flag guards against double-open; an error between `is_open = true` and the close path leaves the menu "stuck" (hence the reset command). Tie state to the window (close on `WinClosed`) instead of a global. |
| C6 | Low | `lsp.lua` `request` | Requests every attached client, including spelling servers; their "Add to dictionary"/"Change spelling to…" actions flood the list on every line. Offer `ignore_clients` / kind filters (`context.only`). |
| C7 | Low | `init.lua` `<leader>ca` | Two mappings existed for `<leader>ca` (fixed in the config review); `custom.code_action` is loaded on `LspAttach` but maps globally, so `<leader>ca` in a non-LSP buffer reports "No LSP clients" — fine, but it could fall back to `vim.ui.select` of nothing quietly. |

### 3.3 Lightbulb bugs

| # | Severity | Problem |
|---|----------|---------|
| L1 | High | `context.diagnostics = vim.diagnostic.get(bufnr, { lnum = line })` sends **Neovim** diagnostic objects (`lnum`, `col`, `bufnr`…) where the spec requires **LSP** diagnostics (`range`, `severity`, `code`, `data`). Servers that match quick-fixes by diagnostic (gopls, rust-analyzer, eslint) find nothing, so the bulb misses real fixes. Use the per-client namespace + `user_data.lsp`. |
| L2 | Medium | Builds params with the **first** client's `offset_encoding` and sends them to all clients via `buf_request` (mixed utf-8/utf-16 servers get wrong columns). |
| L3 | Medium | `buf_request` calls the handler once per client; an empty/err reply from *any* client calls `M.clear()`, so the bulb flickers off when e.g. lua_ls has actions but codebook replies empty. Use `buf_request_all` and decide once. |
| L4 | Medium **[confirmed]** | typos_lsp and codebook advertise code actions; their spelling actions exist on most lines, so the bulb is almost always on. VS Code only asks for `context.only = { "quickfix" }` for the bulb. Ask for quickfix (and maybe refactor) only, and ignore spelling clients. |
| L5 | Low | Runs on `CursorHoldI` too (requests while typing), and `ignore_ft` contains `"explorer"` but not the new explorer prompt filetypes. |

### 3.4 What other plugins do

| Plugin | Notes worth borrowing |
|--------|----------------------|
| **tiny-code-action.nvim** | Several picker backends (`vim.ui.select`, snacks, telescope, fzf-lua, its own buffer picker); diff backends (vim, delta, difftastic); kind filters; signs per kind. |
| **actions-preview.nvim** | Diff preview of the resulting text edits; notes that some servers return only commands (no previewable edit). |
| **fastaction.nvim** | Single-key selection (letters/numbers assigned per action, stable keys for common titles like "Organize imports"). |
| **nvim-lightbulb** | `ignore = { clients = { … } }`, `action_kinds` filter, `actions_without_kind`, a user `filter` function; VS Code-style quickfix-only request. |
| **Built-in `vim.lsp.buf.code_action`** | `filter`, `apply = true` for a single match, `context.only`, correct per-client diagnostics and range handling. |

### 3.5 Recommended changes

**Phase A — correctness**
1. Per-client diagnostics via `vim.lsp.diagnostic.get_namespace` (C1, L1).
2. Correct visual / linewise ranges (C2).
3. Keep server order (C3); pass the source buffer to commands (C4).

**Phase B — one request layer**
4. New `code_action/request.lua` used by both the picker and the lightbulb:
   per-client params (own encoding, own diagnostics), `context.only` support,
   `ignore_clients` (default: typos_lsp, codebook for the bulb), aggregate with
   one callback (`buf_request_all` semantics), cancellation of the previous
   request when the cursor moves.
5. Lightbulb on top of it: quickfix-only by default, Normal mode only,
   per-buffer last-line cache, one decision per request (L2–L5).

**Phase C — UI**
6. Rebuild the picker on the explorer's `picker.lua` (prompt + list, fuzzy
   filter, beside the cursor) so all floating pickers behave alike, keeping
   kind groups as headers and server badges as hints.
7. Quick keys: `1`–`9` (or fastaction-style letters) apply directly; a
   "preferred" action gets `<CR>` by default.
8. Preview: keep the existing diff code (it is good), shown in the picker's
   preview slot; fall back to "command only — no preview" clearly.
9. State tied to the window (C5); drop `:CodeActionMenuReset`.

---

## 4. Suggested order

1. Autoclose Phase A (five small fixes).
2. Code actions Phase A (three fixes).
3. Shared request layer + lightbulb rewrite (Phase B).
4. Autoclose structure (Phase B) and code-action picker on `picker.lua`
   (Phase C).
5. Operator surround and fast-wrap (autoclose Phase C).

---

### Sources

- [mini.pairs README](https://raw.githubusercontent.com/nvim-mini/mini.nvim/main/readmes/mini-pairs.md)
- [nvim-autopairs](https://github.com/halftan/nvim-autopairs)
- [blink.pairs](https://github.com/redxtech/blink.pairs)
- [tiny-code-action.nvim](https://dotfyle.com/plugins/rachartier/tiny-code-action.nvim)
- [actions-preview.nvim](https://www.github.com/aznhe21/actions-preview.nvim)
- [nvim-lightbulb](https://uithub.com/kosayoda/nvim-lightbulb)
- [lspsaga lightbulb issue on quickfix-only requests](https://www.github.com/nvimdev/lspsaga.nvim/issues/1413)
- [ruff-lsp issue: VS Code lightbulb requests only quickfix](https://github.com/astral-sh/ruff-lsp/issues/91)
- [gopls code_action.go (Context.Only handling)](https://go.googlesource.com/tools.git/+/refs/heads/master/gopls/internal/server/code_action.go)
