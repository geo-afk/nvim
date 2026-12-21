-- Lightweight coupling/graph panel adapter over ui.picker (replaces 25-file source graph/).
local M = {}

local PALETTE = {
  "DiagnosticInfo",
  "DiagnosticOk",
  "DiagnosticWarn",
  "Constant",
  "Function",
  "Type",
  "Keyword",
}

function M.rainbow()
  return function(i)
    return PALETTE[((tonumber(i) or 0) % #PALETTE) + 1]
  end, "Comment"
end

---@param opts { graph: table, title?: string|string[], describe?: fun(node: table): string, on_select?: fun(node: table), name?: string }
function M.open(opts)
  opts = opts or {}
  local g = opts.graph or { nodes = {}, edges = {} }
  local by_id = {}
  local degree = {}
  local neighbors = {}

  for _, node in ipairs(g.nodes or {}) do
    by_id[node.id] = node
    degree[node.id] = 0
    neighbors[node.id] = {}
  end

  for _, edge in ipairs(g.edges or {}) do
    local a, b = edge.from or edge.a, edge.to or edge.b
    if a and b then
      degree[a] = (degree[a] or 0) + 1
      degree[b] = (degree[b] or 0) + 1
      local w = edge.weight or edge.label
      neighbors[a] = neighbors[a] or {}
      neighbors[b] = neighbors[b] or {}
      neighbors[a][#neighbors[a] + 1] = { id = b, weight = w }
      neighbors[b][#neighbors[b] + 1] = { id = a, weight = w }
    end
  end

  local items = {}
  for _, node in ipairs(g.nodes or {}) do
    local rels = neighbors[node.id] or {}
    table.sort(rels, function(x, y)
      return (tonumber(x.weight) or 0) > (tonumber(y.weight) or 0)
    end)
    local top = {}
    for i = 1, math.min(4, #rels) do
      local target = by_id[rels[i].id]
      local name = target and (target.label or target.id) or rels[i].id
      top[#top + 1] = rels[i].weight and (name .. "(" .. tostring(rels[i].weight) .. ")") or name
    end
    items[#items + 1] = {
      label = node.label or node.id,
      detail = #top > 0 and ("⇄ " .. table.concat(top, ", ")) or (node.detail or ""),
      node = node,
      degree = degree[node.id] or 0,
    }
  end

  table.sort(items, function(a, b)
    if a.degree ~= b.degree then
      return a.degree > b.degree
    end
    return tostring(a.label) < tostring(b.label)
  end)

  local title_parts = type(opts.title) == "table" and opts.title or { tostring(opts.title or "graph") }
  return require("ported.ui.picker").open(items, {
    name = opts.name or "GraphPanel",
    title = require("ported.ui.title")(unpack(title_parts)),
    prompt = "node",
    filter = true,
    empty = "no coupled files found",
    select_hint = "open",
    on_select = function(item)
      if opts.on_select and item.node then
        opts.on_select(item.node)
      end
    end,
  })
end

return M
