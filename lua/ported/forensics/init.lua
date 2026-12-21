--- Reading a repository's history as evidence: where the code that matters
--- is, what changes together, and who knows it.
---
--- The shell over `forensics.numstat` (reading `git log --numstat`) and
--- `forensics.analysis` (aggregating it). One `git log` per question, run
--- asynchronously in the repository of the current buffer:
---
---   * `:Hotspots` / `;gH` — files ranked by revisions × complexity, the
---     complexity being the file's decision points (`complexity.formula`).
---     The owner and the churn are on each row.
---   * `:Coupling` / `;gC` — files that change in the same commits, drawn on
---     `graph.panel`: around the current file when it has coupled partners,
---     the strongest pairs of the whole repository otherwise. Also the
---     `git.coupling` graph source.
---
--- The history read is the last `M.SINCE` of it, at most `M.LIMIT` commits:
--- a ten-year-old coupling says little about the code as it is now.
local numstat = require("ported.forensics.numstat")
local analysis = require("ported.forensics.analysis")

local M = {}

M.SINCE = "18 months ago"
M.LIMIT = 4000
--- Files whose complexity is measured: the most-changed first. Reading every
--- file of a large repository to rank ones changed twice is not worth it.
M.MEASURED = 300

--- Replaceable, so a spec can hear what is said.
M.notify = require("ported.errors").notifier("History")

--- The repository `directory` is in, or nil.
local function top_of(directory)
  local result = vim.system({ "git", "-C", directory, "rev-parse", "--show-toplevel" }, { text = true }):wait(5000)
  if result.code ~= 0 then return nil end
  return vim.trim(result.stdout)
end

local function here()
  local name = vim.api.nvim_buf_get_name(0)
  if name ~= "" and vim.bo.buftype == "" then return vim.fs.dirname(name), name end
  return vim.fn.getcwd(), nil
end

--- Read the history of `top`: `done(commits)` on the main loop, or
--- `done(nil, why)`.
--- @param top string
--- @param opts {since?:string, limit?:integer}|nil
--- @param done fun(commits: table[]|nil, why: string|nil)
function M.collect(top, opts, done)
  opts = opts or {}
  local argv = vim.list_extend({ "git", "-C", top },
    numstat.args({ since = opts.since or M.SINCE, limit = opts.limit or M.LIMIT }))
  vim.system(argv, { text = true }, vim.schedule_wrap(function(result)
    if result.code ~= 0 then return done(nil, "git log failed: " .. vim.trim(result.stderr or "")) end
    done(numstat.parse(result.stdout))
  end))
end

--- Filetypes of prose and data: their "if", "and" and "for" are words, not
--- branches. Unmeasured, they weigh 1, as a file with no complexity does.
--- Measured, a CHANGELOG outranked every source file of this repository.
M.PROSE = {
  [""] = true, markdown = true, text = true, rst = true, asciidoc = true, org = true, help = true,
  json = true, jsonc = true, json5 = true, yaml = true, toml = true, xml = true, csv = true, tsv = true,
  svg = true, html = true, gitcommit = true, gitignore = true, gitattributes = true,
}

--- Milliseconds of measuring per turn of the event loop: the editor answers
--- keys between slices. 300 files of this repository took 435 ms in one go.
M.SLICE_MS = 8

--- Decision points + 1 of one file that still exists and holds code, or nil.
local function measure(full)
  if vim.fn.filereadable(full) == 0 or vim.fn.getfsize(full) >= 2 * 1024 * 1024 then return nil end
  local ft = vim.filetype.match({ filename = full }) or ""
  if M.PROSE[ft] then return nil end
  local ok, lines = pcall(vim.fn.readfile, full)
  if not ok then return nil end
  local clean = require("ported.complexity.text").clean_lines(lines, ft)
  return 1 + require("ported.complexity.formula").count_decision_points(table.concat(clean, "\n"), ft)
end

--- Decision points + 1 for each of `paths` that still exists and holds code,
--- read from disk in slices of `M.SLICE_MS`: `done(measured)` on the main
--- loop, path → complexity.
--- @param top string
--- @param paths string[]
--- @param done fun(measured: table<string, number>)
function M.complexity_of(top, paths, done)
  local measured, at = {}, 1
  local function slice()
    local stop = vim.uv.hrtime() + M.SLICE_MS * 1e6
    repeat
      local path = paths[at]
      if not path then return done(measured) end
      measured[path] = measure(top .. "/" .. path)
      at = at + 1
    until vim.uv.hrtime() >= stop
    vim.schedule(slice)
  end
  vim.schedule(slice)
end

--- The most-changed paths first, at most `count` of them.
local function most_changed(stats, count)
  local paths = vim.tbl_keys(stats)
  table.sort(paths, function(a, b)
    if stats[a].revisions ~= stats[b].revisions then return stats[a].revisions > stats[b].revisions end
    return a < b
  end)
  for index = count + 1, #paths do paths[index] = nil end
  return paths
