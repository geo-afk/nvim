--- The interface's glyphs, and what they become when the font cannot draw them.
---
--- Every icon in this configuration used to be a literal: seven of them in
--- `ui/tokens.lua`, more spelled into the panels. They are Nerd Font glyphs,
--- patched into Unicode's private use areas, and a terminal whose font was
--- never patched draws a replacement box for each one. The README named that
--- as a limitation of the interface and nothing did anything about it, because
--- a literal has nowhere to put a second drawing.
---
--- So a glyph is a *mark* — the drawings it has, richest first — and the tier
--- in force picks one:
---
---   nerd     the patched glyphs ()           needs a Nerd Font
---   unicode  the marks any font has (→ · ↵)   needs a UTF-8 terminal
---   ascii    what is left (> . $)             needs nothing
---
--- A mark states only the tiers where its drawing differs, and `pick` walks
--- down from the tier in force until it finds one — so `→`, which no font
--- patches and every font has, is written once as its unicode drawing and
--- used at the nerd tier too. Every mark must reach `ascii`, which is what
--- makes the bottom tier a floor rather than a hope; `ui_glyphs_spec` holds
--- that, and holds the ascii tier to actually being ascii.
---
--- The ascii drawings are deliberately Neovim's own default spellings for the
--- same marks — `tab:> `, `trail:-`, `nbsp:+`, `eol:$` — because a person who
--- has turned the glyphs off is a person who knows those.
---
--- The second thing this file is for is that there is *one* of it. The tiers
--- were here from the start and only three features used them; the statusline
--- drew `` for an error, the winbar drew the same glyph with a space stuck on
--- the end to fix its width, the errors popup drew `✗`, the runner drew `✗`
--- and a `■`, the task board drew `✓` and `○`, and neotest drew a fourth set —
--- five vocabularies for one set of meanings, four of them with no fallback at
--- all. A panel now names a mark (`severity.error`) and the name is the same
--- name everywhere, so the gutter, the statusline, the window bar, the
--- notification and the test report agree by construction rather than by
--- somebody remembering. `ui_vocabulary_spec` draws every panel at every tier
--- and fails on a replacement box.
local M = {}

--- Richest first. `pick` walks this order downward, never upward: a tier is a
--- promise about what the terminal can draw, and reaching past it for a better
--- drawing would break the promise.
M.TIERS = { "nerd", "unicode", "ascii" }

--- The characters a file is made of that nobody can see.
---
--- `tab_fill` is the second half of `'listchars'`'s `tab:xy`: x is drawn in
--- the tab's first cell and y repeats across the rest, so the arrow marks
--- where the tab starts and the blank shows how wide it is. Left blank on
--- purpose — with `space` drawn as a dot, blank-versus-dotted is what tells
--- tab indentation from space indentation at a glance, which is the whole
--- point of being able to see them.
M.WHITESPACE = {
  tab = { unicode = "\u{2192}", ascii = ">" },
  tab_fill = { ascii = " " },
  space = { unicode = "\u{00b7}", ascii = "." },
  trail = { unicode = "\u{00b7}", ascii = "-" },
  eol = { unicode = "\u{21b5}", ascii = "$" },
  nbsp = { unicode = "\u{2423}", ascii = "+" },
  extends = { unicode = "\u{203a}", ascii = ">" },
  precedes = { unicode = "\u{2039}", ascii = "<" },
  -- A diff's filler, hatched rather than dashed, so the half of a diff that
  -- has no line here reads as absent rather than as blank.
  diff = { unicode = "\u{2571}", ascii = "/" },
}

--- The interface's own icons: the first screen's, and the ones the statusline
--- puts in front of a fact about the editor rather than about the file.
M.ICON = {
  search = { nerd = "\u{f002}", unicode = "\u{2315}", ascii = "?" },
  recent = { nerd = "\u{f02da}", unicode = "\u{21ba}", ascii = "*" },
  project = { nerd = "\u{f024b}", unicode = "\u{25a3}", ascii = "#" },
  settings = { nerd = "\u{e615}", unicode = "\u{2699}", ascii = "=" },
  lazy = { nerd = "\u{f04b2}", unicode = "\u{23fe}", ascii = "+" },
  quit = { nerd = "\u{f05fc}", unicode = "\u{23fb}", ascii = "x" },
  session = { nerd = "\u{e348}", unicode = "\u{27f2}", ascii = "&" },
  -- The language servers, and the macro register being recorded into. The
  -- recording one is a filled circle on purpose: it is the shape every
  -- machine that has ever recorded anything uses.
  server = { nerd = "\u{f085}", unicode = "\u{2699}", ascii = "@" },
  recording = { nerd = "\u{f111}", unicode = "\u{25cf}", ascii = "o" },
  -- A live server running: a globe, because what it serves is a page.
  live = { nerd = "\u{f0ac}", unicode = "\u{25c9}", ascii = "~" },
  -- Two annotations that drew an emoji. `complexity` reads how tangled a
  -- function is and drew 🧠; `dep_size` weighs a dependency and drew 📦.
  -- Both are two cells wide in every terminal that draws them at all, in a
  -- field built for one — the same thing `⚓` was doing in the certificate
  -- report — and neither had any fallback, so an unpatched or non-colour
  -- terminal got a replacement box on every annotated line.
  --
  -- The crosshatched square is dense, which is what a complexity reading
  -- measures; the filled hexagon is a solid lump, which is what a dependency
  -- weighs. The nerd drawings are FontAwesome's sitemap and archive.
  complexity = { nerd = "\u{f0e8}", unicode = "\u{25a9}", ascii = "C" },
  package = { nerd = "\u{f187}", unicode = "\u{2b22}", ascii = "P" },
  -- Where a remote editor runs (`lua/remote/`). The badge's is the two
  -- facing arrows VS Code's remote indicator made familiar; the kinds are
  -- the tools' own marks — a terminal for ssh, Docker's whale, the Tux of
  -- a Linux distro, Kubernetes' helm — and below the nerd tier each is the
  -- kind's initial, since the word beside it says the rest.
  remote = { nerd = "\u{eb39}", unicode = "\u{21c4}", ascii = "^" },
  ssh = { nerd = "\u{f0489}", unicode = "\u{25b7}", ascii = "S" },
  container = { nerd = "\u{f308}", unicode = "\u{25a3}", ascii = "D" },
  distro = { nerd = "\u{f17c}", unicode = "\u{25c7}", ascii = "W" },
  pod = { nerd = "\u{f10fe}", unicode = "\u{2388}", ascii = "K" },
}

