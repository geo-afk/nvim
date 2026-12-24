# Custom tools: review and improvements

What was checked: every tool under `lua/custom/` except the explorer (reviewed
separately). `codelens`, `java_hover`, `template`, `autoclose` and `loader` were
only skimmed, not read line by line; nothing below is a verdict on them.

## Yardsticks

- **vim.pack** (`:h vim.pack`): 0.13 reports the pending revision of each
  plugin (`rev_to`), and updates are reviewed before they are applied.
- **toggleterm.nvim**: sends the current line or a selection to a terminal.
- **snacks.terminal**: shows the state of each terminal in its title.
- **actions-preview / tiny-code-action**: preview what an action changes, filter
  by kind.
- **VS Code**: "Auto Fix", and a question before a busy terminal is killed.
- **Universal Design**, as far as a terminal goes: never colour alone; say what
  happened; ask before losing work; the same keys mean the same thing.

## Findings

| Tool | Problem | Change |
|---|---|---|
| Terminal manager | Text sent to a terminal ended in `\n`. PowerShell takes that as "new line", not Enter: nothing ran, and lines piled up in reverse. Startup commands too | Send Enter |
| | Closing a terminal killed whatever ran in it, without asking | Ask when something is running |
| | Names and emoji cut by bytes; floating title showed raw `%#…#` codes | Cut by width; build the bar properly |
| | Only a selection could be sent; no way to repeat | Send a line, repeat the last, open a terminal when there is none |
| | A finished shell looked the same whatever its result | Show the exit code |
| Plugin manager | Did not say which plugins have updates or what they bring | Check in the background; list commits, breaking ones first |
| | Opening it froze the editor for 13 s with 47 plugins: Git ran for each before anything was drawn | Opens at once (0.4 s) and fills in; revisions checked against `vim.pack`: all equal |
| | A third of each tab was notes about other plugin managers | Removed |
| LSP keymapper | "Bound" was only looked up under the suggested key, and never matched with `<leader>` | Look up the real binding |
| | A taken key was replaced first and mentioned after; bindings could not be removed | Ask first; `x` removes |
| Swagger highlighting | Its autocmds matched files *named* "go", so edits were never highlighted | Match the filetype |
| Code actions | The common case, one obvious fix, took a menu | `<leader>c.` applies it |
| | Filter needed an exact substring | Fuzzy, as in every other list |
| Workspace manager | `x` ended a stashed job at once | Ask first |
| LazyGit | Left a finished window to dismiss; open files went stale | Close on quit; reload changed files; start in the file's repository |
| Glow | Auto-preview stacked a new window on every save; nagged at start when not installed | Reuse one; say so when it is used |

## Found while testing these

- **The key after any picker or prompt could be lost, and the editor left waiting**
  (`ui/window.lua`): a cleanup inside `vim.on_key` returned a value, which is an
  error there. Covered in `ui_spec`.
- **`q` did not record macros in Git projects**: gitsigns' `on_attach` mapped `q` and
  `<Esc>` to `:pclose` in every tracked file. Removed.

## Terminal: what VS Code and IntelliJ do

| Idea | From | Here |
|---|---|---|
| Shell integration: prompts, commands and exit codes marked (OSC 133), folder tracked (OSC 7) | VS Code | `shell/`, `commands.lua` |
| Success or failure beside each command | VS Code | Sign column; symbol as well as colour |
| Run recent command; open or copy a command's output | VS Code | `<leader>zc`, `zo`, `zy`, `io` / `ao` |
| The command stays in view while its output scrolls | VS Code | In the terminal's title |
| Terminals restored with names and folders | IntelliJ | `sessions.lua`; a shell starts when shown |
| Shells found by themselves | both | `<leader>zp` |

Sources: [VS Code shell integration](https://code.visualstudio.com/docs/terminal/shell-integration),
[VS Code terminal basics](https://code.visualstudio.com/docs/terminal/basics),
[JetBrains' new terminal](https://blog.jetbrains.com/idea/2025/04/jetbrains-terminal-a-new-architecture),
[IntelliJ terminal](https://www.jetbrains.com/help/idea/terminal.html),
[OSC 133 in PowerShell](https://learn.microsoft.com/en-us/windows/terminal/tutorials/shell-integration).

Found on the way: a terminal in the second pane never got its exit code, links or
startup command; splitting with one terminal showed it twice; `<leader>z1`–`z9` were in
the help but did not exist; a relative
path in the output was looked up in Neovim's folder, not the terminal's; closing Git
Bash always asked, because its `bash.exe` starts another.

## Key descriptions

which-key showed "Load plugins.telescope" for 37 keys until their module was loaded.
Every key in the loader's specs now carries its description, which costs nothing at
startup; `loader_spec` fails for one that does not.

## Scrolling and typing speed

Measured in the full config, per key, screen redrawn each time (`<C-e>` / `<C-d>` /
one character in Insert mode), on generated 1,000-line files:

| File | Before | After |
|---|---|---|
| TypeScript | 95 / 78 / 102 ms | 12 / 34 / 42 ms |
| Java | 22 / 37 / 23 ms | 12 / 23 / 19 ms |

What ran for every line or key, and now waits for a pause: the colour
highlighter (which also piled up duplicate marks), inline diagnostics, the
HTML-in-template helper (it parsed the whole file with every embedded language),
bracket matching, and the cursor trail while text scrolls. Neovim's own
diagnostics item, unused here, redrew the window for every server report.
`responsiveness_spec` counts the calls.
