--- forensics/decisions.lua
--- How many decision points a file holds, counted from text — no AST, no
--- parser, just the keyword heuristic most editor linters use. One per
--- branch (if, loop, case label, catch, ternary, short-circuit operator),
--- every point weighted equally regardless of nesting.
---
--- `forensics` weighs a file's hotspot score by this count, so the tangled
--- code that also changes often ranks first. Strings and comments must be
--- blanked before the scan (`utils.code_text.clean_lines`), or `if` inside
--- a comment or an embedded snippet reads as a real branch.
local M = {}

local word = require("ported.utils.code_text").word_pattern

--- How many times `pattern` matches `s`. A pattern may come as
--- `{ needle, pattern }`: the plain-text needle is looked for first, and a
--- line without it is never scanned — most lines hold none of the keywords,
--- and a frontier pattern costs a scan of the whole line to say so.
local function count(s, pattern)
  if type(pattern) == "table" then
    if not s:find(pattern[1], 1, true) then return 0 end
    pattern = pattern[2]
  end
  local n = 0
  for _ in s:gmatch(pattern) do n = n + 1 end
  return n
end

--- A whole-word pattern with its needle, for `count`.
local function keyword(w)
  return { w, word(w) }
end

--- Decision points spelled as one keyword each. code_text.word_pattern
--- wraps each in frontier anchors that only match whole words — `_` counts
--- as a word character, so `if` in `iforward` or `for` in `config_for`
--- never fires. A bare `else` is not here: it is the other side of a branch
--- already counted.
local BRANCH_WORDS = {
  keyword("if"), keyword("elif"), keyword("elseif"), keyword("elsif"),
  keyword("for"), keyword("while"), keyword("case"), keyword("when"),
  keyword("catch"), keyword("except"), keyword("rescue"),
}

--- Short-circuit operators: each one is a branch.
local BOOLEAN_PATTERNS = {
  keyword("and"), { "&&", "&&" },
  keyword("or"), { "||", "||" },
  { "??", "%?%?" },
}

--- A ternary's `?`: with space on both sides (or the line's start before
--- it, for a ternary split over lines). That leaves out `a?.b`, `x ?? y`,
--- Rust's `call()?` and TypeScript's `b?: T`.
--- @param line string
--- @return integer
local function ternaries(line)
  if not line:find("?", 1, true) then return 0 end
  return count(" " .. line, "%s%?%s")
end

--- Branches only one language spells: a Rust match arm (`=>`, the `_`
--- catch-all excepted, as `default:` is for `case`), a Lua `repeat`.
--- @param line string
--- @param ft string|nil
--- @return integer
local function language_branches(line, ft)
  if ft == "rust" then
    return count(line, { "=>", "=>" }) - count(line, { "=>", "%f[%w_]_%s*=>" })
  elseif ft == "lua" then
    return line:match("^%s*repeat%f[^%w_]") and 1 or 0
  end
  return 0
end

--- Count decision points in `text`. Strings and comments are expected to be
--- blanked already (`utils.code_text.clean_lines`).
--- @param text string
--- @param ft? string  for the branches only one language spells
--- @return number
function M.count(text, ft)
  local n = 0
  for _, pattern in ipairs(BRANCH_WORDS) do n = n + count(text, pattern) end
  for _, pattern in ipairs(BOOLEAN_PATTERNS) do n = n + count(text, pattern) end
  if text:find("?", 1, true) or ft == "rust" or ft == "lua" then
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
      n = n + ternaries(line) + language_branches(line, ft)
    end
  end
  return n
end

return M