end

--- Hotspot rows for a picker. Pure over its inputs.
--- @return table[]
function M.hotspot_items(top, stats, ranked, limit)
  local items = {}
  for index = 1, math.min(limit or 200, #ranked) do
    local spot = ranked[index]
    local stat = stats[spot.path]
    local owner = analysis.owner(stat)
    items[#items + 1] = {
      label = spot.path,
      detail = ("%d revs · cc %d · +%d −%d · %s %d%%%s"):format(spot.revisions, spot.complexity,
        stat.added, stat.deleted, owner.author, owner.share,
        owner.authors > 1 and (" of " .. owner.authors) or ""),
      icon = "f",
      path = top .. "/" .. spot.path,
      score = spot.score,
    }
  end
  return items
end

--- `:Hotspots`: the files of this repository ranked by how often they change
--- times how complicated they are.
function M.hotspots()
  local directory = here()
  local top = top_of(directory)
  if not top then return M.notify("not inside a git repository", vim.log.levels.WARN) end
  M.collect(top, nil, function(commits, why)
    if not commits then M.notify(why, vim.log.levels.WARN) return end
    if #commits == 0 then M.notify("no history in the last " .. M.SINCE) return end
    local stats = analysis.files(commits)
    for path in pairs(stats) do
      if vim.fn.filereadable(top .. "/" .. path) == 0 then stats[path] = nil end
    end
    M.complexity_of(top, most_changed(stats, M.MEASURED), function(measured)
      local items = M.hotspot_items(top, stats, analysis.hotspots(stats, measured))
      require("ported.ui.picker").open(items, {
        name = "Hotspots",
        title = require("ported.ui.title")("hotspots", vim.fs.basename(top), #items),
        prompt = "file",
        filter = true,
        empty = "no file matches",
        on_select = function(item) vim.cmd("edit " .. vim.fn.fnameescape(item.path)) end,
      })
    end)
  end)
end

--- The coupling graph of `top`, around `file` (absolute) when it has
--- partners: `done(graph)` or `done(nil, why)`.
function M.coupling_graph(top, file, done)
  M.collect(top, nil, function(commits, why)
    if not commits then return done(nil, why) end
    local stats = analysis.files(commits)
    local found = analysis.coupling(commits)
    if #found == 0 then return done(nil, "no files change together often enough to say") end
    local relative = file and file:sub(1, #top + 1) == top .. "/" and file:sub(#top + 2) or nil
    local center
    if relative then
      for _, pair in ipairs(found) do
        if pair.a == relative or pair.b == relative then center = relative break end
      end
    end
    done(analysis.coupling_graph(found, stats, { root = top, center = center }))
  end)
end

--- `:Coupling`: what changes together with the current file, or across the
--- repository.
function M.coupling()
  local directory, file = here()
  local top = top_of(directory)
  if not top then return M.notify("not inside a git repository", vim.log.levels.WARN) end
  M.coupling_graph(top, file, function(graph, why)
    if not graph then return M.notify(why, vim.log.levels.INFO) end
    local color, link = require("ported.graph.panel").rainbow()
    require("ported.graph.panel").open({
      graph = graph, mode = "graph", name = "Coupling", color = color, link = link,
      title = { "changes together", vim.fs.basename(top) },
      describe = function(node) return node.label .. "  " .. (node.detail or "") end,
      on_select = function(node)
        if node.loc then vim.cmd("edit " .. vim.fn.fnameescape(node.loc.path)) end
      end,
    })
  end)
end

--- The same graph as a source in the graph system's list.
M.provider = {
  name = "git.coupling", domain = "development",
  describe = "files that change in the same commits as this one",
  build = function(ctx, done)
    local name = ctx.buffer and vim.api.nvim_buf_get_name(ctx.buffer) or ""
    local directory = name ~= "" and vim.fs.dirname(name) or (ctx.cwd or vim.fn.getcwd())
    local top = top_of(directory)
    if not top then return done(nil, "not inside a git repository") end
    M.coupling_graph(top, name ~= "" and name or nil, done)
  end,
}

function M.setup()
  require("ported.core.command").register({
    {
      name = "Hotspots",
      callback = function() require("ported.core.safe").call("Hotspots failed", M.hotspots) end,
      opts = { force = true, desc = "Files ranked by how often they change times how complex they are" },
    },
    {
      name = "Coupling",
      callback = function() require("ported.core.safe").call("Coupling failed", M.coupling) end,
      opts = { force = true, desc = "Files that change in the same commits" },
    },
  })
  vim.keymap.set("n", "<leader>gH", M.hotspots, { desc = "Git hotspots (change × complexity)" })
  vim.keymap.set("n", "<leader>gC", M.coupling, { desc = "Git change coupling" })
end

return M
