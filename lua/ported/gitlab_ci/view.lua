--- The CI panel's rows and its preview. Pure: the panel's state and the time
--- now in, canvas rows out, and beside them which item each row is, so the
--- cursor's row is the selection.
---
--- The list is the project's newest pipelines, each one a row; a pipeline
--- opened with `<CR>` has its jobs under it, in the order they run, each
--- naming the runner that took it. The preview follows the cursor: a
--- pipeline's detail and its jobs stage by stage, or a job's runner, times
--- and the end of its log. A state is a glyph *and* a colour, so it reads
--- without colour too.
---
--- The issues and merge requests tabs are one list each, newest change
--- first: a row is the number, the title and its labels, and at its right
--- the state in a word and how long ago it changed. Their preview is the
--- record's fields and its description as written.
local canvas = require("ported.ui.canvas")
local glyphs = require("ported.ui.glyphs")
local items_of = require("ported.ui.items")
local parse = require("ported.gitlab_ci.parse")
local text = require("ported.ui.text")

local M = {}

M.first = items_of.first
M.step = items_of.step

--- The panel's tabs, in the order `<Tab>` walks them.
M.TABS = { "pipelines", "issues", "merge requests" }
--- The record kind each list tab shows; the pipelines tab is none.
M.KIND_OF_TAB = { issues = "issue", ["merge requests"] = "merge_request" }

--- How many lines of a job's log the preview asks for.
M.LOG_LINES = 200

local LOOK = {
  success = { "status.passed", "UiSuccess" },
  failed = { "status.failed", "UiError" },
  running = { "status.running", "UiRunning" },
  pending = { "status.pending", "UiWarning" },
  preparing = { "status.pending", "UiWarning" },
  waiting_for_resource = { "status.pending", "UiWarning" },
  created = { "status.pending", "UiMuted" },
  scheduled = { "status.pending", "UiMuted" },
  manual = { "status.pending", "UiAccent" },
  canceled = { "status.stopped", "UiMuted" },
  skipped = { "status.skipped", "UiMuted" },
}

--- The glyph's name and the colour a state is drawn in. A failure that was
--- allowed to fail is a warning: the pipeline went on past it.
--- @param status string|nil
--- @param allowed boolean|nil
--- @return string glyph, string group
function M.look(status, allowed)
  local look = LOOK[status or ""] or { "status.pending", "UiMuted" }
  if status == "failed" and allowed then return look[1], "UiWarning" end
  return look[1], look[2]
end

local function printable(s) return text.printable(tostring(s or "")) end
local function words(status) return (printable(status):gsub("_", " ")) end
local function glyph(status, allowed)
  local name, group = M.look(status, allowed)
  return { glyphs.get(name), group }
end

--- How long a job has taken, or has been going.
local function elapsed(job, now)
  if job.duration then return parse.duration(job.duration) end
  if job.status == "running" and job.started then return parse.duration(now - job.started) end
  return nil
end

local function runner_name(runner)
  if not runner then return nil end
  return printable(runner.description ~= "" and runner.description or ("runner " .. runner.id))
end

