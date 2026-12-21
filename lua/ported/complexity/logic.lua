--- complexity/logic.lua
--- The boolean layer of a condition, parsed and reasoned about.
---
--- Pure: text in, trees and verdicts out. `formula` counts `and`/`or` with
--- patterns, which says how tangled a condition looks but nothing about what
--- it means. This reads one condition as `and`/`or`/`not` (spelled `&&`, `||`,
--- `!` in C-like languages) over opaque atoms — `x > 1`, `f(a and b)`,
--- `t[i] == nil` — so it can say a condition is always true or false, or that
--- a shorter one tests the same thing.
---
--- Every claim is proved, not pattern-matched: atoms are independent
--- variables, and the truth table over them is the oracle. Independence is
--- the safe side — it never assumes `x.y` implies `x`, so a guard is never
--- dropped. Past `MAX_ATOMS` (2^8 rows) nothing is claimed.
---
--- Not a language grammar. A condition holding a ternary, a lambda, an
--- assignment or a comma is declined (`parse` returns nil) rather than
--- guessed at.
local M = {}

local bit = require("bit")

M.MAX_ATOMS = 8
local TABLE_ATOMS = 12 -- `equivalent` and `truth_table` go a little further

local WORD_OPS = { lua = true, python = true }
local OPEN = { ["("] = ")", ["["] = "]", ["{"] = "}" }

--- Which spellings `ft` uses: words (`and`), symbols (`&&`), or both when
--- the language is unknown.
local function spelling(ft)
  if WORD_OPS[ft] then return { words = true } end
  if ft == nil or ft == "" then return { words = true, symbols = true } end
  return { symbols = true }
end

-- ---------------------------------------------------------------------------
-- Scanning
-- ---------------------------------------------------------------------------

--- The index after the string literal opening at `i`.
local function skip_string(s, i)
  local quote, j = s:sub(i, i), i + 1
  while j <= #s do
    local c = s:sub(j, j)
    if c == "\\" then
      j = j + 2
    elseif c == quote then
      return j + 1
    else
      j = j + 1
    end
  end
  return j
end

