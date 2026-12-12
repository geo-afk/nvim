# Custom Explorer — Full Review and UI Rework Plan

Scope: everything under `lua/custom/explorer/` (18 files, ~8,600 lines, of which
1,641 are the icon table). Every module was read. The explorer was also rendered
headless against this repo to see what it actually draws, and three suspected
bugs were reproduced live (marked **[confirmed]**).

---

## 1. Summary

The explorer works and has a lot going for it: async directory scans, a
debounced render, follow-file, git status with diff stats, folder diagnostic
badges, marks, a project switcher, trash-backed delete and LSP rename
notifications. The code is careful and well commented.

The problems fall into four groups:

1. **Real bugs.** Folder diagnostic badges never appear on Windows, marking a
   file moves the cursor the wrong way, `-` leaves the file watcher on the old
   root, renames don't update imports or open buffers, and `git restore`'s
   confirmation is misleading on a destructive action.
2. **UI architecture.** The search box is a floating window laid over three
   blank lines at the top of the sidebar buffer. That one decision causes most
   of the complexity: hard-coded row offsets everywhere, a `scrolloff` hack,
   `redraw!` calls to clear "ghost frames", focus juggling on close, and
   re-entrancy guards in `layout.lua`. Together with the winbar, chrome uses 4
   of the sidebar's rows before the first file.
3. **Visual density.** Each tree level costs 3 columns, plus 2 for the sign slot
   and 2 for the icon. In the default 36-column sidebar a file three folders
   deep starts at column 16, leaving about 20 columns for its name. Git status
   and marks fight over the same 2-column slot.
4. **Duplication.** There are three hand-drawn "search box" UIs (sidebar,
   move picker, project picker), three fuzzy matchers, two copies of the popup
   highlight definitions, two clipboard-paste helpers, and a private icon table
   while `mini.icons` is already installed.

The recommendation is a staged rework: fix the bugs first (small, independent
changes), then rebuild the presentation layer around a plain sidebar buffer with
**no overlay window**, a compact visual language, and one shared picker/prompt
component. The data layer (`tree.lua`, `git.lua`, `project_store.lua`) can mostly
stay.

---

## 2. How it is built today

```
init.lua ── open/close/toggle, reveal, follow-file, watcher, session hooks
 ├─ state.lua        one global state table (S) shared by every module
 ├─ config.lua       defaults + keymaps
 ├─ tree.lua         async DFS walk → S.items (flat list with _prefix strings)
 ├─ render.lua       S.items → buffer lines + extmarks, cursor restore
 ├─ win.lua          sidebar split, ALL highlight groups, keymaps, winbar
 ├─ layout.lua       floating header window geometry/lifecycle
 ├─ search_ui.lua    header drawing + row/line offset helpers
 ├─ search.lua       live filter: insert-mode input in the header float
 ├─ actions.lua      open/split/add/delete/rename/copy/move/git/expand
 ├─ ui.lua           centred prompt/confirm/info/help popups
 ├─ move.lua         custom folder-picker float (own search box)
 ├─ projects.lua     project switcher float (own search box, own fuzzy)
 ├─ project_store.lua JSON persistence of pinned/recent projects
 ├─ git.lua          3 git processes → sign overlay + right-aligned +N -M
 ├─ diagnostics.lua  folder-level severity badges
 ├─ marks.lua        multi-select marks (files only)
 └─ icons.lua        1,641-line extension/filename → glyph + highlight table
```

Circular requires exist (`win ↔ actions`, `render ↔ search`, `init ↔ projects`)
and are worked around with in-function `require` calls. Every module reaches
into the global `S`, so there is no single owner of "what is on screen".

### What the sidebar actually renders (36 cols, headless dump)