--- How alarming something is — the one family with the most callers.
---
--- The nerd drawings are the ones LazyVim configures as the diagnostic signs
--- (`ui.glyphs.signs()` hands them back to `vim.diagnostic.config`), so the
--- mark in the gutter, the count in the statusline, the badge in the window
--- bar and the notification that pops up are one glyph rather than four.
--- Below that tier they are a shape language instead: a cross is wrong, a
--- triangle is a warning, a disc is a remark, a diamond is a suggestion.
M.SEVERITY = {
  error = { nerd = "\u{f057}", unicode = "\u{2717}", ascii = "x" },
  warn = { nerd = "\u{f071}", unicode = "\u{25b2}", ascii = "!" },
  info = { nerd = "\u{f05a}", unicode = "\u{25cf}", ascii = "i" },
  hint = { nerd = "\u{f0335}", unicode = "\u{25c6}", ascii = "?" },
  debug = { unicode = "\u{00b7}", ascii = "." },
  ok = { nerd = "\u{f058}", unicode = "\u{2713}", ascii = "v" },
}

--- Where a job has got to: a run, a test, a build, a task.
---
--- One family, because the runner, neotest and the task board were each
--- answering the same question with their own glyphs. `failed` and `error`
--- are deliberately the same drawing and deliberately two names: one is a
--- thing that happened to a job, the other is a thing wrong with a file, and
--- a panel that says which it means cannot later be changed into the other by
--- accident.
M.STATUS = {
  running = { nerd = "\u{f04b}", unicode = "\u{25b8}", ascii = ">" },
  passed = { nerd = "\u{f058}", unicode = "\u{2713}", ascii = "v" },
  failed = { nerd = "\u{f057}", unicode = "\u{2717}", ascii = "x" },
  stopped = { nerd = "\u{f04d}", unicode = "\u{25a0}", ascii = "#" },
  pending = { nerd = "\u{f10c}", unicode = "\u{25cb}", ascii = "o" },
  skipped = { nerd = "\u{f05e}", unicode = "\u{2298}", ascii = "-" },
}

--- What git says, where it is said in words rather than in a one-cell column.
---
--- `explorer/git.lua` keeps its own marks and should: that column is one cell
--- beside a filename, where a plus sign carries further than a glyph of a
--- plus sign in a box. These are the statusline's, where the count beside
--- them gives the glyph room to be a picture.
M.GIT = {
  branch = { nerd = "\u{e725}", unicode = "\u{2387}", ascii = "@" },
  added = { nerd = "\u{f0fe}", unicode = "\u{002b}", ascii = "+" },
  changed = { nerd = "\u{f14b}", unicode = "\u{25cf}", ascii = "~" },
  removed = { nerd = "\u{f146}", unicode = "\u{2212}", ascii = "-" },
  -- The gutter's own five, which are a different drawing of the same three
  -- facts: these are read a thousand at a time down the left edge of the
  -- file, so they are rules rather than icons. A bar at the left edge is a
  -- line that is there and is different; a bar along the bottom or the top
  -- edge is lines that are *not* there, below or above.
  --
  -- The three fill different fractions of the cell on purpose — a quarter for
  -- an added line, a half for a changed one — so the gutter is readable
  -- without its colours. `:ThemePreset mono` paints all three in one grey,
  -- and a reader with a colour vision deficiency has one anyway; a column of
  -- identical bars in three shades says only "something happened here".
  -- `lua/git/hunks.lua` names them, and no tier draws them wider than one
  -- cell, which is what keeps the status column the same width on every line.
  hunk_add = { unicode = "\u{258e}", ascii = "+" },
  hunk_change = { unicode = "\u{258c}", ascii = "~" },
  hunk_delete = { unicode = "\u{2581}", ascii = "_" },
  hunk_topdelete = { unicode = "\u{2594}", ascii = "-" },
  hunk_changedelete = { unicode = "\u{258c}", ascii = "*" },
  -- The git panel's commit graph: a commit, and a commit with more than one
  -- parent. Hollow for a merge, because a merge is where two lines meet
  -- rather than where work was done. Ascii is `git log --graph`'s own `*`
  -- for both; the fork line under a merge still says which it is.
  commit = { unicode = "\u{25cf}", ascii = "*" },
  merge = { unicode = "\u{25cb}", ascii = "*" },
}

--- What a buffer is, as the statusline and the window bar say it.
---
--- `pill_left` and `pill_right` are the mode pill's rounded ends, which are
--- powerline glyphs and nothing else — so below the nerd tier they are a
--- space each, and the pill is a block of colour with a word in it, which is
--- what it was anyway. `cursor/badge.lua` draws the same two, so the badge
--- over the cursor and the pill three lines below it are one shape. The
--- statusline's mode and position wear them, and so do the window bar's
--- focused tab and the workspace line's current entry: one shape for "this
--- is the one you are in", on all three bars.
---
--- `divider` is the hairline between two of them. A row of chips separated by
--- spaces reads as a sentence; the same row separated by a rule reads as a
--- row. It is the quietest mark here on purpose — punctuation between things,
--- never a thing.
M.BUFFER = {
  modified = { unicode = "\u{25cf}", ascii = "+" },
  readonly = { nerd = "\u{f023}", unicode = "\u{2298}", ascii = "R" },
  pinned = { nerd = "\u{f0403}", unicode = "\u{25c9}", ascii = "P" },
  -- A tab page that is a workspace rather than a file.
  special = { nerd = "\u{f005}", unicode = "\u{2726}", ascii = "*" },
  -- A tab page that is one window of another workspace, shown alone.
  fullscreen = { nerd = "\u{f0293}", unicode = "\u{2922}", ascii = "F" },
  terminal = { nerd = "\u{f489}", unicode = "\u{25b7}", ascii = "$" },
  more_left = { unicode = "\u{2039}", ascii = "<" },
  more_right = { unicode = "\u{203a}", ascii = ">" },
  pill_left = { nerd = "\u{e0b6}", unicode = " ", ascii = " " },
  pill_right = { nerd = "\u{e0b4}", unicode = " ", ascii = " " },
  divider = { unicode = "\u{2502}", ascii = "|" },
}

