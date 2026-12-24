-- custom/explorer/highlights.lua
--
-- Every Explorer* highlight group, derived from the active colorscheme.
-- Single source of truth: previously split across win.lua, ui.lua (a second
-- copy of the popup groups), git.lua and marks.lua.
--
-- The accent is project-aware without hard-coded colours: it takes the colour
-- mini.icons assigns to the project's main language (itself linked to theme
-- groups), falling back to the theme's Function colour.
--
-- apply() redefines everything; call it on ColorScheme and when the explorer
-- root changes (the accent depends on the project).

local S = require("custom.explorer.state")

local api = vim.api
local uv = vim.uv

local M = {}

-- ── Colour helpers ────────────────────────────────────────────────────────

local function unpack_rgb(c)
  return math.floor(c / 0x10000) % 0x100, math.floor(c / 0x100) % 0x100, c % 0x100
end

---Mix `a` into `b`: t = 1 → a, t = 0 → b.
local function blend(a, b, t)
  local ar, ag, ab = unpack_rgb(a)
  local br, bg, bb = unpack_rgb(b)
  local function lerp(x, y)
    return math.floor(x * t + y * (1 - t) + 0.5)
  end
  return lerp(ar, br) * 0x10000 + lerp(ag, bg) * 0x100 + lerp(ab, bb)
end

---Lighten (dark themes) or darken (light themes) a colour.
local function nudge(c, delta)
  local r, g, b = unpack_rgb(c)
  local d = vim.o.background == "dark" and delta or (delta * -1.5)
  local function clamp(v)
    return math.max(0, math.min(255, v))
  end
  return clamp(r + d) * 0x10000 + clamp(g + d) * 0x100 + clamp(b + d)
end

local function get(name)
  local ok, h = pcall(api.nvim_get_hl, 0, { name = name, link = false })
  return ok and h or {}
end

---First defined foreground among the given groups.
local function fg_of(...)
  for _, n in ipairs({ ... }) do
    local fg = get(n).fg
    if fg then
      return fg
    end
  end
end

local function def(name, opts)
  pcall(api.nvim_set_hl, 0, name, opts)
end

-- ── Project-aware accent ──────────────────────────────────────────────────

-- Root marker → a file name whose mini.icons colour represents the project.
local PROJECT_MARKERS = {
  { "go.mod", "main.go" },
  { "Cargo.toml", "main.rs" },
  { "tsconfig.json", "index.ts" },
  { "package.json", "index.js" },
  { "pyproject.toml", "main.py" },
  { "requirements.txt", "main.py" },
  { "Gemfile", "main.rb" },
  { "composer.json", "index.php" },
  { "CMakeLists.txt", "main.cpp" },
}

---@return integer? accent colour for the project at S.root
local function project_accent()
  local root = S.root
  local ok, icons = pcall(require, "mini.icons")
  if not (root and ok and icons.get) then
    return nil
  end
  for _, m in ipairs(PROJECT_MARKERS) do
    if uv.fs_stat(root .. "/" .. m[1]) then
      local got, _, hl = pcall(icons.get, "file", m[2])
      if got and hl then
        return fg_of(hl)
      end
      return nil
    end
  end
end

-- ── Group names (used by reset) ───────────────────────────────────────────

M.GROUPS = {
  -- sidebar
  "ExplorerNormal",
  "ExplorerLevel1",
  "ExplorerLevel2",
  "ExplorerLevel3",
  "ExplorerGuide1",
  "ExplorerGuide2",
  "ExplorerGuide3",
  "ExplorerSticky",
  "ExplorerCursorLine",
  "ExplorerDirectory",
  "ExplorerFile",
  "ExplorerFileAccent",
  "ExplorerConnector",
  "ExplorerHiddenCount",
  "ExplorerEmpty",
  "ExplorerWinbar",
  "ExplorerWinbarBranch",
  -- icons
  "ExplorerIconDir",
  "ExplorerIconDirOpen",
  "ExplorerIconLink",
  "ExplorerIconDefault",
  -- active file
  "ExplorerActiveFile",
  "ExplorerActiveLine",
  "ExplorerActiveMark",
  -- search field
  "ExplorerSearchBg",
  "ExplorerSearchBgActive",
  "ExplorerSearchIcon",
  "ExplorerSearchIconActive",
  "ExplorerSearchBorder",
  "ExplorerSearchBorderFilter",
  "ExplorerSearchBorderActive",
  "ExplorerSearchBorderEmpty",
  "ExplorerSearchTitle",
  "ExplorerSearchTitleEmpty",
  "ExplorerSearchPlaceholder",
  "ExplorerSearchActiveText",
  "ExplorerSearchCount",
  "ExplorerSearchCountActive",
  "ExplorerSearchCountEmpty",
  "ExplorerSearchCursor",
  "ExplorerSearchMatch",
  -- git
  "ExplorerGitAdded",
  "ExplorerGitModified",
  "ExplorerUnsaved",
  "ExplorerNest",
  "ExplorerNestStem",
  "ExplorerGitDeleted",
  "ExplorerGitRenamed",
  "ExplorerGitUntracked",
  "ExplorerGitConflict",
  "ExplorerGitIgnored",
  "ExplorerGitStatAdd",
  "ExplorerGitStatDel",
  -- marks
  "ExplorerMark",
  -- popups
  "ExplorerPopupNormal",
  "ExplorerPopupBorder",
  "ExplorerPopupTitle",
  "ExplorerPopupFooter",
  "ExplorerPopupPrompt",
  "ExplorerPopupValue",
  "ExplorerPopupDangerBorder",
  "ExplorerPopupDangerTitle",
}

