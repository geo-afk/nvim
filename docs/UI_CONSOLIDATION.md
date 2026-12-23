# UI consolidation: review and task map

## What the review found

| Duplicate | Copies | Best one | Decision |
|---|---|---|---|
| UI toolkit (windows, lists, pickers, inputs) | `custom/ui`, `ported/ui` | ported: width-aware text, layers, footers built from keys, live search, preview pane, colours from the colourscheme | Ported toolkit becomes `lua/ui`. The buffer and extmark helpers custom code relies on move with it; the custom components go |
| `vim.ui.input` / `vim.ui.select` | `custom/cmdline/vim_ui`, `ported/ui/prompt` (never activated) | ported, plus four things only custom did: sits above every float, leaves insert mode, `<C-v>` / `<C-c>`, strips full-width colons | Ported one activated with those added |
| Debounce | `custom/cmdline/debounce`, `ported/utils/debounce` | ported: no allocation per event, keeps nil arguments; custom could cancel | One `ui.debounce` with cancel |
| JDK discovery | `utils/java`, `ported/java/runtime` | `utils/java` knows Windows install folders and reads `release` files; ported picks versions better | Ported selection fed by the `utils/java` scan |
| Mason package path | `utils/mason-pkg`, `utils.get_mason_pkg_path` | identical logic | Keep the `utils` one |

Looks duplicated, but is not (left alone):

- `custom/explorer/picker`: docks beside the sidebar and navigates folders.
- Overseer tasks (`<leader>r`) and the ported Java runner (`<leader>j`, `<leader>T`): different jobs, no shared keys.
- Explorer, terminal manager, code actions and pack manager are features with a
  view of their own. They stay in `custom/` and draw through `lua/ui`.

## Layout

```
lua/ui/
  init.lua                     entry point: ui.input, ui.select, ui.picker, ui.panel ...
  window buffer render         windows, scratch buffers, extmarks
  prompt picker finder ...     components
  canvas text geometry glyphs  drawing and measuring (pure)
  highlights theme/            Ui* groups, taken from the colourscheme
  float terminal place         managed floats, float terminals, splits
  messages showcase            was config/ui, config/ui_showcase
  statusline/ tabline/ cmdline/ menu.lua
```

## Tasks

1. Baseline: every test suite, plus keymaps, commands and messages of a real start.
2. Move the UI into `lua/ui`, keeping git history, and rewrite every reference.
3. Merge the toolkits; port the three users of the custom components (tv, glow,
   workspace manager).
4. Activate the ported `vim.ui`, with custom's extras.
5. Merge debounce, JDK discovery and Mason paths.
6. Add `tests/ui_spec.lua`; run everything again and compare with the baseline.
7. Update the README.

## Second pass: duplicates inside `lua/ui`

| Job | The one place for it |
|---|---|
| Measuring and cutting text | `text.lua` |
| Placing a float | `geometry.lua` |
| Choosing from a list, the right-click menu included | `picker.lua` |
| Fuzzy matching | `fuzzy.lua` (the command line adds a bonus for prefixes) |
| What kind of project this is | `project.lua` |
| Reading and mixing colours | `theme/color.lua`; roles in `theme/vocab.lua`; languages in `theme/accents.lua` |

`annotate.lua`, `viewport.lua` and `results_panel.lua` are not used by anything yet.
