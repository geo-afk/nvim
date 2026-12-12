-- =============================================================================
-- lua/custom/autoclose/rules.lua
-- Smart rules for context verification
-- =============================================================================

local config = require("custom.autoclose.config")
local ts = require("custom.autoclose.ts")

local M = {}

local QUOTES = { ['"'] = true, ["'"] = true, ["`"] = true }

---Is there a closer to the right of the cursor with no opener for it?  Then
---the user is typing the missing opener, and pairing would add a second
---closer.  Quoted text is skipped (escapes only count inside quotes).
---@param after string text from the cursor to the end of the line
---@param open string
---@param close string
---@return boolean
local function unmatched_closer_right(after, open, close)
  local depth = 0
  local quote = nil
  local i = 1
  while i <= #after do
    local ch = after:sub(i, i)
    if quote then
      if ch == "\\" then
        i = i + 1 -- skip the escaped character
      elseif ch == quote then
        quote = nil
      end
    elseif QUOTES[ch] then
      quote = ch
    elseif ch == open then
      depth = depth + 1
    elseif ch == close then
      if depth == 0 then
        return true
      end
      depth = depth - 1
    end
    i = i + 1
  end
  return false
end

---Does the text before the cursor leave a `quote` string open (odd number
---of unescaped quotes)?  Then this quote closes it rather than opening one.
---@param before string text from the line start to the cursor
---@param quote string
---@return boolean
local function inside_open_quote(before, quote)
  local count = 0
  local i = 1
  while i <= #before do
    local ch = before:sub(i, i)
    if ch == "\\" then
      i = i + 1
    elseif ch == quote then
      count = count + 1
    end
    i = i + 1
  end
  return count % 2 == 1
end

---Is `char` listed for the current filetype in filetype_rules[kind]?
---@param kind "no_pair"|"triple"
---@param char string
---@return boolean
function M.ft_rule(kind, char)
  local rules = (config.get("filetype_rules") or {})[kind] or {}
  local fts = rules[char]
  return fts ~= nil and vim.tbl_contains(fts, vim.bo.filetype)
end

---Pairing only applies to file buffers: never to prompts, pickers, the
---explorer (including its edit mode) or terminals.
---@param bufnr? integer
---@return boolean
function M.buffer_enabled(bufnr)
  bufnr = bufnr or 0
  if not config.get("enabled") then
    return false
  end
  local bt = vim.bo[bufnr].buftype
  if bt ~= "" and bt ~= "acwrite" then
    return false
  end
  local ft = vim.bo[bufnr].filetype
  if vim.startswith(ft, "explorer") or vim.startswith(ft, "codeaction") then
    return false
  end
  return not vim.tbl_contains(config.get("disable_filetypes"), ft)
end

---Validate if it is safe to autoclose given the context
---@param open string
---@param close string
---@return boolean
function M.can_close(open, close)
  -- 1. Enabled for this buffer (global toggle, buftype, filetype)
  if not M.buffer_enabled() then
    return false
  end

  -- 2. Per-filetype exclusions
  if M.ft_rule("no_pair", open) then
    return false
  end

  -- 3. Treesitter Context Checking
  local node = ts.get_node()
  local ignored_nodes = config.get("ignored_nodes")
  if ts.in_comment(ignored_nodes, node) then
    return false
  end

  -- Quote triggers inside string contexts should be ignored to prevent nesting quotes
  if open == close then
    local ignored_quote = config.get("ignored_quote_nodes")
    if ts.in_string(ignored_quote, node) then
      return false
    end
  end

  -- 4. Line and Cursor Context Checking
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] -- 0-indexed byte offset
  local prev_char = col > 0 and line:sub(col, col) or ""
  local next_char = line:sub(col + 1, col + 1)

  -- Don't pair if the next character is alphanumeric or an underscore
  -- (e.g. typing '(' inside 'word' -> 'w(ord')
  if next_char:match("[%w_]") then
    return false
  end

  -- Don't pair if we are right after an escape backslash (e.g. typing '(' after '\' -> '\(')
  if prev_char == "\\" then
    return false
  end

  -- For identical pairs (quotes): don't pair if the next char is the same quote
  -- (the caller will handle skip-over separately)
  if open == close and next_char == close then
    return false
  end

  -- Don't pair quotes right after a word character (e.g. it's, don't)
  if open == close and prev_char:match("[%w_]") then
    return false
  end

  -- 5. Balance around the cursor
  if open == close then
    if inside_open_quote(line:sub(1, col), open) then
      return false
    end
  elseif unmatched_closer_right(line:sub(col + 1), open, close) then
    return false
  end

  return true
end

return M
