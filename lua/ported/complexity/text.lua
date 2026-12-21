--- complexity/text.lua
--- Pure lexical helper shared by the parser and formula: neutralise the
--- interior of string literals before any keyword-pattern scan runs.
--- Without this, a decision-point count or a keyword block-end search
--- cannot tell `if` the real keyword from `"if"` the four characters
--- sitting inside a string of embedded shell/Python/JSON/prose text — and
--- `end`-less prose inside a string can push a keyword block scanner's
--- depth counter positive for the rest of the file, merging every
--- following function into one enormous false span.
local M = {}

--- Blank the interior of every '...'/"..." literal on `line`, keeping the
--- quotes and any non-string text exactly where they were. Handles
--- backslash-escaped quotes via Lua's standard balanced-string pattern, so
--- an escaped quote inside the literal never reads as its closing
--- delimiter. Language-agnostic — like formula.tokenize, any quote is
--- treated as a string start, since this module carries no per-language
--- grammar.
--- @param line string
--- @return string
function M.mask_strings(line)
  local out = {}
  local i, len = 1, #line
  while i <= len do
    local c = line:sub(i, i)
    if c == '"' or c == "'" then
      local quote = c
      out[#out + 1] = quote
      i = i + 1
      -- Lua patterns support neither alternation nor group repetition, so a
      -- balanced-quote *pattern* (the usual regex trick) isn't expressible
      -- here — this loop is the manual equivalent, one character at a time.
      while i <= len and line:sub(i, i) ~= quote do
        if line:sub(i, i) == "\\" and i < len then
          out[#out + 1] = "x"
          out[#out + 1] = "x"
          i = i + 2
        else
          out[#out + 1] = "x"
          i = i + 1
        end
      end
      if i <= len then -- closing quote found; an unterminated literal just ends here
        out[#out + 1] = quote
        i = i + 1
      end
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  return table.concat(out)
end

--- Wrap `word` (a literal pattern fragment — escape any magic characters
--- before calling, same as any other Lua pattern) in frontier anchors that
--- treat `_` as a word character. Lua's built-in `%w` class is alnum-only,
--- so the bare idiom `%f[%w]word%f[%W]` reads the `for` inside identifiers
--- like `config_for` as the real keyword: `_` counts as "not a word
--- character", so the frontier opens right there.
--- @param word string
--- @return string
function M.word_pattern(word)
  return "%f[%w_]" .. word .. "%f[^%w_]"
end

--- Apply mask_strings across a whole buffer, preserving line count and order.
--- @param lines string[]
--- @return string[]
function M.mask_lines(lines)
  local result = {}
  for i, line in ipairs(lines) do
    result[i] = M.mask_strings(line)
  end
  return result
end

--- What each filetype's comments and multi-line literals look like, for the
--- languages complexity.parsers knows how to scan. `line` lists line-comment
--- markers; `block` is a `/* */`-style pair; `long_bracket` is Lua's
--- `[[ ]]` / `[==[ ]==]` (and `--` in front of one makes it a comment);
--- `triple` is Python/Kotlin `"""`/`'''`; `backtick` is a JS template or a Go
--- raw string. Without these a comment or docstring that runs over several
--- lines read as code from its second line on: a C function whose only
--- content was `/* if for && */` scored CC 6 and O(n).
local C_LIKE = { line = { "//" }, block = { "/*", "*/" } }
local JS_LIKE = { line = { "//" }, block = { "/*", "*/" }, backtick = true }
local SYNTAX = {
  lua = { line = { "--" }, long_bracket = true },
  python = { line = { "#" }, triple = true },
  ruby = { line = { "#" } },
  php = { line = { "#", "//" }, block = { "/*", "*/" } },
  go = JS_LIKE,
  kotlin = { line = { "//" }, block = { "/*", "*/" }, triple = true },
  rust = C_LIKE, java = C_LIKE, c = C_LIKE, cpp = C_LIKE, cs = C_LIKE,
}
for _, ft in ipairs({ "javascript", "javascriptreact", "typescript", "typescriptreact",
  "js", "jsx", "mjs", "cjs", "ts", "tsx" }) do
  SYNTAX[ft] = JS_LIKE
end

--- The first line-comment marker of a filetype (`--`, `#`, `//`).
--- @param ft string
--- @return string|nil
function M.line_comment_prefix(ft)
  local syntax = SYNTAX[ft]
  return syntax and syntax.line[1] or nil
end

--- Cut `line` at the first *unmasked* occurrence of `prefix`. Call only on
--- an already-mask_strings'd line — a prefix that only appears inside a
--- (now-neutralised) string literal must not be read as a real comment.
--- A nil/absent `prefix` (unknown filetype) is a no-op.
--- @param line string
--- @param prefix string|nil
--- @return string
function M.strip_line_comment(line, prefix)
  if not prefix then return line end
  local at = line:find(prefix, 1, true)
  if not at then return line end
  return line:sub(1, at - 1)
end

--- Characters that can begin a string or a comment in any known syntax; the
--- scanner copies every run of anything else in one piece.
local INTERESTING = "[\"'`/#%-%[]"

--- What starts at `i` on `line`, for one syntax: nil when it is plain text,
--- else the kind, the opener's length, and the closer to look for.
--- @return string|nil kind  "line" | "block" | "string" | "quote"
--- @return integer|nil length
--- @return string|nil closer
local function opener_at(line, i, syntax)
  local c = line:sub(i, i)
  if syntax.long_bracket then
    local eqs = line:match("^%-%-%[(=*)%[", i)
    if eqs then return "block", #eqs + 4, "]" .. eqs .. "]" end
    eqs = line:match("^%[(=*)%[", i)
    if eqs then return "string", #eqs + 2, "]" .. eqs .. "]" end
  end
  if syntax.block and line:sub(i, i + #syntax.block[1] - 1) == syntax.block[1] then
    return "block", #syntax.block[1], syntax.block[2]
  end
  for _, marker in ipairs(syntax.line) do
    if line:sub(i, i + #marker - 1) == marker then return "line", #marker end
  end
  if syntax.triple then
    local triple = line:sub(i, i + 2)
    if triple == '"""' or triple == "'''" then return "string", 3, triple end
  end
  if c == "`" and syntax.backtick then return "string", 1, "`" end
  if c == '"' or c == "'" then return "quote", 1, c end
  return nil
end

--- Find `closer` on `line` from `i`, stepping over backslash escapes inside
--- strings (Lua's long brackets have none: `[[a\]]` ends at its `]]`). Returns the index just past it, or nil.
local function close_at(line, i, closer, escapes)
  if not escapes then
    local _, last = line:find(closer, i, true)
    return last and last + 1 or nil
  end
  local len = #line
  while i <= len do
    if line:sub(i, i) == "\\" then
      i = i + 2
    elseif line:sub(i, i + #closer - 1) == closer then
      return i + #closer
    else
      i = i + 1
    end
  end
  return nil
end

--- Clean one line, given what was still open when it began.
--- @return string cleaned, table|nil open  what is still open at its end
local function clean_line(line, syntax, open)
  local out, i, len = {}, 1, #line
  if open then
    local after = close_at(line, 1, open.closer, open.kind == "string" and open.closer:sub(1, 1) ~= "]")
    if not after then return (" "):rep(len), open end
    out[1] = (" "):rep(after - 1)
    i = after
  end
  while i <= len do
    local next_at = line:find(INTERESTING, i)
    if not next_at then
      out[#out + 1] = line:sub(i)
      break
    end
    out[#out + 1] = line:sub(i, next_at - 1)
    i = next_at
    local kind, length, closer = opener_at(line, i, syntax)
    if not kind or not length then
      out[#out + 1] = line:sub(i, i)
      i = i + 1
    elseif kind == "line" then
      break
    else
      closer = closer or ""
      local body = i + length
      local after = close_at(line, body, closer, kind ~= "block" and closer:sub(1, 1) ~= "]")
      local stop = after or (len + 1)
      if kind == "block" then
        out[#out + 1] = (" "):rep(stop - i)
      else
        local delimiter_end = after and #closer or 0
        out[#out + 1] = line:sub(i, body - 1)
        out[#out + 1] = ("x"):rep(stop - body - delimiter_end)
        if after then out[#out + 1] = closer end
      end
      if not after and kind ~= "quote" then
        return table.concat(out), { kind = kind == "block" and "block" or "string", closer = closer }
      end
      i = stop
    end
  end
  return table.concat(out), nil
end

--- Blank every string interior and comment of a buffer, for one filetype:
--- the single call site every keyword-pattern scanner reads through, so
--- prose in a comment, a docstring or embedded source in a literal is never
--- read as a decision point or a block-opening keyword.
---
--- Line count and line order are kept. A comment or literal that fits on
--- one line keeps its length: comments become spaces, literal interiors
--- `x`s between their delimiters. A line wholly inside a multi-line one is
--- all spaces — no text, so it can never read as a dedent — and the part of
--- a closing line up to its closer is spaces too. An unknown filetype gets
--- string masking alone.
--- @param lines string[]
--- @param ft string|nil
--- @return string[]
function M.clean_lines(lines, ft)
  local syntax = ft and SYNTAX[ft]
  if not syntax then return M.mask_lines(lines) end
  local result, open = {}, nil
  for i, line in ipairs(lines) do
    result[i], open = clean_line(line, syntax, open)
  end
  return result
end

return M