--- What a job's row says at its right: how long, and which runner — in the
--- room the name leaves. The name is what the row is read for, so it never
--- gives way to the runner; a runner with too little room is left out (the
--- preview names it in full).
--- @param used integer  the cells the row's left takes
local function job_right(job, now, width, used)
  local right = {}
  local took = elapsed(job, now)
  if took then right[#right + 1] = { took, "UiMuted" } end
  local runner = runner_name(job.runner)
  if runner then
    local room = width - used - 2 - (took and text.width(took) or 0) - 2
    local cells = math.min(room, math.max(6, math.floor(width * 0.35)))
    if cells >= 6 then right[#right + 1] = { "  " .. text.elide_middle(runner, cells), "UiFaint" } end
  end
  return right
end

-- ---------------------------------------------------------------------------
-- The list
-- ---------------------------------------------------------------------------

local function matches(state, p)
  return items_of.matches(state.filter, p.ref, p.status, "#" .. tostring(p.id), p.short, p.source)
end

--- The pipelines tab's summary: this branch's newest pipeline, and how many
--- are moving.
local function pipeline_summary(state, now)
  local summary = { { " " } }
  local pipelines = state.pipelines
  if pipelines then
    local latest
    for _, p in ipairs(pipelines) do
      if state.branch and p.ref == state.branch then latest = p break end
    end
    if latest then
      local g = glyph(latest.status)
      vim.list_extend(summary, { { g[1] .. " ", g[2] }, { printable(latest.ref) .. ": ", "UiText" },
        { words(latest.status), g[2] },
        { (" · #%d · %s ago"):format(latest.id, parse.ago(now - (latest.created or now))), "UiMuted" } })
    elseif state.branch then
      summary[#summary + 1] = { "no pipeline for " .. printable(state.branch), "UiMuted" }
    end
    local moving = 0
    for _, p in ipairs(pipelines) do
      if parse.active(p.status) then moving = moving + 1 end
    end
    if moving > 0 then summary[#summary + 1] = { (" · %d running"):format(moving), "UiRunning" } end
  end
  if state.filter and state.filter ~= "" then
    summary[#summary + 1] = { "  filter: " .. printable(state.filter), "UiAccent" }
  end
  return summary
end

local NOUN = { issue = "issues", merge_request = "merge requests" }
local STATE_WORD = { opened = "open", closed = "closed", merged = "merged", locked = "locked" }
local MINE = { issue = "assigned to you", merge_request = "opened by you" }

--- What a work tab lists, in words: `open issues`, `merged merge requests`.
local function listed(kind, w)
  local state = w.state or "opened"
  return (state ~= "all" and (STATE_WORD[state] or state) .. " " or "") .. NOUN[kind]
end

local function work_summary(kind, w)
  local summary = { { " " } }
  if w.items then summary[#summary + 1] = { ("%d "):format(#w.items), "UiNumber" } end
  summary[#summary + 1] = { listed(kind, w), "UiText" }
  if (w.state or "opened") == "all" then summary[#summary + 1] = { " · all", "UiMuted" } end
  if w.mine then summary[#summary + 1] = { " · " .. MINE[kind], "UiAccent" } end
  if w.search and w.search ~= "" then
    summary[#summary + 1] = { "  search: " .. printable(w.search), "UiAccent" }
  end
  return summary
end

local function header(state, width, now)
  local tab = state.tab or "pipelines"
  local kind = M.KIND_OF_TAB[tab]
  local r = state.remote or {}
  local left = { { " gitlab", "UiTitle" }, { " · " .. printable(r.path or "no project"), "UiMuted" } }
  local right
  if state.busy then
    right = { { printable(state.busy) .. "…", "UiRunning" } }
  elseif state.token_source then
    -- Where the token came from is the least of the row: it is said in
    -- full, or without its label, or not at all, in the room the project
    -- leaves.
    local source = state.token_source == "keychain" and "keychain" or "$GITLAB_TOKEN"
    local room = width - canvas.measure({ canvas.row(left) }) - 2
    for _, said in ipairs({ "token: " .. source, source }) do
      if text.width(said) <= room then
        right = { { said, "UiFaint" } }
        break
      end
    end
  end
  local summary = kind and work_summary(kind, (state.work or {})[kind] or {}) or pipeline_summary(state, now)
  return {
    canvas.fit(require("ported.ui.tabbed_panel").tab_strip(M.TABS, tab), width),
    canvas.spread(left, right, width),
    canvas.fit(canvas.row(summary), width),
    canvas.blank(),
  }
end

local function pipeline_row(state, p, width, now, id_cells)
  local pending = (state.pending or {})["pipeline:" .. p.id]
  local g = glyph(p.status)
  local right = {
    pending and { pending .. "…", "UiRunning" } or { words(p.status), g[2] },
    { "  " .. text.pad_left(parse.ago(now - (p.created or now)), 3), "UiMuted" },
  }
  local marker = (state.expanded or {})[p.id] and "▾ " or "▸ "
  local left = {
    { " " .. marker, "UiFaint" },
    { g[1] .. " ", g[2] },
    { text.pad_right("#" .. p.id, id_cells), "UiNumber" },
    { "  " .. printable(p.ref), "UiText" },
    { "  " .. printable(p.short), "UiMuted" },
    { "  " .. printable(p.source), "UiFaint" },
  }
  return canvas.spread(left, right, width)
end

local function job_row(state, job, width, now)
  local pending = (state.pending or {})["job:" .. job.id]
  local g = glyph(job.status, job.allow_failure)
  local name = printable(job.name)
  local left = {
    { "     " },
    { g[1] .. " ", g[2] },
    { name, "UiText" },
    { "  " .. printable(job.stage), "UiFaint" },
  }
  local right = pending and { { pending .. "…", "UiRunning" } }
    or job_right(job, now, width, 7 + text.width(name))
  return canvas.spread(left, right, width)
end

local function say(rows, message, group, width)
  rows[#rows + 1] = canvas.fit(canvas.row({ { " " .. printable(message), group or "UiMuted" } }), width)
end

--- What stands in place of a list that is not there: its error, folded
--- rather than cut (the end of an error is where it says what to do), or
--- how to give a token, or that it is loading. True when it said one.
local function notice(rows, state, error, loaded, width)
  if error then
    for _, line in ipairs(vim.split(error, "\n", { plain = true })) do
      vim.list_extend(rows, canvas.fold_words(canvas.row({ { " " .. printable(line), "UiError" } }), width, 1))
    end
    return true
  end
  if loaded then return false end
  if state.token_source == false then
    say(rows, "no GitLab token for " .. printable((state.remote or {}).host or "this host"), "UiWarning", width)
    say(rows, ":GitlabToken stores one in the system's keychain", nil, width)
    say(rows, "(or set $GITLAB_TOKEN; it needs the read_api scope)", "UiFaint", width)
  else
    say(rows, "loading…", nil, width)
  end
  return true
end

local function pipeline_rows(state, width, now, rows, items)
  if notice(rows, state, state.error, state.pipelines ~= nil, width) then return end
  local shown = vim.tbl_filter(function(p) return matches(state, p) end, state.pipelines)
  if #state.pipelines == 0 then
    say(rows, "no pipelines yet", nil, width)
  elseif #shown == 0 then
    say(rows, "nothing matches " .. printable(state.filter), nil, width)
  end
  local id_cells = 0
  for _, p in ipairs(shown) do id_cells = math.max(id_cells, #tostring(p.id) + 1) end
  for _, p in ipairs(shown) do
    rows[#rows + 1] = pipeline_row(state, p, width, now, id_cells)
    items[#rows] = { kind = "pipeline", pipeline = p }
    if (state.expanded or {})[p.id] then
      local jobs = (state.jobs or {})[p.id]
      if not jobs then
        say(rows, "     loading jobs…", "UiFaint", width)
      elseif #jobs == 0 then
        say(rows, "     no jobs", "UiFaint", width)
      else
        for _, job in ipairs(jobs) do
          rows[#rows + 1] = job_row(state, job, width, now)
          items[#rows] = { kind = "job", job = job, pipeline = p }
        end
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- Issues and merge requests
-- ---------------------------------------------------------------------------

--- The glyph's name, the colour and the word a record's state is drawn in.
--- An open merge request that is a draft says "draft".
--- @param r { state: string|nil, draft: boolean|nil }
--- @return string glyph, string group, string word
function M.work_look(r)
  local state = r.state or ""
  if state == "opened" and r.draft then return "mark.draft", "UiMuted", "draft" end
  if state == "opened" then return "mark.opened", "UiSuccess", "open" end
  if state == "merged" then return "mark.merged", "UiAccent", "merged" end
  if state == "closed" then return "mark.closed", "UiMuted", "closed" end
  if state == "locked" then return "mark.locked", "UiWarning", "locked" end
  return "mark.opened", "UiMuted", state ~= "" and words(state) or "unknown"
end

local function work_glyph(r)
  local name, group, word = M.work_look(r)
  return glyphs.get(name), group, word
end

local ref_of = require("ported.gitlab_ci.work").ref

local function work_row(state, r, width, now, id_cells)
  local pending = (state.pending or {})[r.kind .. ":" .. tostring(r.iid)]
  local mark, group, word = work_glyph(r)
  local left = {
    { " " .. mark .. " ", group },
    { text.pad_right(ref_of(r), id_cells), "UiNumber" },
    { "  " .. printable(r.title), "UiText" },
  }
  if #r.labels > 0 then
    left[#left + 1] = { "  " .. printable(table.concat(r.labels, " · ")), "UiFaint" }
  end
  local right = {
    pending and { pending .. "…", "UiRunning" } or { word, group },
    { "  " .. text.pad_left(parse.ago(now - (r.updated or now)), 3), "UiMuted" },
  }
  return canvas.spread(left, right, width)
end

local function work_rows(state, kind, width, now, rows, items)
  local w = (state.work or {})[kind] or {}
  -- No project at all is the panel's error, whichever tab is open.
  local error = w.error or (not state.remote and state.error) or nil
  if notice(rows, state, error, w.items ~= nil, width) then return end
  if #w.items == 0 then
    say(rows, "no " .. listed(kind, w) .. (w.mine and (" " .. MINE[kind]) or "")
      .. ((w.search and w.search ~= "") and (" match " .. printable(w.search)) or ""), nil, width)
  end
  local id_cells = 0
  for _, r in ipairs(w.items) do id_cells = math.max(id_cells, #tostring(r.iid) + 1) end
  for _, r in ipairs(w.items) do
    rows[#rows + 1] = work_row(state, r, width, now, id_cells)
    items[#rows] = { kind = kind, record = r }
  end
  local page = w.page or 1
  if page > 1 or w.more then
    local turn = { ("page %d"):format(page) }
    if w.more then turn[#turn + 1] = "]p next" end
    if page > 1 then turn[#turn + 1] = "[p previous" end
    rows[#rows + 1] = canvas.blank()
    say(rows, table.concat(turn, " · "), "UiFaint", width)
  end
end

--- The list's rows, and the item each row is.
--- @param state table
--- @param width integer
--- @param now integer  seconds since the epoch
--- @return table[] rows, table<integer, table> items
function M.rows(state, width, now)
  local rows, items = header(state, width, now), {}
  local kind = M.KIND_OF_TAB[state.tab or "pipelines"]
  if kind then
    work_rows(state, kind, width, now, rows, items)
  else
    pipeline_rows(state, width, now, rows, items)
  end
  return rows, items
end

-- ---------------------------------------------------------------------------
-- The preview
-- ---------------------------------------------------------------------------

--- The label column: the longest label ("milestone", "conflicts") and a space.
local LABEL_CELLS = 10

local function field(label, value, group, width)
  if value == nil or value == "" then return nil end
  return canvas.fit(canvas.row({ { " " .. text.pad_right(label, LABEL_CELLS), "UiFaint" },
    { printable(value), group or "UiText" } }), width)
end

local function push(rows, row) if row then rows[#rows + 1] = row end end

local function title_row(status, name, width, allowed)
  local g = glyph(status, allowed)
  return canvas.fit(canvas.row({ { " " .. g[1] .. " ", g[2] }, { printable(name), "UiTitle" },
    { "  " .. words(status), g[2] } }), width)
end

--- A runner in words, in `cells`: the id and what kind of runner it is are
--- kept whole, and a long description (GitLab's shared runners are named
--- `blue-3.saas-linux-small-amd64.runners-manager.gitlab.com/default`) is
--- what gives way, from its middle.
local function runner_text(runner, cells)
  if not runner then return nil end
  local parts = { "#" .. runner.id, runner.shared and "shared" or "project" }
  if runner.paused then parts[#parts + 1] = "paused" end
  if runner.online == false then parts[#parts + 1] = "offline" end
  local tail = " " .. table.concat(parts, " · ")
  local name = runner_name(runner) or ""
  local room = math.max(6, cells - text.width(tail))
  return text.elide_middle(name, room) .. tail
end

local function pipeline_preview(p, extra, width, now)
  local rows = { title_row(p.status, "#" .. p.id, width) }
  push(rows, field("ref", p.ref, "UiText", width))
  push(rows, field("commit", p.sha, "UiMuted", width))
  push(rows, field("source", p.source, "UiMuted", width))
  push(rows, field("by", p.user, "UiText", width))
  push(rows, field("created", p.created and (parse.ago(now - p.created) .. " ago") or nil, "UiMuted", width))
  push(rows, field("took", parse.duration(p.duration), "UiText", width))
  push(rows, field("queued", parse.duration(p.queued), "UiMuted", width))
  rows[#rows + 1] = canvas.blank()
  local jobs = extra.jobs
  if not jobs then
    rows[#rows + 1] = canvas.row({ { " loading jobs…", "UiFaint" } })
    return rows
  end
  local stage
  for _, job in ipairs(jobs) do
    if job.stage ~= stage then
      if stage then rows[#rows + 1] = canvas.blank() end
      stage = job.stage
      rows[#rows + 1] = canvas.fit(canvas.row({ { " " .. printable(stage ~= "" and stage or "jobs"), "UiTitle" } }), width)
    end
    local g = glyph(job.status, job.allow_failure)
    local name = printable(job.name)
    rows[#rows + 1] = canvas.spread({ { "   " .. g[1] .. " ", g[2] }, { name, "UiText" } },
      job_right(job, now, width, 5 + text.width(name)), width)
  end
  return rows
end

local function job_preview(item, extra, width, now)
  local job, p = item.job, item.pipeline
  local rows = { title_row(job.status, job.name, width, job.allow_failure) }
  push(rows, field("stage", job.stage, "UiText", width))
  push(rows, field("pipeline", p and ("#%d · %s"):format(p.id, printable(p.ref)) or nil, "UiMuted", width))
  push(rows, field("runner", runner_text(job.runner, width - LABEL_CELLS - 2) or (parse.active(job.status) and "no runner yet" or nil),
    job.runner and job.runner.online == false and "UiWarning" or "UiText", width))
  push(rows, field("took", elapsed(job, now), "UiText", width))
  push(rows, field("queued", parse.duration(job.queued), "UiMuted", width))
  push(rows, field("failure", job.failure and (job.failure .. (job.allow_failure and " (allowed)" or "")) or nil,
    "UiError", width))
  push(rows, field("tags", job.tags and #job.tags > 0 and table.concat(job.tags, ", ") or nil, "UiMuted", width))
  rows[#rows + 1] = canvas.blank()
  local log = extra.log
  if not log then
    rows[#rows + 1] = canvas.row({ { " loading log…", "UiFaint" } })
  elseif #log == 0 then
    rows[#rows + 1] = canvas.row({ { " the log is empty", "UiFaint" } })
  else
    for _, line in ipairs(log) do
      rows[#rows + 1] = canvas.fit(canvas.row({ { " " .. text.printable(text.expand_tabs(line, 8)), "UiText" } }), width)
    end
  end
  return rows
end

local function people(names)
  if not names or #names == 0 then return nil end
  return table.concat(vim.tbl_map(function(name) return "@" .. name end, names), ", ")
end

local function ago(now, t) return t and (parse.ago(now - t) .. " ago") or nil end

local function work_preview(r, width, now)
  local mark, group, word = work_glyph(r)
  -- The number and the state on one row, the title folded under them: a
  -- preview is where a title is read whole, at any width.
  local rows = { canvas.fit(canvas.row({ { " " .. mark .. " ", group }, { ref_of(r), "UiNumber" },
    { "  " .. word, group } }), width) }
  vim.list_extend(rows, canvas.fold_words(canvas.row({ { " " .. printable(r.title), "UiTitle" } }), width, 1))
  push(rows, field("author", r.author and ("@" .. r.author) or nil, "UiText", width))
  push(rows, field("assigned", people(r.assignees), "UiText", width))
  push(rows, field("labels", #r.labels > 0 and table.concat(r.labels, ", ") or nil, "UiAccent", width))
  push(rows, field("milestone", r.milestone, "UiText", width))
  if r.kind == "merge_request" then
    push(rows, field("branches", r.source and (r.source .. " " .. glyphs.get("mark.arrow") .. " " .. (r.target or "?")) or nil, "UiText", width))
    push(rows, field("merge", r.merge_status, "UiMuted", width))
    push(rows, field("conflicts", r.conflicts and "yes" or nil, "UiError", width))
    push(rows, field("draft", r.draft and "yes" or nil, "UiMuted", width))
  elseif r.confidential then
    push(rows, field("visible", "confidential — project members only", "UiWarning", width))
  end
  push(rows, field("locked", r.locked and "yes — discussion is locked" or nil, "UiWarning", width))
  push(rows, field("updated", ago(now, r.updated), "UiMuted", width))
  push(rows, field("created", ago(now, r.created), "UiMuted", width))
  push(rows, field("comments", r.notes and r.notes > 0 and tostring(r.notes) or nil, "UiMuted", width))
  rows[#rows + 1] = canvas.blank()
  if (r.description or "") == "" then
    rows[#rows + 1] = canvas.row({ { " no description", "UiFaint" } })
    return rows
  end
  for _, line in ipairs(vim.split(r.description, "\n", { plain = true })) do
    if line == "" then
      rows[#rows + 1] = canvas.blank()
    else
      vim.list_extend(rows, canvas.fold_words(
        canvas.row({ { " " .. text.printable(text.expand_tabs(line, 4)), "UiText" } }), width, 1))
    end
  end
  return rows
end

--- The preview of `item`. `extra` is what was read for it: a pipeline's
--- `jobs`, a job's `log` lines; nil while they are being read. An issue or a
--- merge request needs nothing more: the list's answer holds all of it.
function M.preview(item, extra, width, now)
  extra = extra or {}
  if not item then return { canvas.row({ { " nothing selected", "UiMuted" } }) } end
  if item.record then return work_preview(item.record, width, now) end
  if item.kind == "job" then return job_preview(item, extra, width, now) end
  return pipeline_preview(item.pipeline, extra, width, now)
end

return M
