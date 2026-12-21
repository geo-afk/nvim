--- A directed graph as a bit matrix, and the four things everything asks of one.
---
--- Three features here hold a graph of exactly the same shape — a Makefile's
--- targets, a binary's functions, a project's tasks — numbered nodes with
--- their rows kept as bitsets, so folding one row into another is a `bor` per
--- thirty-two nodes rather than a table index per node. Each of them had
--- written its own transpose, and two of them their own topological sort and
--- closure. They are not feature logic: "turn every edge around" and "what
--- order can these be done in" are properties of the matrix, and a copy per
--- feature is three places for the same off-by-one to hide.
---
--- The shape, which is the whole interface:
---
---   { size   = how many nodes,
---     names  = index -> name,
---     index  = name -> index,
---     rows   = index -> bitset of what that node points at }
---
--- Anything else a feature keeps on its graph — attributes, addresses, flags
--- — comes along through `transpose` untouched, so a caller gets its own
--- graph back rather than a stripped one.
---
--- Pure: a graph in, a graph or an order out, and nothing modified.
local bit = require("bit")
local bitset = require("ported.utils.bitset")

local M = {}

--- The keys this module owns. Everything else on a graph belongs to whoever
--- built it.
local RESERVED = { size = true, names = true, index = true, rows = true }

-- ---------------------------------------------------------------------------
-- Turning the edges around
-- ---------------------------------------------------------------------------