```
 winbar →   󰉋  nvim    main
 row 1  →  ╭──────────────────────────────────╮   ← floating window
 row 2  →  │    Search files                 │   ← over 3 blank
 row 3  →  ╰──────────────────────────────────╯   ← buffer lines
 row 4  →    ├─ 󰉋 after
             ├─ 󰉋 docs
             ├─ 󰝰 lua
             │  ├─ 󰉋 config
             │  ├─ 󰝰 custom
             │  │  ├─ 󰝰 explorer
             │  │  │  ├─  actions.lua      ← name starts at col 16
             …
             󰘓 4 hidden files                  ← real buffer line
```

---

## 3. Bugs (fix first)

| # | Severity | Where | Problem |
|---|----------|-------|---------|
| B1 | High **[confirmed]** | `diagnostics.lua:84-109` | On Windows `nvim_buf_get_name()` returns `C:\…\file.lua` but tree items use `C:/…/file.lua`. The severity maps are keyed by the backslash path, so **no folder badge ever matches**. Live test: an error in `lua/custom/explorer/render.lua` painted 0 badges. Fix: `tree.norm()` the buffer name (and use `vim.fs.dirname` on the normalised path). |
| B2 | Medium **[confirmed]** | `actions.lua` `toggle_mark` | Clamps the next row to `#S.items + 1`, ignoring the 3 header lines. Marking the last file moved the cursor from `typos.toml` *up* to `nvim-pack-lock.json`. Fix: clamp to `search_ui.line_for_item(#S.items)`. |
| B3 | Medium | `actions.lua` `go_up` | Changes `S.root` but never restarts the file watcher (still watching the old root), never records the old root as recent, and never invalidates the git repo cache. |
| B4 | High | `actions.lua` `rename`, `move_paths` | Only sends `workspace/didRenameFiles`. Servers such as vtsls, gopls and rust-analyzer update imports in response to **`workspace/willRenameFiles`**, which must be sent *before* the rename, with the returned `WorkspaceEdit` applied. Imports are not updated today. Open buffers for renamed or moved files also keep the old name, so `:w` silently recreates the old file. |
| B5 | High | `actions.lua` `git_restore` | The prompt asks "Also restore staged changes? (y/N)" and the footer says `<Esc> no (working tree only)`. In reality `<Esc>` closes the popup and does nothing, while Enter (or anything other than `y`) **discards working-tree changes**. A destructive action is reachable by pressing Enter on what looks like a yes/no question, and nothing shows what will be lost. |
| B6 | Medium | `actions.lua` `delete` | Deleted files' buffers stay loaded, and saving one recreates the file. Also sends no `willDeleteFiles`/`didDeleteFiles`. |
| B7 | Medium | `git.lua:140` | `is_git_repo` only checks `<root>/.git`. If the root is a sub-folder of a repo (monorepo package, after `-`, `:Explorer path`), git status is never shown. Fixing this also needs path handling: `--porcelain` paths are relative to the repo top level, not to `-C root`. |
| B8 | Low | `git.lua` | Paths with non-ASCII characters come back C-quoted with octal escapes (`"caf\303\251.md"`), and the code only strips the quotes. Use `--porcelain=v1 -z`. Also `I` (ignored) is never produced because `--ignored` isn't passed, so the ignored icon/highlight is dead. |
| B9 | Medium | `win.lua:108-160` | `ensure_hl` returns early once `ExplorerNormal` exists, so the "project-aware accent" is computed once at first open and **never changes when you switch projects**, contrary to its comment. |
| B10 | Low | `ui.lua:204-207` | The default value of a prompt is typed in with `nvim_replace_termcodes` + `feedkeys`. A filename containing `<…>` sequences is interpreted as keys. Set the line text directly instead. |
| B11 | Low | `actions.lua` `expand_all` | Throws away the user's open folders, and expands *every* sub-directory including `.git`, `node_modules`, `vendor`, even when hidden files are off. The help popup says "expand one level", but the default depth is 2. |
| B12 | Low | `init.lua:576` | `<leader>e` is hard-coded, and `config.keymaps.toggle` is never read. The buffer-local `<leader>ef` (fit width) also makes `<leader>e` *inside* the explorer wait `timeoutlen` before toggling. |
| B13 | Low | `marks.lua` | A mark overlays the same 2-column slot as the git sign, so marked files hide their git status. Directories cannot be marked (`toggle` returns early), yet delete/move accept marked dirs. |

