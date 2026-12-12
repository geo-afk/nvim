-- =============================================================================
-- lua/custom/autoclose/handlers.lua
-- Keyboard handlers for backspace, carriage return, and skip-over
-- =============================================================================

local config = require("custom.autoclose.config")

local M = {}

-- <C-g>U keeps the cursor move inside the current undo step, so an inserted
-- pair stays one change: `u` removes all of it and `.` repeats all of it.
-- (A plain <Left>/<Right> in Insert mode starts a new undo step.)
M.LEFT = "<C-g>U<Left>"
M.RIGHT = "<C-g>U<Right>"

---Check if autoclose is active for the current buffer
---@return boolean
local function is_active()
  return require("custom.autoclose.rules").buffer_enabled()
end

---Smart backspace handler to delete matching pairs
---@return string
function M.handle_backspace()
  if not is_active() then
    return "<BS>"
  end

  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] -- 0-indexed byte offset
  local char_before = col > 0 and line:sub(col, col) or ""
  local char_after = line:sub(col + 1, col + 1)

  local pairs_map = config.get("pairs")
  if pairs_map[char_before] == char_after then
    return "<BS><Del>"
  end

  return "<BS>"
end

local OPEN_ABOVE = "<CR><Cmd>lua require('custom.autoclose.handlers').open_line_above(true)<CR>"
-- Blocks whose content is not indented (triple quotes, Markdown fences).
local OPEN_BLOCK = "<CR><Cmd>lua require('custom.autoclose.handlers').open_line_above(false)<CR>"

---After <CR> between a pair the cursor is on the closer's line; insert an
---indented line above it and put the cursor there (without leaving Insert).
---@param indent boolean indent the new line one level
function M.open_line_above(indent)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  -- Indent relative to the opener's line; indentexpr may have mis-indented
  -- the closer, so align it with the opener too.
  local opener_line = vim.api.nvim_buf_get_lines(0, row - 2, row - 1, false)[1] or ""
  local closer_line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1] or ""
  local base = opener_line:match("^%s*")
  local unit = not indent and "" or (vim.bo.expandtab and (" "):rep(vim.fn.shiftwidth()) or "\t")
  local closer = base .. closer_line:gsub("^%s*", "")
  vim.api.nvim_buf_set_lines(0, row - 1, row, false, { base .. unit, closer })
  vim.api.nvim_win_set_cursor(0, { row, #base + #unit })
end

---Smart carriage return expansion for open pairs (e.g. { | } or [ | ])
---@return string
function M.handle_cr()
  if not is_active() then
    return "<CR>"
  end

  -- Avoid carriage return interference when completion popup is active
  local ok_blink, blink = pcall(require, "blink.cmp")
  if ok_blink and blink.is_visible() then
    return "<CR>"
  end

  if vim.fn.pumvisible() ~= 0 then
    return "<CR>"
  end

  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2]
  local char_before = col > 0 and line:sub(col, col) or ""
  local char_after = line:sub(col + 1, col + 1)

  local cr_pairs = {
    ["{"] = "}",
    ["["] = "]",
    ["("] = ")",
  }

  -- Expand to three lines with the cursor on the indented middle one.
  -- <Esc>O and <C-o>O both fire InsertLeave (ending LuaSnip sessions and
  -- running every InsertLeave hook); a <Cmd> call never leaves Insert mode.
  if cr_pairs[char_before] == char_after then
    return OPEN_ABOVE
  end

  -- Triple quotes / fences: """|""" → block (content not indented)
  local before3 = col >= 3 and line:sub(col - 2, col) or ""
  local after3 = line:sub(col + 1, col + 3)
  if #before3 == 3 and before3 == after3 and before3:match('^(["\'`])%1%1$') then
    return OPEN_BLOCK
  end

  -- Tag expansion: <tag>|</tag>
  if char_before == ">" and char_after == "<" then
    local prev_text = line:sub(1, col)
    local next_text = line:sub(col + 1)
    if prev_text:match("<(%w+)>$") and next_text:match("^</%w+>") then
      return OPEN_ABOVE
    end
  end

  return "<CR>"
end

-- Fast wrap grows over member access / calls / indexing that start at the
-- same position, but stops before an operator expression: `foo.bar(1) + 2`
-- wraps `foo.bar(1)`, not the whole sum.
local STOP_AT = {}
for _, t in ipairs({
  "binary_expression",
  "binary_operator",
  "boolean_operator",
  "comparison_operator",
  "ternary_expression",
  "conditional_expression",
  "assignment",
  "assignment_expression",
  "assignment_statement",
  "expression_list",
  "variable_list",
  "concatenated_string",
}) do
  STOP_AT[t] = true
end

---Fast wrap (Insert mode): move the closer right after the cursor past the
---next expression.  `(|)foo.bar(x)` → `(|foo.bar(x))`.  Uses the largest
---treesitter node starting there on the same line; without a parser, the
---next run of non-blank characters.
function M.fast_wrap()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  row = row - 1
  local line = vim.api.nvim_get_current_line()
  local closer = line:sub(col + 1, col + 1)
  if not config.get("closers")[closer] then
    return
  end

  local start = col + 1 -- 0-based column of the text after the closer
  if start >= #line then
    return
  end
  local stop -- 0-based exclusive end of the text to wrap
  local ok, node = pcall(vim.treesitter.get_node, { pos = { row, start } })
  if ok and node then
    local nr, nc = node:start()
    if nr == row and nc == start then
      while true do
        local parent = node:parent()
        if not parent then
          break
        end
        local pr, pc = parent:start()
        local per = parent:end_()
        if pr ~= row or pc ~= start or per ~= row or STOP_AT[parent:type()] then
          break
        end
        node = parent
      end
      local er, ec = node:end_()
      if er == row then
        stop = ec
      end
    end
  end
  if not stop then
    local _, e = line:find("^%S+", start + 1)
    stop = e
  end
  if not stop or stop <= start then
    return
  end

  local new = line:sub(1, col) .. line:sub(start + 1, stop) .. closer .. line:sub(stop + 1)
  vim.api.nvim_buf_set_lines(0, row, row + 1, false, { new })
  vim.api.nvim_win_set_cursor(0, { row + 1, col })
end

---Smart skip-over handler for closing delimiters (non-quote)
---@param char string The typed character
---@return string
function M.handle_close(char)
  if not is_active() then
    return char
  end

  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2]
  local next_char = line:sub(col + 1, col + 1)

  if char == next_char then
    return M.RIGHT
  end

  return char
end

---Smart handler for quote characters (where open == close)
---Determines whether to: skip over existing closer, insert a pair, or insert raw
---@param char string The quote character
---@param can_pair boolean Whether rules.can_close approved pairing
---@return string
function M.handle_quote(char, can_pair)
  if not is_active() then
    return char
  end

  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2]
  local next_char = line:sub(col + 1, col + 1)

  -- Priority 0: third quote of a triple-quote block (""" / ```), when the
  -- filetype uses them and the two quotes before were not escaped.
  if
    require("custom.autoclose.rules").ft_rule("triple", char)
    and col >= 2
    and line:sub(col - 1, col) == char .. char
    and (col < 3 or line:sub(col - 2, col - 2) ~= "\\")
    and next_char ~= char
  then
    return char .. char:rep(3) .. M.LEFT:rep(3)
  end

  -- Priority 1: Skip over existing closing quote
  if next_char == char then
    return M.RIGHT
  end

  -- Priority 2: Insert a pair if rules approved
  if can_pair then
    return char .. char .. M.LEFT
  end

  -- Priority 3: Insert raw character
  return char
end

return M