--- The index after the bracket opening at `i` closes; nil when it never does.
local function skip_balanced(s, i)
  local stack, j = { OPEN[s:sub(i, i)] }, i + 1
  while j <= #s do
    local c = s:sub(j, j)
    if c == '"' or c == "'" or c == "`" then
      j = skip_string(s, j)
    else
      if OPEN[c] then
        stack[#stack + 1] = OPEN[c]
      elseif c == stack[#stack] then
        stack[#stack] = nil
        if #stack == 0 then return j + 1 end
      elseif c == ")" or c == "]" or c == "}" then
        return nil
      end
      j = j + 1
    end
  end
  return nil
end

--- Call `visit(i, c)` for every character of `s` outside strings and
--- brackets; stop early when it returns a value, and return that.
local function top_level(s, visit)
  local i = 1
  while i <= #s do
    local c = s:sub(i, i)
    if c == '"' or c == "'" or c == "`" then
      i = skip_string(s, i)
    elseif OPEN[c] then
      local found = visit(i, c)
      if found ~= nil then return found end
      i = skip_balanced(s, i) or (#s + 1)
    else
      local found = visit(i, c)
      if found ~= nil then return found end
      i = i + 1
    end
  end
  return nil
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function word_at(s, i, w)
  return s:sub(i, i + #w - 1) == w
    and not s:sub(i - 1, i - 1):match("[%w_]")
    and not s:sub(i + #w, i + #w):match("[%w_]")
end

-- Comparison operators, longest first so `===` is not read as `==`.
local COMPARISONS = { "===", "!==", "==", "~=", "!=", "<=", ">=", "<", ">" }
local NEGATED = { ["~="] = "==", ["!="] = "==", ["!=="] = "===" }

--- Every top-level comparison operator in `s`: { at, op }[].
local function comparisons(s)
  local found = {}
  if not s:find("[=~!<>]") then return found end
  local skip_to = 0
  top_level(s, function(i, c)
    if i < skip_to or not c:match("[=~!<>]") then return nil end
    local two = s:sub(i, i + 1)
    if two == "->" or two == "<<" or two == ">>" or two == "=>" or s:sub(i - 1, i) == "->" then
      skip_to = i + 2
      return nil
    end
    for _, op in ipairs(COMPARISONS) do
      if s:sub(i, i + #op - 1) == op then
        found[#found + 1] = { at = i, op = op }
        skip_to = i + #op
        return nil
      end
    end
    return nil
  end)
  return found
end

-- ---------------------------------------------------------------------------
-- Tokens
-- ---------------------------------------------------------------------------

--- @alias complexity.LogicToken {type:"and"|"or"|"not"|"("|")"|"atom", s:integer, e:integer}

--- `expr` as tokens; nil and a reason for a shape this does not read.
--- @param expr string
--- @param ft? string
--- @return complexity.LogicToken[]|nil, string|nil
function M.tokenize(expr, ft)
  local sp = spelling(ft)
  local tokens, i, n = {}, 1, #expr
  local atom_s, atom_e -- the atom being gathered

  local function flush()
    if atom_s then tokens[#tokens + 1] = { type = "atom", s = atom_s, e = atom_e } end
    atom_s, atom_e = nil, nil
  end
  local function extend(s, e)
    atom_s = atom_s or s
    atom_e = e
  end

  local python = ft == "python"
  while i <= n do
    local c = expr:sub(i, i)
    -- A name is read whole and compared once: testing `and`, `or` and
    -- `not` at every character was most of what parsing cost.
    local name = c:match("[%a_]") and expr:match("^[%w_]+", i)
    local two = expr:sub(i, i + 1)
    if name then
      if sp.words and (name == "and" or name == "or") then
        flush()
        tokens[#tokens + 1] = { type = name, s = i, e = i + #name - 1 }
      elseif sp.words and name == "not" and not atom_s then
        tokens[#tokens + 1] = { type = "not", s = i, e = i + 2 }
      elseif python and (name == "if" or name == "else" or name == "lambda" or name == "for") then
        return nil, "a conditional expression"
      else
        extend(i, i + #name - 1)
      end
      i = i + #name
    elseif c:match("%s") then
      i = i + 1
    elseif c == '"' or c == "'" or c == "`" then
      local after = skip_string(expr, i)
      extend(i, after - 1)
      i = after
    elseif c == "(" and not atom_s then
      tokens[#tokens + 1] = { type = "(", s = i, e = i }
      i = i + 1
    elseif OPEN[c] then
      local after = skip_balanced(expr, i)
      if not after then return nil, "unbalanced " .. c end
      extend(i, after - 1)
      i = after
    elseif c == ")" then
      flush()
      tokens[#tokens + 1] = { type = ")", s = i, e = i }
      i = i + 1
    elseif c == "]" or c == "}" then
      return nil, "unbalanced " .. c
    elseif sp.symbols and (two == "&&" or two == "||") then
      flush()
      tokens[#tokens + 1] = { type = two == "&&" and "and" or "or", s = i, e = i + 1 }
      i = i + 2
    elseif sp.symbols and c == "!" and two ~= "!=" and not atom_s then
      tokens[#tokens + 1] = { type = "not", s = i, e = i }
      i = i + 1
    elseif c == "?" and two ~= "?." and two ~= "??" and expr:sub(i - 1, i) ~= "??" then
      return nil, "a ternary"
    elseif two == "=>" then
      return nil, "a lambda"
    elseif c == "=" and not expr:sub(i - 1, i - 1):match("[=~!<>:]") and two ~= "==" then
      return nil, "an assignment"
    elseif two == ":=" then
      return nil, "an assignment"
    elseif c == "," or c == ";" then
      return nil, "a list"
    else
      local len = two == "==" and 2 or 1
      extend(i, i + len - 1)
      i = i + len
    end
  end
  flush()
  return tokens
end

-- ---------------------------------------------------------------------------
-- Trees
-- ---------------------------------------------------------------------------

--- @class complexity.LogicNode
--- @field kind "atom"|"not"|"and"|"or"|"const"
--- @field key? string        atom: identity (spacing and equality sides normalised)
--- @field text? string       atom: how it reads
--- @field eq? {lhs:string, op:string, rhs:string}  atom: an equality, positive form
--- @field call? boolean      atom: holds a call, so may do something
--- @field precedence? {operand:string, op:string, rhs:string}  atom: `not a == b` read as `(not a) == b`
--- @field arg? complexity.LogicNode
--- @field args? complexity.LogicNode[]
--- @field value? boolean

local function squash(s)
  if not s:find("%s") then return s end
  return (trim(s):gsub("%s+", " "))
end

--- Whether `text` calls something: a `(` straight after a name, `)` or
--- `]`, outside string literals. Lua's `f"s"` / `f{…}` sugar is not read —
--- a string's last letter before its quote looked exactly like it, and
--- every string comparison became a "call" no claim could be made about.
local function has_call(text)
  if not text:find("(", 1, true) then return false end
  local i, prev = 1, ""
  while i <= #text do
    local c = text:sub(i, i)
    if c == '"' or c == "'" or c == "`" then
      i = skip_string(text, i)
      prev = c
    else
      if c == "(" and prev:match("[%w_%]%)]") then return true end
      if not c:match("%s") then prev = c end
      i = i + 1
    end
  end
  return false
end

--- An atom from source text. An equality is kept positive — `a ~= b` is
--- `not (a == b)` — with its sides in a fixed order, so `x == nil`,
--- `nil == x` and `x ~= nil` are one variable.
local function atom(raw)
  local text = squash(raw)
  local node = { kind = "atom", text = text, key = text }
  node.call = has_call(text)
  local found = comparisons(text)
  if #found == 1 then
    local op = found[1].op
    local positive = NEGATED[op] or op
    if positive == "==" or positive == "===" then
      local lhs = trim(text:sub(1, found[1].at - 1))
      local rhs = trim(text:sub(found[1].at + #op))
      if lhs ~= "" and rhs ~= "" then
        local a, b = squash(lhs), squash(rhs)
        if b < a then a, b = b, a end
        node.key = a .. " " .. positive .. " " .. b
        node.eq = { lhs = squash(lhs), op = positive, rhs = squash(rhs) }
        if NEGATED[op] then
          node.text = node.eq.lhs .. " " .. positive .. " " .. node.eq.rhs
          return { kind = "not", arg = node }
        end
      end
    end
  end
  return node
end

local function nary(kind, args)
  local flat = {}
  for _, a in ipairs(args) do
    if a.kind == kind then
      vim.list_extend(flat, a.args)
    else
      flat[#flat + 1] = a
    end
  end
  if #flat == 1 then return flat[1] end
  return { kind = kind, args = flat }
end

--- `expr` as a tree, or nil and why not.
--- @param expr string
--- @param ft? string
--- @return complexity.LogicNode|nil, string|nil
function M.parse(expr, ft)
  local tokens, err = M.tokenize(expr, ft)
  if not tokens then return nil, err end
  if #tokens == 0 then return nil, "empty" end
  local pos = 1
  local tight_not = not (ft == "python") -- `not a == b` is `(not a) == b` everywhere else

  local parse_or

  -- A run of atoms and groups with no operator between them is one atom:
  -- `(a + b) > c`. Its text is the source it covers.
  local function primary()
    local first = tokens[pos]
    if not first or (first.type ~= "atom" and first.type ~= "(") then
      return nil, "expected an operand"
    end
    local s, e, node, pieces = first.s, first.e, nil, 0
    while tokens[pos] and (tokens[pos].type == "atom" or tokens[pos].type == "(") do
      local t = tokens[pos]
      pieces = pieces + 1
      if t.type == "atom" then
        node = atom(expr:sub(t.s, t.e))
        e = t.e
        pos = pos + 1
      else
        pos = pos + 1
        local inner, why = parse_or()
        if not inner then return nil, why end
        if not tokens[pos] or tokens[pos].type ~= ")" then return nil, "unclosed (" end
        node = inner
        e = tokens[pos].e
        pos = pos + 1
      end
    end
    if pieces > 1 then node = atom(expr:sub(s, e)) end
    return node, nil, s, e, pieces == 1 and first.type == "atom"
  end

  local function unary()
    local t = tokens[pos]
    if t and t.type == "not" then
      pos = pos + 1
      local next_token = tokens[pos]
      local operand, why, e, bare
      if next_token and next_token.type == "not" then
        operand, why = unary()
      else
        local _
        operand, why, _, e, bare = primary()
      end
      if not operand then return nil, why end
      -- `not x == nil` outside Python: the `not` takes `x` alone.
      if tight_not and bare and next_token and e then
        local raw = expr:sub(next_token.s, e)
        local found = comparisons(raw)
        if #found > 0 then
          local node = atom(expr:sub(t.s, e))
          node.precedence = {
            operand = trim(raw:sub(1, found[1].at - 1)),
            op = found[1].op,
            rhs = trim(raw:sub(found[1].at + #found[1].op)),
          }
          return node
        end
      end
      return { kind = "not", arg = operand }
    end
    return primary()
  end

  local function parse_and()
    local left, why = unary()
    if not left then return nil, why end
    local args = { left }
    while tokens[pos] and tokens[pos].type == "and" do
      pos = pos + 1
      local right, why2 = unary()
      if not right then return nil, why2 end
      args[#args + 1] = right
    end
    return nary("and", args)
  end

  parse_or = function()
    local left, why = parse_and()
    if not left then return nil, why end
    local args = { left }
    while tokens[pos] and tokens[pos].type == "or" do
      pos = pos + 1
      local right, why2 = parse_and()
      if not right then return nil, why2 end
      args[#args + 1] = right
    end
    return nary("or", args)
  end

  local node, why = parse_or()
  if not node then return nil, why end
  if pos <= #tokens then return nil, "unexpected " .. tokens[pos].type end
  return node
end

-- ---------------------------------------------------------------------------
-- Reading a tree
-- ---------------------------------------------------------------------------

--- Distinct atoms, in the order they first appear.
--- @param node complexity.LogicNode
--- @return complexity.LogicNode[] atoms, table<string, integer> index by key
function M.atoms(node)
  local list, index = {}, {}
  local function walk(n)
    if n.kind == "atom" then
      if not index[n.key] then
        list[#list + 1] = n
        index[n.key] = #list
      end
    elseif n.kind == "not" then
      walk(n.arg)
    elseif n.args then
      for _, a in ipairs(n.args) do walk(a) end
    end
  end
  walk(node)
  return list, index
end

function M.atom_count(node)
  return #(M.atoms(node))
end

--- Atom occurrences: the size of a condition as a reader meets it.
function M.literals(node)
  if node.kind == "atom" then return 1 end
  if node.kind == "not" then return M.literals(node.arg) end
  if node.kind == "const" then return 0 end
  local n = 0
  for _, a in ipairs(node.args) do n = n + M.literals(a) end
  return n
end

--- How many `and`, `or` and `not` a reader passes.
local function operators(node)
  if node.kind == "atom" or node.kind == "const" then return 0, 0 end
  if node.kind == "not" then
    if node.arg.kind == "atom" and node.arg.eq then return 0, 0 end -- `~=` is one operator
    local ops, nots = operators(node.arg)
    return ops + 1, nots + 1
  end
  local ops, nots = #node.args - 1, 0
  for _, a in ipairs(node.args) do
    local o, n = operators(a)
    ops, nots = ops + o, nots + n
  end
  return ops, nots
end

--- `node`'s value when atom `key` is `env[key]`.
--- @param node complexity.LogicNode
--- @param env table<string, boolean>
--- @return boolean
function M.eval(node, env)
  local kind = node.kind
  if kind == "atom" then return env[node.key] == true end
  if kind == "const" then return node.value end
  if kind == "not" then return not M.eval(node.arg, env) end
  if kind == "and" then
    for _, a in ipairs(node.args) do
      if not M.eval(a, env) then return false end
    end
    return true
  end
  for _, a in ipairs(node.args) do
    if M.eval(a, env) then return true end
  end
  return false
end

--- Row `r` of a table over `atoms`: bit k-1 of r, highest atom first, so
--- the rows read in the usual order (first column changes slowest).
local function env_for(atoms, r)
  local env, k = {}, #atoms
  for i, a in ipairs(atoms) do
    env[a.key] = bit.band(bit.rshift(r, k - i), 1) == 1
  end
  return env
end

--- The bit mask of the true rows, as a list of row numbers.
local function minterms(node, atoms)
  local list = {}
  for r = 0, bit.lshift(1, #atoms) - 1 do
    if M.eval(node, env_for(atoms, r)) then list[#list + 1] = r end
  end
  return list
end

--- Every row of `node`'s truth table; nil past `TABLE_ATOMS` atoms.
--- @param node complexity.LogicNode
--- @return {atoms:string[], rows:{values:boolean[], result:boolean}[]}|nil
function M.truth_table(node)
  local atoms = M.atoms(node)
  if #atoms > TABLE_ATOMS then return nil end
  local names, rows = {}, {}
  for i, a in ipairs(atoms) do names[i] = a.text end
  for r = 0, bit.lshift(1, #atoms) - 1 do
    local env, values = env_for(atoms, r), {}
    for i, a in ipairs(atoms) do values[i] = env[a.key] end
    rows[#rows + 1] = { values = values, result = M.eval(node, env) }
  end
  return { atoms = names, rows = rows }
end

--- Whether two trees agree on every row; nil when they hold too many atoms
--- between them to check.
function M.equivalent(a, b)
  local atoms, seen = {}, {}
  for _, list in ipairs({ (M.atoms(a)), (M.atoms(b)) }) do
    for _, x in ipairs(list) do
      if not seen[x.key] then
        seen[x.key] = true
        atoms[#atoms + 1] = x
      end
    end
  end
  if #atoms > TABLE_ATOMS then return nil end
  for r = 0, bit.lshift(1, #atoms) - 1 do
    local env = env_for(atoms, r)
    if M.eval(a, env) ~= M.eval(b, env) then return false end
  end
  return true
end

-- ---------------------------------------------------------------------------
-- Minimising: Quine–McCluskey, then factoring
-- ---------------------------------------------------------------------------

local popcount = require("ported.utils.bitset").popcount

--- Prime implicants of the true rows, as { value, dash } cubes: a set bit
--- in `dash` is an atom the cube does not care about.
local function prime_implicants(rows)
  local current, primes = {}, {}
  for _, r in ipairs(rows) do current[#current + 1] = { value = r, dash = 0 } end
  while #current > 0 do
    local next_level, merged, seen = {}, {}, {}
    for i = 1, #current do
      for j = i + 1, #current do
        local a, b = current[i], current[j]
        if a.dash == b.dash then
          local diff = bit.bxor(a.value, b.value)
          if popcount(diff) == 1 then
            merged[i], merged[j] = true, true
            local cube = { value = bit.band(a.value, bit.bnot(diff)), dash = bit.bor(a.dash, diff) }
            local key = cube.value .. ":" .. cube.dash
            if not seen[key] then
              seen[key] = true
              next_level[#next_level + 1] = cube
            end
          end
        end
      end
    end
    for i, cube in ipairs(current) do
      if not merged[i] then primes[#primes + 1] = cube end
    end
    current = next_level
  end
  return primes
end

local function covers(cube, r)
  return bit.band(bit.bxor(cube.value, r), bit.bnot(cube.dash)) == 0
end

--- Essential primes first, then the prime covering the most rows left
--- (fewest literals on a tie). Greedy past the essentials: not always the
--- smallest cover, always a correct one.
local function cover(primes, rows, k)
  local chosen, left = {}, {}
  for _, r in ipairs(rows) do left[r] = true end
  local function take(p)
    chosen[#chosen + 1] = p
    for _, r in ipairs(rows) do
      if covers(p, r) then left[r] = nil end
    end
  end
  for _, r in ipairs(rows) do
    local only, count = nil, 0
    for _, p in ipairs(primes) do
      if covers(p, r) then only, count = p, count + 1 end
    end
    if count == 1 and left[r] then take(only) end
  end
  while next(left) do
    local best, best_n, best_lits
    for _, p in ipairs(primes) do
      local n = 0
      for r in pairs(left) do
        if covers(p, r) then n = n + 1 end
      end
      local lits = k - popcount(p.dash)
      if n > 0 and (not best or n > best_n or (n == best_n and lits < best_lits)) then
        best, best_n, best_lits = p, n, lits
      end
    end
    take(best)
  end
  return chosen
end

--- A cube as literals { index, negated }, in first-appearance order.
local function literals_of(cube, k)
  local out = {}
  for i = 1, k do
    local b = bit.lshift(1, k - i)
    if bit.band(cube.dash, b) == 0 then
      out[#out + 1] = { index = i, negated = bit.band(cube.value, b) == 0 }
    end
  end
  return out
end

local function literal_node(lit, atoms)
  local a = atoms[lit.index]
  if lit.negated then return { kind = "not", arg = a } end
  return a
end

local function lit_id(lit)
  return (lit.negated and -1 or 1) * lit.index
end

--- Products as a tree, pulling the most shared literal out first:
--- `a b + a c` → `a (b + c)`. Ties go to the earliest atom, so a guard
--- stays in front of what it guards.
local function factor(products, atoms)
  if #products == 1 then
    local parts = {}
    for _, lit in ipairs(products[1]) do parts[#parts + 1] = literal_node(lit, atoms) end
    return nary("and", parts)
  end
  local counts, best, best_n = {}, nil, 1
  for _, p in ipairs(products) do
    for _, lit in ipairs(p) do
      local id = lit_id(lit)
      counts[id] = (counts[id] or 0) + 1
      if counts[id] > best_n or (counts[id] == best_n and best and lit.index < best.index) then
        best, best_n = lit, counts[id]
      end
    end
  end
  if not best then
    local parts = {}
    for _, p in ipairs(products) do parts[#parts + 1] = factor({ p }, atoms) end
    return nary("or", parts)
  end
  local with, without, id = {}, {}, lit_id(best)
  for _, p in ipairs(products) do
    local rest, has = {}, false
    for _, lit in ipairs(p) do
      if lit_id(lit) == id then has = true else rest[#rest + 1] = lit end
    end
    if has then with[#with + 1] = rest else without[#without + 1] = p end
  end
  local inner
  for _, rest in ipairs(with) do
    if #rest == 0 then inner = false end -- `a + a b` = `a`; QM never makes it
  end
  local grouped = literal_node(best, atoms)
  if inner ~= false then grouped = nary("and", { grouped, factor(with, atoms) }) end
  if #without == 0 then return grouped end
  return nary("or", { grouped, factor(without, atoms) })
end

local function sum_of_products(rows, atoms)
  local k = #atoms
  local chosen = cover(prime_implicants(rows), rows, k)
  local products = {}
  for _, cube in ipairs(chosen) do products[#products + 1] = literals_of(cube, k) end
  table.sort(products, function(a, b)
    for i = 1, math.min(#a, #b) do
      if a[i].index ~= b[i].index then return a[i].index < b[i].index end
    end
    return #a < #b
  end)
  return products
end

--- `not` over a tree, pushed down to the atoms (De Morgan).
local function negate(node)
  if node.kind == "not" then return node.arg end
  if node.kind == "atom" then return { kind = "not", arg = node } end
  if node.kind == "const" then return { kind = "const", value = not node.value } end
  local parts = {}
  for i, a in ipairs(node.args) do parts[i] = negate(a) end
  return nary(node.kind == "and" and "or" or "and", parts)
end

--- `node` with every `and`/`or` reading its parts in the order their
--- first atom appears in the original. Factoring pulls the most shared
--- test to the front; that put `best.score == …` ahead of `not best`.
local function in_source_order(node, index)
  local function first(n)
    if n.kind == "atom" then return index[n.key] or math.huge end
    if n.kind == "not" then return first(n.arg) end
    if n.kind == "const" then return 0 end
    local m = math.huge
    for _, a in ipairs(n.args) do m = math.min(m, first(a)) end
    return m
  end
  local function go(n)
    if n.kind == "not" then return { kind = "not", arg = go(n.arg) } end
    if not n.args then return n end
    local parts = {}
    for i, a in ipairs(n.args) do parts[i] = { node = go(a), at = first(a), i = i } end
    table.sort(parts, function(x, y)
      if x.at ~= y.at then return x.at < y.at end
      return x.i < y.i
    end)
    local args = {}
    for i, p in ipairs(parts) do args[i] = p.node end
    return { kind = n.kind, args = args }
  end
  return go(node)
end

local function cost(node)
  local ops, nots = operators(node)
  return { M.literals(node), ops, nots }
end

local function cheaper(a, b)
  for i = 1, 3 do
    if a[i] ~= b[i] then return a[i] < b[i] end
  end
  return false
end

--- The shortest tree found that tests the same thing: `node` itself, its
--- sum of products factored, or the negation of its complement's. Past
--- `MAX_ATOMS` atoms, `node` unchanged.
--- @param node complexity.LogicNode
--- @return complexity.LogicNode
function M.minimize(node)
  local atoms = M.atoms(node)
  if #atoms > M.MAX_ATOMS then return node end
  local trues = minterms(node, atoms)
  local all = bit.lshift(1, #atoms)
  if #trues == 0 then return { kind = "const", value = false } end
  if #trues == all then return { kind = "const", value = true } end

  local falses, is_true = {}, {}
  for _, r in ipairs(trues) do is_true[r] = true end
  for r = 0, all - 1 do
    if not is_true[r] then falses[#falses + 1] = r end
  end

  local _, index = M.atoms(node)
  local best, best_cost = node, cost(node)
  for _, candidate in ipairs({
    in_source_order(factor(sum_of_products(trues, atoms), atoms), index),
    in_source_order(negate(factor(sum_of_products(falses, atoms), atoms)), index),
  }) do
    local c = cost(candidate)
    if cheaper(c, best_cost) then best, best_cost = candidate, c end
  end
  return best
end

-- ---------------------------------------------------------------------------
-- Writing a tree back
-- ---------------------------------------------------------------------------

local function negated_op(op, ft)
  if op == "===" then return "!==" end
  return ft == "lua" and "~=" or "!="
end

--- An atom reads alone after `not` only when it is one operand: a name, a
--- call, an index — nothing a `not` could bind tighter than.
local function simple(text)
  return top_level(text, function(_, c)
    if c:match("[%s=~!<>+%-*/%%&|^]") then return false end
    return nil
  end) == nil
end

--- `node` in `ft`'s spelling, with parentheses only where precedence needs
--- them.
--- @param node complexity.LogicNode
--- @param ft? string
--- @return string
function M.render(node, ft)
  local words = spelling(ft).words and not spelling(ft).symbols
  local AND, OR = words and " and " or " && ", words and " or " or " || "
  local function go(n, parent)
    if n.kind == "atom" then return n.text end
    if n.kind == "const" then
      if ft == "python" then return n.value and "True" or "False" end
      return n.value and "true" or "false"
    end
    if n.kind == "not" then
      local a = n.arg
      if a.kind == "atom" and a.eq then
        return a.eq.lhs .. " " .. negated_op(a.eq.op, ft) .. " " .. a.eq.rhs
      end
      local inner = go(a, "not")
      if a.kind == "atom" and not simple(a.text) or a.kind == "and" or a.kind == "or" then
        inner = "(" .. inner .. ")"
      end
      return (words and "not " or "!") .. inner
    end
    local parts = {}
    for i, a in ipairs(n.args) do parts[i] = go(a, n.kind) end
    local s = table.concat(parts, n.kind == "and" and AND or OR)
    if parent == "and" and n.kind == "or" then s = "(" .. s .. ")" end
    return s
  end
  return go(node, nil)
end

-- ---------------------------------------------------------------------------
-- Verdicts
-- ---------------------------------------------------------------------------

--- @class complexity.LogicCheck
--- @field node complexity.LogicNode
--- @field atoms integer
--- @field literals integer
--- @field constant? boolean   always this value, whatever the atoms are
--- @field simpler? string     a shorter condition testing the same thing
--- @field saves? integer      atoms fewer in `simpler`
--- @field precedence? string  `not a == b` (Lua/C) — what was likely meant

local function call_counts(node)
  local counts = {}
  local function walk(n)
    if n.kind == "atom" then
      if n.call then counts[n.key] = (counts[n.key] or 0) + 1 end
    elseif n.kind == "not" then
      walk(n.arg)
    elseif n.args then
      for _, a in ipairs(n.args) do walk(a) end
    end
  end
  walk(node)
  return counts
end

local function same_calls(a, b)
  local ca, cb = call_counts(a), call_counts(b)
  for k, v in pairs(ca) do
    if cb[k] ~= v then return false end
  end
  for k in pairs(cb) do
    if not ca[k] then return false end
  end
  return true
end

--- Which atoms `node` reads on one row, short-circuiting as the language does.
local function reads(node, env, seen)
  local kind = node.kind
  if kind == "atom" then
    seen[node.key] = true
    return env[node.key] == true
  end
  if kind == "const" then return node.value end
  if kind == "not" then return not reads(node.arg, env, seen) end
  local stop = kind == "or"
  for _, a in ipairs(node.args) do
    if reads(a, env, seen) == stop then return stop end
  end
  return not stop
end

--- Atoms that are not safe to read early: calls, and fields of something
--- the condition also tests (`best.score` beside `best` or `best == nil`).
local function guarded(atoms)
  local roots = {}
  for _, a in ipairs(atoms) do
    roots[#roots + 1] = a.text
    if a.eq then
      roots[#roots + 1] = a.eq.lhs
      roots[#roots + 1] = a.eq.rhs
    end
  end
  local out = {}
  for _, a in ipairs(atoms) do
    if a.call then out[a.key] = true end
    for _, root in ipairs(roots) do
      if root:match("^[%w_.:]+$") and root ~= a.text then
        local at = 1
        while true do
          local s, e = a.text:find(root, at, true)
          if not s then break end
          local before, after = a.text:sub(s - 1, s - 1), a.text:sub(e + 1, e + 1)
          if not before:match("[%w_.:]") and after:match("^[.:%[]") then
            out[a.key] = true
            break
          end
          at = e + 1
        end
      end
    end
  end
  return out
end

--- Whether `rewrite` can stand in for `original` at run time, not just in
--- the algebra: on no row does it read a guarded atom the original would
--- not have reached.
--- @param original complexity.LogicNode
--- @param rewrite complexity.LogicNode
--- @return boolean
function M.safe_rewrite(original, rewrite)
  local atoms = M.atoms(original)
  if #atoms > TABLE_ATOMS then return false end
  local sensitive = guarded(atoms)
  if next(sensitive) == nil then return true end
  for r = 0, bit.lshift(1, #atoms) - 1 do
    local env = env_for(atoms, r)
    local before, after = {}, {}
    reads(original, env, before)
    reads(rewrite, env, after)
    for key in pairs(after) do
      if sensitive[key] and not before[key] then return false end
    end
  end
  return true
end

local function precedence_fix(node, ft)
  local found
  local function walk(n)
    if found then return end
    if n.kind == "atom" and n.precedence then
      local p = n.precedence
      local positive = NEGATED[p.op] or p.op
      if p.op == positive and (positive == "==" or positive == "===") then
        found = p.operand .. " " .. negated_op(positive, ft) .. " " .. p.rhs
      elseif p.op ~= positive then
        found = p.operand .. " " .. positive .. " " .. p.rhs
      else
        local words = spelling(ft).words and not spelling(ft).symbols
        found = (words and "not (" or "!(") .. p.operand .. " " .. p.op .. " " .. p.rhs .. ")"
      end
    elseif n.kind == "not" then
      walk(n.arg)
    elseif n.args then
      for _, a in ipairs(n.args) do walk(a) end
    end
  end
  walk(node)
  return found
end

--- Whether a `not` holds another one somewhere inside: `not (not a and b)`.
--- A `~=` is not a `not` to a reader, so `not (a ~= b)` does not count.
local function nested_not(node)
  local function plain_not(n)
    return n.kind == "not" and not (n.arg.kind == "atom" and n.arg.eq)
  end
  local function has(n, inside)
    if plain_not(n) then
      if inside then return true end
      return has(n.arg, true)
    end
    if n.kind == "not" then return false end
    for _, a in ipairs(n.args or {}) do
      if has(a, inside) then return true end
    end
    return false
  end
  return has(node, false)
end

--- Whether `check` could have anything to say about `expr`, read from its
--- text alone, so most conditions are never parsed. A constant or a shorter
--- form needs an atom twice, and an atom twice means some name twice; a
--- `not` inside a `not` needs two; `not x == y` needs a `not` and a
--- comparison. May say yes needlessly; never no to a finding (spec'd
--- against `check` over random conditions).
--- @param expr string
--- @return boolean
function M.worth_checking(expr)
  local nots = 0
  for at in expr:gmatch("()!") do
    if expr:sub(at + 1, at + 1) ~= "=" then nots = nots + 1 end
  end
  for _ in expr:gmatch("%f[%w_]not%f[^%w_]") do nots = nots + 1 end
  if nots >= 2 or (nots == 1 and expr:find("[=~<>]")) then return true end
  local seen = {}
  for name in expr:gmatch("[%w_]+") do
    if name ~= "and" and name ~= "or" and name ~= "not" then
      if seen[name] then return true end
      seen[name] = true
    end
  end
  return false
end

--- What can be said about one condition; nil when it does not parse.
--- A rewrite is offered only when it has fewer atoms, or as many and sheds
--- a `not` inside a `not` — plain De Morgan (`not (a or b)` → `not a and
--- not b`) is taste, and was most of what a looser rule found in this repo —
--- and calls every function exactly as often as the original does; a
--- constant is claimed only when no atom is a call.
--- @param expr string
--- @param ft? string
--- @return complexity.LogicCheck|nil
function M.check(expr, ft)
  local node = M.parse(expr, ft)
  if not node then return nil end
  local atoms = M.atoms(node)
  local result = {
    node = node,
    atoms = #atoms,
    literals = M.literals(node),
    precedence = precedence_fix(node, ft),
  }
  if #atoms > M.MAX_ATOMS then return result end
  -- Each atom once: every one decides some row, so nothing is shorter and
  -- nothing is constant — most conditions, settled without a table.
  if result.literals == #atoms and not nested_not(node) then return result end

  local small = M.minimize(node)
  if small.kind == "const" then
    for _, a in ipairs(atoms) do
      if a.call then return result end
    end
    result.constant = small.value
    return result
  end
  if not same_calls(node, small) or not M.safe_rewrite(node, small) then return result end
  local lits, small_lits = result.literals, M.literals(small)
  if small_lits < lits or (small_lits == lits and nested_not(node) and not nested_not(small)) then
    result.simpler = M.render(small, ft)
    result.saves = lits - small_lits
  end
  return result
end

-- ---------------------------------------------------------------------------
-- Finding the condition in a statement
-- ---------------------------------------------------------------------------

local PAREN_FTS = {
  c = true, cpp = true, java = true, javascript = true, typescript = true,
  javascriptreact = true, typescriptreact = true, cs = true, kotlin = true,
  php = true, dart = true, scala = true, groovy = true, objc = true,
}

local HEADERS = {
  lua = { "if", "elseif", "while", "until" },
  python = { "if", "elif", "while" },
}
local DEFAULT_HEADERS = { "if", "while" }

local MAX_JOIN = 8

--- The text after the header keyword on `line`, or nil when `line` opens
--- no condition.
local function after_keyword(line, ft)
  local body = line:gsub("^%s*}?%s*", "")
  if ft ~= "lua" and ft ~= "python" then body = body:gsub("^else%s+", "") end
  for _, w in ipairs(HEADERS[ft] or DEFAULT_HEADERS) do
    if word_at(body, 1, w) then
      local rest = body:sub(#w + 1)
      if rest:match("^%s*let%f[^%w_]") or rest:match("^%s*case%f[^%w_]") then return nil end
      return rest, w
    end
  end
  return nil
end

--- The condition the statement starting on line `lnum` tests: its text and
--- the lines it spans. Only conditions — `if`, `elseif`/`elif`, `while`,
--- `until` — never a value (`x = a and b or c` is Lua's ternary, not a test).
--- @param lines string[]
--- @param lnum integer
--- @param ft? string
--- @return {text:string, lnum:integer, end_lnum:integer}|nil
function M.condition_at(lines, lnum, ft)
  local line = lines[lnum]
  if not line then return nil end
  local rest, keyword = after_keyword(line, ft)
  if not rest then return nil end

  local joined, last = rest, lnum
  local function more()
    local nxt = lines[last + 1]
    if not nxt or last - lnum >= MAX_JOIN then return false end
    joined = joined .. " " .. trim(nxt)
    last = last + 1
    return true
  end
  local is_continuation = require("ported.complexity.formula").is_continuation
  -- A header that ends in its block opener is whole: nothing to join.
  local complete = rest:find("%f[%w_]then%s*$") or rest:find("%f[%w_]do%s*$")
    or rest:find("[:{]%s*$") or rest:find("%f[%w_]end%s*$")
  while not complete and lines[last + 1] and is_continuation(lines[last + 1], lines[last]) do
    if not more() then break end
  end

  local text
  local body = trim(joined)
  if PAREN_FTS[ft] or (not HEADERS[ft] and body:sub(1, 1) == "(" and ft ~= "go" and ft ~= "rust" and ft ~= "swift") then
    if body:sub(1, 1) ~= "(" then return nil end
    local after = skip_balanced(body, 1)
    if not after then return nil end
    text = body:sub(2, after - 2)
  elseif ft == "lua" then
    local stop = keyword == "while" and "do" or "then"
    local at = body:find("%f[%w_]" .. stop .. "%f[^%w_]")
    if at and body:sub(1, at):find("[\"'`%(%[{]") then
      at = top_level(body, function(i) return word_at(body, i, stop) and i or nil end)
    end
    if keyword == "until" then at = nil end
    text = at and body:sub(1, at - 1) or body
  elseif ft == "python" then
    local at = top_level(body, function(i, c)
      return c == ":" and body:sub(i + 1, i + 1) ~= "=" and i or nil
    end)
    text = at and body:sub(1, at - 1) or body
  else
    local at = top_level(body, function(i, c) return c == "{" and i or nil end)
    text = at and body:sub(1, at - 1) or body
    local semi
    top_level(text, function(i, c) if c == ";" then semi = i end end)
    if semi then text = text:sub(semi + 1) end
  end
  text = trim(text)
  if text == "" then return nil end
  return { text = text, lnum = lnum, end_lnum = last }
end

--- A line fit for `condition_at`: the raw text wherever cleaning left
--- something, so comments are gone but string contents are back — cleaned
--- text turns `"a"` and `"b"` into the same `"x"`, and two different tests
--- into one.
--- @param raw string
--- @param clean string
--- @return string
function M.readable(raw, clean)
  if raw == clean or #raw ~= #clean then return clean end
  local out = {}
  for i = 1, #raw do
    out[i] = clean:byte(i) == 32 and " " or raw:sub(i, i)
  end
  return table.concat(out)
end

return M
