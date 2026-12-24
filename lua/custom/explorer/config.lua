-- custom/explorer/config.lua

local M = {}

-- ── Tree connector style presets ──────────────────────────────────────────
--
--  'rounded'  (default)     'sharp'              'minimal'
--  ╰─ file.lua              └─ file.lua            file.lua
--  ├─ foo.lua               ├─ foo.lua             foo.lua
--  │  ╰─ bar.lua            │  └─ bar.lua            bar.lua
--
M.TREE_STYLES = {
  -- Indent guides, 2 columns per level (default):
  --   󰝰 lua
  --   │ 󰝰 custom
  --   │ │  render.lua
  guides = { last = "", branch = "", vert = "│ ", blank = "│ " },
  rounded = { last = "╰─ ", branch = "├─ ", vert = "│  ", blank = "   " },
  sharp = { last = "└─ ", branch = "├─ ", vert = "│  ", blank = "   " },
  minimal = { last = "  ", branch = "  ", vert = "  ", blank = "   " },
  dots = { last = "  · ", branch = "  · ", vert = "    ", blank = "    " },
}

M.defaults = {
  width = 36,
  expanded_width = 72,
  -- "fixed" keeps `width`; "fit" grows to visible rows and keeps that width.
  width_mode = "fixed",
  min_width = 24,
  max_width = 72,
  side = "left",
  show_hidden = false,
  -- Initial sort: "name" | "type" | "modified" | "size" (cycle with S).
  sort = "name",
  -- Show folders that hold nothing but one folder on a single row:
  -- "src/main/java" instead of three levels.
  compact_folders = true,
  -- Fold files that come with another under it (<Tab> unfolds them).
  -- See nesting.lua for the pattern format.
  file_nesting = {
    enabled = true,
    patterns = {
      { "^package%.json$", { "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "pnpm-workspace.yaml", "bun.lock", "bun.lockb" } },
      { "^tsconfig%.json$", { "tsconfig.*.json" } },
      { "^(.+)%.component%.ts$", { "%1.component.html", "%1.component.css", "%1.component.scss", "%1.component.less", "%1.component.spec.ts" } },
      { "^(.+)%.(tsx?)$", { "%1.spec.%2", "%1.test.%2", "%1.d.ts", "%1.js", "%1.js.map", "%1.module.css", "%1.module.scss" } },
      { "^(.+)%.(jsx?)$", { "%1.spec.%2", "%1.test.%2", "%1.%2.map", "%1.min.js", "%1.module.css", "%1.module.scss" } },
      { "^go%.mod$", { "go.sum" } },
      { "^go%.work$", { "go.work.sum" } },
      { "^(.+)%.go$", { "%1_test.go" } },
      { "^pom%.xml$", { "mvnw", "mvnw.cmd" } },
      { "^build%.gradle$", { "gradlew", "gradlew.bat", "gradle.properties", "settings.gradle" } },
      { "^build%.gradle%.kts$", { "gradlew", "gradlew.bat", "gradle.properties", "settings.gradle.kts" } },
      { "^Cargo%.toml$", { "Cargo.lock" } },
      { "^pyproject%.toml$", { "poetry.lock", "uv.lock", "pdm.lock" } },
      { "^%.env$", { ".env.*" } },
    },
  },
  show_git = true,
  follow_file = true,
  auto_close = false,
  delete_to_trash = true,
  -- File watching: "auto" (recursive on Windows/macOS, one watcher per open
  -- folder elsewhere), "recursive" or "per_dir".
  watch = "auto",

  icons = { style = "auto" },

  -- 'guides' | 'rounded' | 'sharp' | 'minimal' | 'dots' | nil for custom `tree`
  tree_style = "guides",

  -- Give every level its own colour: a folder and the line below it share it.
  -- The colours are the groups ExplorerLevel1..3 (folders) and
  -- ExplorerGuide1..3 (lines); after the third they start over.
  level_colors = true,
  -- Keep the folders a scrolled row is in at the top: at most this many.
  -- 0 turns it off.
  sticky_folders = 5,
  -- Dim what Git ignores.
  dim_ignored = true,

  -- Override individual connector keys (nil = derive from tree_style)
  tree = nil,

  -- ── expand_all depth ─────────────────────────────────────────────────────
  --
  -- Number of directory levels opened by the expand_all keymap (E by default).
  -- 1 = immediate children of root only.
  -- 2 = two levels deep (recommended default — covers most project layouts).
  -- Increase carefully: very deep expansion on large repos will fan out many
  -- async scandir calls.
  expand_all_depth = 2,

  -- ── Git sign column ───────────────────────────────────────────────────
  --
  -- git_icons   — Nerd Font glyphs shown as the status icon (preferred).
  -- git_signs   — Plain-text fallback used when Nerd Fonts are not available.
  -- use_git_icons — true  → use git_icons glyphs (default)
  --                 false → use git_signs text
  --
  use_git_icons = true,

  git_icons = {
    modified = "󰏫", -- nf-md-pencil
    added = "", -- nf-fa-plus
    deleted = "", -- nf-md-delete
    renamed = "", -- nf-fa-arrow_right
    untracked = "", -- nf-fa-question
    conflict = "", -- nf-fa-times_circle
    ignored = "◌", -- nf-md-circle_outline
  },
  -- Plain-text fallbacks (used when use_git_icons = false)
  git_signs = {
    modified = "~",
    added = "+",
    deleted = "x",
    renamed = ">",
    untracked = "?",
    conflict = "!",
    ignored = "-",
  },

  -- Unsaved changes. Without Nerd Font glyphs (use_git_icons = false): "●".
  unsaved_icon = "󰣕", -- nf-md-circle_edit_outline

  -- Show a match-count badge in the search bar when a filter is active
  search_count = true,
  search_icon = "󰍉", -- nf-md-magnify
  search_placeholder = "Search files",
  -- Frame around the search box, at the top of the sidebar while you search:
  -- "rounded" | "sharp" draw a box (3 rows), "top" a rule above the field
  -- (2 rows), "none" the field alone.
  search_border = "rounded",
  empty_folder_label = "Empty folder",
  empty_search_label = "No matching files",
  empty_changes_label = "No changes",

  -- ── Project switcher ──────────────────────────────────────────────────
  projects = {
    dirs = {}, -- explicit project paths
    roots = {}, -- parent dirs to scan for projects
    recent_limit = 20,
    store_path = nil, -- defaults to stdpath("data") .. "/explorer/projects.json"
  },

  keymaps = {
    toggle = "<leader>e",

    open = { "<CR>", "l" },
    close_dir = "h",
    go_up = "-",
    root_here = "+",
    -- Back to the project after wandering off with - and +.
    reset_view = "=",
    open_file = "o",
    toggle_nested = "<Tab>",
    vsplit = "v",
    split = "s",
    tab = "t",
    add = "a",
    delete = "d",
    rename = "r",
    copy = "c",
    -- File clipboard: cut, copy, paste into the folder under the cursor.
    clip_cut = "x",
    clip_copy = "C",
    clip_paste = "V",
    move = "m",
    toggle_hidden = ".",
    cycle_sort = "S",
    toggle_width = "zw",
    -- Not under <leader>e: a buffer-local <leader>e… map makes the global
    -- <leader>e toggle wait 'timeoutlen' while the explorer is focused.
    fit_width = "zW",
    refresh = "R",
    add_project = "P",
    copy_path = "y",
    file_info = "i",
    preview = "p",
    -- Scroll the preview while it is open (otherwise they page the tree).
    preview_down = "<C-f>",
    preview_up = "<C-b>",
    open_external = "gx",
    show_in_files = "gX",
    grep_folder = "F",
    compare = "gd",
    local_history = "gh",
    unsaved = "gu",
    terminal_here = "gt",
    mark = "M",
    undo = "u",
    edit_mode = "ge",
    collapse_all = "W",
    expand_all = "E",
    git_stage = "gs",
    git_restore = "gr",
    changes_view = "gc",
    search = "/",
    -- Clears a filter kept with <CR> (no-op otherwise).
    clear_filter = "<Esc>",
    quit = "q",
    help = "?",
    projects = "gp",
    -- Previously "P" — conflicts with add_project.
    projects_toggle_pin = "<C-p>",
  },
}

M.current = nil

function M.get()
  local c = M.current or M.defaults
  -- Lazily resolve tree connector table from style preset.
  -- Shallow-copy so the original table is never mutated.
  if not c.tree then
    local style = c.tree_style or "rounded"
    c = vim.tbl_extend("force", {}, c, {
      tree = M.TREE_STYLES[style] or M.TREE_STYLES.rounded,
    })
  end
  return c
end

return M
