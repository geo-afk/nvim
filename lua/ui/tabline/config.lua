-- tabline/config.lua
-- Holds default configuration and the apply() merge helper.

local M = {}

---@class TablineConfig
---@field style            string   How the bar looks; one of M.STYLES. :TablineStyle tries one out
---@field max_name_length  integer  Shorten names longer than this (0 = unlimited)
---@field close_icon       string   Close button character
---@field show_close       boolean  Whether to show the close button
---@field show_bufnr       boolean  Whether to show the buffer number in tabs
---@field show_readonly    boolean  Whether to show a lock icon for readonly buffers
---@field show_diagnostics boolean  Whether to show the errors, or else the warnings, of a file
---@field show_stash       boolean  Whether to show how many windows are stashed (workspace manager)
---@field offset_explorer  boolean  Whether tabs start where the explorer ends
---@field focus_on_close   string   Which buffer to focus after closing: "left"|"right"|"previous"
---@field keymaps          table    Keymap strings; set a key to false to disable

--- The styles, in the order :TablineStyle offers them.
M.STYLES = { "carousel", "ribbon", "wings", "strip", "accent", "connected" }

M.defaults = {
  -- The active file in the middle, the others numbered and by project:
  --   "carousel"   this project's files; other projects folded at the ends
  --   "ribbon"     every file of every project on one strip
  --   "wings"      this project on the left, other projects on the right
  --   "strip"      like "ribbon", with only the active file named
  -- A row of tabs:
  --   "accent"     the active one slanted, in its project's colour
  --   "connected"  the active one joined to the text below it
  style = "carousel",
  max_name_length = 24,
  -- Premium Close Icon options (copy/paste into close_icon below):
  --   "󰅖" (Nerd Font square cross)
  --   "󰅱" (Nerd Font cancel button)
  --   "" (Nerd Font thin cross)
  --   "" (Nerd Font minus/remove circle)
  --   "" (Nerd Font diagonal cross)
  -- close_icon = "✘",
  close_icon = "",
  show_close = true,
  show_bufnr = false, -- Default to false (buffer numbers removed as requested)
  show_readonly = true,
  show_diagnostics = true,
  show_stash = true,
  offset_explorer = true,
  focus_on_close = "left", -- "left" | "right" | "previous"

  keymaps = {
    next = "<Tab>",
    prev = "<S-Tab>",
    close = "<A-c>",
    close_others = "<leader>bo",
    pin = "<leader>bp",
    move_left = "<leader>bh",
    move_right = "<leader>bl",
    next_project = "<leader>b]",
    prev_project = "<leader>b[",
    -- To the file with that number, 1 to 9. %d is the number.
    go_to = "<A-%d>",
  },
}

--- Deep-merge user config over defaults.
---@param user_config table|nil
---@return TablineConfig
function M.apply(user_config)
  return vim.tbl_deep_extend("force", M.defaults, user_config or {})
end

return M
