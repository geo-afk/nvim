--- complexity/parsers.lua
--- Pure functions: buffer lines -> {name, lnum, end_lnum}[] function spans.
--- Detection is regex-based on purpose — a simple, best-effort heuristic
--- (like dep_size's parsers), not a full per-language grammar. It can miss
--- multi-line signatures or unusual styles; it will not crash on them.
local M = {}

local text = require("ported.complexity.text")

-- ---------------------------------------------------------------------------
-- Block-end finders (pure)
-- ---------------------------------------------------------------------------

--- Find the line where a brace-delimited block opened on `start_lnum`
--- closes, by counting `{`/`}` from `start_lnum` onward. Ignores braces
--- inside strings/comments — a deliberate simplification.
--- @param lines string[]
--- @param start_lnum number
--- @return number
function M.find_brace_block_end(lines, start_lnum)
  local depth, seen_open = 0, false
  for lnum = start_lnum, #lines do
    for ch in lines[lnum]:gmatch("[{}]") do
      if ch == "{" then
        depth = depth + 1
        seen_open = true
      else
        depth = depth - 1
      end
    end
    if seen_open and depth <= 0 then return lnum end
  end
  return #lines
end

--- Find the line where an indentation-delimited block (Python) ends: the
--- last line whose indentation is greater than the header line's.
--- @param lines string[]
--- @param start_lnum number
--- @return number
function M.find_indent_block_end(lines, start_lnum)
  local base_indent = #(lines[start_lnum]:match("^(%s*)"))
  local last = start_lnum
  for lnum = start_lnum + 1, #lines do
    local line = lines[lnum]
    if line:match("%S") then
      local indent = #(line:match("^(%s*)"))
      if indent <= base_indent then break end
      last = lnum
    end
  end
  return last
end

--- Find the line where a keyword-delimited block (Lua-style
--- `function ... end`) closes, by counting block-opening keywords against
--- `end` from `start_lnum` onward. `do` is deliberately excluded from
--- `openers` — in `for x in t do` / `while x do` it is syntax glue for the
--- already-counted `for`/`while`, not a second block needing its own `end`.
--- @param lines string[]
--- @param start_lnum number
--- @param openers string[]
--- @return number
function M.find_keyword_block_end(lines, start_lnum, openers)
  local depth, seen_open = 0, false
  for lnum = start_lnum, #lines do
    local line = lines[lnum]
    for _, keyword in ipairs(openers) do
      for _ in line:gmatch(text.word_pattern(keyword)) do
        depth = depth + 1
        seen_open = true
      end
    end
    for _ in line:gmatch(text.word_pattern("end")) do
      depth = depth - 1
    end
    if seen_open and depth <= 0 then return lnum end
  end
  return #lines
end

-- ---------------------------------------------------------------------------
-- Per-language function-start patterns
-- ---------------------------------------------------------------------------

local LUA_OPENERS = { "function", "if", "for", "while" }

--- Given patterns anchored with a leading `^%s*`, generate additional
--- variants that also match a leading `export` / `export default` — very
--- common at JS/TS module top level and otherwise invisible to every
--- pattern below (they all expect the declaration keyword first). Accepts
--- both bare-string patterns and `{pattern, block}` override entries (see
--- arrow_variants below), carrying `block` through to the generated
--- variants rather than silently dropping it.
--- @param patterns (string|{pattern:string, block:string})[]
--- @return (string|{pattern:string, block:string})[]
local function with_export_variants(patterns)
  local result = {}
  for _, p in ipairs(patterns) do
    result[#result + 1] = p
    local text, block
    if type(p) == "table" then
      text, block = p.pattern, p.block
    else
      text = p
    end
    local rest = text:match("^%^%%s%*(.*)$")
    if rest then
      local function variant(pattern_text)
        return block and { pattern = pattern_text, block = block } or pattern_text
      end
      result[#result + 1] = variant("^%s*export%s+" .. rest)
      result[#result + 1] = variant("^%s*export%s+default%s+" .. rest)
    end
  end
  return result
end

-- Reserved words that would otherwise fall through to the generic
-- method-shorthand fallback pattern (`NAME(...) {`) and get misread as a
-- function named "if"/"for"/etc. Only keywords that actually share that
-- `word (...) {` shape need listing — `else`/`do`/`try`/`finally` have no
-- parens at all and are structurally excluded already.
local JS_REJECT_NAMES = {
  ["if"] = true, ["for"] = true, ["while"] = true, ["switch"] = true,
  ["catch"] = true, ["function"] = true, ["else"] = true, ["do"] = true,
  ["try"] = true, ["finally"] = true, ["with"] = true, ["return"] = true,
}

--- An arrow's body is a `{ ... }` block on the *same* line as often as it is
--- a bare expression (`=> x * 2;`, no braces at all). The default "brace"
--- block-end strategy is only correct for the first shape — pointed at the
--- second, it finds no brace to close on this line and keeps walking
--- forward for the next unrelated `{`/`}` pair anywhere later in the file,
--- wildly inflating (or misplacing) the span. So every arrow "head" below
--- becomes two pattern entries: block-bodied (requires a trailing `{`, kept
--- on the default brace strategy) tried first, and expression-bodied
--- (`block = "line"`, its own declaration line is the whole span) as the
--- fallback once the trailing-`{` form fails to match.
--- @param head string  pattern text up to and including `=>`
--- @return (string|{pattern:string, block:string})[]
local function arrow_variants(head)
  return { head .. "%s*{%s*$", { pattern = head, block = "line" } }
end

local JS_ARROW_HEADS = {
  -- const/let/var = (async) (params) =>
  "^%s*const%s+([%w_$]+)%s*=%s*async%s*%([^)]*%)%s*=>",
  "^%s*let%s+([%w_$]+)%s*=%s*async%s*%([^)]*%)%s*=>",
  "^%s*var%s+([%w_$]+)%s*=%s*async%s*%([^)]*%)%s*=>",
  -- const/let/var = (async) singleArg =>  (unparenthesized single arg)
  "^%s*const%s+([%w_$]+)%s*=%s*async%s+[%w_$]+%s*=>",
  "^%s*let%s+([%w_$]+)%s*=%s*async%s+[%w_$]+%s*=>",
  "^%s*var%s+([%w_$]+)%s*=%s*async%s+[%w_$]+%s*=>",
  "^%s*const%s+([%w_$]+)%s*=%s*%([^)]*%)%s*=>",
  "^%s*let%s+([%w_$]+)%s*=%s*%([^)]*%)%s*=>",
  "^%s*var%s+([%w_$]+)%s*=%s*%([^)]*%)%s*=>",
  "^%s*const%s+([%w_$]+)%s*=%s*[%w_$]+%s*=>",
  "^%s*let%s+([%w_$]+)%s*=%s*[%w_$]+%s*=>",
  "^%s*var%s+([%w_$]+)%s*=%s*[%w_$]+%s*=>",

  -- object property / class field arrow — no declarator keyword at all.
  -- Both the colon (`name: ... =>`) and bare-assignment (`name = ... =>`)
  -- forms, each in (async ×) (parenthesized × unparenthesized-single-arg).
  -- The `=` form's captured name allows dots (`this.handleClick = ... =>`,
  -- the standard class-constructor method-binding idiom) — the `:` form
  -- doesn't, since an object/class-field key is never a dotted path.
  "^%s*([%w_$]+)%s*:%s*async%s*%([^)]*%)%s*=>",
  "^%s*([%w_$]+)%s*:%s*async%s+[%w_$]+%s*=>",
  "^%s*([%w_$]+)%s*:%s*%([^)]*%)%s*=>",
  "^%s*([%w_$]+)%s*:%s*[%w_$]+%s*=>",
  "^%s*([%w_$.]+)%s*=%s*async%s*%([^)]*%)%s*=>",
  "^%s*([%w_$.]+)%s*=%s*async%s+[%w_$]+%s*=>",
  "^%s*([%w_$.]+)%s*=%s*%([^)]*%)%s*=>",
  "^%s*([%w_$.]+)%s*=%s*[%w_$]+%s*=>",
}

local JS_ARROW_PATTERNS = {}
for _, head in ipairs(JS_ARROW_HEADS) do
  local block_bodied, expression_bodied = unpack(arrow_variants(head))
  JS_ARROW_PATTERNS[#JS_ARROW_PATTERNS + 1] = block_bodied
  JS_ARROW_PATTERNS[#JS_ARROW_PATTERNS + 1] = expression_bodied
end

-- Built via explicit appends, not a `{ a, unpack(b), c }` table literal:
-- unpack() only expands to every value in the *last* constructor slot, so
-- splicing JS_ARROW_PATTERNS in the middle of one would silently keep just
-- its first entry and drop the rest.
local JS_BASE_PATTERNS = {
  -- function declarations, incl. generators
  "^%s*async%s+function%*%s*([%w_$]+)%s*%(",
  "^%s*async%s+function%s+([%w_$]+)%s*%(",
  "^%s*function%*%s*([%w_$]+)%s*%(",
  "^%s*function%s+([%w_$]+)%s*%(",

  -- const/let/var = function(...)
  "^%s*const%s+([%w_$]+)%s*=%s*function%s*%(",
  "^%s*let%s+([%w_$]+)%s*=%s*function%s*%(",
  "^%s*var%s+([%w_$]+)%s*=%s*function%s*%(",

  -- class / object method shorthand, incl. getters/setters/generators.
  -- Ordered last (before the arrow patterns get appended below, then kept
  -- that way) and guarded by JS_REJECT_NAMES since this is the most
  -- permissive shape (`NAME(...) {`) and would otherwise catch `if (x) {`
  -- and friends.
  "^%s*get%s+([%w_$]+)%s*%(.-%)%s*{%s*$",
  "^%s*set%s+([%w_$]+)%s*%(.-%)%s*{%s*$",
  "^%s*async%s+([%w_$]+)%s*%(.-%)%s*{%s*$",
  "^%s*%*%s*([%w_$]+)%s*%(.-%)%s*{%s*$",
  "^%s*([%w_$]+)%s*%(.-%)%s*{%s*$",
}
for _, p in ipairs(JS_ARROW_PATTERNS) do
  JS_BASE_PATTERNS[#JS_BASE_PATTERNS + 1] = p
end

-- Trailing modifier words a definition may carry between its parameter
-- list and its opening brace: `const`, `override`, `noexcept`, C++11
-- trailing return types (`-> int`), Java `throws X, Y` clauses. None of
-- the original single-line patterns tolerated any of these — a bare
-- `const` (or any word at all) after the parens broke the match outright.
local TRAILING_MODIFIERS = "[%w_%s,%-%>]-"

local C_PATTERNS = {
  "^%s*[%w_][%w_%s%*]-%s+([%w_]+)%s*%([^;{]*%)" .. TRAILING_MODIFIERS .. "{%s*$",
  -- pointer glued directly to the name (`int *add(...)`, no space before
  -- the name) — the pattern above requires a `%s+` gap and never matches
  -- this style at all.
  "^%s*[%w_][%w_%s%*]-%*%s*([%w_]+)%s*%([^;{]*%)" .. TRAILING_MODIFIERS .. "{%s*$",
}

local CPP_PATTERNS = (function()
  local result = {}
  for _, p in ipairs(C_PATTERNS) do result[#result + 1] = p end
  -- out-of-class qualified definitions (`ReturnType Class::method(...) {`)
  -- — extremely common C++ style that C_PATTERNS structurally can't match:
  -- `::` never has whitespace around it, so the `%s+` gap the base
  -- patterns rely on to find the name never appears here.
  result[#result + 1] = "^%s*[%w_][%w_%s%*]-%s+[%w_]+::([%w_]+)%s*%([^;{]*%)" .. TRAILING_MODIFIERS .. "{%s*$"
  -- block-bodied lambda assigned via `auto`, incl. trailing specifiers
  -- (`mutable`, `noexcept`) and a C++11 trailing return type (`-> int`).
  -- Harmless no-op in plain C, which is why these stay cpp-only rather
  -- than joining C_PATTERNS: C has no `[...]` lambda syntax to match.
  result[#result + 1] = "^%s*auto%s+([%w_]+)%s*=%s*%[.-%]%s*%(.-%)" .. TRAILING_MODIFIERS .. "{%s*$"
  -- out-of-class constructor / destructor: no return type at all, so even
  -- the qualified-member pattern above (which still expects one) can't
  -- match. `%1` is a backreference to the first capture, requiring the
  -- class name to repeat — exactly what distinguishes `Widget::Widget(`
  -- from an ordinary qualified call.
  result[#result + 1] = "^%s*([%w_]+)::%1%s*%(.-%)" .. TRAILING_MODIFIERS .. "{%s*$"
  result[#result + 1] = "^%s*([%w_]+)::~%1%s*%(.-%)" .. TRAILING_MODIFIERS .. "{%s*$"
  return result
end)()

-- `.` for qualified types (`java.util.List`), `%[%]` for array types
-- (`String[]`) — both were previously missing entirely: a plain
-- `String[] getNames() {` couldn't match at all since `]` had no way to
-- appear anywhere in the old character class. `%s` is included (unlike
-- the original class) so a multi-word modifier/type prefix like
-- `public int` can actually be spanned — see the leading-char + lazy-`-`
-- + mandatory-`%s+` structure below, the same shape C_PATTERNS already
-- uses successfully for `static inline int`-style prefixes.
local JAVA_TYPE_CLASS = "[%w_.<>%[%],%s]"

local CSHARP_TYPE_CLASS = "[%w_.<>%[%],%?%s]"

local CSHARP_PATTERNS = {
  "^%s*[%w_]" .. CSHARP_TYPE_CLASS .. "-%s+([%w_]+)%s*%([^%)]*%)" .. TRAILING_MODIFIERS .. "{%s*$",
  -- expression-bodied member (C# 6+): `int Add(a, b) => a + b;` has no
  -- block at all — `block = "line"` tells the dispatcher its span is just
  -- its own line, not "walk forward counting braces" (which would sprawl
  -- into whatever unrelated brace-delimited code follows it).
  { pattern = "^%s*[%w_]" .. CSHARP_TYPE_CLASS .. "-%s+([%w_]+)%s*%([^%)]*%)%s*=>", block = "line" },
  -- lambda assigned to a variable, block-bodied (checked first — see below)
  -- then expression-bodied (checked only once the block-bodied form fails,
  -- since a bare `=>` prefix-matches either).
  "^%s*[%w_]" .. CSHARP_TYPE_CLASS .. "-%s+([%w_]+)%s*=%s*%([^%)]*%)%s*=>%s*{%s*$",
  "^%s*[%w_]" .. CSHARP_TYPE_CLASS .. "-%s+([%w_]+)%s*=%s*[%w_]+%s*=>%s*{%s*$",
  { pattern = "^%s*[%w_]" .. CSHARP_TYPE_CLASS .. "-%s+([%w_]+)%s*=%s*%([^%)]*%)%s*=>", block = "line" },
  { pattern = "^%s*[%w_]" .. CSHARP_TYPE_CLASS .. "-%s+([%w_]+)%s*=%s*[%w_]+%s*=>", block = "line" },
}

local CONFIGS = {
  lua = {
    block = "keyword",
    openers = LUA_OPENERS,
    patterns = {
      "^%s*local%s+function%s+([%w_.:]+)%s*%(",
      "^%s*function%s+([%w_.:]+)%s*%(",
      -- anonymous function assigned to a variable / table field
      "^%s*local%s+([%w_.:]+)%s*=%s*function%s*%(",
      "^%s*([%w_.:]+)%s*=%s*function%s*%(",
    },
  },
  python = {
    block = "indent",
    patterns = {
      "^%s*async%s+def%s+([%w_]+)%s*%(",
      "^%s*def%s+([%w_]+)%s*%(",
      -- `name = lambda args: expr` — a lambda's "block" is just its own
      -- line; find_indent_block_end naturally returns lnum itself here
      -- since a lambda never opens a deeper indentation scope.
      "^%s*([%w_]+)%s*=%s*lambda%f[^%w_]",
    },
  },
  go = {
    block = "brace",
    patterns = {
      "^%s*func%s+%([^%)]-%)%s*([%w_]+)%s*%(",
      "^%s*func%s+([%w_]+)%s*%(",
      -- func literal assigned to a variable
      "^%s*([%w_]+)%s*:=%s*func%s*%(",
      "^%s*var%s+([%w_]+)%s*=%s*func%s*%(",
    },
  },
  rust = {
    block = "brace",
    patterns = {
      "^%s*pub%s+async%s+fn%s+([%w_]+)%s*[%(<]",
      "^%s*pub%s+fn%s+([%w_]+)%s*[%(<]",
      "^%s*async%s+fn%s+([%w_]+)%s*[%(<]",
      "^%s*fn%s+([%w_]+)%s*[%(<]",
      -- block-bodied closures only (`{` right after the `|params|`) — an
      -- expression-bodied closure (`|a, b| a + b`) has no brace to bound
      -- its extent, so it's deliberately not matched.
      "^%s*let%s+mut%s+([%w_]+)%s*=%s*move%s*|.-|%s*{",
      "^%s*let%s+mut%s+([%w_]+)%s*=%s*|.-|%s*{",
      "^%s*let%s+([%w_]+)%s*=%s*move%s*|.-|%s*{",
      "^%s*let%s+([%w_]+)%s*=%s*|.-|%s*{",
    },
  },
  kotlin = {
    block = "brace",
    patterns = {
      "^%s*fun%s+([%w_]+)%s*%(",
      -- anonymous function value
      "^%s*val%s+([%w_]+)%s*=%s*fun%s*%(",
      -- lambda value: `val name = { params -> ... }`. A bare `{` assigned
      -- via `=` is idiomatically always a lambda in Kotlin (object/map
      -- literals use different call syntax), so this is a safe heuristic.
      "^%s*val%s+([%w_]+)%s*=%s*{",
    },
  },
  javascript = {
    block = "brace",
    patterns = with_export_variants(JS_BASE_PATTERNS),
    reject_name = function(name) return JS_REJECT_NAMES[name] end,
  },
  -- Best-effort: modifiers/type followed by `name(...) {` on one line. Will
  -- miss multi-line signatures — a deliberate, documented limitation of
  -- staying regex-based rather than parsing the grammar.
  java = {
    block = "brace",
    patterns = {
      "^%s*[%w_]" .. JAVA_TYPE_CLASS .. "-%s+([%w_]+)%s*%([^%)]*%)" .. TRAILING_MODIFIERS .. "{%s*$",
      -- block-bodied lambdas only, same rationale as Rust above.
      "^%s*[%w_]" .. JAVA_TYPE_CLASS .. "-%s+([%w_]+)%s*=%s*%([^%)]*%)%s*%-%>%s*{%s*$",
      "^%s*[%w_]" .. JAVA_TYPE_CLASS .. "-%s+([%w_]+)%s*=%s*[%w_]+%s*%-%>%s*{%s*$",
    },
  },
  c = {
    block = "brace",
    patterns = C_PATTERNS,
  },
}

CONFIGS.typescript      = CONFIGS.javascript
CONFIGS.javascriptreact = CONFIGS.javascript
CONFIGS.typescriptreact = CONFIGS.javascript
CONFIGS.js              = CONFIGS.javascript
CONFIGS.jsx             = CONFIGS.javascript
CONFIGS.mjs             = CONFIGS.javascript
CONFIGS.cjs             = CONFIGS.javascript
CONFIGS.ts              = CONFIGS.javascript
CONFIGS.tsx             = CONFIGS.javascript
CONFIGS.cpp             = { block = "brace", patterns = CPP_PATTERNS }
CONFIGS.cs              = { block = "brace", patterns = CSHARP_PATTERNS }

-- ---------------------------------------------------------------------------
-- Dispatch
-- ---------------------------------------------------------------------------

local function block_end(lines, lnum, config)
  if config.block == "brace" then
    return M.find_brace_block_end(lines, lnum)
  elseif config.block == "indent" then
    return M.find_indent_block_end(lines, lnum)
  else
    return M.find_keyword_block_end(lines, lnum, config.openers)
  end
end

--- Return a parser `(lines) -> {name,lnum,end_lnum}[]` for the filetype, or
--- nil if unsupported.
--- Each entry in `config.patterns` is either a bare string (uses the
--- language's own `config.block` strategy) or a `{pattern=str, block=str}`
--- table overriding the strategy for just that one pattern — used for
--- constructs that never open a `{...}` block at all, e.g. C#'s
--- expression-bodied members (`int Add(int a, int b) => a + b;`), whose
--- "body" is the declaration's own line rather than something to walk
--- braces for.
--- @param ft string
--- @return function|nil
function M.for_filetype(ft)
  local config = CONFIGS[ft]
  if not config then return nil end

  return function(lines)
    -- Clean string-literal contents and line comments once, up front: a
    -- decision-point count or a keyword block-end search can't tell `if`
    -- the keyword from `"if"` inside a string or `-- ...if...` inside a
    -- comment, and an unmatched keyword hiding in either can otherwise push
    -- a keyword block scanner's depth counter positive for the rest of the
    -- file.
    local masked = text.clean_lines(lines, ft)
    local result = {}
    for lnum, line in ipairs(masked) do
      for _, entry in ipairs(config.patterns) do
        local pattern, block_kind
        if type(entry) == "table" then
          pattern, block_kind = entry.pattern, entry.block
        else
          pattern = entry
        end
        local name = line:match(pattern)
        if name and not (config.reject_name and config.reject_name(name)) then
          local end_lnum = block_kind == "line" and lnum or block_end(masked, lnum, config)
          result[#result + 1] = { name = name, lnum = lnum, end_lnum = end_lnum }
          break
        end
      end
    end
    return result
  end
end

return M
