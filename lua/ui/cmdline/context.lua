-- nvim-cmdline/context.lua
-- Pure helpers shared by ui.lua and completion.lua.
--
-- This module performs no I/O and touches no Neovim state, so every function
-- here is testable without opening a window (see tests/cmdline_spec.lua).
--
-- It exists because ui.lua and completion.lua previously each derived the
-- "word being completed" with DIFFERENT rules, and disagreed:
--
--   input ":!g"   ui.lua fragment = "!g"   completion.lua word = "!g"
--   candidates    "gettext.exe", "git.exe", ...   (no leading "!")
--
-- so fuzzy_score() matched nothing, every candidate scored nil, and the
-- `or 0` fallback silently kept the whole unranked list.  Worse,
-- apply_selection() could not re-attach the "!" and produced ":gettext.exe"
-- instead of ":!gettext.exe".
--
-- Both now call get_context() here, and "!" is part of the boundary class.

local M = {}

-- Characters that terminate the token being completed.  "!" is included so
-- that ":!git" splits into head="!" / fragment="git" rather than one token.
local BOUNDARY = "[%s=,(!]"

-- ---------------------------------------------------------------------------
-- Token boundary
-- ---------------------------------------------------------------------------

---Byte index of the last boundary character in `input`, or 0 if there is none.
---@param input string
---@return integer
function M.find_boundary(input)
  if type(input) ~= "string" then
    return 0
  end
  for i = #input, 1, -1 do
    if input:sub(i, i):match(BOUNDARY) then
      return i
    end
  end
  return 0
end

---Split `input` into the part that stays put and the part being completed.
---
---  "lua vim.ap" -> head="lua ", token="vim.ap", qualifier="vim.", fragment="ap"
---  "!g"         -> head="!",    token="g",      qualifier="",     fragment="g"
---  "set nu"     -> head="set ", token="nu",     qualifier="",     fragment="nu"
---
---@param input string
---@return { head:string, token:string, qualifier:string, fragment:string }
function M.get_context(input)
  input = type(input) == "string" and input or ""
  local boundary = M.find_boundary(input)
  local head = input:sub(1, boundary)
  local token = input:sub(boundary + 1)
  local qualifier, fragment = token:match("^(.*[%.:])([^. :]*)$")

  return {
    head = head,
    token = token,
    qualifier = qualifier or "",
    fragment = fragment or token,
  }
end

