--- What a repository's history says about its files. Pure.
---
--- Three aggregations over the commits `forensics.numstat` reads, after
--- Adam Tornhill's code-maat and "Your Code as a Crime Scene":
---
---   * `files`: per file, how often it changed (revisions), how much (lines
---     added and deleted) and by whom.
---   * `coupling`: pairs of files that change in the same commits, as a
---     degree — shared commits over the mean of their revisions. Logical
---     coupling no import graph shows: the test and the code, the schema and
---     its three readers, the copy-pasted twin.
---   * `hotspots`: change frequency times complexity. The code that is both
---     complicated and constantly edited is where a newcomer should read
---     first, and where defects concentrate.
local M = {}

--- code-maat's defaults: a pair needs a few shared commits and a strong
--- enough degree before it is anything but noise, and a commit touching
--- dozens of files (a reformat, a rename sweep, a vendored update) says
--- nothing about which of them belong together.
M.DEFAULTS = { min_shared = 3, min_degree = 30, min_revisions = 5, max_changeset = 50 }

--- @param commits table[]  from numstat.parse
--- @return table<string, {revisions:integer, added:integer, deleted:integer, authors:table<string, integer>}>
function M.files(commits)
  local stats = {}
  for _, commit in ipairs(commits) do
    for _, file in ipairs(commit.files) do
      local stat = stats[file.path]
      if not stat then
        stat = { revisions = 0, added = 0, deleted = 0, authors = {} }
        stats[file.path] = stat
      end
      stat.revisions = stat.revisions + 1
      stat.added = stat.added + file.added
      stat.deleted = stat.deleted + file.deleted
      stat.authors[commit.author] = (stat.authors[commit.author] or 0) + 1
    end
  end
  return stats
end

--- Who knows a file: the author of most of its revisions, their share in
--- whole percent, and how many people have changed it.
--- @param stat table  one entry of `files`
--- @return {author:string, share:integer, authors:integer}
function M.owner(stat)
  local best, best_count, count = nil, -1, 0
  for author, revisions in pairs(stat.authors) do
    count = count + 1
    if revisions > best_count or (revisions == best_count and author < best) then
      best, best_count = author, revisions
    end
  end
  return { author = best, share = math.floor(best_count * 100 / math.max(1, stat.revisions) + 0.5), authors = count }
end

--- @param commits table[]
--- @param opts table|nil  overrides of M.DEFAULTS
--- @return {a:string, b:string, shared:integer, degree:integer, revisions:number}[]
function M.coupling(commits, opts)
  opts = vim.tbl_extend("force", M.DEFAULTS, opts or {})
  local revisions, shared = {}, {}
  for _, commit in ipairs(commits) do
    local files = commit.files
    for _, file in ipairs(files) do revisions[file.path] = (revisions[file.path] or 0) + 1 end
    if #files <= opts.max_changeset then
      local paths = {}
      for index, file in ipairs(files) do paths[index] = file.path end
      table.sort(paths)
      for i = 1, #paths - 1 do
        for j = i + 1, #paths do
          if paths[i] ~= paths[j] then
            local key = paths[i] .. "\0" .. paths[j]
            shared[key] = (shared[key] or 0) + 1
          end
        end
      end
    end
  end

  local found = {}
  for key, count in pairs(shared) do
    local a, b = key:match("^(.-)%z(.*)$")
    local mean = (revisions[a] + revisions[b]) / 2
    local degree = math.floor(count * 100 / mean)
    if count >= opts.min_shared and degree >= opts.min_degree and mean >= opts.min_revisions then
      found[#found + 1] = { a = a, b = b, shared = count, degree = degree, revisions = mean }
    end
  end
  table.sort(found, function(left, right)
    if left.degree ~= right.degree then return left.degree > right.degree end
    if left.shared ~= right.shared then return left.shared > right.shared end
    if left.a ~= right.a then return left.a < right.a end
    return left.b < right.b
  end)
  return found
end

--- @param stats table  from `files`
--- @param complexity table<string, number>  path → complexity; missing is 1
--- @return {path:string, revisions:integer, complexity:number, score:number}[]
function M.hotspots(stats, complexity)
  local ranked = {}
  for path, stat in pairs(stats) do
    local weight = complexity[path] or 1
    ranked[#ranked + 1] = { path = path, revisions = stat.revisions, complexity = weight,
      score = stat.revisions * weight }
  end
  table.sort(ranked, function(left, right)
    if left.score ~= right.score then return left.score > right.score end
    return left.path < right.path
  end)
  return ranked
end

--- Coupled pairs as a picture graph for `graph.panel`: a file a node, a
--- pair an edge labelled with its degree. With `center`, only that file and
--- what it is coupled to.
--- @param pairs_found table[]  from `coupling`
--- @param stats table  from `files`
--- @param opts {root:string, center?:string, limit?:integer}
--- @return table
function M.coupling_graph(pairs_found, stats, opts)
  local nodes, edges, at = {}, {}, {}
  local function node_of(path)
    if at[path] then return at[path] end
    local stat = stats[path]
    nodes[#nodes + 1] = {
      id = path, label = path, kind = path == opts.center and "center" or "symbol",
      detail = stat and ("%d revisions"):format(stat.revisions) or nil,
      loc = { path = opts.root .. "/" .. path },
    }
    at[path] = #nodes
    return #nodes
  end
  if opts.center then node_of(opts.center) end
  local limit = opts.limit or 60
  for _, pair in ipairs(pairs_found) do
    if #edges >= limit then break end
    if not opts.center or pair.a == opts.center or pair.b == opts.center then
      edges[#edges + 1] = { from = node_of(pair.a), to = node_of(pair.b), label = pair.degree .. "%",
        kind = "coupled", dir = "none" }
    end
  end
  return { nodes = nodes, edges = edges, center = opts.center and at[opts.center] or nil }
end

return M
