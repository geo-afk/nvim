--- complexity/advice.lua
--- What to change in one function, read from its scores and its text.
---
--- Pure: an analysis entry and the evidence formula gathered while scoring it
--- (cognitive points, loops, recursion, allocations) in, a ranked list of
--- findings out. Each finding is a line, a rule, a short label for the
--- summary panel's Fix column, a sentence for the diagnostic, and a weight —
--- for nesting rules the cognitive points the change saves, worked out from
--- the same point table the score came from, so "−4" is the score's own
--- arithmetic and not a guess.
---
--- The catalogue, worst first by weight:
---   constant-condition  a condition always true or always false (complexity.logic proves it)
---   not-precedence   `not x == y` in Lua/C: `(not x) == y`, a boolean compared
---   memoize          exponential recursion → cache results by argument
---   nested-loops     O(n^k) loop nest → index the inner collection once
---   extract          the block whose extraction saves the most points
---   guard            an `if` wrapping the rest of a body → return / continue early
---   merge-ifs        `if a` holding only `if b` → `if a and b`
---   chain            ≥ 5-branch if/elseif or switch → a lookup table
---   allocation       a structure grown inside nested loops
---   long-function    more than 60 lines of its own
---   simplify-condition  a shorter condition that tests the same thing
---   name-condition   three or more boolean operators on one line
---   recursion-depth  linear recursion in a language with a shallow stack
---   parameters       more than 5 parameters
---   tests            CC ≥ 20: how many tests branch coverage takes
local M = {}

local formula = require("ported.complexity.formula")
local logic = require("ported.complexity.logic")
local word = require("ported.complexity.text").word_pattern

--- @alias complexity.Finding {rule:string, lnum:integer, end_lnum?:integer, saves?:integer, weight:number, short:string, message:string}

local NESTING_GATE = 8   -- cognitive "moderate": below it, nesting advice is noise
local DEEP_LEVEL = 3     -- …unless something sits this deep
local CHAIN_BRANCHES = 5
local SWITCH_BRANCHES = 6
local LONG_LINES = 60
local MAX_PARAMETERS = 5
local BOOLEAN_OPERATORS = 3
local TESTS_CC = 20     -- CC "very high"; at 10 it was on 1,124 of 9,308 functions here

local SHALLOW_STACK = {
  python = "Python stops at 1,000 frames",
  javascript = "a JavaScript engine stops near 10,000 frames",
  typescript = "a JavaScript engine stops near 10,000 frames",
  javascriptreact = "a JavaScript engine stops near 10,000 frames",
  typescriptreact = "a JavaScript engine stops near 10,000 frames",
}

local MEMO_HOW = {
  python = "decorate it with @functools.cache",
  lua = "keep results in a table keyed by the argument",
  javascript = "keep results in a Map keyed by the argument",
  typescript = "keep results in a Map keyed by the argument",
  go = "keep results in a map keyed by the argument",
  rust = "keep results in a HashMap keyed by the argument",
  java = "keep results in a HashMap keyed by the argument",
  kotlin = "keep results in a HashMap keyed by the argument",
}

-- ---------------------------------------------------------------------------
-- Blocks: what each structural point opens
-- ---------------------------------------------------------------------------

local ARM = { "^%s*}?%s*else%f[^%w_]", "^%s*}?%s*elseif%f[^%w_]", "^%s*elif%f[^%w_]",
  "^%s*}?%s*catch%f[^%w_]", "^%s*except%f[^%w_]", "^%s*}?%s*finally%f[^%w_]", "^%s*}?%s*until%f[^%w_]" }

--- A line that continues the block above it at the same indent: an else
--- arm, a catch, a do-while's tail.
local function is_arm(line)
  for _, pattern in ipairs(ARM) do
    if line:match(pattern) then return true end
  end
  return line:match("^%s*}%s*while%f[^%w_]") ~= nil
end

--- A line that only closes a block: `end`, `}`, `});`.
local function is_closer(line)
  return line:match("^%s*end[%s%),;]*$") ~= nil or line:match("^%s*}[%s%)%];,]*$") ~= nil