--- The lines a tree is drawn with, and the two faces of a row that has more
--- under it.
---
--- `ui/tree.lua` builds its three-cell guide pieces out of these rather than
--- holding `'│  '` and `'├─ '`, so the one drawing of a hierarchy in this
--- configuration degrades like everything else. The ascii pieces are the ones
--- `tree(1)` itself uses, which is the same argument as the whitespace marks:
--- somebody who has asked for ascii knows that drawing.
M.TREE = {
  vertical = { unicode = "\u{2502}", ascii = "|" },
  tee = { unicode = "\u{251c}", ascii = "+" },
  corner = { unicode = "\u{2570}", ascii = "\\" },
  dash = { unicode = "\u{2500}", ascii = "-" },
  -- A branch that goes on below what is drawn: cut off by a depth limit, a
  -- repeat of a subtree drawn elsewhere, or a guide that gave up its outer
  -- levels to leave room for the name.
  more = { unicode = "\u{2026}", ascii = "~" },
  -- A fold, a closed directory, a collapsed section: the caret says which way
  -- it will go, which is what the gutter's fold column is for.
  collapsed = { nerd = "\u{f0da}", unicode = "\u{203a}", ascii = "+" },
  expanded = { nerd = "\u{f0d7}", unicode = "\u{2304}", ascii = "-" },
}

--- Measurements drawn as a length rather than as a number.
---
--- Two shapes because they say two different things. `bar_*` is a block bar,
--- which reads as a quantity — `dep_size` and `complexity` draw a function's
--- rating with it. `gauge_*` is a line, heavy for what is done and dotted for
--- what is not, which reads as progress through something with an end.
M.METER = {
  bar_full = { unicode = "\u{2588}", ascii = "#" },
  bar_empty = { unicode = "\u{2591}", ascii = "." },
  gauge_done = { unicode = "\u{2501}", ascii = "=" },
  gauge_todo = { unicode = "\u{2504}", ascii = "-" },
  rule = { unicode = "\u{2500}", ascii = "-" },
}

--- A colour written down, marked beside it.
---
--- The swatch was a pill: two background-filled cells with powerline ends,
--- and it asked for those ends by the mode pill's name (`buffer.pill_left`).
--- Two things wrong with that. The shape was the statusline's rather than one
--- of its own, and the mode pill's ends are a space each below the nerd tier
--- — because a statusline mode reads perfectly well without them — so an
--- unpatched font got a bare patch of colour with no boundary at all.
---
--- A dot instead, drawn in the colour as ink: one cell rather than five, so a
--- line declaring four colours shifts by eight cells instead of twenty. The
--- fill says how much of the page shows through, which a composited colour
--- cannot say for itself — half red over a dark page is a dark red, and so is
--- an opaque dark red.
---
--- Not `mark.bullet`, which is the same drawing: these three only mean
--- anything as a set, and `mark.bullet` has no business growing a `_partial`.
M.COLOR = {
  dot = { unicode = "\u{25cf}", ascii = "*" },
  dot_partial = { unicode = "\u{25d0}", ascii = "o" },
  dot_empty = { unicode = "\u{25cb}", ascii = "." },
}

--- The small marks a panel points with.
---
--- `edge` is the bar a line of output wears in the gutter when it is the
--- error in two hundred lines; `anchor` is a trust anchor in the certificate
--- report, which used to be `⚓` — two cells wide in every terminal that
--- draws it, in a field built to be one.
M.MARK = {
  bullet = { unicode = "\u{25cf}", ascii = "*" },
  dot = { unicode = "\u{00b7}", ascii = "." },
  pointer = { unicode = "\u{25b8}", ascii = ">" },
  chevron = { unicode = "\u{276f}", ascii = ">" },
  arrow = { unicode = "\u{2192}", ascii = ">" },
  back = { unicode = "\u{2190}", ascii = "<" },
  ellipsis = { unicode = "\u{2026}", ascii = "~" },
  check = { unicode = "\u{2713}", ascii = "v" },
  cross = { unicode = "\u{2717}", ascii = "x" },
  pin = { nerd = "\u{f08d}", unicode = "\u{2301}", ascii = "^" },
  anchor = { nerd = "\u{f13d}", unicode = "\u{29bf}", ascii = "#" },
  edge = { unicode = "\u{258c}", ascii = "|" },
  -- "three of them", "three by eight": a count or a dimension, never a letter
  -- `x` where the terminal can draw the sign for it.
  times = { unicode = "\u{00d7}", ascii = "x" },
  linewise = { unicode = "\u{25a4}", ascii = "=" },
  blockwise = { unicode = "\u{25a5}", ascii = "#" },
  charwise = { unicode = "\u{25aa}", ascii = "." },
  -- An issue's or a merge request's state (`gitlab_ci`). Each is drawn
  -- beside its word, so the shape only has to tell them apart at a glance:
  -- hollow for open, a check for merged, a slashed circle for closed.
  opened = { unicode = "\u{25cb}", ascii = "o" },
  closed = { unicode = "\u{2298}", ascii = "x" },
  merged = { unicode = "\u{2713}", ascii = "m" },
  draft = { unicode = "\u{270e}", ascii = "d" },
  locked = { unicode = "\u{25a8}", ascii = "L" },
}

