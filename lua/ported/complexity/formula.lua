--- complexity/formula.lua
--- Pure complexity formulas: count decision points in a function's text —
--- no AST, no parser, just text, the same heuristic most editor linters use.
---
--- Two scores are computed:
---   • cyclomatic complexity (CC) — McCabe's classic count: 1 + one per
---     decision point (if, loop, case label, catch, ternary, short-circuit
---     operator), every point weighted equally regardless of nesting.
---   • cognitive complexity — SonarSource's metric, read from text:
---     structural points (if, loop, switch, catch, ternary) cost 1 plus
---     their nesting level, the function body being level 0; else / else-if
---     arms cost a flat 1 (they read as part of the `if` they continue);
---     each *sequence* of like boolean operators costs 1 (`a and b and c` is
---     one idea, `a and b or c` two); recursion costs 1; case labels cost
---     nothing (the switch paid). CC cannot tell two flat `if`s from one
---     nested in another — both are 3 — and cognitive complexity exists to.
---
--- test/complexity_accuracy_spec.lua holds both against answers worked out
--- by hand.
local M = {}

local text = require("ported.complexity.text")

local word = text.word_pattern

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

-- ---------------------------------------------------------------------------
-- Decision-point patterns
-- ---------------------------------------------------------------------------

--- McCabe decision points spelled as one keyword each. text.word_pattern
--- wraps each in frontier anchors that only match whole words — `_` counts
--- as a word character, so `if` in `iforward` or `for` in `config_for`
--- never fires. A bare `else` is not here: it is the other side of a branch
--- already counted.
local BRANCH_WORDS = {
  keyword("if"), keyword("elif"), keyword("elseif"), keyword("elsif"),
  keyword("for"), keyword("while"), keyword("case"), keyword("when"),
  keyword("catch"), keyword("except"), keyword("rescue"),
}

--- Short-circuit operators: each one is a branch for CC.
local BOOLEAN_PATTERNS = {
  { keyword("and"), "and" }, { { "&&", "&&" }, "and" },
  { keyword("or"), "or" }, { { "||", "||" }, "or" },
  { { "??", "%?%?" }, "??" },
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
--- catch-all excepted, as `default:` is for `case`), a Lua `repeat`, a Go
--- `select`.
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
--- blanked already (complexity.text.clean_lines).
--- @param text string
--- @param ft? string  for the branches only one language spells
--- @return number
function M.count_decision_points(text, ft)
  local n = 0
  for _, pattern in ipairs(BRANCH_WORDS) do n = n + count(text, pattern) end
  for _, entry in ipairs(BOOLEAN_PATTERNS) do n = n + count(text, entry[1]) end
  if text:find("?", 1, true) or ft == "rust" or ft == "lua" then
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
      n = n + ternaries(line) + language_branches(line, ft)
    end
  end
  return n
end