--- The names a row points at, sorted.
--- @param graph table
--- @param row table  a bitset of `graph.size` bits
--- @return string[]
function M.names(graph, row)
  local found = {}
  for position in bitset.each(row) do found[#found + 1] = graph.names[position] end
  table.sort(found)
  return found
end

--- The transpose: an edge from a to b becomes an edge from b to a.
---
--- "What depends on this" is a *column* of the matrix, which costs a pass
--- over every row to read. It is a row of the transpose, which costs a bit
--- test — so a question asked for every node is asked once of the transpose
--- instead of n times of the original.
--- @param graph table
--- @return table
function M.transpose(graph)
  local rows = {}
  for index = 1, graph.size do rows[index] = bitset.new(graph.size) end
  for from = 1, graph.size do
    for to in bitset.each(graph.rows[from]) do bitset.set(rows[to], from) end
  end

  local out = {}
  for key, value in pairs(graph) do
    if not RESERVED[key] then out[key] = value end
  end
  out.size = graph.size
  out.names = graph.names
  out.index = graph.index
  out.rows = rows
  return out
end

-- ---------------------------------------------------------------------------
-- Reachability
-- ---------------------------------------------------------------------------

--- The transitive closure: for each node, everything it can reach.
---
--- Warshall over bitsets. The operations are lifted out of the module table
--- and the loop body is written out rather than calling `bitset.test` and
--- `bitset.union`. That is not premature: measured at n=800 the call overhead
--- was most of the run, and the speedup over a boolean matrix was falling as
--- the graph grew instead of holding — three function calls per row, n² times
--- over, will do that. Inlined, the ratio stops depending on the size.
---
--- `runner.graph` computes its closure by repeatedly squaring the matrix
--- instead, and deliberately: a task pipeline is wide and shallow, so
--- doubling every row's reach reaches the fixed point in two products where
--- Warshall always costs n passes. A build graph and a call graph are neither
--- wide nor shallow, and this is the right one for them.
--- @param graph table
--- @return table[]  index -> bitset of everything that node reaches
function M.closure(graph)
  local size = graph.size
  local reach = {}
  for index = 1, size do reach[index] = bitset.copy(graph.rows[index]) end
  if size == 0 then return reach end

  -- One less than the number of words, because the array is zero-based.
  local words = bitset.words(size) - 1
  local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

  for k = 1, size do
    local through = reach[k]
    -- Which word of a row holds bit k, and the mask to test it with.
    local k_word = rshift(k - 1, 5)
    local k_mask = lshift(1, band(k - 1, 31))

    local source = through.words
    for i = 1, size do
      local row = reach[i].words
      -- If i reaches k, then i reaches everything k reaches: one `bor` per
      -- thirty-two nodes, which is the point of the whole representation.
      -- The words are read and written straight out of the `uint32_t[]` a
      -- set holds; `bitset.union` would be the same loop plus a check of
      -- whether anything changed, which Warshall does not ask here.
      if band(row[k_word], k_mask) ~= 0 then
        for word = 0, words do row[word] = bor(row[word], source[word]) end
      end
    end
  end
  return reach
end

--- Everything `sources` reaches, as one bitset over node indices.
---
--- A traversal, not a closure. The closure answers this for *every* node at
--- O(n³/32), and the two callers that wanted it wanted it for one node —
--- "what does changing this rebuild" — or for a handful — "what do these
--- goals pull in". On a graph of eight thousand nodes the closure takes four
--- and a half seconds; this is O(n + e), and it crosses a chain of twenty
--- thousand in a few milliseconds. It is the same mistake `M.cycles` used to
--- make, one level down.
---
--- Not reflexive, matching the closure it replaces: a source appears in the
--- answer only when a path leads back to it. A caller that wants the sources
--- included says so by setting their bits, which is what `make.graph`'s
--- `reachable` does and what its `impact` deliberately does not.
---
--- Iterative, with its own stack in a table, for the reason `M.cycles` is:
--- the recursive spelling is shorter and on a twenty-thousand-node chain it
--- is twenty thousand frames deep.
--- @param graph table
--- @param sources number[]  node indices
--- @return table  a bitset over node indices
function M.reachable_from(graph, sources)
  local reached = bitset.new(graph.size)
  local stack, top = {}, 0

  for _, source in ipairs(sources) do
    local row = graph.rows[source]
    if row then
      -- The first step is taken without marking the source, which is what
      -- keeps this non-reflexive: the source is reached only if something it
      -- leads to leads back.
      for index in bitset.each(row) do
        if not bitset.test(reached, index) then
          bitset.set(reached, index)
          top = top + 1
          stack[top] = index
        end
      end
    end
  end

  while top > 0 do
    local node = stack[top]
    top = top - 1
    local row = graph.rows[node]
    if row then
      for index in bitset.each(row) do
        if not bitset.test(reached, index) then
          bitset.set(reached, index)
          top = top + 1
          stack[top] = index
        end
      end
    end
  end

  return reached
end

--- Every node that sits on a cycle.
---
--- "Can this node reach itself" is the definition, and taking the transitive
--- closure to answer it is the obvious reading — it is what this was. The
--- closure costs n² iterations before a single edge is looked at, though, and
--- the question does not need it: a node reaches itself exactly when it is in
--- a strongly connected component of more than one node, or points at itself.
--- Tarjan's algorithm finds every component in one pass over the nodes and
--- the edges, so this is O(n + e) where it was O(n³/32) in the worst case and
--- O(n²) even on a graph with no edges at all.
---
--- The difference is not academic. A thousand-node build graph spent most of
--- a 57 ms `make.analyse.diagnose` in the closure, on every keystroke in the
--- Makefile; a twenty-thousand-node chain — a generated dependency file,
--- which is exactly the kind that gets large — took nearly two minutes.
--- `test/utils_digraph_spec.lua` holds this against the closure reading on a
--- thousand random graphs, because the two must agree exactly, down to the
--- order the names come back in.
---
--- Iterative rather than recursive, with the search's own stack in a table:
--- the recursive spelling is shorter, and on that twenty-thousand-node chain
--- it is twenty thousand frames deep.
---
--- Left in one piece. The two halves of the inner branch are Tarjan's own
--- two phases — descend into the next successor, or finish this node — and
--- they read like a decomposition waiting to happen, but the six pieces of
--- state they share (the two numbers per node, the component stack, its
--- membership set, the frames and the counter) are shared by both and by
--- nothing else. Splitting them means a table of six fields threaded through
--- the hottest loop of a graph algorithm, which is a worse description of
--- one thing rather than a good description of two.
--- @param graph table
--- @return string[]
function M.cycles(graph)
  local size = graph.size or 0
  local on_cycle = {}

  -- Tarjan's two numbers per node: when it was discovered, and the oldest
  -- discovery reachable from it. A node whose own number is the oldest it can
  -- reach is the root of a component.
  local discovered, oldest = {}, {}
  local component, in_component = {}, {}
  local counter = 0

  -- The depth-first search's stack, each frame a node and how far through its
  -- successors the search has got.
  local frames = {}

  --- What `node` points at, as a list, read once per node.
  local function successors(node)
    local out = {}
    for to in bitset.each(graph.rows[node]) do out[#out + 1] = to end
    return out
  end

  for root = 1, size do
    if not discovered[root] then
      counter = counter + 1
      discovered[root], oldest[root] = counter, counter
      component[#component + 1] = root
      in_component[root] = true
      frames[#frames + 1] = { node = root, edges = successors(root), at = 1 }

      while #frames > 0 do
        local frame = frames[#frames]
        local node = frame.node

        if frame.at <= #frame.edges then
          local next_node = frame.edges[frame.at]
          frame.at = frame.at + 1

          -- A node pointing at itself reaches itself, and is a component of
          -- one — the single case the component size does not catch.
          if next_node == node then on_cycle[node] = true end

          if not discovered[next_node] then
            counter = counter + 1
            discovered[next_node], oldest[next_node] = counter, counter
            component[#component + 1] = next_node
            in_component[next_node] = true
            frames[#frames + 1] = { node = next_node, edges = successors(next_node), at = 1 }
          elseif in_component[next_node] and discovered[next_node] < oldest[node] then
            -- An edge back into the component being built: the oldest thing
            -- this node can reach is at least that old.
            oldest[node] = discovered[next_node]
          end
        else
          frames[#frames] = nil

          if oldest[node] == discovered[node] then
            -- The root of a component: everything above it on the component
            -- stack belongs to it. More than one of them means every one is
            -- on a cycle through the others.
            local members = {}
            repeat
              local member = component[#component]
              component[#component] = nil
              in_component[member] = false
              members[#members + 1] = member
            until members[#members] == node
            if #members > 1 then
              for _, member in ipairs(members) do on_cycle[member] = true end
            end
          end

          -- Carry what this node could reach back to the node that reached it.
          local parent = frames[#frames]
          if parent and oldest[node] < oldest[parent.node] then
            oldest[parent.node] = oldest[node]
          end
        end
      end
    end
  end

  -- In the graph's own numbering, which is its sorted names: the answer is
  -- read by people and compared between runs.
  local found = {}
  for index = 1, size do
    if on_cycle[index] then found[#found + 1] = graph.names[index] end
  end
  return found
end

-- ---------------------------------------------------------------------------
-- Order
-- ---------------------------------------------------------------------------

--- An order in which every node comes after everything it points at.
---
--- Kahn's algorithm, where a node is ready once everything in its row has
--- been emitted. Ties are broken by name rather than by whichever edge was
--- discovered first, so the order — and any diagram laid out from it — is the
--- same on every run.
--- @param graph table
--- @return string[]|nil order, string[]|nil cycle  the cycle when there is no order
function M.topological(graph)
  local remaining, dependents = {}, {}
  for index = 1, graph.size do
    remaining[index] = bitset.count(graph.rows[index])
    dependents[index] = {}
  end
  for from = 1, graph.size do
    for to in bitset.each(graph.rows[from]) do
      dependents[to][#dependents[to] + 1] = from
    end
  end

  local ready = {}
  for index = 1, graph.size do
    if remaining[index] == 0 then ready[#ready + 1] = index end
  end
  table.sort(ready, function(left, right) return graph.names[left] < graph.names[right] end)

  local order = {}
  while #ready > 0 do
    local index = table.remove(ready, 1)
    order[#order + 1] = graph.names[index]

    local freed = {}
    for _, dependent in ipairs(dependents[index]) do
      remaining[dependent] = remaining[dependent] - 1
      if remaining[dependent] == 0 then freed[#freed + 1] = dependent end
    end
    -- Merged in name order rather than appended, so the result does not
    -- depend on the order edges happened to be discovered in.
    for _, candidate in ipairs(freed) do ready[#ready + 1] = candidate end
    table.sort(ready, function(left, right) return graph.names[left] < graph.names[right] end)
  end

  if #order < graph.size then return nil, M.cycles(graph) end
  return order
end

return M