--- How much a task matters. Shape rather than colour carries it, because the
--- board also colours by whether a task is late and two colour scales in one
--- column is neither.
M.PRIORITY = {
  high = { unicode = "\u{25b2}", ascii = "!" },
  medium = { unicode = "\u{25c6}", ascii = "+" },
  low = { unicode = "\u{25bd}", ascii = "-" },
  none = { unicode = "\u{00b7}", ascii = "." },
}

--- The four buttons the window bar's toolbar offers: run, debug, test, stop.
---
--- A sixth vocabulary, found the way the first five were. `code_runner`'s
--- toolbar drew no marks at all — its own docstring describes an icon that
--- stays put while the word on the button changes between Debug, Continue
--- and Pause, and there was never an icon there to stay put. It borrowed the
--- *diagnostic* groups for its colours as well, so Run was an informational
--- diagnostic and Test was a hint.
---
--- `run` and `stop` are deliberately `status.running`'s and
--- `status.stopped`'s own drawings: starting a run and stopping one are the
--- same two things the runner's report already draws, and a toolbar that
--- disagreed with the report about which triangle means play would be the
--- very thing this file exists to prevent. `debug` and `test` are the two
--- that had no mark yet.
M.ACTION = {
  run = { nerd = "\u{f04b}", unicode = "\u{25b8}", ascii = ">" },
  debug = { nerd = "\u{f188}", unicode = "\u{25c9}", ascii = "D" },
  test = { nerd = "\u{f0c3}", unicode = "\u{2697}", ascii = "T" },
  stop = { nerd = "\u{f04d}", unicode = "\u{25a0}", ascii = "#" },
  -- A fix is on offer for the problem on this line (`code_action`). Hollow,
  -- beside the severity marks' filled shapes: a remedy, not a finding.
  fix = { nerd = "\u{f0eb}", unicode = "\u{25c7}", ascii = "*" },
}

--- How a tab page's windows are tiled, as one cell.
---
--- `window_manager/tile.lua` names six layouts and the workspace line used to
--- spell the name out — `tall`, `dwindle` — which is four or seven cells of
--- the line spent on a word that is the same word every time you look at it.
--- Each of these draws the partition instead: a square divided the way the
--- windows are. `◧` is a master pane down the left with the rest beside it,
--- `⬒` the same rotated, `▥` and `▤` are panes all the way across and all
--- the way down, `▦` is a grid, and `◰` is one quadrant of a square that
--- keeps being quartered, which is what dwindle does.
---
--- Geometric shapes rather than patched glyphs, and so stated at the unicode
--- tier where the nerd tier inherits them: a partition *is* a shape, and no
--- picture of one beats the shape itself. The ascii drawings are the
--- layouts' own initials, which is the one fallback that stays distinct in
--- one cell — and `%` is deliberately not among them, because a statusline
--- reads that as an item rather than as a character.
M.LAYOUT = {
  tall = { unicode = "\u{25e7}", ascii = "T" },
  wide = { unicode = "\u{2b12}", ascii = "W" },
  grid = { unicode = "\u{25a6}", ascii = "G" },
  dwindle = { unicode = "\u{25f0}", ascii = "D" },
  columns = { unicode = "\u{25a5}", ascii = "C" },
  rows = { unicode = "\u{25a4}", ascii = "R" },
}

--- A small number drawn as one mark rather than as a digit.
---
--- The workspace line identifies a workspace by its number, which is also
--- the key that goes to it, so the number cannot be replaced by a picture of
--- a workspace — it would look like an icon and answer nothing. Drawn as a
--- circled digit it is both: a mark the eye reads as a chip and a number the
--- eye reads as a number.
---
--- One through nine, because that is how many there are glyphs for and about
--- how many workspaces anybody keeps; `M.ordinal` hands back the bare digits
--- past that rather than nothing. Stated at the unicode tier for the reason
--- `→` is: no font patches these and every font has them.
M.ORDINAL = {
  n1 = { unicode = "\u{2460}", ascii = "1" },
  n2 = { unicode = "\u{2461}", ascii = "2" },
  n3 = { unicode = "\u{2462}", ascii = "3" },
  n4 = { unicode = "\u{2463}", ascii = "4" },
  n5 = { unicode = "\u{2464}", ascii = "5" },
  n6 = { unicode = "\u{2465}", ascii = "6" },
  n7 = { unicode = "\u{2466}", ascii = "7" },
  n8 = { unicode = "\u{2467}", ascii = "8" },
  n9 = { unicode = "\u{2468}", ascii = "9" },
}

--- Keys, written the way they are printed on a keyboard.
---
--- The one family whose ascii drawings are words. Everything else here lands
--- in a column one cell wide; a keycap is drawn inline in a hint line, where
--- `S-TAB` is what Vim's own documentation calls that key and a single letter
--- would be a riddle. `ui_glyphs_spec` exempts this family from the one-cell
--- rule by name, and holds it to the ascii floor like every other.
M.KEY = {
  leader = { unicode = "\u{2423}", ascii = "_" },
  space = { unicode = "\u{2423}", ascii = "_" },
  enter = { unicode = "\u{23ce}", ascii = "CR" },
  escape = { unicode = "\u{238b}", ascii = "ESC" },
  tab = { unicode = "\u{21e5}", ascii = "TAB" },
  shift_tab = { unicode = "\u{21e4}", ascii = "S-TAB" },
  backspace = { unicode = "\u{232b}", ascii = "BS" },
  up = { unicode = "\u{2191}", ascii = "^" },
  down = { unicode = "\u{2193}", ascii = "v" },
  left = { unicode = "\u{2190}", ascii = "<" },
  right = { unicode = "\u{2192}", ascii = ">" },
  meta = { unicode = "\u{2325}", ascii = "M-" },
  shift = { unicode = "\u{21e7}", ascii = "S-" },
  command = { unicode = "\u{2318}", ascii = "D-" },
}