---

## 4. Robustness and performance

- **The file watcher is coarse.** `uv.new_fs_event` with `recursive = true`
  watches everything under the root, including `.git/` and `node_modules/`. Any
  event clears the **entire** scan cache and schedules a full rebuild plus three
  `git` processes. A `git fetch`, `npm install` or a build writing to `dist/`
  causes repeated full refreshes. Recursive watching is also unsupported by
  libuv on Linux, so this only works recursively on Windows/macOS. Better:
  invalidate only the directory the event names, ignore `.git/objects`, `.git/logs`
  and ignored folders, and refresh git only when `.git/index` or `HEAD` change.
- **The filter scans the disk serially.** In filter mode `tree.walk` visits every
  directory one at a time (each step is `vim.schedule` → `fs_scandir` → callback),
  including `node_modules`. The `MAX_INFLIGHT = 16` gate never engages because the
  walk is serial. On a large repo the first filter keystroke can take seconds.
  Better: get the file list once from `rg --files` / `fd` (respects `.gitignore`),
  cache it, and filter in memory with `vim.fn.matchfuzzypos` (C, fast).
- **No `.gitignore` awareness.** Only dotfiles are hidden. `node_modules`,
  `dist`, `target`, `__pycache__` always show. Most explorers grey out or hide
  ignored files.
- **Search results are not ranked.** Scores are computed but results stay in
  tree order, and the result count includes directories.
- **Rendering writes everything every time.** `_paint` replaces every line and
  re-creates every extmark (one `pcall` each) for every item, then git, marks,
  diagnostics and the active indicator each clear and re-add their own layer. A
  `nvim_set_decoration_provider` that colours only visible rows would make large
  trees cheap.
- **Windows file operations spawn Windows PowerShell 5.1** (`powershell`, not
  `pwsh`) per item for delete/recycle and single-file copy. Start-up is slow, and a
  multi-mark delete spawns one process per file in parallel. Prefer
  `vim.uv.fs_rename`/`fs_copyfile`/`fs_unlink` for plain operations and batch the
  recycle call into one process.
- **`redraw!`** is called after close and after header retries to clear ghost
  frames. It repaints the whole screen and visibly flickers. It exists only
  because of the overlay window.
- **Follow-file is spread over two autocmd sets** (`BufEnter/WinEnter/TabEnter`
  and `WinEnter/BufWinEnter`) that both write `S.active_buf_path`. It works
  because of registration order, which is fragile.

---

## 5. Redundancy and code quality

| Duplicate | Locations | Consolidate into |
|-----------|-----------|------------------|
| Search box drawn with box characters in buffer text | `search_ui.lua`, `move.lua`, `projects.lua` | one prompt component (see §7.4) |
| Fuzzy matching | `utils.strings.fuzzy_match`, `projects.fuzzy_score`, `move.apply_filter` (substring) | `vim.fn.matchfuzzypos` |
| Popup highlight groups | `win.ensure_hl` **and** `ui.ensure_hl` (first caller wins) | one `highlights.lua` |
| Clipboard paste helper | `ui.lua`, `search.lua`, `projects.lua` | one helper |
| "Disable completion in this buffer" | `win.make_buf`, `search.kill_completion`, `projects.open` | one helper |
| Icon table (1,641 lines) | `icons.lua` | `mini.icons` (already installed and loaded at startup), keep a small override table |
| Custom UI kit not used | `custom/ui/components/{input,list,picker,preview}` exist but the explorer only uses `ui.buffer/window/render` | reuse or delete |