--- McCabe cyclomatic complexity: 1 (the function's own path) plus one for
--- every decision point.
--- @param text string
--- @param ft? string
--- @return number
function M.cyclomatic_complexity(text, ft)
  return 1 + M.count_decision_points(text, ft)
end

-- ---------------------------------------------------------------------------
-- Rating
-- ---------------------------------------------------------------------------

local THRESHOLDS = {
  { min = 20, label = "very high" },
  { min = 10, label = "high" },
  { min = 6,  label = "moderate" },
  { min = 0,  label = "low" },
}

--- Bucket a cyclomatic-complexity score into a human label.
--- @param cc number
--- @return string
function M.rating(cc)
  for _, tier in ipairs(THRESHOLDS) do
    if cc >= tier.min then return tier.label end
  end
  return "low"
end

-- ---------------------------------------------------------------------------
-- Indentation
-- ---------------------------------------------------------------------------

--- Count of leading whitespace columns. Tabs count as one column each — a
--- deliberate simplification consistent with this module's text-heuristic
--- design (mixed tabs/spaces defeat any fixed-width assumption anyway).
--- @param line string
--- @return number
function M.line_indent(line)
  return #(line:match("^(%s*)") or "")
end

--- Detect the smallest positive indent step used inside a span, relative to
--- its declaration line's own indent. Falls back to 2 when the span has no
--- indented line of its own (e.g. a one-line function) — any positive
--- constant works there since no line will ever score above level 0.
--- @param lines string[]
--- @param span {lnum:number, end_lnum:number}
--- @return number
function M.detect_indent_unit(lines, span)
  local base = M.line_indent(lines[span.lnum] or "")
  local smallest
  for i = span.lnum + 1, span.end_lnum do
    local line = lines[i]
    if line and line:match("%S") then
      local delta = M.line_indent(line) - base
      if delta > 0 and (not smallest or delta < smallest) then
        smallest = delta
      end
    end
  end
  return smallest or 2
end

--- A function that gives a line's indentation level inside `span`: 0 on the
--- declaration line, 1 for the body, and so on.
--- @param lines string[]
--- @param span {lnum:number, end_lnum:number}
--- @return fun(line: string): integer
function M.indent_levels(lines, span)
  local base = M.line_indent(lines[span.lnum] or "")
  local unit = M.detect_indent_unit(lines, span)
  return function(line)
    return math.max(0, math.floor((M.line_indent(line) - base) / unit))
  end
end

-- ---------------------------------------------------------------------------
-- Cognitive complexity (nesting-weighted)
-- ---------------------------------------------------------------------------

local ELSE_IF = { "else", "%f[%w_]else%s+if%f[^%w_]" }
local IF = keyword("if")
local LOOPISH = {}
for _, w in ipairs({ "for", "while", "catch", "except", "rescue", "switch", "when" }) do LOOPISH[#LOOPISH + 1] = keyword(w) end
local ARMS = { keyword("elseif"), keyword("elif"), keyword("elsif") }

--- Structural points on one line: each costs 1 plus its nesting.
--- @param line string
--- @param ft string|nil
--- @return integer
local function structural_points(line, ft)
  local n = count(line, IF) - count(line, ELSE_IF)
  for _, pattern in ipairs(LOOPISH) do n = n + count(line, pattern) end
  if line:match("^%s*}%s*while%f[^%w_]") then n = n - 1 end -- a do-while's tail…
  if ft ~= "lua" and line:match("^%s*do%s*{") then n = n + 1 end -- …is scored at its head
  if line:match("^%s*match%s+.+[:{]%s*$") then n = n + 1 end -- Python / Rust match
  if ft == "go" and line:match("^%s*select%s*{") then n = n + 1 end
  if ft == "lua" and line:match("^%s*repeat%f[^%w_]") then n = n + 1 end
  return n + ternaries(line)
end

--- Else-arms on one line: each costs a flat 1. A bare `else` counts only
--- where it begins the line (after an optional `}`), which leaves out
--- Python's `x if c else y` — that one's `if` was already counted.
--- @param line string
--- @return integer
local function hybrid_points(line)
  local n = count(line, ELSE_IF)
  for _, pattern in ipairs(ARMS) do n = n + count(line, pattern) end
  if line:match("^%s*}?%s*else%f[^%w_]") and not line:match("^%s*}?%s*else%s+if%f[^%w_]") then
    n = n + 1
  end
  return n
end

--- Boolean-operator sequences on one line: 1 for the first operator, and 1
--- more each time the operator changes. `last` is the operator a wrapped
--- statement's previous line ended its run on: `a and\n b and\n c` is one
--- sequence, not one per line.
--- @param line string
--- @param last? string
--- @return integer sequences
--- @return integer operators  how many operators in all
--- @return string|nil last    the operator the line ends its run on
local function boolean_sequences(line, last)
  local found = {}
  for _, entry in ipairs(BOOLEAN_PATTERNS) do
    if line:find(entry[1][1], 1, true) then
      for at in line:gmatch("()" .. entry[1][2]) do found[#found + 1] = { at, entry[2] } end
    end
  end
  if #found == 0 then return 0, 0, last end
  table.sort(found, function(a, b) return a[1] < b[1] end)
  local sequences = 0
  for _, op in ipairs(found) do
    if op[2] ~= last then sequences = sequences + 1 end
    last = op[2]
  end
  return sequences, #found, last
end

--- Whether `line` carries on the statement `previous` began, rather than
--- opening a deeper block: it starts with an operator (`? b`, `&& c`,
--- `.then(`), or the line before ended mid-expression (`(`, `,`, `=`, an
--- operator). A wrapped line is indented for alignment, not nesting, and
--- read as nesting it charged a split ternary or condition a level it never
--- had.
--- @param line string
--- @param previous string
--- @return boolean
function M.is_continuation(line, previous)
  if line:match("^%s*[%?:%.]") or line:match("^%s*&&") or line:match("^%s*||")
    or line:match("^%s*and%f[^%w_]") or line:match("^%s*or%f[^%w_]") then
    return not line:match("^%s*::") -- a C++ scope, not a ternary arm
  end
  local tail = previous:match("(%S+)%s*$") or ""
  return tail:match("[%(,=]$") ~= nil and not tail:match("[=!<>]=$")
    or tail:match("&&$") ~= nil or tail:match("||$") ~= nil
    or previous:match("%f[%w_]and%s*$") ~= nil or previous:match("%f[%w_]or%s*$") ~= nil
end

--- One scored point.
--- @alias complexity.Point {lnum:integer, kind:"structural"|"hybrid"|"boolean"|"recursion", level:integer, cost:integer, operators?:integer}

--- Cognitive complexity, point by point: what each line costs and why. The
--- total is `cognitive_complexity`; the points are what `complexity.advice`
--- reads to say where a function could be made simpler.
--- @param lines string[]  the buffer, already cleaned
--- @param span {name?:string, lnum:number, end_lnum:number}
--- @param ft? string
--- @param recursion? complexity.Recursion|false  already worked out (false: none)
--- @return {total:integer, points:complexity.Point[]}
function M.cognitive_breakdown(lines, span, ft, recursion)
  local level_of = M.indent_levels(lines, span)
  local points, total = {}, 0
  local function add(point)
    points[#points + 1] = point
    total = total + point.cost
  end

  local statement_level, previous, last_op = 0, "", nil
  for i = span.lnum, span.end_lnum do
    local line = lines[i]
    if line and line:match("%S") then
      local level = math.max(0, level_of(line) - 1) -- the body is level 0
      if M.is_continuation(line, previous) then
        level = statement_level
      else
        statement_level, last_op = level, nil
      end
      previous = line
      for _ = 1, structural_points(line, ft) do
        add({ lnum = i, kind = "structural", level = level, cost = 1 + level })
      end
      for _ = 1, hybrid_points(line) do
        add({ lnum = i, kind = "hybrid", level = level, cost = 1 })
      end
      local sequences, operators
      sequences, operators, last_op = boolean_sequences(line, last_op)
      if sequences > 0 then
        add({ lnum = i, kind = "boolean", level = level, cost = sequences, operators = operators })
      end
    end
  end

  if recursion == nil then recursion = M.recursion(lines, span) end
  if recursion then
    add({ lnum = recursion.lnums[1], kind = "recursion", level = 0, cost = 1 })
  end
  return { total = total, points = points }
end

--- Cognitive complexity: the sum of `cognitive_breakdown`'s points.
--- @param lines string[]  full buffer lines
--- @param span {lnum:number, end_lnum:number}
--- @param ft? string
--- @return number
function M.cognitive_complexity(lines, span, ft)
  return M.cognitive_breakdown(lines, span, ft).total
end

local COGNITIVE_THRESHOLDS = {
  { min = 25, label = "very high" },
  { min = 15, label = "high" },
  { min = 8,  label = "moderate" },
  { min = 0,  label = "low" },
}

--- Bucket a cognitive-complexity score into a human label. Thresholds run
--- higher than CC's since nesting compounds the score quickly; anchored on
--- SonarQube's default "too complex" threshold of 15.
--- @param score number
--- @return string
function M.cognitive_rating(score)
  for _, tier in ipairs(COGNITIVE_THRESHOLDS) do
    if score >= tier.min then return tier.label end
  end
  return "low"
end

local SEVERITY_ORDER = { low = 1, moderate = 2, high = 3, ["very high"] = 4 }

--- How severe a rating label is, 1 (low) to 4 (very high).
--- @param label string
--- @return integer
function M.severity(label)
  return SEVERITY_ORDER[label] or 1
end

--- Pick whichever of two rating labels is the more severe. Used to colour a
--- function by the worse of its CC and cognitive signals, so a function
--- that's textually short but deeply nested doesn't hide behind a mild CC.
--- @param a string
--- @param b string
--- @return string
function M.worse_rating(a, b)
  return M.severity(a) >= M.severity(b) and a or b
end


-- ---------------------------------------------------------------------------
-- Halstead volume + maintainability index
-- ---------------------------------------------------------------------------

--- Symbol tokens, longest first so a left-to-right scan matches "==" before
--- either of its two "="s — sorted once at load time rather than re-sorted
--- per call.
local OPERATOR_TOKENS = {
  "==", "!=", "<=", ">=", "&&", "||", "->", "=>", "::",
  "+=", "-=", "*=", "/=",
  "+", "-", "*", "/", "%", "=", "<", ">", "!", "&", "|", "^", "~",
  "(", ")", "{", "}", "[", "]", ",", ".", ";", ":", "?",
}
table.sort(OPERATOR_TOKENS, function(a, b) return #a > #b end)

--- Left-to-right tokenizer for Halstead's operator/operand split. A
--- simplification, not a full lexer: identifiers are always counted as
--- operands (including language keywords — Halstead proper treats
--- reserved words as operators; distinguishing them needs a per-language
--- keyword table this module deliberately doesn't carry), and string/
--- number literals are single opaque operand tokens.
--- @param text string
--- @return string[] operators, string[] operands
function M.tokenize(text)
  local operators, operands = {}, {}
  local i, len = 1, #text

  while i <= len do
    local c = text:sub(i, i)

    if c:match("%s") then
      i = i + 1
    elseif c:match("[%a_]") then
      local j = i
      while j <= len and text:sub(j, j):match("[%w_]") do j = j + 1 end
      operands[#operands + 1] = text:sub(i, j - 1)
      i = j
    elseif c:match("%d") then
      local j = i
      while j <= len and text:sub(j, j):match("[%w%.]") do j = j + 1 end
      operands[#operands + 1] = text:sub(i, j - 1)
      i = j
    elseif c == '"' or c == "'" then
      local quote = c
      local j = i + 1
      while j <= len and text:sub(j, j) ~= quote do
        if text:sub(j, j) == "\\" then j = j + 1 end
        j = j + 1
      end
      j = math.min(j + 1, len + 1)
      operands[#operands + 1] = text:sub(i, j - 1)
      i = j
    else
      local matched = false
      for _, op in ipairs(OPERATOR_TOKENS) do
        if text:sub(i, i + #op - 1) == op then
          operators[#operators + 1] = op
          i = i + #op
          matched = true
          break
        end
      end
      if not matched then i = i + 1 end -- unrecognised punctuation: skip silently
    end
  end

  return operators, operands
end

--- Pure: count distinct values in a list.
--- @param values string[]
--- @return number
local function distinct_count(values)
  local seen, count = {}, 0
  for _, v in ipairs(values) do
    if not seen[v] then
      seen[v] = true
      count = count + 1
    end
  end
  return count
end

--- Halstead's four base counts for `text`: n1/n2 distinct operators/
--- operands, N1/N2 total operator/operand occurrences.
--- @param text string
--- @return {n1:number, n2:number, N1:number, N2:number}
function M.halstead_metrics(text)
  local operators, operands = M.tokenize(text)
  return {
    n1 = distinct_count(operators),
    n2 = distinct_count(operands),
    N1 = #operators,
    N2 = #operands,
  }
end

--- Halstead volume: V = N * log2(n), where N is program length (total
--- tokens) and n is vocabulary (distinct tokens). Bigger, more varied
--- bodies score a larger volume; 0 for an empty vocabulary (log2(0) is
--- undefined, and an empty function has no volume to speak of).
--- @param text string
--- @return number
function M.halstead_volume(text)
  local m = M.halstead_metrics(text)
  local n, total = m.n1 + m.n2, m.N1 + m.N2
  if n == 0 then return 0 end
  return total * (math.log(n) / math.log(2))
end

--- Maintainability Index: the classic (Microsoft/Ada, 1990s) formula,
--- normalised to a 0-100 scale (the same normalisation Visual Studio's
--- code metrics use) so it reads like a health percentage rather than the
--- raw, occasionally-negative 0-171 scale:
---   MI = 171 - 5.2*ln(V) - 0.23*CC - 16.2*ln(LOC)
--- Higher is better — the inverse sense of CC/cognitive complexity, where
--- higher means worse. Volume and LOC are floored at 1 so `ln` never sees
--- zero (an empty function has zero volume, not undefined maintainability).
--- @param volume number  Halstead volume
--- @param cc number       cyclomatic complexity
--- @param loc number      lines of code
--- @return number  clamped to [0, 100]
function M.maintainability_index(volume, cc, loc)
  local v = math.max(volume, 1)
  local l = math.max(loc, 1)
  local mi = 171 - 5.2 * math.log(v) - 0.23 * cc - 16.2 * math.log(l)
  local scaled = mi * 100 / 171
  return math.max(0, math.min(100, scaled))
end

local MAINTAINABILITY_THRESHOLDS = {
  { min = 20, label = "good" },
  { min = 10, label = "fair" },
  { min = 0,  label = "poor" },
}

--- Bucket a (0-100, normalised) maintainability index into a human label.
--- Thresholds mirror Visual Studio's traffic-light bands (green >=20,
--- yellow 10-19, red <10) on this same normalised scale.
--- @param mi number
--- @return string
function M.maintainability_rating(mi)
  for _, tier in ipairs(MAINTAINABILITY_THRESHOLDS) do
    if mi >= tier.min then return tier.label end
  end
  return "poor"
end

-- ---------------------------------------------------------------------------
-- Growth: a Big-O value
-- ---------------------------------------------------------------------------
-- n^poly · log^log n, or 2^n when `exp`. A value rather than a label so that
-- loops can multiply (a loop inside a loop) and recursion can be solved
-- against the work each call does — neither is possible on strings.

--- @alias complexity.Growth {poly:integer, log:integer, exp:boolean}

--- @return complexity.Growth
local function growth(poly, log, exp)
  return { poly = poly or 0, log = log or 0, exp = exp or false }
end

--- Render a growth as the label the panel and badge show.
--- @param g complexity.Growth
--- @return string
function M.growth_label(g)
  if g.exp then return "O(2^n)" end
  local parts = {}
  if g.poly == 1 then parts[#parts + 1] = "n" elseif g.poly > 1 then parts[#parts + 1] = "n^" .. g.poly end
  if g.log == 1 then parts[#parts + 1] = "log n" elseif g.log > 1 then parts[#parts + 1] = "log^" .. g.log .. " n" end
  return "O(" .. (#parts > 0 and table.concat(parts, " ") or "1") .. ")"
end

--- Read a label back into a growth; anything unrecognised is O(1).
--- @param label string
--- @return complexity.Growth
function M.parse_growth(label)
  if label:find("2^n", 1, true) then return growth(0, 0, true) end
  local poly = tonumber(label:match("^O%(n%^(%d+)")) or (label:match("^O%(n[ )]") and 1) or 0
  local log = tonumber(label:match("log%^(%d+)")) or (label:find("log n", 1, true) and 1) or 0
  return growth(poly, log)
end

--- @param a complexity.Growth
--- @param b complexity.Growth
--- @return boolean  whether `a` grows strictly faster than `b`
local function faster(a, b)
  if a.exp ~= b.exp then return a.exp end
  if a.poly ~= b.poly then return a.poly > b.poly end
  return a.log > b.log
end

--- @return complexity.Growth
local function worse_growth(a, b)
  return faster(b, a) and b or a
end

--- Growth order for a Big-O label, for comparison only — not a real number.
--- @param label string
--- @return number
function M.complexity_order(label)
  local g = M.parse_growth(label)
  if g.exp then return 1000 end
  return g.poly + g.log / 100
end

--- Pick whichever of two Big-O labels grows faster.
--- @param a string
--- @param b string
--- @return string
function M.worse_complexity(a, b)
  return M.complexity_order(a) >= M.complexity_order(b) and a or b
end

-- ---------------------------------------------------------------------------
-- Loops
-- ---------------------------------------------------------------------------
-- Text heuristics, same spirit as the rest of this module: no knowledge of
-- what a loop iterates over. A loop is O(n) unless its own lines halve or
-- double its control variable (`mid = (lo + hi) // 2`, `n >>= 1`,
-- `i *= 2`) — and, to keep `total / 2` in a for-each body from passing for
-- that, only a `while`/`repeat` loop or a header that does it itself counts.

local HALVING = {
  "/=%s*2%f[%D]", "/%s*2%f[%D]", ">>=?%s*1%f[%D]", "%*=%s*2%f[%D]",
  "=%s*[%w_]+%s*%*%s*2%f[%D]", "<<=%s*1%f[%D]",
}

local function halves(line)
  for _, pattern in ipairs(HALVING) do
    if line:find(pattern) then return true end
  end
  return false
end

local function is_loop_header(line, ft)
  if line:match("^%s*}%s*while%f[^%w_]") then return false end -- do-while's tail…
  if ft ~= "lua" and line:match("^%s*do%s*{") then return true end -- …its head
  if line:find(word("for")) or line:find(word("while")) then return true end
  return ft == "lua" and line:match("^%s*repeat%f[^%w_]") ~= nil
end

--- Per-line loop nesting depth (0 = not inside any loop) across `span`.
--- @param lines string[]
--- @param span {lnum:number, end_lnum:number}
--- @return table<number, number>
function M.loop_depths(lines, span)
  local depths = {}
  local loops, owner = M.loops(lines, span)
  for i = span.lnum, span.end_lnum do
    local line = lines[i]
    if line and line:match("%S") then
      local depth, at = 0, owner[i]
      while at do
        depth = depth + 1
        at = loops[at].parent
      end
      depths[i] = depth
    end
  end
  return depths
end

--- @alias complexity.Loop {lnum:integer, end_lnum:integer, level:integer, parent?:integer, kind:"n"|"log"}

--- Every loop in `span`, with how far it reaches, the loop it sits in, and
--- whether it is linear or logarithmic; plus, per line, the innermost loop
--- that line belongs to.
--- @param lines string[]
--- @param span {lnum:number, end_lnum:number}
--- @param ft? string
--- @return complexity.Loop[] loops, table<integer, integer> owner
function M.loops(lines, span, ft)
  local level_of = M.indent_levels(lines, span)
  local loops, stack, owner = {}, {}, {}

  for i = span.lnum, span.end_lnum do
    local line = lines[i]
    if line and line:match("%S") and is_loop_header(line, ft) then
      local level, last = level_of(line), i
      for j = i + 1, span.end_lnum do
        local inner = lines[j]
        if inner and inner:match("%S") then
          if level_of(inner) <= level then break end
          last = j
        end
      end
      while #stack > 0 and loops[stack[#stack]].end_lnum < i do table.remove(stack) end
      loops[#loops + 1] = { lnum = i, end_lnum = last, level = level, parent = stack[#stack], kind = "n" }
      stack[#stack + 1] = #loops
    end
  end

  -- Inner loops come later in the list and overwrite their own lines.
  for index, loop in ipairs(loops) do
    for j = loop.lnum, loop.end_lnum do owner[j] = index end
  end
  for index, loop in ipairs(loops) do
    local header = lines[loop.lnum]
    local conditional = header:find(word("while")) or header:match("^%s*repeat%f[^%w_]")
    if halves(header) then
      loop.kind = "log"
    elseif conditional then
      for j = loop.lnum + 1, loop.end_lnum do
        if owner[j] == index and lines[j] and halves(lines[j]) then
          loop.kind = "log"
          break
        end
      end
    end
  end
  return loops, owner
end

--- The growth of the work done on line `i`: the product of every loop it is in.
--- @return complexity.Growth
local function line_growth(loops, owner, i)
  local g, at = growth(), owner[i]
  while at do
    if loops[at].kind == "log" then g.log = g.log + 1 else g.poly = g.poly + 1 end
    at = loops[at].parent
  end
  return g
end

-- ---------------------------------------------------------------------------
-- Recursion
-- ---------------------------------------------------------------------------

local MEMO_WORDS = { "memo", "cache" }

--- The call pattern for a function's own name: its last segment, so
--- `M.walk` is found as `M.walk(` and `Tree:walk` as `self:walk(`.
local function call_pattern(name)
  local last = name:match("[%w_]+$")
  if not last then return nil end
  return "()" .. word(last) .. "%s*%(", last
end

local SELF = { self = true, this = true, cls = true }

--- Whether the name matched at `at` is a call of the function itself, by
--- what comes before it: `string.format(` inside `M.format`, or
--- `line:find(` inside `M.find`, is somebody else's. A qualified function
--- (`M.walk`, `Tree:walk`) calls itself through its own qualifier or
--- `self`; an unqualified one by its bare name or `self.`/`this.`.
local function calls_itself(line, at, name)
  local qualifier = name:match("^(.-)[.:][%w_]+$")
  local before = line:sub(1, at - 1)
  local via = before:match("([%w_]+)%s*[.:]%s*$")
  if not via then
    if before:match("[.:]%s*$") then return false end -- `x[i].walk(`, `f().walk(`
    return qualifier == nil
  end
  if SELF[via] then return true end
  return qualifier ~= nil and via == qualifier:match("[%w_]+$")
end

--- The argument text of a call whose `(` is at `open` on `line`.
local function call_args(line, open)
  local depth, i = 0, open
  while i <= #line do
    local c = line:sub(i, i)
    if c == "(" then depth = depth + 1 elseif c == ")" then
      depth = depth - 1
      if depth == 0 then return line:sub(open + 1, i - 1) end
    end
    i = i + 1
  end
  return line:sub(open + 1)
end

--- Names the body assigns from a halving expression: `m = (l + r) // 2`.
local function halving_names(lines, span)
  local names = {}
  for i = span.lnum + 1, span.end_lnum do
    local line = lines[i]
    if line then
      local name, rhs = line:match("^%s*local%s+([%a_][%w_]*)%s*=%s*(.+)$")
      if not name then name, rhs = line:match("^%s*([%a_][%w_]*)%s*:?=%s*([^=].*)$") end
      if name and halves(rhs) then names[#names + 1] = name end
    end
  end
  return names
end

--- How a recursive call's arguments shrink the problem. `n - 1`, a slice
--- from 1, `rest` or `tail` take one away; `i + 1` only says a counter
--- moved — a depth, or an index walking forward — which inside a loop over
--- children (`written(child, depth + 1)`) is a tree walk, not a countdown.
--- @return "halve"|"decrement"|nil
local function shrink_of(args, halving, in_loop)
  if halves(args) then return "halve" end
  for _, w in ipairs({ "mid", "half", "middle" }) do
    if args:find(word(w)) then return "halve" end
  end
  for _, name in ipairs(halving) do
    if args:find(word(name)) then return "halve" end
  end
  if args:find("%-%s*%d") or args:find("%[%s*1%s*:") or args:find("slice%s*%(%s*1")
    or args:find(word("rest")) or args:find(word("tail")) or args:find("sub%s*%(%s*2") then
    return "decrement"
  end
  if args:find("%+%s*%d") and not in_loop then return "decrement" end
  return nil
end

--- @alias complexity.Recursion {calls:integer, shrink:"halve"|"decrement"|"split", memo:boolean, lnums:integer[], call_loops:table<integer, boolean>}

--- How a function calls itself: how many calls one invocation makes on its
--- path (a lone `return f(..)` in each branch is one call, not two — binary
--- search), how the arguments shrink, and whether results are cached. Nil
--- when it does not call itself.
--- @param lines string[]
--- @param span {name?:string, lnum:number, end_lnum:number}
--- @param owner? table<integer, integer>  formula.loops' line → loop map
--- @return complexity.Recursion|nil
function M.recursion(lines, span, owner)
  if not span.name or span.name == "" then return nil end
  local pattern, last = call_pattern(span.name)
  if not pattern then return nil end
  if not owner then _, owner = M.loops(lines, span) end
  local halving = halving_names(lines, span)

  local straight, alternatives, lnums, shrinks, call_loops = 0, 0, {}, {}, {}
  for i = span.lnum + 1, span.end_lnum do
    local line = lines[i]
    if line then
      local here = 0
      for at in line:gmatch(pattern) do
        if calls_itself(line, at, span.name) then
          here = here + 1
          local open = line:find("(", at, true)
          shrinks[#shrinks + 1] = shrink_of(call_args(line, open), halving, owner[i] ~= nil) or "split"
          if owner[i] then call_loops[owner[i]] = true end
        end
      end
      if here > 0 then
        lnums[#lnums + 1] = i
        local alone = here == 1 and line:find("return%s+[%w_.:]*" .. last .. "%s*%(") ~= nil
        if alone then alternatives = alternatives + 1 else straight = straight + here end
      end
    end
  end
  if #lnums == 0 then return nil end

  local shrink = "split"
  for _, s in ipairs(shrinks) do
    if s == "halve" then shrink = "halve" break end
    if s == "decrement" then shrink = "decrement" end
  end

  local memo = false
  local first = span.lnum - 1
  while first >= 1 and lines[first] and lines[first]:match("^%s*@") do first = first - 1 end
  for i = first + 1, span.end_lnum do
    local lower = (lines[i] or ""):lower()
    for _, w in ipairs(MEMO_WORDS) do
      if lower:find(w, 1, true) and i ~= span.lnum then memo = true end
    end
  end

  return {
    calls = straight + (alternatives > 0 and 1 or 0),
    shrink = shrink,
    memo = memo,
    lnums = lnums,
    call_loops = call_loops,
  }
end

--- Count direct self-recursive calls in `span`'s body, excluding its own
--- declaration line (which always contains the function's name too).
--- @param lines string[]
--- @param span {name:string, lnum:number, end_lnum:number}
--- @return number
function M.recursive_call_count(lines, span)
  if not span.name or span.name == "" then return 0 end
  local pattern = call_pattern(span.name)
  if not pattern then return 0 end
  local n = 0
  for i = span.lnum + 1, span.end_lnum do
    local line = lines[i]
    if line then
      for at in line:gmatch(pattern) do
        if calls_itself(line, at, span.name) then n = n + 1 end
      end
    end
  end
  return n
end

-- ---------------------------------------------------------------------------
-- Time / space complexity
-- ---------------------------------------------------------------------------

--- The growth of the deepest loop work anywhere in the span.
local function loop_work(loops, owner, span)
  local worst = growth()
  for i = span.lnum, span.end_lnum do
    if owner[i] then worst = worse_growth(worst, line_growth(loops, owner, i)) end
  end
  return worst
end

--- Solve T(n) = a·T(n/2 or n-1) + work, the master theorem read loosely:
---   • shrinking by one: one call per path multiplies the work by n
---     (T(n-1) + n^k → n^(k+1)); two or more is 2^n (naive Fibonacci) —
---     unless results are cached, when each n is solved once;
---   • halving (or splitting a structure — a tree's children, a partition):
---     with a calls, the critical exponent is log2 a; work below it gives
---     n^log2 a, work at it gains a log, work above it wins (binary search
---     O(log n), tree walk O(n), merge sort O(n log n)).
--- @param work complexity.Growth
--- @param r complexity.Recursion
--- @return complexity.Growth
local function solve(work, r)
  local shrink = r.shrink
  if shrink == "split" and r.calls <= 1 then shrink = "decrement" end
  if shrink == "decrement" then
    if r.calls >= 2 and not r.memo then return growth(0, 0, true) end
    return growth(work.poly + 1, work.log)
  end
  local critical = r.calls <= 1 and 0 or math.ceil(math.log(r.calls) / math.log(2) - 1e-9)
  if work.poly < critical then return growth(critical, 0) end
  if work.poly == critical then return growth(work.poly, work.log + 1) end
  return work
end

--- Heuristic time-complexity estimate from loop nesting and self-recursion.
--- @param lines string[]
--- @param span {name:string, lnum:number, end_lnum:number}
--- @param ft? string
--- @return string
function M.time_complexity(lines, span, ft)
  local loops, owner = M.loops(lines, span, ft)
  return M.growth_label(M.time_growth(loops, owner, span, M.recursion(lines, span)))
end

--- Time growth from loops and recursion already worked out.
--- @return complexity.Growth
function M.time_growth(loops, owner, span, r)
  if r and r.shrink == "split" and next(r.call_loops) then
    -- Recursing into each child from a loop over the children: the loop is
    -- the walk, and every node is visited once — n times whatever else a
    -- node does (loops that hold no recursive call).
    local other = growth()
    for i = span.lnum, span.end_lnum do
      local at, walk = owner[i], false
      while at do
        if r.call_loops[at] then walk = true end
        at = loops[at].parent
      end
      if owner[i] and not walk then other = worse_growth(other, line_growth(loops, owner, i)) end
    end
    return growth(other.poly + 1, other.log)
  end
  local work = loop_work(loops, owner, span)
  return r and solve(work, r) or work
end

-- Generic, cross-language markers for "this line grows a structure":
-- literal-assignment (`x = [...]`, `x = {...}`), `new Foo(...)`, Go's
-- `make(...)`, the common append calls, and Lua's `t[#t + 1] =`.
local ALLOCATION_PATTERNS = {
  "=%s*%[",
  "=%s*{",
  word("new") .. "%s*[%w_.]+%s*%(",
  word("make") .. "%s*%(",
  word("append") .. "%s*%(",
  word("push") .. "%s*%(",
  "%[%s*#[%w_.]+%s*%+%s*1%s*%]%s*=",
}

--- Lines inside a loop that grow a structure, each with the growth of the
--- loops around it.
--- @return {lnum:integer, growth:complexity.Growth}[]
function M.allocations(lines, span, ft, loops, owner)
  if not loops then loops, owner = M.loops(lines, span, ft) end
  local found = {}
  for i = span.lnum + 1, span.end_lnum do
    local line = lines[i]
    if line and owner[i] then
      for _, pattern in ipairs(ALLOCATION_PATTERNS) do
        if line:find(pattern) then
          found[#found + 1] = { lnum = i, growth = line_growth(loops, owner, i) }
          break
        end
      end
    end
  end
  return found
end

--- Heuristic space-complexity estimate: the worse of a structure grown
--- inside loops (by those loops' growth) and the call stack of recursion —
--- log n deep when halving, n otherwise, and n for a cache.
--- @param lines string[]
--- @param span {name:string, lnum:number, end_lnum:number}
--- @param ft? string
--- @return string
function M.space_complexity(lines, span, ft)
  return M.growth_label(M.space_growth(M.allocations(lines, span, ft), M.recursion(lines, span)))
end

--- Space growth from allocations and recursion already worked out.
--- @return complexity.Growth
function M.space_growth(allocations, r)
  local estimate = growth()
  for _, found in ipairs(allocations) do
    estimate = worse_growth(estimate, found.growth)
  end
  if r then
    local deep = (r.shrink == "halve" and not r.memo) and growth(0, 1) or growth(1, 0)
    estimate = worse_growth(estimate, deep)
  end
  return estimate
end

-- ---------------------------------------------------------------------------
-- Span analysis
-- ---------------------------------------------------------------------------

--- What one span's analysis answers.
--- @alias complexity.Analysis {name:string, lnum:number, end_lnum:number, cc:number, cognitive:number, lines:number, rating:string, cognitive_rating:string, maintainability:number, maintainability_rating:string, time_complexity:string, space_complexity:string, advice:complexity.Finding[]}

--- Where one function begins and ends, and what it is called.
--- @alias complexity.Span {name:string, lnum:number, end_lnum:number}

--- One span, against a buffer that has already been masked, with the lines
--- of the functions nested inside it blanked: a closure's branches are the
--- closure's, and it is scored on its own row.
--- @param masked string[]
--- @param span complexity.Span
--- @param ft string|nil
--- @param nested complexity.Span[]|nil  spans strictly inside this one
--- @param raw string[]|nil  the buffer as written, for advice that must read string contents
--- @return complexity.Analysis
local function analyze_masked(masked, span, ft, nested, raw)
  local own = {}
  for i = math.max(1, span.lnum - 3), span.end_lnum do own[i] = masked[i] end
  for _, child in ipairs(nested or {}) do
    for i = child.lnum, child.end_lnum do own[i] = "" end
  end

  local body, own_lines = {}, 0
  for i = span.lnum, span.end_lnum do
    body[#body + 1] = own[i] or ""
    if own[i] and own[i]:match("%S") then own_lines = own_lines + 1 end
  end
  local joined     = table.concat(body, "\n")
  local cc         = M.cyclomatic_complexity(joined, ft)
  local loops, owner = M.loops(own, span, ft)
  local recursion  = M.recursion(own, span, owner)
  local allocations = M.allocations(own, span, ft, loops, owner)
  local breakdown  = M.cognitive_breakdown(own, span, ft, recursion or false)
  local volume     = M.halstead_volume(joined)
  local mi         = M.maintainability_index(volume, cc, own_lines)
  local entry = {
    name                    = span.name,
    lnum                    = span.lnum,
    end_lnum                = span.end_lnum,
    cc                      = cc,
    cognitive               = breakdown.total,
    lines                   = span.end_lnum - span.lnum + 1,
    rating                  = M.rating(cc),
    cognitive_rating        = M.cognitive_rating(breakdown.total),
    maintainability         = mi,
    maintainability_rating  = M.maintainability_rating(mi),
    time_complexity         = M.growth_label(M.time_growth(loops, owner, span, recursion)),
    space_complexity        = M.growth_label(M.space_growth(allocations, recursion)),
  }
  entry.advice = require("ported.complexity.advice").suggest(entry, {
    lines = own,
    raw = raw,
    span = span,
    ft = ft,
    breakdown = breakdown,
    recursion = recursion,
    loops = { loops, owner },
    allocations = allocations,
    own_lines = own_lines,
  })
  return entry
end

--- One span. Masks the buffer for this call alone.
---
--- `clean_lines` is the single choke point every raw-text scanner below
--- (decision points, cognitive complexity, loop/recursion detection) reads
--- through — see complexity.text for why: without it, prose or embedded
--- other-language source sitting inside a string literal or a comment reads
--- as real decision points and loop headers.
---
--- @param lines string[]  full buffer lines
--- @param span complexity.Span
--- @param ft? string  filetype, to also strip that language's comments
--- @return complexity.Analysis
function M.analyze(lines, span, ft)
  return analyze_masked(text.clean_lines(lines, ft), span, ft, nil, lines)
end

--- Every span of one buffer, against one masking of it.
---
--- The mask is a pure function of the lines and the filetype, so it is the
--- same for every span — but `analyze` built its own, and the caller ran it
--- once per function found. On a file with a function per line that is the
--- whole buffer masked once per line: 10,000 functions in a 10,000-line file
--- meant masking 100,000,000 lines, and the editor stopped answering for
--- minutes on a file under a megabyte. The work is linear in the buffer; only
--- the arrangement made it quadratic.
---
--- Spans are walked in line order; each one's nested spans are the ones that
--- start after it and end inside it, found by looking ahead only as far as
--- its own last line.
---
--- @param lines string[]
--- @param spans {name:string, lnum:integer, end_lnum:integer}[]
--- @param ft string|nil
--- @return table[]
function M.analyze_all(lines, spans, ft)
  local masked = text.clean_lines(lines, ft)
  spans = spans or {}
  local order = {}
  for index in ipairs(spans) do order[index] = index end
  table.sort(order, function(a, b) return spans[a].lnum < spans[b].lnum end)

  local results = {}
  for position, index in ipairs(order) do
    local span, nested = spans[index], {}
    for later = position + 1, #order do
      local other = spans[order[later]]
      if other.lnum > span.end_lnum then break end
      if other.lnum > span.lnum and other.end_lnum <= span.end_lnum then nested[#nested + 1] = other end
    end
    results[index] = analyze_masked(masked, span, ft, nested, lines)
  end
  return results
end

return M