--- What is being typed at the command line, drawn in front of it.
---
--- `cmdline/view.lua` puts one of these where the `:` or the `/` used to be.
--- It is the one cell of the floating command line that says what kind of
--- thing the rest of the line is, so the drawings are kinds rather than
--- decoration: a chevron for a command about to run, a magnifier for a
--- search, a terminal for a line handed to a shell.
---
--- The ascii drawings are the characters Neovim itself puts there — `:`,
--- `/`, `=`, `!` — so a terminal with no glyphs at all gets the command line
--- it has always had rather than a letter standing in for one.
M.CMDLINE = {
  -- The same chevron at both tiers, and deliberately: `ui.prompt` draws
  -- `vim.ui.input` with `\u{276f}` in front of it, and an Ex line is the
  -- other half of the same interface — somewhere to type. A patched font
  -- had a chevron inside a circle here, which is a heavier drawing of the
  -- same idea and made the two surfaces look unrelated.
  command = { nerd = "\u{276f}", unicode = "\u{276f}", ascii = ":" },
  search = { nerd = "\u{f002}", unicode = "\u{2315}", ascii = "/" },
  expression = { unicode = "\u{2261}", ascii = "=" },
  lua = { nerd = "\u{e620}", unicode = "\u{2609}", ascii = "L" },
  filter = { nerd = "\u{f120}", unicode = "\u{203a}", ascii = "!" },
  prompt = { nerd = "\u{f059}", ascii = "?" },
  -- The line a long command has been scrolled past, on the left-hand edge:
  -- the same mark `'listchars'` uses for a line continuing off the screen,
  -- because it means the same thing.
  precedes = { unicode = "\u{2039}", ascii = "<" },
}

--- What a tagged comment is about, drawn in the sign column beside it.
---
--- Keyed by the tag in lower case, so `qol.todo` finds a tag's mark by its
--- name; a tag with none here gets its severity's (`severity.error` for a
--- tag coloured as an error), so a tag added to the table is never blank.
--- The nerd drawings are the ones todo-comments.nvim made familiar — a bug
--- for a fix, a tick for a task, a flame for a hack — and below that tier
--- the severity shapes carry them, with a box for a task still to tick.
M.TAG = {
  fixme = { nerd = "\u{f188}", unicode = "\u{2717}", ascii = "x" },
  bug = { nerd = "\u{f188}", unicode = "\u{2717}", ascii = "x" },
  xxx = { nerd = "\u{f06a}", unicode = "\u{2717}", ascii = "x" },
  hack = { nerd = "\u{f490}", unicode = "\u{25b2}", ascii = "!" },
  warn = { nerd = "\u{f071}", unicode = "\u{25b2}", ascii = "!" },
  todo = { nerd = "\u{f00c}", unicode = "\u{25a1}", ascii = "o" },
  perf = { nerd = "\u{f0e4}", unicode = "\u{25c6}", ascii = "~" },
  note = { nerd = "\u{f249}", unicode = "\u{25cf}", ascii = "i" },
  info = { nerd = "\u{f05a}", unicode = "\u{25cf}", ascii = "i" },
}

--- Every family. A mark is named `family.name` from anywhere outside the
--- family that owns it.
M.SETS = {
  { "whitespace", M.WHITESPACE },
  { "icon", M.ICON },
  { "severity", M.SEVERITY },
  { "status", M.STATUS },
  { "git", M.GIT },
  { "buffer", M.BUFFER },
  { "color", M.COLOR },
  { "action", M.ACTION },
  { "layout", M.LAYOUT },
  { "ordinal", M.ORDINAL },
  { "tree", M.TREE },
  { "meter", M.METER },
  { "mark", M.MARK },
  { "priority", M.PRIORITY },
  { "key", M.KEY },
  { "cmdline", M.CMDLINE },
  { "tag", M.TAG },
}

--- The families a *bare* name reaches, in search order.
---
--- These two were the whole vocabulary when a bare name was the only way to
--- ask for a mark, and both are still asked that way: `'listchars'` takes the
--- whitespace marks by their option names, and `ui.tokens.icon` is indexed by
--- icon name. Everything added since is asked for by family, which is why
--- `key.tab` (the key on the keyboard, `⇥`) and `whitespace.tab` (the
--- character in the file, `→`) can both exist and mean what they say.
--- `ui_glyphs_spec` holds these two to one name meaning one thing.
M.BARE = { "whitespace", "icon" }

local BY_FAMILY = {}
for _, entry in ipairs(M.SETS) do BY_FAMILY[entry[1]] = entry[2] end

-- ---------------------------------------------------------------------------
-- The sets that are lists
-- ---------------------------------------------------------------------------

--- A window border, as Neovim takes one: eight pieces from the top left,
--- clockwise. A tier states a whole border rather than eight marks, because
--- the corners only make sense together — rounded corners with square sides
--- is not a quieter border, it is a mistake.
M.BORDERS = {
  unicode = { "\u{256d}", "\u{2500}", "\u{256e}", "\u{2502}", "\u{256f}", "\u{2500}", "\u{2570}", "\u{2502}" },
  ascii = { "+", "-", "+", "|", "+", "-", "+", "|" },
}