Also:
- `state.lua` mixes persistent state, transient UI state and private flags
  (`_search_clear_on_leave`, `_post_search_row`). Splitting "model" (root, open
  dirs, items, git, marks) from "view" (windows, cursor, search UI) would remove
  most cross-module reaching.
- Comments like "Fixes applied vs original" and "Changes vs original" in
  `tree.lua`, `render.lua`, `git.lua` describe history, not behaviour. Git has
  that history; the comments can go.
- The hard-coded language colours (Go `#00ADD8`, Rust `#DEA584`, …) ignore the
  active colorscheme.

---

## 6. What current explorers do

| Explorer | Model | Ideas worth borrowing |
|----------|-------|----------------------|
| **oil.nvim** | Directory as an editable buffer; `:w` applies the changes | Rename, create, move and delete by *editing text*. No popups for file operations. A confirmation list of the pending operations before anything touches disk. |
| **fyler.nvim** | oil-style editing, but as a tree | The same editing model applied to a tree like yours: rename in place, `dd`/`p` to move. |
| **mini.files** | Miller columns (parent → current → preview) in floats | Columns and preview; edit-to-operate with a synchronisation step; no sidebar. |
| **snacks.nvim explorer** | A *picker* presented as a sidebar | The same list/filter/preview engine for the tree, file search and project switching; git and diagnostics shown as right-hand indicators; folders with errors auto-open; one consistent layout system. |
| **neo-tree.nvim** | Sidebar with sources (files, buffers, git status) | Source tabs in the header; a git-status view listing only changed files; a configurable component pipeline for each row. |
| **nvim-lsp-file-operations / yazi.nvim** | Glue between explorer operations and LSP | The correct rename order: `willRenameFiles` → apply edit → rename on disk → `didRenameFiles`. |

The common direction: **less chrome, more content**; status shown at the right
edge, not in front of the name; **one** filtering/picking component; file
operations either inline (oil/fyler) or in small prompts anchored to the row,
not modals in the middle of the screen.

---

## 7. UI rework proposal

### 7.1 Principles

1. **No overlay windows on the sidebar.** The sidebar is one normal split with
   one buffer. Item *i* is buffer line *i* (or *i + 1* with a root row). All the
   `HEADER_LINES`/`ITEM_ROW_OFFSET` arithmetic, `layout.lua`, the `scrolloff`
   trick and the `redraw!` calls go away.
2. **Names first.** Indentation is 2 columns per level, drawn with subtle
   indent guides. The icon sits directly before the name. Git status, diff
   stats, diagnostics and marks live in a right-hand gutter.
3. **Chrome lives in the winbar and statusline.** These are drawn for free, never
   scroll and need no window management.
4. **One prompt/picker component** used for filtering, moving, projects and
   input, anchored to the sidebar instead of floating in the middle of the
   editor.
5. **Colours come from the theme**, derived once per `ColorScheme` and project
   switch, with no hard-coded hex values.

### 7.2 Proposed sidebar layout (36 cols)

```
  nvim   main ↑1  ●3 +2          ← winbar: root · branch · ahead · changes
──────────────────────────────────
 󰝰 nvim                           ← root row (optional), collapsible
   󰉋 after
   󰉋 docs
   󰝰 lua                        ●  ← folder: has errors (red dot, right)
   │ 󰉋 config
   │ 󰝰 custom                   M
   │ │ 󰝰 explorer               M
   │ │ │  actions.lua      +12 -3 ← diff stat, right gutter
   │ │ │  config.lua
   │ │ │  render.lua    ▍ +40 -8 ← active file: accent bar + bold
   │ │ │  tree.lua        ✓       ← marked: check in right gutter
   󰈙 README.md                  ?  ← untracked
   󰈙 nvim-pack-lock.json        M
   ╌╌ 4 hidden · . to show ╌╌     ← dim footer, not selectable
──────────────────────────────────
 󰉋 lua/custom/explorer  14 items   ← statusline (or winbar right side)
```

What changes compared with today:

