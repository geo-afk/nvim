-- nvim-cmdline/config.lua
-- The single source of truth for defaults.
--
-- There used to be two: a DEFAULTS table in init.lua (the user-facing shape,
-- with a nested `ui` section) and an M.config table in ui.lua (the flat shape
-- the runtime reads).  setup() copied one into the other field by field, so the
-- two drifted apart without anything failing:
--
--   ui.min_width            init.lua 46   ui.lua 52
--   completion.debounce_ms  init.lua 35   ui.lua 80
--   animation.duration_ms   init.lua 75   ui.lua 72
--
-- init.lua's values won, because setup() always runs; ui.lua's were a
-- fallback nobody saw.  The header comment in init.lua records an earlier bug
-- of the same class, where `border_cmd` was written but `border` was read.
--
-- Now the literals live here once, in the user-facing shape, and to_ui_config()
-- is the one place key names have to line up.  Validation lives here too, next
-- to the thing it validates.

local M = {}

-- ---------------------------------------------------------------------------
-- Defaults (user-facing shape — this is what setup() accepts)
-- ---------------------------------------------------------------------------

---@class CmdlineConfig
M.defaults = {
  -- "float"  : remap ":" "/" "?" to a scratch-buffer prompt (the original design)
  -- "native" : let Neovim run the cmdline and style ui2's window instead, which
  --            restores c_CTRL-R, c_CTRL-F, cmdline blocks, 'incsearch',
  --            'inccommand', :s///c and interactive :!cmd (F8).
  engine = "float",

  replace_cmdline = true,
  replace_search = true,
  visual_range = true,

  ui = {
    width_ratio = 0.58,
    max_width = 92,
    min_width = 46,
    border_cmd = "rounded",
    border_search = "rounded",
    -- Key cheat-sheet row under the input (Tab / Up-Down / Enter / Esc).
    -- Off by preference: the extra virt_line row made the float look busy.
    show_hint = false,
  },

  animation = { enabled = true, steps = 4, duration_ms = 75 },
  completion = { debounce_ms = 35, auto_open = true, min_length = 1 },
  syntax = { enable = true },
  output = {
    min_width = 30,
    max_height_ratio = 0.60,
    default_wrap = false,
    enable_syntax = true,
  },

  range_preview = { enable = true, context = 2, max_lines = 8 },
  live_preview = { enable = true },

  -- nil -> auto-detect via vim.g.have_nerd_font
  nerd_font = nil,

  keymaps = {
    confirm = "<CR>",
    dismiss = { "<Esc>", "<C-c>" },
    complete = "<Tab>",
    complete_prev = "<S-Tab>",
    complete_show = "<C-d>",
    hist_older = { "<Up>", "<C-p>" },
    hist_newer = { "<Down>", "<C-n>" },
    word_del = "<C-w>",
    line_del = "<C-u>",
    go_home = { "<C-a>", "<Home>" },
    go_end = { "<C-e>", "<End>" },
  },
}

-- ---------------------------------------------------------------------------
-- Window stacking
--
-- Neovim's ui2 places its own message windows with `cfg.zindex = 201 - i`
-- (vim/_core/ui2.lua:98), i.e. 197..200 for cmd / dialog / msg / pager.  Our
-- cmdline float used zindex 200 -- an exact tie with ui2's topmost window, so
-- the stacking order between a message and the prompt was undefined.  The
-- output float at 150 sat *below* every ui2 window, so command output could be
-- buried by a message.  With 'cmdheight' = 0 they share the bottom rows, which
-- is when this shows (F16 in docs/cmdline-eval.md).
--
-- Everything here therefore sits above ui2's band, ordered among itself.
M.zindex = {
  output = 210, -- command output, above ui2 messages
  range_preview = 215, -- range peek, above output
  input = 220, -- the cmdline prompt itself
  completion = 230, -- completion popup, above the prompt
  prompt = 250, -- vim.ui.input / vim.ui.select, above everything
}

-- Fallback border, used when border_cmd / border_search are not set.
M.border_fallback = { "╭", "─", "╮", "│", "╯", "─", "╰", "│" }

-- ---------------------------------------------------------------------------
-- Validation
-- ---------------------------------------------------------------------------

---@param opts table?
function M.validate(opts)
  vim.validate("opts", opts, "table", true)
  if not opts then
    return
  end

  local function section(name, value, fields)
    vim.validate("opts." .. name, value, "table", true)
    if not value then
      return
    end
    for key, validator in pairs(fields) do
      vim.validate(("opts.%s.%s"):format(name, key), value[key], validator, true)
    end
  end

  vim.validate("opts.engine", opts.engine, function(v)
    return v == nil or v == "float" or v == "native"
  end, 'one of "float" | "native"')

  section("ui", opts.ui, {
    width_ratio = "number",
    max_width = "number",
    min_width = "number",
    border_cmd = { "string", "table" },
    border_search = { "string", "table" },
    show_hint = "boolean",
  })
  section("animation", opts.animation, { enabled = "boolean", steps = "number", duration_ms = "number" })
  section("completion", opts.completion, { debounce_ms = "number", auto_open = "boolean", min_length = "number" })
  section("syntax", opts.syntax, { enable = "boolean" })
  section("output", opts.output, {
    min_width = "number",
    max_height_ratio = "number",
    default_wrap = "boolean",
    enable_syntax = "boolean",
  })
  section("range_preview", opts.range_preview, { enable = "boolean", context = "number", max_lines = "number" })
  section("live_preview", opts.live_preview, { enable = "boolean" })
  vim.validate("opts.keymaps", opts.keymaps, "table", true)
end

-- ---------------------------------------------------------------------------
-- Resolution
-- ---------------------------------------------------------------------------

---Merge user options over the defaults, after validating them.
---@param opts table?
---@return CmdlineConfig
function M.resolve(opts)
  M.validate(opts)
  return vim.tbl_deep_extend("force", M.defaults, opts or {})
end

---Whether to draw Nerd Font icons: what setup() was told, else what the
---editor says (`vim.g.have_nerd_font`).
---@return boolean
function M.use_nerd_font()
  if M.nerd_font ~= nil then
    return M.nerd_font == true
  end
  return vim.g.have_nerd_font == true or vim.g.have_nerd_font == 1
end

---Flatten a resolved config into the shape ui.lua reads at runtime.
---
---This is the ONLY place where the user-facing key names and the runtime key
---names have to agree.  Adding a field means touching this function; forgetting
---to is the bug class this module exists to prevent.
---@param cfg CmdlineConfig
---@return table
function M.to_ui_config(cfg)
  M.nerd_font = cfg.nerd_font
  return {
    width_ratio = cfg.ui.width_ratio,
    max_width = cfg.ui.max_width,
    min_width = cfg.ui.min_width,
    border_cmd = cfg.ui.border_cmd,
    border_search = cfg.ui.border_search,
    show_hint = cfg.ui.show_hint,
    border = M.border_fallback,
    animation = cfg.animation,
    completion = cfg.completion,
    syntax = cfg.syntax,
    output = cfg.output,
    range_preview = cfg.range_preview,
    live_preview = cfg.live_preview,
    nerd_font = cfg.nerd_font,
    keymaps = cfg.keymaps,
  }
end

return M