--- The lines a diagram is drawn with, named by the directions that leave the
--- cell.
---
--- `ui/diagram.lua` held these as eleven literals in a lookup table, which is
--- the one set in this configuration that had no ascii drawing at all — a
--- build graph or a dependency tree drawn on a terminal that cannot encode
--- `│` was eleven kinds of replacement box arranged in the shape of a tree.
---
--- The ascii drawings are the ones every program that has ever drawn a tree
--- in ascii uses: a pipe, a dash, and a plus at every junction. A plus for
--- all nine junctions loses which way the line turns, and that is the honest
--- loss — the alternatives (`\`, `/`, backtick) claim a direction the
--- character does not actually have in a monospace cell, and `tree -A` and
--- graphviz's ascii output both made the same call.
M.BOXES = {
  unicode = {
    up_down = "\u{2502}", left_right = "\u{2500}",
    up_right = "\u{2514}", up_left = "\u{2518}",
    down_right = "\u{250c}", down_left = "\u{2510}",
    up_down_right = "\u{251c}", up_down_left = "\u{2524}",
    up_left_right = "\u{2534}", down_left_right = "\u{252c}",
    cross = "\u{253c}",
  },
  ascii = {
    up_down = "|", left_right = "-",
    up_right = "+", up_left = "+",
    down_right = "+", down_left = "+",
    up_down_right = "+", up_down_left = "+",
    up_left_right = "+", down_left_right = "+",
    cross = "+",
  },
}

--- The spinner, as frames to turn through.
---
--- Braille where it can be drawn: eight dots in one cell is the only thing in
--- Unicode that can spin without moving, which is what a spinner beside a
--- line of text has to do. The ascii one is the four-frame barber pole every
--- terminal program has used since before that was true.
M.SPINNERS = {
  unicode = { "\u{280b}", "\u{2819}", "\u{2839}", "\u{2838}", "\u{283c}",
    "\u{2834}", "\u{2826}", "\u{2827}", "\u{2807}", "\u{280f}" },
  ascii = { "|", "/", "-", "\\" },
}

--- A ramp, quietest step first: a proportion drawn in one cell.
---
--- Eight steps at every tier, because the step is chosen by indexing the ramp
--- with a proportion — a ramp with fewer steps at the ascii tier would draw a
--- coarser measurement rather than a plainer one, which is a different claim
--- about the data. The ascii ramp climbs by ink, which is the one channel a
--- terminal with no block characters still has.
M.RAMPS = {
  unicode = { "\u{2581}", "\u{2582}", "\u{2583}", "\u{2584}", "\u{2585}", "\u{2586}", "\u{2587}", "\u{2588}" },
  ascii = { ".", ":", "-", "=", "+", "*", "%", "#" },
}

--- A cell filling from the left, emptiest first: the eighths of a horizontal
--- bar.
---
--- `M.RAMPS` stood on its side, and the distinction is the one between a bar
--- *chart* and a bar. A ramp fills from the bottom, so eight of them in a row
--- are eight columns of a histogram; these fill from the left, so eight of
--- them in a row are one bar eight cells long — and the last cell of it can be
--- a fraction rather than a whole, which is what makes a bar move smoothly
--- instead of in steps the width of a character.
---
--- Eight steps, because a cell is eight eighths wide and Unicode has all of
--- them. The ascii tier cannot subdivide a cell at all, so it climbs by ink
--- the way the ramp does: a coarser bar rather than no bar.
M.BLOCKS = {
  unicode = { "\u{258f}", "\u{258e}", "\u{258d}", "\u{258c}", "\u{258b}", "\u{258a}", "\u{2589}", "\u{2588}" },
  ascii = { ".", ".", ":", ":", "+", "+", "#", "#" },
}

--- How solid a whole cell is, faintest first: a cell of *density* rather than
--- a cell with a quantity drawn in it.
---
--- Not `M.RAMPS`, which is the same idea stood on its end. A ramp's steps
--- fill a cell from the bottom up, so a row of them reads as a bar chart —
--- which is what it is for. These fill the cell evenly, so a row of them
--- reads as one thing fading, which is what a trail behind a moving cursor
--- is. Drawn in the same colour, the ramp would make a motion across the
--- screen look like a histogram of itself.
---
--- Four steps, because the glyphs have four: the shade blocks are quarter,
--- half, three-quarter and full, and the ascii tier climbs by ink in the same
--- four stages.
M.SHADES = {
  unicode = { "\u{2591}", "\u{2592}", "\u{2593}", "\u{2588}" },
  ascii = { ".", ":", "+", "#" },
}

local TIER_INDEX = {}
for index, tier in ipairs(M.TIERS) do TIER_INDEX[tier] = index end

--- Pure: the drawing of `mark` at `tier`, or the best one below it.
--- @param mark table|nil  { nerd?, unicode?, ascii }
--- @param tier? string  a name from M.TIERS; the richest when unknown
--- @return string  "" for a mark that does not exist, never nil
function M.pick(mark, tier)
  if type(mark) ~= "table" then return "" end
  for index = TIER_INDEX[tier] or 1, #M.TIERS do
    local drawing = mark[M.TIERS[index]]
    if drawing then return drawing end
  end
  return ""
end

--- Pure: one of the list-shaped sets at `tier`, walked down the same way a
--- mark is. `M.BORDERS`, `M.SPINNERS`, `M.RAMPS`, `M.BLOCKS` and `M.SHADES`
--- all have this shape.
--- @param sets table  tier -> list
--- @param tier string|nil
--- @return table  never nil; the richest tier's list for an unknown tier
local function list_at(sets, tier)
  for index = TIER_INDEX[tier] or 1, #M.TIERS do
    local list = sets[M.TIERS[index]]
    if list then return list end
  end
  return {}
end

--- Pure: a whole set of marks, resolved at one tier.
--- @param set table  name -> mark
--- @param tier string|nil
--- @return table  name -> string
function M.resolve(set, tier)
  local resolved = {}
  for name, mark in pairs(set or {}) do resolved[name] = M.pick(mark, tier) end
  return resolved
end

--- Pure: which tier the facts of a terminal allow.
---
--- Only the first rule is a detection. Nothing can ask a terminal which font
--- it has loaded — there is no escape sequence for it and no environment
--- variable that means it — so the font is a declaration
--- (`vim.g.have_nerd_font`, or `vim.g.ui_glyph_tier` to say it outright). The
--- encoding is different: a terminal whose `'encoding'` cannot represent `→`
--- settles the question by itself, and overrides the declaration, because the
--- bytes cannot be written whatever anybody intended.
--- @param facts table { encoding: string|nil, declared: string|nil, nerd_font: boolean|nil }
--- @return string  a name from M.TIERS
function M.tier_for(facts)
  facts = facts or {}
  local encoding = tostring(facts.encoding or "utf-8"):lower()
  if not (encoding == "utf-8" or encoding == "utf8") then return "ascii" end
  if TIER_INDEX[facts.declared] then return facts.declared end
  -- A screen reader reads a Nerd Font icon as "unknown" and a box drawing
  -- by its Unicode name: plain text is what reads.
  if facts.screen_reader then return "ascii" end
  if facts.nerd_font == false then return "unicode" end
  return "nerd"
end

--- The tier this editor is in. The boundary over `tier_for`.
function M.tier()
  return M.tier_for({
    encoding = vim.o.encoding,
    declared = vim.g.ui_glyph_tier,
    nerd_font = vim.g.have_nerd_font,
    screen_reader = M.reading_aloud(),
  })
end

--- Whether the editor is being read aloud: `vim.g.ui_screen_reader`. It
--- draws plain glyphs, blank borders and no motion, and says every popup on
--- the message line, where a screen reader looks.
function M.reading_aloud()
  local value = vim.g.ui_screen_reader
  return value == true or value == 1
end

--- The mark a name stands for, as a mark rather than as a drawing.
---
--- `family.name` names one family's mark; a bare name reaches the families in
--- `M.BARE`, which is what keeps `tokens.icon.project` and `'listchars'`
--- working unchanged.
--- @param name string
--- @return table|nil
function M.mark(name)
  local family, own = tostring(name or ""):match("^([%w_]+)%.([%w_]+)$")
  if family then
    local set = BY_FAMILY[family]
    return set and set[own] or nil
  end
  for _, searched in ipairs(M.BARE) do
    local found = BY_FAMILY[searched][name]
    if found then return found end
  end
  return nil
end

--- One mark by name, resolved for this editor. The boundary over `pick`.
--- @param name string  `family.name`, or a bare name
--- @return string
function M.get(name)
  return M.pick(M.mark(name), M.tier())
end

--- A number as one mark: the circled digit for 1 through 9, the bare digits
--- for anything else.
---
--- Not a lookup a caller should do itself. `M.ORDINAL` stops at nine because
--- the glyphs do, and a workspace line asking for `ordinal.n12` would get an
--- empty string and draw nothing where a number belongs — which is how a
--- tenth workspace would have become unreachable rather than merely plain.
--- @param n number
--- @param tier string|nil
--- @return string
function M.ordinal(n, tier)
  local index = math.floor(tonumber(n) or 0)
  local mark = index >= 1 and index <= 9 and M.ORDINAL["n" .. index] or nil
  if not mark then return tostring(index) end
  return M.pick(mark, tier or M.tier())
end

--- A whole family, resolved.
--- @param family string  a name from M.SETS
--- @param tier string|nil  this editor's tier when omitted
--- @return table  name -> string
function M.set(family, tier)
  return M.resolve(BY_FAMILY[family] or {}, tier or M.tier())
end

--- A panel's marks, resolved when they are read.
---
--- The shape a panel holds its icons in. A table of strings built when the
--- module loads freezes whatever `vim.g.have_nerd_font` said at that moment,
--- and the declaration can arrive later — from `init.lua`, from a `:lua` line,
--- from a session. A view has no state: every read resolves again, and the
--- panels that hold one keep their purity, because nothing is captured.
---
--- `names` is either a family name (the family's own names) or a map from the
--- name the panel wants to use to the name in the vocabulary.
--- @param names string|table
--- @return table  name -> string, empty string for a name it does not carry
function M.view(names)
  if type(names) == "string" then
    local family = names
    return setmetatable({}, { __index = function(_, name) return M.get(family .. "." .. name) end })
  end
  local map = names or {}
  return setmetatable({}, { __index = function(_, name) return M.get(map[name]) end })
end

--- The eight border pieces for a tier, this editor's by default.
--- @param tier string|nil
--- @return string[]
function M.border(tier)
  -- Read aloud, a border is a run of "box drawings light horizontal"; drawn
  -- in spaces it is silent, and still holds the title and the keys.
  if not tier and M.reading_aloud() then return { " ", " ", " ", " ", " ", " ", " ", " " } end
  return list_at(M.BORDERS, tier or M.tier())
end

--- The value of 'winborder' for a tier: every float that names no border of
--- its own — a language server's hover, a plugin's popup — takes it. Pure.
--- `rounded` where the box characters can be drawn, the ascii pieces where
--- they cannot, and `solid` — a border of space — when read aloud.
--- @param tier string
--- @param reading boolean|nil
--- @return string
function M.winborder_for(tier, reading)
  if reading then return "solid" end
  if tier == "ascii" then return table.concat(M.BORDERS.ascii, ",") end
  return "rounded"
end

--- The interface's own punctuation, spelled in ascii, one cell for one cell.
---
--- A hundred modules write their separators and arrows as literals —
--- `" · "`, `"…"`, `"→"`, a `─` rule — and at the ascii tier each is a
--- character the screen cannot have. Editing every one would also edit the
--- literals that are *read*, not drawn (runner/parse recognises a test
--- runner's `✓`; docker/parse reads its `→`), so the drawn ones are spelled
--- plainly at the one place rows become lines: `ui.canvas.render`. Exactly
--- as wide as what each replaces, so a row fitted to its window still fits
--- and every mark still lands on the bytes it was measured on. Letters are
--- not here: a name is content, and content is not respelled.
M.PLAIN = {
  ["\u{00b7}"] = ".", ["\u{2022}"] = "*", ["\u{2014}"] = "-", ["\u{2013}"] = "-", ["\u{2026}"] = "~",
  ["\u{2192}"] = ">", ["\u{2190}"] = "<", ["\u{2191}"] = "^", ["\u{2193}"] = "v", ["\u{21b5}"] = "$",
  ["\u{2265}"] = ">", ["\u{2264}"] = "<", ["\u{00d7}"] = "x", ["\u{00b0}"] = "o", ["\u{2300}"] = "o",
  ["\u{201c}"] = '"', ["\u{201d}"] = '"', ["\u{2018}"] = "'", ["\u{2019}"] = "'",
  ["\u{00ab}"] = "<", ["\u{00bb}"] = ">", ["\u{2039}"] = "<", ["\u{203a}"] = ">",
  ["\u{25b8}"] = ">", ["\u{25b6}"] = ">", ["\u{25be}"] = "v", ["\u{25bc}"] = "v", ["\u{25b2}"] = "^",
  ["\u{2610}"] = "o", ["\u{2611}"] = "x", ["\u{2713}"] = "+", ["\u{2717}"] = "x",
  ["\u{2500}"] = "-", ["\u{2502}"] = "|", ["\u{253c}"] = "+", ["\u{2550}"] = "=", ["\u{2551}"] = "|",
  ["\u{2554}"] = "+", ["\u{2557}"] = "+", ["\u{255a}"] = "+", ["\u{255d}"] = "+",
  ["\u{250c}"] = "+", ["\u{2510}"] = "+", ["\u{2514}"] = "+", ["\u{2518}"] = "+", ["\u{251c}"] = "+",
  ["\u{2524}"] = "+", ["\u{252c}"] = "+", ["\u{2534}"] = "+", ["\u{256d}"] = "+", ["\u{256e}"] = "+",
  ["\u{256f}"] = "+", ["\u{2570}"] = "+", ["\u{2588}"] = "#", ["\u{2591}"] = ":", ["\u{2592}"] = ":",
  ["\u{2593}"] = "#", ["\u{25cf}"] = "*", ["\u{25cb}"] = "o", ["\u{2571}"] = "/",
}

--- `s` with the interface's punctuation spelled in ascii (`M.PLAIN`). Pure.
--- @param s string
--- @return string
function M.plain(s)
  if not s:find("[\128-\255]") then return s end
  return (s:gsub("[\194-\244][\128-\191]*", M.PLAIN))
end

--- `s` as this editor draws it: spelled plainly at the ascii tier, as
--- given at any other. The boundary over `M.plain`, for a string sink.
--- @param s string
--- @return string
function M.plainly(s)
  if M.tier() ~= "ascii" then return s end
  return M.plain(s)
end

--- A list of chunks — a float's title, virtual text, a message — spelled
--- plainly at the ascii tier (`M.plain`), groups kept. A new list: the
--- caller's is not changed. The same list at any other tier.
--- @param chunks table[]|nil  `{ text, group }` pairs
--- @return table[]|nil
function M.plain_chunks(chunks)
  if type(chunks) ~= "table" or M.tier() ~= "ascii" then return chunks end
  local out = {}
  for index, chunk in ipairs(chunks) do
    if type(chunk) == "table" and type(chunk[1]) == "string" then
      local copy = vim.list_extend({}, chunk)
      copy[1] = M.plain(chunk[1])
      out[index] = copy
    else
      out[index] = chunk
    end
  end
  return out
end

--- `nvim_echo`, spelled plainly at the ascii tier. Every message is said
--- through this (test/ui_ascii_sinks_spec.lua holds that).
function M.echo(chunks, history, opts)
  return vim.api.nvim_echo(M.plain_chunks(chunks), history, opts or {})
end

--- The window separators of 'fillchars' for a tier, from the diagram's
--- lines (`M.BOXES`): a split is drawn with the same pipe, dash and plus a
--- tree is. Pure. Neovim's defaults are box drawing on every tier.
--- @param tier string
--- @return table  'fillchars' item -> one character
function M.fillchars_for(tier)
  local box = list_at(M.BOXES, tier)
  return {
    vert = box.up_down, horiz = box.left_right,
    horizup = box.up_left_right, horizdown = box.down_left_right,
    vertleft = box.up_down_left, vertright = box.up_down_right, verthoriz = box.cross,
  }
end

--- 'winborder' for this editor.
--- @return string
function M.winborder()
  return M.winborder_for(M.tier(), M.reading_aloud())
end

--- The diagram lines for a tier, this editor's by default.
---
--- The whole set at once rather than a mark at a time: a diagram asks for one
--- of these per cell of the drawing, and resolving the tier per cell would
--- read `vim.g` a few thousand times to answer the same question.
--- @param tier string|nil
--- @return table  name -> string
function M.box(tier)
  return list_at(M.BOXES, tier or M.tier())
end

--- The spinner's frames for a tier, this editor's by default.
--- @param tier string|nil
--- @return string[]
function M.frames(tier)
  return list_at(M.SPINNERS, tier or M.tier())
end

--- The ramp's steps, quietest first, for a tier, this editor's by default.
--- @param tier string|nil
--- @return string[]
function M.ramp(tier)
  return list_at(M.RAMPS, tier or M.tier())
end

--- The eighths of a cell filling from the left, emptiest first, for a tier.
--- @param tier string|nil
--- @return string[]
function M.blocks(tier)
  return list_at(M.BLOCKS, tier or M.tier())
end

--- The shades of a whole cell, faintest first, for a tier, this editor's by
--- default.
--- @param tier string|nil
--- @return string[]
function M.shades(tier)
  return list_at(M.SHADES, tier or M.tier())
end

--- The diagnostic signs, as `vim.diagnostic.config` takes them.
---
--- The one place the vocabulary reaches something this configuration does not
--- draw itself. Neovim puts these in the gutter and LazyVim sets its own,
--- which is how the gutter came to disagree with the statusline about what a
--- hint looks like. Handing it this table is what makes them the same mark.
--- @return table  severity -> drawing
function M.signs()
  local severity = M.set("severity")
  return {
    [vim.diagnostic.severity.ERROR] = severity.error,
    [vim.diagnostic.severity.WARN] = severity.warn,
    [vim.diagnostic.severity.INFO] = severity.info,
    [vim.diagnostic.severity.HINT] = severity.hint,
  }
end

return M
