# Neovim 0.12 Configuration

This repository is a personal Neovim setup built around **Neovim 0.12**, the
native **`vim.pack`** plugin manager, and a fairly large set of **custom UI
modules** that replace or extend the stock editor experience.

## At a Glance

> [!IP]
> **Main UI Overview Image Placeholder**
> _Insert a screenshot showing the dashboard/editor with explorer, statusline, and tabline visible._

- Requires **Neovim >= 0.12**
- Replaces `lazy.nvim` or `packer.nvim`
- Uses **Mason** for installing many LSP servers and CLI tools
- Uses **native `vim.lsp.config()` / `vim.lsp.enable()`**
- **Integrated Task Runner:** [overseer.nvim](https://github.com/stevearc/overseer.nvim) with custom templates for Go, Node, and Angular.
- **Full Debugging Suite:** [nvim-dap](https://github.com/mfussenegger/nvim-dap) with UI, virtual text, and language-specific adapters.
- Ships several custom UI modules:
  - file explorer
  - floating command line / search UI
  - custom code action picker
  - custom statusline with partial invalidation
  - custom tabline (bufferline)
  - persistent session manager
  - GUI plugin manager for `vim.pack`
  - managed terminal panel with profile support
  - floating terminal wrapper used by LazyGit and Go tools
  - Markdown preview via Glow
- Includes language-specific extras for:
  - Go
  - Markdown
  - Angular templates / Angular project detection

## Requirements

### Hard requirements

- Neovim `0.12.x` or newer
- `git`
- A Nerd Font-enabled terminal

### Strongly recommended

- `make`
  - used to build `telescope-fzf-native.nvim`
- `pwsh` or `nu`
  - the config has Windows-oriented shell setup and will prefer `nu`, then `pwsh`
- `tree-sitter` and a C compiler (`gcc`, `clang` or MSVC)
  - build the Treesitter parsers, which are installed on first use
- `lazygit`
  - required for `<leader>gg`
- `diffbandit`
  - used by `<leader>gv`, which offers to install it (with `mise` or `cargo`)
- `glow`
  - required for Markdown preview features (`<leader>ip`)

### Optional but used by specific features

- `ng`
  - used by the Angular dev server preset (`ng serve`)
- `sleek`
  - SQL formatter used by Conform
- `sqruff`
  - SQL linter used by `nvim-lint`
- `htmlhint`
  - HTML linter used by `nvim-lint`

### Debugging & Task Runner Tools

- **Go (Delve):** `go install github.com/go-delve/delve/cmd/dlv@latest`
- **Node / TS / Angular:** [vscode-js-debug](https://github.com/microsoft/vscode-js-debug) installed to `%LOCALAPPDATA%\nvim-data\vscode-js-debug`
- **Go workflow tools:** `gotests`, `gomodifytags`, `iferr`, `gotestsum`, `fillstruct`, `fillswitch`, `govulncheck`

## Installation

### 1. Install this config

Linux / macOS:

```bash
mv ~/.config/nvim ~/.config/nvim.bak
git clone https://github.com/geo-afk/nvim ~/.config/nvim
```

Windows:

```powershell
Rename-Item $env:LOCALAPPDATA\nvim $env:LOCALAPPDATA\nvim.bak
git clone https://github.com/geo-afk/nvim $env:LOCALAPPDATA\nvim
```

### 2. Start Neovim

On first launch, `vim.pack` will install plugins. Mason will also begin
installing many configured language servers and tools.

### 3. Verify the basics

Inside Neovim:

```vim
:checkhealth
:checkhealth vim.lsp
:Mason
:LspConfigs
:PackManager
```

## Repository Layout

```text
.
├── init.lua
├── README.md
├── nvim-pack-lock.json
├── after/
│   ├── ftplugin/
│   │   ├── just.lua
│   │   └── markdown.lua
│   └── queries/go/
├── ftplugin/
│   └── help.lua
├── tests/
└── lua/
    ├── config/
    │   ├── autocmds.lua
    │   ├── keymaps.lua
    │   ├── lsp.lua
    │   └── options.lua
    ├── custom/
    │   ├── autoclose/
    │   ├── diffbandit.lua
    │   ├── fold_imports.lua
    │   ├── git_tui.lua                ← lazygit and diffbandit open through this
    │   ├── glow.lua
    │   ├── lazygit.lua
    │   ├── codelens.lua
    │   ├── code_action/
    │   ├── explorer/
    │   ├── lsp_keymapper/
    │   ├── loader/
    │   ├── pack_manager/
    │   └── terminal_manager/
    ├── overseer/                      ← task runner templates (Go, Node, Angular)
    ├── ported/                        ← ported IDE features (Java/Spring, logs, history, GitLab CI …)
    ├── plugins/
    │   ├── dap.lua                    ← debugger config
    │   └── overseer.lua               ← task runner config
    ├── ui/                            ← everything the editor draws
    │   ├── init.lua                   ← entry point: require("ui")
    │   ├── window, picker, prompt …   ← toolkit
    │   ├── theme/ highlights.lua      ← Ui* groups, from the colourscheme
    │   ├── messages.lua               ← notifications and message routing
    │   ├── cmdline/ statusline/ tabline/ menu.lua
    │   └── float.lua terminal.lua     ← floating windows and terminals
    └── utils/
```

## Startup Flow

`init.lua` loads modules in this order:

1. `config.options`
2. `plugins` (plugin registration)
3. `config.keymaps`
4. `config.autocmds`
5. `ui.messages`
6. `ui.statusline`
7. `ui.tabline`
8. deferred `config.lsp`
9. trigger-loaded custom modules (Explorer, LazyGit, Cmdline, etc.)

## Tasks and Debugging

### Overseer.nvim (Task Runner)

A fully modular, production-grade **[stevearc/overseer.nvim](https://github.com/stevearc/overseer.nvim)** configuration using **native `vim.pack`**.

#### Features
- **Auto-discovery templates** for Go, Node.js (npm/pnpm), and Angular.
- **Diagnostics & Quickfix integration** for task output.
- **Persistent task list** (saves on exit).
- **Floating task output** with rounded borders.
- **DAP Integration:** Auto-run build tasks before debugging.

#### Keymaps
| Key | Action |
|-----|--------|
| `<leader>or` | Run task (Telescope or picker) |
| `<leader>ot` | Toggle task panel |
| `<leader>oo` | Open task output (float) |
| `<leader>ol` | Re-run last task |
| `<leader>ob` | Task builder (form UI) |
| `<leader>os` | Save task bundle |
| `<leader>oL` | Load task bundle |

### nvim-dap (Debugger)

Full-featured debugging via **[mfussenegger/nvim-dap](https://github.com/mfussenegger/nvim-dap)**.

#### Registered Plugins
- `rcarriga/nvim-dap-ui`: Full debug UI (scopes, stacks, watches, REPL).
- `theHamsta/nvim-dap-virtual-text`: Inline variable values while paused.
- `leoluz/nvim-dap-go`: Delve (Go) high-level wrapper.
- `mxsdev/nvim-dap-vscode-js`: vscode-js-debug wrapper (Node/TS/Angular).

#### Keymaps
| Key | Action |
|-----|--------|
| `<leader>dc` | Continue / start session |
| `<leader>dq` | Terminate session |
| `<leader>dr` | Restart session |
| `<leader>dn` | Step over |
| `<leader>di` | Step into |
| `<leader>do` | Step out |
| `<leader>dB` | Toggle breakpoint |
| `<leader>dh` | Hover variable under cursor |
| `<leader>du` | Toggle DAP UI |
| `<leader>de` | Evaluate expression |

---

## Custom Modules

### `custom.bigfile`
Keeps large files from freezing Neovim. The limits are at the top of
`lua/custom/bigfile.lua`.
- **50 MB and up**: the file is not read. The buffer shows its size and offers
  `o` open, `p` look at the first 10,000 lines (read only), `q` close.
- **4 MB and up, or minified** (over 256 KB, lines of 1000+ bytes on average):
  opened in light mode, without Treesitter, language servers or linting.
- `:BigFileFull` turns those on for the current file.

### `custom.diffbandit`
[DiffBandit](https://github.com/CoreyKaylor/diffbandit) in a floating terminal: diffs
side by side, staging, commit graph, 3-way merge. If it is missing, you are asked how to
install it.
- `<leader>gv` shows the repository's changes; `?` lists its keys, `q` quits.
- `:DiffBandit log`, `:DiffBandit compare main`, `:DiffBandit diff % other.lua` and the
  rest of its command line work too.
- `:DiffBanditInstall` installs it again, or a newer version.
- Its `E` key needs the separate plugin diffbandit.nvim, which is not installed.

### `custom.fold_imports`
Folds the imports of a file when it is opened (Go, Java, Groovy, Python, JS/TS, Lua
`require`s, CSS/SCSS, C/C++ includes; C++ once its parser is installed).
- `<leader>ui` or `:FoldImports` opens and closes them; so do `zo`, `zc` and `za`.
- A fold you opened stays open. A closed one takes in imports added next to it on save.
- Blocks under 3 lines, and one the cursor was put in, are not folded.
- `auto`, `min_lines`, `key` and `languages` are at the top of
  `lua/custom/fold_imports.lua`.

### `custom.lightbulb`

A high-performance, lightweight LSP code-action indicator inspired by VSCode's lightbulb.

Features:
- **Async existence check:** Queries LSP servers without blocking the UI.
- **Smart throttling:** Uses `CursorHold` and line-change detection to minimize server load.
- **Extmark-based rendering:** Uses dedicated namespaces for clean, non-intrusive indicators in the sign column.
- **Automatic cleanup:** Clears indicators immediately on movement or mode change.

### `custom.explorer`
A custom file explorer with Git status, project pinning, and filesystem watching.
- `:Explorer`, `:ExplorerReveal`, `:ExplorerProjects`, `:ExplorerFitWidth`
- `?` lists every key. Beyond opening and filtering:

  | Key | Action |
  |---|---|
  | `x` / `C` / `V` | Cut, copy, paste files (marked items or the one under the cursor) |
  | `M` | Mark, to act on several at once |
  | `ge` | Edit the tree as text; `:w` applies the changes |
  | `u` | Undo the last rename, move, copy or create |
  | `+` / `-` | Make this folder the root / go up one level |
  | `=` | Reset: back to the project, cursor on the open file (the bar shows it when you are away) |
  | `o` | Go to the file being edited |
  | `<Tab>` | Unfold or fold the files under this one (`▸`), or a folder |
  | `gu` | Unsaved changes: each file with its diff; `<CR>` open, `<C-s>` save, `<C-x>` discard, `<C-v>` side by side |
  | `gd` | Compare two files: mark both, or press it on one and then the other |
  | `gh` | Older versions of this file, kept without Git |
  | `F` | Search text in this folder |
  | `gt` | Open a terminal in this folder |
  | `gx` / `gX` | Open with the system app / show in the file manager |
  | `p`, `<C-f>`, `<C-b>` | Preview, and scroll it |
  | `S` | Sort by name, type, modified or size (the last two show the value) |

- The root you set (`+`, `-`, `=`, `:Explorer <dir>` or the project switcher) is kept
  for the project Neovim was started in, and is there again after a restart.
- Each level has its own colour, shared by a folder and the line below it
  (`level_colors`; change the groups `ExplorerLevel1`–`3` and `ExplorerGuide1`–`3`).
- Scrolled into a long folder, the folders it is in stay pinned at the top, at most
  `sticky_folders` of them (0: none). Click one to go to it.
- What Git ignores is dimmed and in italics (`dim_ignored`).
- Folders that hold only one folder share a row (`src/main/java`). Turn this off
  with `compact_folders = false`.
- Files that come with another are folded under it and named beside it
  (`list.component.ts ▸ html spec`), or counted when the row is short of room:
  lock files under `package.json`, a component's template and styles under its `.ts`.
  One with unsaved or Git changes is marked there. Change the
  patterns in `file_nesting`, or set `file_nesting = { enabled = false }`.
- `󰣕` in the last column marks unsaved changes, on a closed folder too; the bar at the
  top counts them. `:ExplorerUnsaved` shows them from any window. Marked files have `✓`.
- `/` opens a slim search box at the top of the sidebar, with the number of matching
  files in its frame; results start right below it. The frame turns red when nothing
  matches. `?` lists the keys. Set the frame with `search_border`, the icon with
  `search_icon`.
- Active files use a subtle persistent row surface plus an accented filename;
  cursor focus remains a separate state. Empty folders and empty searches render
  explicit non-selectable messages instead of a blank panel.
- Width defaults to the fixed `width`. Set `width_mode = "fit"` to grow to the
  widest currently rendered row (including connectors, icons, and signs), bounded
  by `min_width` and `max_width`. Automatic fit only grows, so refreshes and
  filtering do not cause jitter. `:ExplorerFitWidth` or the explorer-local
  `<leader>ef` mapping performs an explicit fit and may shrink. The fitted width
  persists until explicitly changed or Neovim exits. Native `z=` spelling
  suggestions remain available.
- Active-file state follows regular file buffers on buffer, window, and tabpage
  transitions. Files outside the explorer root clear the active marker without
  changing the root or opening the explorer.

### `ui`
The one place the interface lives. Features open windows, ask questions and
offer lists through it, so they share keys, colours and layering.

```lua
local ui = require("ui")
ui.input({ prompt = "Name: " }, function(value) end)
ui.select(items, { prompt = "Pick:" }, function(item, index) end)
ui.picker(items, { title = " things ", filter = true, on_select = fn, actions = { d = { fn, "delete" } } })
ui.terminal("lazygit", { width_ratio = 0.85 })
```

`vim.ui.input` and `vim.ui.select` use the same prompts. See
`docs/UI_CONSOLIDATION.md` for how it is laid out.

### `ui.cmdline`
Floating command line and search UI with live preview and animated transitions.

### `ui.statusline` & `ui.tabline`
Hand-rolled, high-performance UI components with component-level dirty tracking.

The statusline has two styles: `style` in `lua/ui/statusline/config.lua`, or
`:StatuslineStyle classic` to try one until you quit.

- `live`: the mode and git on the left, problems and the position on the right. The
  middle says which function or Markdown section the cursor is in. While you select,
  stand on a search match, record a macro or debug, it says that instead.
  `progress` in the same file draws how far into the file you are as an
  upright `gauge`, a `bar`, a thin `line` or the `percent` alone.
- A language server that is not installed or has crashed is named on the right;
  `:LspProblems`, or a click on it, says why and what to do.
- `classic`: the file with its size, lines and encoding, and the working directory.
- Encoding and line endings show in `live` only when they are not the usual ones.
- Git is that of the file's own repository, with the commits to push and to pull.

The tabline shows the listed buffers in one of six styles. Set `style` in
`lua/ui/tabline/config.lua`; `:TablineStyle ribbon` tries one until you quit.

| Style | |
|---|---|
| `carousel` | The active file in the middle of its project's; other projects folded at the ends |
| `ribbon` | Every file on one strip, by project, the active one in the middle |
| `wings` | The active file in the middle, its project on the left, the others on the right |
| `strip` | Like `ribbon`, with only the active file named |
| `accent` | A row of tabs, the active one slanted in its project's colour |
| `connected` | A row of tabs, the active one joined to the text below it |

- The first four number the files: `<A-1>` to `<A-9>` go there. `carousel` and `wings`
  count within the project, the others along the whole bar. `<leader>b]` and
  `<leader>b[` go to the next and previous project, as does a click on a folded one.
- `●` in place of the close button marks unsaved changes. Closing such a file, or a
  terminal that is still running, asks first.
- The errors of a file, or else its warnings, are counted on its tab.
- Tabs start where the explorer ends. When they do not all fit, `‹ 3` and `5 ›` say how
  many are out of sight; a click goes to the nearest.
- On the right: the stashed windows (click for the list) and the tab pages.
- `<Tab>` / `<S-Tab>` next and previous, `<A-c>` close, `<leader>bp` pin, `<leader>bo`
  close the others (not the pinned, unsaved or running), `<leader>bh` / `<leader>bl` move.
  The order and the pins come back with the session.

### `custom.terminal_manager`
VS Code-style managed terminal panel with profiles, virtualenv detection, and sidebar list.
- `<leader>zs` sends the line or selection to the terminal, opening one if needed;
  `<leader>zr` sends the last thing again.
- Closing or restarting a terminal asks first when something is running in it.
- Each command shows `✓` or `✗` beside it, with the exit code and time of one that
  failed or ran long; the title names the command, also while scrolled back.
  PowerShell and bash get a small script for this when they start (your profile and
  prompt stay as they are); Nushell and fish do it themselves. Not in `cmd`.
- `[[` / `]]` go between prompts; `yio` copies a command's output, `vao` selects it
  with its prompt.
- A command that ran over 10 s and ends out of sight says so.
- The terminals of a project come back the next time: names, profiles and folders,
  not what was running. `exit` closes a terminal.

| Key | Action |
|---|---|
| `<leader>zc` | Recent commands: `<CR>` runs one again, `<C-o>` opens its output |
| `<leader>zo` / `zy` | Open / copy the output of the last command, or the one under the cursor |
| `<leader>zk` | Clear the terminal |
| `<leader>zd` | New terminal in the file's folder |
| `<leader>z1`–`z9` | Go to that terminal |
| `<leader>zp` | New terminal from a profile or any shell found here |

To turn parts off, set `shell_integration`, `command_marks`, `notify_after` or
`restore` in `lua/custom/terminal_manager/config.lua`.

### `custom.pack_manager`
`<leader>pp`. `c` checks every plugin for updates in the background, `s` shows only
those with one, and the Changes tab lists what each brings, breaking changes first.
`u` opens `vim.pack`'s own review before anything is applied.

### `custom.code_action`
`<leader>ca` lists the actions here; `<leader>c.` applies the obvious fix directly.

*(See `lua/custom/`, `lua/ported/` and `lua/ui/` for the rest)*

---

## Language-Specific Workflow

### Go
- Startup check for Go CLI tools.
- Auto-organize imports on save.
- Floating terminal integration for Go commands.
- **DAP Configurations:** 9 built-in configs including package debug, test debug, and remote attach.

### Java & Spring Boot
- `K` shows the documentation of libraries too: their sources are downloaded in the
  background when a Maven project is opened (into `~/.m2`), and `gd` goes into them.
  Settings in `application.yaml` have theirs once a Java file of the project is open.
- The Spring CodeLens "Show AOT-generated Implementation, Query, etc..." runs the build,
  then shows each query's SQL and leads to the generated code. `:SpringBuildLog` has the
  build's output.

### Angular
- **DAP Configurations:** Chrome/Edge launch/attach, Karma test attach.
- Dev server preset using `ng serve`.
- Automatic parser switching for Angular HTML.

---

## Notable Global Keymaps

### Editor Essentials
- `<leader>ww` or `<C-s>` save current file
- `<leader>wa` save all (creating parent directories if needed)
- `<leader>P` paste without replacing clipboard
- `<C-h/j/k/l>` window navigation
- `<leader>nr` restart Neovim with the native `:restart` command

### UI & Tools
- `<leader>e` toggle file explorer
- `<leader>pp` open Pack Manager GUI
- `<leader>ca` open Code Action picker
- `<leader>zt` toggle managed terminal panel
- `<leader>gg` open LazyGit
- `<leader>ip` Markdown preview (Glow)

### Quickfix
- Moving through a quickfix or location list shows each entry in the editor.
  `:QuickfixFollow` turns this off and on.
- `<CR>` goes to the entry and closes the list; `o` goes there and keeps it; `q` closes
  it. `:copen` brings it back, and `:cnext` / `:cprev` work without it.
- Colours are the `Quickfix…` groups in `lua/ported/quickfix/panel.lua`.

### LSP & Diagnostics
- `gd` / `gD` definition / declaration
- `gi` peek implementation
- `gm` peek diagnostics
- `<leader>cr` rename all instances
- `<leader>ck` open LSP keymapper
- `[d` / `]d` previous / next diagnostic

---

## Maintenance Notes
- **Lockfile:** Plugin revisions are pinned in `nvim-pack-lock.json`. Use `<leader>pu` to update.
- **Windows Focus:** This config is optimized for Windows (`pwsh`/`nu`) but compatible with Linux/macOS.
- **Experimental Features:** Leverages Neovim 0.12 `ui2` and progress reporting.