end

--- @alias complexity.Block {lnum:integer, last:integer, close:integer, level:integer, raw:integer, points:complexity.Point[]}

--- The block each structural-point line opens: from its header to the last
--- line indented deeper than it (else arms included), plus the closer that
--- ends it, when there is one.
--- @return complexity.Block[] blocks
local function blocks(lines, span, points)
  local level_of = formula.indent_levels(lines, span)
  local first_point, order, result = {}, {}, {}
  for _, point in ipairs(points) do
    if point.kind == "structural" and not first_point[point.lnum] then
      first_point[point.lnum] = point
      order[#order + 1] = point.lnum
    end
  end
  for _, h in ipairs(order) do
    local raw, last, close = level_of(lines[h]), h, h
    for j = h + 1, span.end_lnum do
      local line = lines[j]
      if line and line:match("%S") then
        if level_of(line) <= raw and not is_arm(line) then
          if is_closer(line) and level_of(line) == raw then close = j end
          break
        end
        last, close = j, j
      end
    end
    if close < last then close = last end
    result[#result + 1] = { lnum = h, last = last, close = close, level = first_point[h].level, raw = raw, points = {} }
  end
  for _, block in ipairs(result) do
    for _, point in ipairs(points) do
      if point.lnum >= block.lnum and point.lnum <= block.last and point.kind ~= "recursion" then
        block.points[#block.points + 1] = point
      end
    end
  end
  return result
end

local function count_kind(points, kind, from, to)
  local n = 0
  for _, p in ipairs(points) do
    if p.kind == kind and p.lnum >= from and p.lnum <= to then n = n + 1 end
  end
  return n
end

local function cost_of(points)
  local n = 0
  for _, p in ipairs(points) do n = n + p.cost end
  return n
end

--- Whether a block is a plain `if` with no else arm of its own.
local function is_bare_if(block, lines)
  local header = lines[block.lnum]
  if not header:find(word("if")) or header:find("%f[%w_]else%s+if%f[^%w_]") then return false end
  if header:find(word("for")) or header:find(word("while")) then return false end
  for j = block.lnum + 1, block.last do
    local line = lines[j]
    if line and is_arm(line) then return false end
  end
  return true
end

--- The block's own body has statements after `upto`.
local function has_lines_after(lines, from, to)
  for j = from, to do
    local line = lines[j]
    if line and line:match("%S") and not is_closer(line) then return true end
  end
  return false
end

-- ---------------------------------------------------------------------------
-- Rules
-- ---------------------------------------------------------------------------

local function range(a, b)
  return a == b and ("L%d"):format(a) or ("L%d-%d"):format(a, b)
end

local function lines_word(a, b)
  return a == b and ("line %d"):format(a) or ("lines %d-%d"):format(a, b)
end

--- The block whose extraction into its own function saves the most points:
--- every structural point inside it stops paying the block's nesting level.
local function extract(entry, all, total)
  local best
  for _, block in ipairs(all) do
    if block.level >= 1 then
      local structural = count_kind(block.points, "structural", block.lnum, block.last)
      local saves = block.level * structural
      if saves >= 2 and (not best or saves > best.saves) then
        best = { block = block, saves = saves }
      end
    end
  end
  if not best then return nil end
  local block, subtotal = best.block, cost_of(best.block.points)
  local after, new = total - subtotal, subtotal - best.saves
  return {
    rule = "extract", lnum = block.lnum, end_lnum = block.close, saves = best.saves,
    weight = best.saves * 2,
    short = ("extract %s (-%d)"):format(range(block.lnum, block.close), best.saves),
    message = ("Extract %s into a function: this one falls from %d to %d, the new one scores %d (-%d in all)")
      :format(lines_word(block.lnum, block.close), total, after, new, best.saves),
  }
end

--- An `if` with no else that holds the rest of the function body, or the
--- rest of a loop's: inverted into `return`/`continue`, everything inside
--- loses a level.
local function guards(entry, all, ctx)
  local found = {}
  local loops, owner = ctx.loops[1], ctx.loops[2]
  for _, block in ipairs(all) do
    if is_bare_if(block, ctx.lines) and block.last > block.lnum + 1 then
      local inner = count_kind(block.points, "structural", block.lnum + 1, block.last)
      local loop = owner[block.lnum] and loops[owner[block.lnum]]
      local where
      if block.level == 0 and not loop then
        if not has_lines_after(ctx.lines, block.close + 1, ctx.span.end_lnum) then where = "return" end
      elseif loop and loop.lnum ~= block.lnum and loop.level == block.raw - 1 then
        if not has_lines_after(ctx.lines, block.close + 1, loop.end_lnum) then where = "continue" end
      end
      if where and inner >= 2 then
        found[#found + 1] = {
          rule = "guard", lnum = block.lnum, saves = inner, weight = inner * 2,
          short = ("early %s L%d (-%d)"):format(where, block.lnum, inner),
          message = ("Invert the if on line %d into an early %s: the %d branches inside each lose a level (-%d)")
            :format(block.lnum, where, inner, inner),
        }
      end
    end
  end
  return found
end

--- `if a` whose only statement is `if b`, neither with an else: one `if a
--- and b` scores a boolean (1) instead of a nested if (1 + its level).
local function merges(all, lines)
  local found = {}
  local by_line = {}
  for _, block in ipairs(all) do by_line[block.lnum] = block end
  for _, outer in ipairs(all) do
    if is_bare_if(outer, lines) then
      local first
      for j = outer.lnum + 1, outer.last do
        if lines[j] and lines[j]:match("%S") then first = j break end
      end
      local inner = first and by_line[first]
      if inner and is_bare_if(inner, lines) and inner.level >= 1
        and not has_lines_after(lines, inner.close + 1, outer.last) then
        found[#found + 1] = {
          rule = "merge-ifs", lnum = outer.lnum, end_lnum = inner.lnum, saves = inner.level, weight = inner.level * 2,
          short = ("merge ifs L%d (-%d)"):format(outer.lnum, inner.level),
          message = ("The if on line %d holds only the if on line %d: join their conditions with and (-%d)")
            :format(outer.lnum, inner.lnum, inner.level),
        }
      end
    end
  end
  return found
end

--- A long if/elseif chain or a switch with many cases: each branch maps a
--- value to a result, which is what a table is.
local function chains(all, lines, points)
  local found = {}
  for _, block in ipairs(all) do
    local header = lines[block.lnum]
    local branches
    if header:find(word("switch")) or header:match("^%s*match%s") or header:find(word("when")) then
      local cases = 0
      for j = block.lnum + 1, block.last do
        local line = lines[j] or ""
        if line:find(word("case")) or line:find("=>") or line:find("%->") then cases = cases + 1 end
      end
      if cases >= SWITCH_BRANCHES then branches = cases end
    elseif header:find(word("if")) and not header:find("%f[%w_]else%s+if%f[^%w_]") then
      local arms = 0
      for _, p in ipairs(points) do
        if p.kind == "hybrid" and p.lnum > block.lnum and p.lnum <= block.last and p.level == block.level then
          local line = lines[p.lnum]
          if not line:match("^%s*}?%s*else%s*{?%s*$") and not line:match("^%s*else:") then arms = arms + 1 end
        end
      end
      if 1 + arms >= CHAIN_BRANCHES then branches = 1 + arms end
    end
    if branches then
      found[#found + 1] = {
        rule = "chain", lnum = block.lnum, end_lnum = block.close, weight = branches,
        short = ("table for %d branches"):format(branches),
        message = ("The %d branches on %s pick a result by value: a lookup table (value -> result or handler) says it in one line")
          :format(branches, lines_word(block.lnum, block.close)),
      }
    end
  end
  return found
end

--- The loops around the line with the most work, outermost first.
local function deepest_nest(loops, owner, span)
  local best, best_poly = nil, 1
  for i = span.lnum, span.end_lnum do
    local chain, poly, at = {}, 0, owner[i]
    while at do
      if loops[at].kind == "n" then
        poly = poly + 1
        table.insert(chain, 1, loops[at].lnum)
      end
      at = loops[at].parent
    end
    if poly > best_poly then best, best_poly = chain, poly end
  end
  return best, best_poly
end

local function nested_loops(ctx)
  local loops, owner = ctx.loops[1], ctx.loops[2]
  local chain, poly = deepest_nest(loops, owner, ctx.span)
  if not chain then return nil end
  local others = {}
  for i = 2, #chain do others[#others + 1] = ("line %d"):format(chain[i]) end
  local label = formula.growth_label({ poly = poly, log = 0, exp = false })
  local better = formula.growth_label({ poly = poly - 1, log = 0, exp = false })
  return {
    rule = "nested-loops", lnum = chain[1], weight = 20 * (poly - 1),
    short = ("index inner loop L%d"):format(chain[#chain]),
    message = ("The loop on line %d holds the one on %s: %s. If the inner loop looks something up, build a set or map of it once before the outer loop: %s")
      :format(chain[1], table.concat(others, ", "), label, better),
  }
end

local function memoize(entry, ctx)
  local r = ctx.recursion
  if not r or r.calls < 2 or entry.time_complexity ~= "O(2^n)" then return nil end -- a cached one is not 2^n
  local how = MEMO_HOW[ctx.ft] or "cache results keyed by the argument"
  return {
    rule = "memoize", lnum = r.lnums[1], weight = 100,
    short = "memoize -> O(n)",
    message = ("%s calls itself %d times on a slightly smaller input: O(2^n), the same answers worked out again and again. To compute each once, %s: O(n)")
      :format(entry.name, r.calls, how),
  }
end

local function recursion_depth(ctx)
  local r = ctx.recursion
  local stack = SHALLOW_STACK[ctx.ft]
  if not r or not stack or r.memo or r.calls ~= 1 or r.shrink == "halve" then return nil end
  return {
    rule = "recursion-depth", lnum = r.lnums[1], weight = 5,
    short = "loop, not recursion",
    message = ("Each call goes one level deeper, so the depth grows with the input and %s: a loop does the same work in constant stack")
      :format(stack),
  }
end

local function allocation(ctx)
  for _, found in ipairs(ctx.allocations) do
    if found.growth.poly >= 2 then
      return {
        rule = "allocation", lnum = found.lnum, weight = 15,
        short = ("alloc in loops L%d"):format(found.lnum),
        message = ("Line %d grows a structure inside nested loops: %s memory. If only a total or the latest row is needed, keep that instead")
          :format(found.lnum, formula.growth_label(found.growth)),
      }
    end
  end
  return nil
end

local function long_function(entry, ctx)
  if ctx.own_lines <= LONG_LINES then return nil end
  return {
    rule = "long-function", lnum = entry.lnum, weight = 5 + (ctx.own_lines - LONG_LINES) / 10,
    short = ("split: %d lines"):format(entry.lines),
    message = ("%d lines of its own (maintainability %d, %s): split it where its steps change subject, one function per step")
      :format(ctx.own_lines, math.floor(entry.maintainability + 0.5), entry.maintainability_rating),
  }
end

local function name_condition(points)
  local worst
  for _, p in ipairs(points) do
    if p.kind == "boolean" and p.operators >= BOOLEAN_OPERATORS and (not worst or p.operators > worst.operators) then
      worst = p
    end
  end
  if not worst then return nil end
  return {
    rule = "name-condition", lnum = worst.lnum, weight = worst.operators,
    short = ("name condition L%d"):format(worst.lnum),
    message = ("Line %d joins %d boolean operators: give the condition a name (a local or a small function) so it reads as one idea")
      :format(worst.lnum, worst.operators),
  }
end

--- Needles a condition worth reading holds: an operator, or a `not`.
local LOGIC_NEEDLES = { "and", "or", "not", "&&", "||", "!" }

--- A line that may open a condition: a plain needle first (most lines hold
--- none), then the whole word — `if` is in `notify`, `diff`, `modified`.
local HEADER_WORDS = { { "if", "^%s*}?%s*if%f[^%w_]" }, { "if", "^%s*}?%s*else%s*if%f[^%w_]" },
  { "if", "^%s*}?%s*elseif%f[^%w_]" }, { "elif", "^%s*elif%f[^%w_]" },
  { "while", "^%s*}?%s*while%f[^%w_]" }, { "until", "^%s*}?%s*until%f[^%w_]" } }

local function is_header(line)
  for _, w in ipairs(HEADER_WORDS) do
    if line:find(w[1], 1, true) and line:find(w[2]) then return true end
  end
  return false
end

local function has_logic(s)
  for _, needle in ipairs(LOGIC_NEEDLES) do
    if s:find(needle, 1, true) then return true end
  end
  return false
end

--- What `complexity.logic` proves about each condition in the function:
--- never or always true, a `not` binding tighter than it looks, or a
--- shorter test. Conditions are found in the cleaned lines (cheap, no
--- strings or comments to fool the header match) and read from the raw
--- ones, comments blanked — cleaned literals are all `x`, and `"a"` and
--- `"b"` would read as one test.
local function conditions(ctx)
  local out = {}
  local lines, raw = ctx.lines, ctx.raw
  if not raw then return out end
  local readable = {}
  local function readable_line(i)
    if readable[i] == nil then
      local clean = lines[i] or ""
      readable[i] = clean == "" and "" or logic.readable(raw[i] or clean, clean)
    end
    return readable[i]
  end
  local proxy = setmetatable({}, { __index = function(_, i) return readable_line(i) end })

  local i = ctx.span.lnum
  while i <= ctx.span.end_lnum do
    local line = lines[i]
    local found = line and is_header(line) and logic.condition_at(lines, i, ctx.ft)
    if found and has_logic(found.text) and logic.worth_checking(found.text) then
      -- Read again from the raw text only where it differs: a line with no
      -- string or comment cleans to itself.
      for j = found.lnum, found.end_lnum do
        if readable_line(j) ~= lines[j] then
          found = logic.condition_at(proxy, i, ctx.ft)
          break
        end
      end
    else
      found = nil
    end
    local check = found and logic.check(found.text, ctx.ft)
    if found and check then
      local where = { lnum = found.lnum, end_lnum = found.end_lnum ~= found.lnum and found.end_lnum or nil }
      local function add(f)
        out[#out + 1] = vim.tbl_extend("force", where, f)
      end
      if check.constant ~= nil then
        add({
          rule = "constant-condition", weight = 30,
          short = ("always %s L%d"):format(check.constant and "true" or "false", found.lnum),
          message = check.constant
            and ("Line %d: `%s` is always true, so the test decides nothing; one of its parts covers what another leaves out")
              :format(found.lnum, found.text)
            or ("Line %d: `%s` is never true, so the branch never runs; one of its tests contradicts another")
              :format(found.lnum, found.text),
        })
      elseif check.precedence then
        add({
          rule = "not-precedence", weight = 20,
          short = ("not binds L%d"):format(found.lnum),
          message = ("Line %d: in `%s` the `not` takes only its first operand, so a boolean is compared; write `%s` if that is what is meant")
            :format(found.lnum, found.text, check.precedence),
        })
      elseif check.simpler then
        add({
          rule = "simplify-condition", weight = 4 + (check.saves or 0),
          short = ("simplify L%d"):format(found.lnum),
          message = ("Line %d: `%s` tests the same as `%s`%s")
            :format(found.lnum, found.text, check.simpler,
              (check.saves or 0) > 0 and (" (%d %s fewer)"):format(check.saves, check.saves == 1 and "term" or "terms") or ""),
        })
      end
    end
    i = (found and found.end_lnum or i) + 1
  end
  return out
end

local GROUP_HOW = {
  lua = "an options table", python = "a dataclass", go = "a struct", rust = "a struct",
  c = "a struct", cpp = "a struct", java = "a record", kotlin = "a data class", cs = "a record",
}

local function parameters(entry, ctx)
  local declaration = ctx.lines[ctx.span.lnum] or ""
  local inside = declaration:match("%((.-)%)")
  if not inside or not inside:match("%S") then return nil end
  local n = 0
  for name in (inside .. ","):gmatch("([^,]*),") do
    local bare = name:match("^%s*&?%s*([%w_]+)")
    if name:match("%S") and bare ~= "self" and bare ~= "cls" and bare ~= "this" then n = n + 1 end
  end
  if n <= MAX_PARAMETERS then return nil end
  return {
    rule = "parameters", lnum = entry.lnum, weight = 3,
    short = ("%d params -> group"):format(n),
    message = ("%d parameters: pass the ones that travel together as %s"):format(n, GROUP_HOW[ctx.ft] or "an object"),
  }
end

local function tests(entry)
  if entry.cc < TESTS_CC then return nil end
  return {
    rule = "tests", lnum = entry.lnum, weight = 1,
    short = (">=%d tests to cover"):format(entry.cc),
    message = ("CC %d: covering every branch takes at least %d test cases; fewer branches is fewer tests")
      :format(entry.cc, entry.cc),
  }
end

-- ---------------------------------------------------------------------------
-- Diagnostics
-- ---------------------------------------------------------------------------

--- Every finding of every function as a `vim.diagnostic` hint: on its line,
--- coded by its rule, its message prefixed with the function's name.
--- @param results complexity.Analysis[]
--- @return vim.Diagnostic[]
function M.diagnostics(results)
  local out = {}
  for _, entry in ipairs(results) do
    for _, f in ipairs(entry.advice or {}) do
      out[#out + 1] = {
        lnum = f.lnum - 1,
        end_lnum = (f.end_lnum or f.lnum) - 1,
        col = 0,
        severity = vim.diagnostic.severity.HINT,
        source = "complexity",
        code = f.rule,
        message = entry.name .. ": " .. f.message,
      }
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Entry point
-- ---------------------------------------------------------------------------

--- @class complexity.AdviceContext
--- @field lines string[]  the cleaned buffer, nested functions blanked
--- @field raw? string[]   the buffer as written
--- @field span complexity.Span
--- @field ft string|nil
--- @field breakdown {total:integer, points:complexity.Point[]}
--- @field recursion complexity.Recursion|nil
--- @field loops table  { loops, owner } from formula.loops
--- @field allocations {lnum:integer, growth:complexity.Growth}[]
--- @field own_lines integer

--- Every finding for one function, most worth doing first.
--- @param entry complexity.Analysis
--- @param ctx complexity.AdviceContext
--- @return complexity.Finding[]
function M.suggest(entry, ctx)
  local points, total = ctx.breakdown.points, ctx.breakdown.total
  local all = blocks(ctx.lines, ctx.span, points)
  local found = {}
  local function add(f)
    if f then found[#found + 1] = f end
  end

  local deepest = 0
  for _, p in ipairs(points) do
    if p.kind == "structural" then deepest = math.max(deepest, p.level) end
  end
  if total >= NESTING_GATE or deepest >= DEEP_LEVEL then
    add(extract(entry, all, total))
    for _, f in ipairs(guards(entry, all, ctx)) do add(f) end
    for _, f in ipairs(merges(all, ctx.lines)) do add(f) end
  end
  for _, f in ipairs(chains(all, ctx.lines, points)) do add(f) end
  add(memoize(entry, ctx))
  add(nested_loops(ctx))
  add(allocation(ctx))
  add(recursion_depth(ctx))
  add(long_function(entry, ctx))
  for _, f in ipairs(conditions(ctx)) do add(f) end
  add(name_condition(points))
  add(parameters(entry, ctx))
  add(tests(entry))

  table.sort(found, function(a, b)
    if a.weight ~= b.weight then return a.weight > b.weight end
    return a.lnum < b.lnum
  end)
  return found
end

return M