-- ── apply ─────────────────────────────────────────────────────────────────

function M.apply()
  local normal = get("Normal")
  local float = get("NormalFloat")
  local comment = get("Comment")
  local cursor = get("CursorLine")
  local pmenu = get("Pmenu")

  local editor_bg = normal.bg or 0x1e1e2e
  local sidebar_bg = float.bg or pmenu.bg or nudge(editor_bg, -8)
  if sidebar_bg == editor_bg then
    sidebar_bg = nudge(editor_bg, -10)
  end

  local normal_fg = normal.fg or 0xcdd6f4
  local dim_fg = comment.fg or 0x585b70
  local accent = project_accent() or fg_of("Function", "@function", "Special", "Statement") or 0xcba6f7
  local dir_fg = fg_of("Directory", "@namespace", "Special") or 0x89b4fa
  local str_fg = fg_of("String", "@string", "Constant") or 0xa6e3a1
  local note_fg = fg_of("DiagnosticInfo", "MoreMsg", "Special") or 0x74c7ec
  local warn_fg = fg_of("DiagnosticWarn", "WarningMsg", "Special") or 0xf9e2af
  local err_fg = fg_of("DiagnosticError", "ErrorMsg") or 0xf38ba8
  -- 0.10+ ships Added/Changed/Removed; older themes still define Diff*.
  local added_fg = fg_of("Added", "DiffAdd", "GitSignsAdd") or 0xa6e3a1
  local changed_fg = fg_of("Changed", "DiffChange", "GitSignsChange") or 0xf9e2af
  local removed_fg = fg_of("Removed", "DiffDelete", "GitSignsDelete") or 0xf38ba8

  -- ── Sidebar ────────────────────────────────────────────────────────────
  def("ExplorerNormal", { bg = sidebar_bg, fg = normal_fg })
  def("ExplorerCursorLine", { bg = cursor.bg or blend(accent, sidebar_bg, 0.15) })
  def("ExplorerDirectory", { fg = dir_fg, bold = true })
  def("ExplorerFile", { fg = blend(normal_fg, sidebar_bg, 0.75) })
  def("ExplorerFileAccent", { fg = normal_fg, bold = true })
  def("ExplorerConnector", { fg = blend(dim_fg, sidebar_bg, 0.45) })
  -- One hue per level; none that says error, unsaved or changed elsewhere.
  local levels = {
    fg_of("RainbowDelimiterBlue", "Function", "Directory") or 0x89b4fa,
    fg_of("RainbowDelimiterViolet", "Statement", "Keyword") or 0xcba6f7,
    fg_of("RainbowDelimiterCyan", "Type", "Special") or 0x94e2d5,
  }
  for level, fg in ipairs(levels) do
    def("ExplorerLevel" .. level, { fg = fg, bold = true })
    def("ExplorerGuide" .. level, { fg = fg })
  end
  def("ExplorerSticky", { bg = blend(accent, sidebar_bg, 0.10), fg = normal_fg })
  def("ExplorerHiddenCount", { fg = dim_fg, italic = true })
  def("ExplorerEmpty", { fg = blend(dim_fg, sidebar_bg, 0.62), italic = true })
  def("ExplorerWinbar", { bg = sidebar_bg, fg = blend(accent, normal_fg, 0.25) })
  def("ExplorerWinbarBranch", { bg = sidebar_bg, fg = blend(dim_fg, normal_fg, 0.5), italic = true })

  -- ── Icons (file icons use mini.icons' own groups) ──────────────────────
  def("ExplorerIconDir", { fg = dir_fg, bold = true })
  def("ExplorerIconDirOpen", { fg = blend(dir_fg, accent, 0.45), bold = true })
  def("ExplorerIconLink", { fg = note_fg, italic = true })
  def("ExplorerIconDefault", { fg = blend(normal_fg, sidebar_bg, 0.70) })

  -- ── Active file ────────────────────────────────────────────────────────
  def("ExplorerActiveFile", { fg = accent, bold = true })
  def("ExplorerActiveLine", { bg = blend(accent, sidebar_bg, 0.08) })
  def("ExplorerActiveMark", { fg = blend(accent, sidebar_bg, 0.55), bold = true })

  -- ── Search field ───────────────────────────────────────────────────────
  local search_bg = blend(accent, sidebar_bg, 0.12)
  def("ExplorerSearchBg", { bg = search_bg, fg = normal_fg })
  def("ExplorerSearchBgActive", { bg = sidebar_bg, fg = normal_fg })
  def("ExplorerSearchIcon", { fg = blend(accent, dim_fg, 0.75), bg = search_bg })
  def("ExplorerSearchIconActive", { fg = accent, bold = true })
  -- The frame sits on the sidebar, not on the tinted input row, so border,
  -- title and footer all carry the sidebar background.
  def("ExplorerSearchBorder", { fg = blend(dim_fg, sidebar_bg, 0.40), bg = sidebar_bg })
  def("ExplorerSearchBorderFilter", { fg = blend(accent, dim_fg, 0.55), bg = sidebar_bg })
  def("ExplorerSearchBorderActive", { fg = accent, bg = sidebar_bg })
  def("ExplorerSearchBorderEmpty", { fg = blend(err_fg, sidebar_bg, 0.75), bg = sidebar_bg })
  def("ExplorerSearchTitle", { fg = blend(accent, normal_fg, 0.85), bg = sidebar_bg, bold = true })
  def("ExplorerSearchTitleEmpty", { fg = err_fg, bg = sidebar_bg, bold = true })
  def("ExplorerSearchPlaceholder", { fg = blend(dim_fg, sidebar_bg, 0.45), italic = true })
  def("ExplorerSearchActiveText", { fg = str_fg, bold = true })
  def("ExplorerSearchCount", { fg = blend(accent, dim_fg, 0.6), italic = true })
  def("ExplorerSearchCountActive", { fg = accent, bold = true })
  def("ExplorerSearchCountEmpty", { fg = err_fg, bold = true })
  def("ExplorerSearchCursor", { bg = blend(accent, sidebar_bg, 0.30) })
  def("ExplorerSearchMatch", { fg = accent, bold = true, underline = true })

  -- ── Git ────────────────────────────────────────────────────────────────
  def("ExplorerGitAdded", { fg = added_fg, bold = true })
  def("ExplorerGitModified", { fg = changed_fg, bold = true })
  def("ExplorerGitDeleted", { fg = removed_fg, bold = true })
  def("ExplorerGitRenamed", { fg = changed_fg, bold = true })
  def("ExplorerGitUntracked", { fg = accent, bold = true })
  def("ExplorerGitConflict", { fg = err_fg, bold = true })
  def("ExplorerGitIgnored", { fg = dim_fg, italic = true })
  def("ExplorerGitStatAdd", { fg = added_fg })
  def("ExplorerGitStatDel", { fg = removed_fg })

  -- ── Unsaved changes, and files folded under another ─────────────────────
  def("ExplorerUnsaved", { fg = warn_fg, bold = true })
  def("ExplorerNest", { fg = blend(dim_fg, normal_fg, 0.7) })
  def("ExplorerNestStem", { fg = dim_fg })

  -- ── Marks ──────────────────────────────────────────────────────────────
  def("ExplorerMark", { fg = fg_of("Visual", "Search") or warn_fg, bold = true })

  -- ── Popups ─────────────────────────────────────────────────────────────
  local float_bg = float.bg or sidebar_bg
  local float_fg = float.fg or normal_fg
  local border_fg = fg_of("FloatBorder") or accent
  local title_fg = fg_of("FloatTitle") or accent
  def("ExplorerPopupNormal", { bg = float_bg, fg = float_fg })
  def("ExplorerPopupBorder", { bg = float_bg, fg = border_fg })
  def("ExplorerPopupTitle", { bg = float_bg, fg = title_fg, bold = true })
  def("ExplorerPopupFooter", { bg = float_bg, fg = dim_fg, italic = true })
  def("ExplorerPopupPrompt", { bg = float_bg, fg = dim_fg })
  def("ExplorerPopupValue", { bg = float_bg, fg = float_fg, bold = true })
  def("ExplorerPopupDangerBorder", { bg = float_bg, fg = warn_fg })
  def("ExplorerPopupDangerTitle", { bg = float_bg, fg = warn_fg, bold = true })
end

---Define the groups once (no-op when they already exist).
function M.ensure()
  if next(get("ExplorerNormal")) then
    return
  end
  M.apply()
end

return M