---Rebuild the full input line with `selection` substituted for the token.
---@param input     string
---@param selection string
---@return string
function M.apply_selection(input, selection)
  if type(selection) ~= "string" then
    return type(input) == "string" and input or ""
  end
  local ctx = M.get_context(input)

  if selection:sub(1, #ctx.token) == ctx.token then
    return ctx.head .. selection
  end

  if ctx.qualifier ~= "" then
    if selection:sub(1, #ctx.qualifier) == ctx.qualifier then
      return ctx.head .. selection
    end
    return ctx.head .. ctx.qualifier .. selection
  end

  return ctx.head .. selection
end

-- ---------------------------------------------------------------------------
-- Fuzzy scoring (case-insensitive)
-- ---------------------------------------------------------------------------

---Score how well `query` matches `str`.
---Returns nil when `query` is not a subsequence of `str` — callers must treat
---nil as "no match" and drop the candidate, not coerce it to 0.
---@param str   string
---@param query string
---@return integer|nil
function M.fuzzy_score(str, query)
  if not query or query == "" then
    return 1
  end

  local sl = str:lower()
  local ql = query:lower()
  local qi = 1
  local score = 0
  local consecutive = 0
  local last_ci = -2

  for ci = 1, #sl do
    if qi > #ql then
      break
    end
    if sl:sub(ci, ci) == ql:sub(qi, qi) then
      if ci == last_ci + 1 then
        consecutive = consecutive + 1
        score = score + consecutive * 3
      else
        consecutive = 1
        score = score + 1
      end
      if ci == 1 then
        score = score + 8
      end
      if ci > 1 then
        local prev = sl:sub(ci - 1, ci - 1)
        if prev == " " or prev == "_" or prev == "-" or prev == "." then
          score = score + 4
        end
      end
      last_ci = ci
      qi = qi + 1
    end
  end

  if qi > #ql then
    if vim.startswith(sl, ql) then
      score = score + 50
    end
    score = score - math.floor(#str / 8)
    return math.max(1, score)
  end

  return nil
end

---Rank `items` against `query`, dropping non-matches.
---
---The comparator breaks ties deterministically (score, then length, then
---lexical) so the popup does not re-order itself between keystrokes.
---@param items  string[]
---@param query  string
---@return string[]
function M.rank(items, query)
  local scored = {}
  for _, item in ipairs(items) do
    local s = M.fuzzy_score(item, query)
    if s then
      scored[#scored + 1] = { item = item, score = s }
    end
  end

  table.sort(scored, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    if #a.item ~= #b.item then
      return #a.item < #b.item
    end
    return a.item < b.item
  end)

  local out = {}
  for i = 1, #scored do
    out[i] = scored[i].item
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Line editing
--
-- These used to operate on the whole line regardless of where the cursor was:
-- <C-w> always deleted the LAST word on the line and <C-u> always cleared all
-- of it, so editing anywhere but the end silently destroyed the wrong text
-- (F6).  Native cmdline deletes only what is before the cursor.
-- ---------------------------------------------------------------------------

---Delete the word before `col` (a 0-based byte column), as c_CTRL-W does.
---Trailing whitespace before the cursor goes first, then the run of
---non-whitespace before that.
---@param line string
---@param col  integer  0-based byte column of the cursor
---@return string new_line
---@return integer new_col
function M.delete_word_before(line, col)
  if type(line) ~= "string" then
    return "", 0
  end
  col = math.max(0, math.min(type(col) == "number" and col or #line, #line))

  local before, after = line:sub(1, col), line:sub(col + 1)
  -- Strip trailing whitespace, then one word.
  local stripped = before:gsub("%s+$", "")
  stripped = stripped:gsub("[^%s]+$", "")

  return stripped .. after, #stripped
end

---Delete everything before `col`, as c_CTRL-U does.
---@param line string
---@param col  integer  0-based byte column of the cursor
---@return string new_line
---@return integer new_col
function M.delete_before(line, col)
  if type(line) ~= "string" then
    return "", 0
  end
  col = math.max(0, math.min(type(col) == "number" and col or #line, #line))
  return line:sub(col + 1), 0
end

-- ---------------------------------------------------------------------------
-- Expensive completion gating
-- ---------------------------------------------------------------------------

-- Shell-command completion walks every directory on $PATH.  Measured on
-- Neovim 0.12.6 with a 71-entry PATH, under `nvim --clean -u NONE`:
--
--   getcompletion("!",         "cmdline")  ->  6911 items,  691 ms
--   getcompletion("terminal ", "cmdline")  ->  6911 items,  592 ms
--   getcompletion("!g",        "cmdline")  ->   155 items,   31 ms
--   getcompletion("!gi",       "cmdline")  ->    14 items,   16 ms
--
-- getcompletion() is synchronous, so on the keystroke path this blocks the UI
-- for the better part of a second.  getcmdcompltype() cannot be used to detect
-- it: the real cmdline is never active here, so it returns "".  We therefore
-- match the input prefix and require a minimum fragment length instead.
local EXPENSIVE = {
  { pattern = "^%s*!", min_fragment = 2 }, -- :!cmd
  { pattern = "^%s*te%a*%s", min_fragment = 2 }, -- :terminal cmd
}

---True when completing `input` would be too slow to do on a keystroke.
---Explicit requests (<Tab>, <C-d>) should bypass this and accept the cost.
---@param input string
---@return boolean
function M.is_expensive(input)
  if type(input) ~= "string" then
    return false
  end
  for _, rule in ipairs(EXPENSIVE) do
    if input:match(rule.pattern) then
      return #M.get_context(input).fragment < rule.min_fragment
    end
  end
  return false
end

return M