- The name of a file three levels deep starts at column **9** instead of 16.
- Indent guides (`│`) use a very low-contrast colour and are *not* drawn for the
  last child's descendants; no `├─`/`╰─` elbows, which double the width.
- Git status shows as a single letter or glyph in the right gutter, with the
  diff stat next to it on files and the highest status on folders.
- Diagnostics show as a coloured dot on folders and, optionally, files.
- The active file gets a left accent bar (`▍`) plus bold, instead of a full-row
  tint that is hard to tell apart from the cursor line.
- The hidden-files line becomes a dim footer with the key that reveals them.

### 7.3 Filtering (`/`)

Replace the floating header with the standard Neovim pattern of a **prompt at
the bottom of the sidebar** (a 1-line split, or a float anchored with
`relative = "win"` to the sidebar's last row):

```
   │ │ │  render.lua
   │ │ │  search.lua            ← matched chars highlighted in name
   │ │ │  search_ui.lua
──────────────────────────────────
   sear▏                3 / 58  ← prompt, count on the right
```

- Results stay in tree form (folders shown only when they contain matches).
  `<C-n>`/`<C-p>` move, `<CR>` opens, `<C-v>`/`<C-s>`/`<C-t>` open in splits.
- Matching uses `vim.fn.matchfuzzypos` on the relative path, so `exp/ren`
  finds `explorer/render.lua`, and the best match is selected first.
- The file list comes from `rg --files` / `fd` (respects `.gitignore`), cached
  per root and invalidated by the watcher, so typing never touches the disk.
- `<Esc>` restores the previous tree state exactly (open folders, cursor).

### 7.4 One prompt / picker component

Today: centred 60-column prompt (`ui.lua`), hand-drawn move picker
(`move.lua`), hand-drawn project picker (`projects.lua`). Proposed: one module
with two shapes.

- **Inline input** for create/rename/copy. A 1-line float positioned *on the
  row being edited* (`relative = "win"`, `bufpos = {row, name_col}`), pre-filled
  with the name and the base name selected (stem without extension):

  ```
     │ │ │  render.lua
     │ │ │ ╭ Rename ───────────────╮
     │ │ │ │ render_v2.lua▏       │
     │ │ │ ╰ ⏎ apply · Esc cancel ╯
  ```

- **Picker** for move-to-folder and projects: a float attached to the sidebar's
  right edge (or centred if the editor is narrow), with a native `border`,
  `title` and `footer` instead of box characters written into the buffer, a
  prompt line, a list, and an optional preview pane.

### 7.5 Edit-to-operate mode (optional, high value)

Borrowing from oil.nvim and fyler.nvim: a key (e.g. `ge`) makes the tree
buffer editable. Changing a name renames; `dd` + `p` moves; `o` + typing creates;
deleting a line deletes. `:w` (or `<CR>`) shows a summary float of the pending
operations to confirm:

```
╭ Apply 3 changes ──────────────────╮
│  RENAME  render.lua → paint.lua   │
│  MOVE    marks.lua → ui/          │
│  DELETE  old_layout.lua (trash)   │
╰ y apply · n discard · Esc back ───╯
```

This replaces most of the popups and makes multi-file operations natural. It
can be built on the same flat `S.items` model: diff the edited lines against
the items by a hidden per-line id (an extmark), as oil does.

### 7.6 Other UI pieces

- **Help (`?`)**: a compact two-column cheat sheet anchored to the sidebar,
  generated from the keymap table (with `desc` set on every map so which-key
  shows the same text).
- **Preview (`p` / `<Tab>`)**: a float to the right of the sidebar showing the
  file with syntax highlighting (`vim.treesitter.start` on a scratch buffer) or
  the folder's contents. Follows the cursor while open.
- **Confirmations** for destructive actions list exactly what will happen
  (paths, "to Recycle Bin" vs "permanently", files with unstaged changes), with
  `y`/`n` as single keys, no Enter-to-submit text prompt.
- **File info (`i`)**: same anchored float; add git last-commit line (`git log
  -1 --format=…`) and line count for text files.
- **Empty and loading states**: show "Loading…" for slow scans and "Not a git
  repository" in the winbar when git is absent, rather than nothing.
- **Highlights**: one `highlights.lua` that derives every group from the theme
  (`Normal`, `NormalFloat`, `Directory`, `Comment`, `Diagnostic*`, `Added`/
  `Changed`/`Removed`), re-run on `ColorScheme` *and* on root change, and links
  rather than copies where possible so themes can override them.

---

## 8. Feature gaps worth adding

| Feature | Why |
|---------|-----|
| `.gitignore` awareness (dim or hide ignored) | The biggest usability gap in large repos |
| Open folder as root (`<C-]>` / `.` on a dir) | Quick zoom into a package |
| Cut/copy/paste clipboard (`x`, `y`, `p`) | Faster than the move picker for one-off moves |
| Undo for the last file operation | Safety net, cheap with trash + a log |
| Sort modes (name, type, modified, size) | Common request |
| Git-changes-only view | Review changed files quickly (neo-tree's git source) |
| Open with system app (`gx`) | `vim.ui.open(path)` is built in |
| LSP create/delete notifications | `willCreateFiles`/`didCreateFiles`, same for delete |
| Auto-open folders containing errors | snacks.nvim does this; complements B1 |

---

## 9. Suggested plan

**Phase 1 — bug fixes (small, independent; no UI change)**
B1, B2, B3, B5, B9, B10, B12, B13 are each a few lines. B4/B6 (LSP rename
handshake, buffer renames/wipes) is one focused change in `actions.lua`.
B7/B8 (git root and `-z` parsing) is one change in `git.lua`.

**Phase 2 — foundations**
1. `highlights.lua`: one theme-derived highlight module; delete both
   `ensure_hl` copies and the hard-coded language colours.
2. Swap `icons.lua` for `mini.icons` plus a small override table.
3. A file index from `rg --files`/`fd` with `.gitignore` support, and
   `matchfuzzypos` for every filter.
4. A targeted watcher: per-directory cache invalidation, ignore `.git` internals
   and ignored folders, refresh git only on `index`/`HEAD` changes.

**Phase 3 — UI rework**
1. Remove the header overlay (`layout.lua`, most of `search_ui.lua`); items
   start at line 1; winbar carries root/branch/counts.
2. New row renderer: 2-column indent guides, right gutter for git/diag/marks,
   active-file accent bar; a decoration provider for visible-row highlighting.
3. Bottom-anchored filter prompt with ranked, path-aware results.
4. One prompt/picker component; rebuild rename/create/copy as inline inputs and
   move/projects as pickers; delete `move.lua`/`projects.lua` drawing code.
5. Preview float and generated help.

**Phase 4 — optional**
Edit-to-operate mode (§7.5), git-changes view, sort modes, undo.

Each phase leaves the explorer working, and Phase 1 is worth doing even if the
rework is postponed.

---

### Sources

- [oil.nvim](https://github.com/stevearc/oil.nvim)
- [fyler.nvim documentation](https://docsearch.algolia.com/mcp/docs/repo/fylerorg/fyler.nvim)
- [mini.files README](https://raw.githubusercontent.com/nvim-mini/mini.nvim/main/readmes/mini-files.md)
- [snacks.nvim](https://github.com/folke/snacks.nvim)
- [neo-tree.nvim documentation](https://docsearch.algolia.com/mcp/docs/repo/nvim-neo-tree/neo-tree.nvim)
- [Neovim file explorers (Paweł Grzybek)](https://pawelgrzybek.com/neovim-file-explorers/)
- [nvim-lsp-file-operations](https://github.com/antosha417/nvim-lsp-file-operations)
- [yazi.nvim documentation (rename flow)](https://docsearch.algolia.com/mcp/docs/repo/mikavilpas/yazi.nvim)
