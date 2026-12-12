-- =============================================================================
-- lua/custom/autoclose/surround.lua
-- Visual and Normal mode surrounding utility
-- =============================================================================

local ts = require("custom.autoclose.ts")

local M = {}

-- Delimiter map with spacing rules
local DELIMITER_MAP = {
  ["("] = { open = "( ", close = " )" },
  [")"] = { open = "(", close = ")" },
  ["["] = { open = "[ ", close = " ]" },
  ["]"] = { open = "[", close = "]" },
  ["{"] = { open = "{ ", close = " }" },
  ["}"] = { open = "{", close = "}" },
  ["<"] = { open = "<", close = ">" },
  [">"] = { open = "<", close = ">" },
  ['"'] = { open = '"', close = '"' },
  ["'"] = { open = "'", close = "'" },
  ["`"] = { open = "`", close = "`" },
}

---Resolve open/close strings based on selected delimiter character
---@param char string
---@return string|nil open
---@return string|nil close
local function resolve_delimiters(char)
  if char == "t" or char == "<" then
    -- Interactive tag prompt
    local tag = vim.fn.input("Tag name: ")
    if tag == "" then
      return nil, nil
    end
    return "<" .. tag .. ">", "</" .. tag .. ">"
  end

  local pair = DELIMITER_MAP[char]
  if pair then
    return pair.open, pair.close
  end

  -- Default fallback: wrap with the character itself on both sides
  return char, char
end

---Surrounds visual selection with chosen delimiter
function M.visual_surround()
  -- Exit visual mode to set '< and '> marks
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", true)

  vim.schedule(function()
    local start_pos = vim.api.nvim_buf_get_mark(0, "<")
    local end_pos = vim.api.nvim_buf_get_mark(0, ">")
    local start_row, start_col = start_pos[1] - 1, start_pos[2]
    local end_row, end_col = end_pos[1] - 1, end_pos[2]

    -- Ensure valid coordinates
    if start_row < 0 or end_row < 0 then
      return
    end

    -- Visual block end is inclusive, let's adjust end_col to include the last selected character
    local line = vim.api.nvim_buf_get_lines(0, end_row, end_row + 1, false)[1]
    if line then
      end_col = math.min(#line, end_col + 1)
    end

    -- Prompt user for delimiter character
    vim.api.nvim_echo({ { "Delimiter to wrap selection (or t for tag): ", "Question" } }, false, {})
    local char = vim.fn.getcharstr()
    if not char or char == "" or char:byte(1) == 27 then -- ESC check
      vim.api.nvim_echo({ { "Surround cancelled", "WarningMsg" } }, false, {})
      return
    end

    local open_str, close_str = resolve_delimiters(char)
    if not open_str then
      return
    end

    local ok, text = pcall(vim.api.nvim_buf_get_text, 0, start_row, start_col, end_row, end_col, {})
    if not ok or not text then
      return
    end

    -- Prepend open and append close
    text[1] = open_str .. text[1]
    text[#text] = text[#text] .. close_str

    vim.api.nvim_buf_set_text(0, start_row, start_col, end_row, end_col, text)
  end)
end

---Surrounds the current word under the cursor
function M.word_surround()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row = cursor[1] - 1 -- 0-indexed row for nvim API
  local col = cursor[2] -- 0-indexed byte column
  local line = vim.api.nvim_get_current_line()

  local cword = vim.fn.expand("<cword>")
  if cword == "" then
    vim.api.nvim_echo({ { "No word found under cursor", "WarningMsg" } }, false, {})
    return
  end

  -- Work in 1-indexed Lua positions for string operations
  local lua_col = col + 1 -- 1-indexed cursor position

  -- Find start of word (1-indexed)
  local word_start = lua_col
  while word_start > 1 and line:sub(word_start - 1, word_start - 1):match("[%w_]") do
    word_start = word_start - 1
  end

  -- Find end of word (1-indexed, inclusive)
  local word_end = lua_col
  while word_end < #line and line:sub(word_end + 1, word_end + 1):match("[%w_]") do
    word_end = word_end + 1
  end

  -- Prompt user for delimiter character
  vim.api.nvim_echo({ { "Delimiter to wrap word (or t for tag): ", "Question" } }, false, {})
  local char = vim.fn.getcharstr()
  if not char or char == "" or char:byte(1) == 27 then
    return
  end

  local open_str, close_str = resolve_delimiters(char)
  if not open_str then
    return
  end

  -- Convert to 0-indexed for nvim_buf_set_text (end col is exclusive)
  local s_col = word_start - 1
  local e_col = word_end

  local text = line:sub(word_start, word_end)
  local new_text = open_str .. text .. close_str

  vim.api.nvim_buf_set_text(0, row, s_col, row, e_col, { new_text })
  -- Reposition cursor to first char inside the surround
  vim.api.nvim_win_set_cursor(0, { row + 1, s_col + #open_str })
end

---Surrounds the current Treesitter node under the cursor
function M.node_surround()
  local node = ts.get_node()
  if not node then
    vim.api.nvim_echo({ { "No Treesitter node found under cursor", "WarningMsg" } }, false, {})
    return
  end

  local start_row, start_col, end_row, end_col = node:range()

  -- Prompt user for delimiter character
  vim.api.nvim_echo({ { "Delimiter to wrap Treesitter node (or t for tag): ", "Question" } }, false, {})
  local char = vim.fn.getcharstr()
  if not char or char == "" or char:byte(1) == 27 then
    return
  end

  local open_str, close_str = resolve_delimiters(char)
  if not open_str then
    return
  end

  local ok, text = pcall(vim.api.nvim_buf_get_text, 0, start_row, start_col, end_row, end_col, {})
  if not ok then
    return
  end

  text[1] = open_str .. text[1]
  text[#text] = text[#text] .. close_str

  vim.api.nvim_buf_set_text(0, start_row, start_col, end_row, end_col, text)
end

---Delete the nearest surrounding pair (delimiters or tags)
function M.delete_surround()
  local node, open, close = ts.get_pair_node()
  if not node then
    vim.api.nvim_echo({ { "No surrounding pair found", "WarningMsg" } }, false, {})
    return
  end
  local o_sr, o_sc, o_er, o_ec = open:range()
  local c_sr, c_sc, c_er, c_ec = close:range()
  -- Closing first so the opening positions stay valid.
  vim.api.nvim_buf_set_text(0, c_sr, c_sc, c_er, c_ec, {})
  vim.api.nvim_buf_set_text(0, o_sr, o_sc, o_er, o_ec, {})
end

---Replace the nearest surrounding pair
function M.replace_surround()
  local node, open, close = ts.get_pair_node()
  if not node then
    vim.api.nvim_echo({ { "No surrounding pair found", "WarningMsg" } }, false, {})
    return
  end

  vim.api.nvim_echo({ { "New delimiter character: ", "Question" } }, false, {})
  local char = vim.fn.getcharstr()
  if not char or char == "" or char:byte(1) == 27 then
    return
  end

  local open_str, close_str = resolve_delimiters(char)
  if not open_str then
    return
  end

  local o_sr, o_sc, o_er, o_ec = open:range()
  local c_sr, c_sc, c_er, c_ec = close:range()
  vim.api.nvim_buf_set_text(0, c_sr, c_sc, c_er, c_ec, { close_str })
  vim.api.nvim_buf_set_text(0, o_sr, o_sc, o_er, o_ec, { open_str })
end

return M
