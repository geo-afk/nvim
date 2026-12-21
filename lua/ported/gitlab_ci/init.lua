--- A GitLab panel: this project's pipelines and their jobs, its issues and
--- its merge requests, in the editor — three tabs, `<Tab>` between them.
---
--- The Docker panel's shape (`lua/docker/`) for GitLab: the newest
--- pipelines on the left, a preview on the right that follows the cursor,
--- the keys along the bottom. `<CR>` on a pipeline opens its jobs under it,
--- each with the runner that took it; on a job it opens the whole log. The
--- preview of a job is its runner, its times and the end of its log, so a
--- failure is read without leaving the editor.
---
--- It stays current while it is open: every ten seconds while anything is
--- still moving, every minute when nothing is.
---
--- The project is the one `origin` names (`vim.g.gitlab_ci` can say another:
--- `{ host, project, api, remote }`), and the token is the system keychain's
--- (`gitlab_ci.token`; `:GitlabToken` stores one), else `$GITLAB_TOKEN`, else
--- none — a public project needs none. The decisions are in `remote`, `api`,
--- `parse`, `work`, `form` and `view`; what is here is asking, the windows
--- and the keys.
---
--- An issue or a merge request is edited as text (`gitlab_ci.form`): `n`
--- opens a new one, `e` the one under the cursor, and `:w` sends only what
--- changed — after reading the item again, so an edit made on GitLab in the
--- meantime is not overwritten without `:w!`. `c` closes or reopens; `D`
--- deletes, once the number is typed back.
local api = require("ported.gitlab_ci.api")
local form = require("ported.gitlab_ci.form")
local parse = require("ported.gitlab_ci.parse")
local remote = require("ported.gitlab_ci.remote")
local token = require("ported.gitlab_ci.token")
local view = require("ported.gitlab_ci.view")
local work = require("ported.gitlab_ci.work")

local M = {}
--- What a live edit of this file must not forget: lua/live/swap.lua.
M._keep = { "panel", "running", "preview_timer", "poll_timer", "lookups", "forms" }

--- The share of the panel's width the list takes; the preview has the rest.
M.LIST_SHARE = 0.55
--- How long the cursor rests on a row before its preview is asked for.
M.PREVIEW_DEBOUNCE = 80
--- How often the list is read again while a pipeline is moving, and while none is.
M.POLL_ACTIVE = 10000
M.POLL_IDLE = 60000

--- The time now, in seconds since the epoch. A spec stands a clock in.
M._now = function() return os.time() end
--- Run git; `callback(result)` off the main loop.
M._git = function(args, cwd, callback)
  return vim.system(vim.list_extend({ "git", "--no-optional-locks", "-C", cwd }, args), { text = true }, callback)
end

local notify = function(message, level)
  require("ported.errors").report("GitLab", message, level or vim.log.levels.INFO)
end

local function window() return require("ported.ui.window") end
local function title(...) return require("ported.ui.title")(...) end
local function valid(handle) return handle and vim.api.nvim_win_is_valid(handle.window) end

---@type table|nil
local panel = nil
--- Calls to GitLab still out.
local running = 0
local preview_timer, poll_timer
--- What the edit form completes with and looks names up in, by project
--- path, read once a session: `{ labels, members, milestones, branches }`.
local lookups = {}
--- The open edit forms, by buffer: `{ kind, current }`.
local forms = {}

local NOUN = { issue = "issue", merge_request = "merge request" }

--- Whether the panel has nothing left to do. For a spec.
function M.idle()
  return running == 0 and not (preview_timer and preview_timer:is_active())
end

function M.panel() return panel end

-- ---------------------------------------------------------------------------
-- The project
-- ---------------------------------------------------------------------------

--- The GitLab project and branch `cwd` is in: `callback(project, branch,
--- error, default_branch)` on the main loop, `project` as
--- `gitlab_ci.remote` resolves it, `default_branch` the remote's HEAD.
function M.project(cwd, callback)
  local settings = vim.g.gitlab_ci or {}
  local name = settings.remote or "origin"
  local answers, remaining = {}, 3
  local function finish()
    remaining = remaining - 1
    if remaining > 0 then return end
    vim.schedule(function()
      local url = answers.url
      local project = remote.resolve(url, settings)
      if not project then
        return callback(nil, nil, url and ("%s is not a GitLab URL: %s"):format(name, url)
          or ("no git remote %q here — vim.g.gitlab_ci = { host, project } names one"):format(name))
      end
      callback(project, answers.branch, nil, answers.default)
    end)
  end
  local ok = pcall(M._git, { "remote", "get-url", name }, cwd, function(result)
    if result.code == 0 then answers.url = vim.trim(result.stdout or "") end
    finish()
  end)
  if not ok then finish() end
  ok = pcall(M._git, { "symbolic-ref", "--quiet", "--short", "HEAD" }, cwd, function(result)
    if result.code == 0 then answers.branch = vim.trim(result.stdout or "") end
    finish()
  end)
  if not ok then finish() end
  ok = pcall(M._git, { "symbolic-ref", "--quiet", "--short", "refs/remotes/" .. name .. "/HEAD" }, cwd,
    function(result)
      if result.code == 0 then
        local said = vim.trim(result.stdout or "")
        answers.default = said:sub(#name + 2) ~= "" and said:sub(#name + 2) or nil
      end
      finish()
    end)
  if not ok then finish() end
end

-- ---------------------------------------------------------------------------
-- Asking GitLab
-- ---------------------------------------------------------------------------

--- Make `call` with the panel's token; `callback(answer)` on the main loop.
--- A 401 forgets the token in memory, so the next refresh reads the store
--- again — where `:GitlabToken` may have put a new one. `owner` is the
--- panel the call is for, when it is not the open one: a form outlives the
--- panel it was opened from.
local function ask(call, callback, owner)
  local current = owner or panel
  if not current then return end
  running = running + 1
  api.request(call, current.token, function(answer)
    running = running - 1
    if answer.status == 401 then token.clear_cache(current.project.host) end
    callback(answer)
  end)
end
M._ask = ask

-- ---------------------------------------------------------------------------
-- Layout and drawing
-- ---------------------------------------------------------------------------

local function identity(item)
  if not item then return nil end
  if item.record then return item.kind .. ":" .. tostring(item.record.iid) end
  return item.kind == "job" and ("job:" .. item.job.id) or ("pipeline:" .. item.pipeline.id)
end

--- Cursor, selection, redraw, tabs, filter and close: the part every tabbed
--- panel does alike. The work tabs share one set of keys.
local ctl = require("ported.ui.tabbed_panel").controller({
  panel = function() return panel end,
  view = view,
  rows = function(p) return view.rows(p.state, p.rects.list.width, M._now()) end,
  keys_of = function(tab) return view.KIND_OF_TAB[tab] and M._tab_keys.work or M._tab_keys.pipelines end,
  identity = identity,
  preview = function() M.preview() end,
  augroup = "GitlabCIPanel",
  -- A work tab is read the first time it is shown.
  shown = function(tab)
    local kind = view.KIND_OF_TAB[tab]
    if kind and panel and panel.project and not panel.state.work[kind].items then M.refresh() end
  end,
})
local cursor_row, selected, render = ctl.cursor_row, ctl.selected, ctl.render
M.selected = selected

--- What is held for the preview, by item: `{ key, detail, jobs, log }`.
local preview_cache = {}
local preview_generation = 0

--- The key a preview is good for: an item still moving is read again on
--- every refresh, one that has finished is read once.
local function preview_key(item)
  local thing = item.kind == "job" and item.job or item.pipeline
  return ("%s:%s:%s"):format(identity(item), thing.status, parse.active(thing.status) and (panel and panel.generation or 0) or "")
end

local function draw_preview(item, extra)
  local p = panel
  if not (p and valid(p.preview)) then return end
  local shown = item
  if item and item.kind == "pipeline" and extra and extra.detail then
    shown = { kind = "pipeline", pipeline = extra.detail }
  end
  local rows = view.preview(shown, extra, p.rects.preview.width, M._now())
  local name = ""
  if item and item.record then
    name = work.ref(item.record)
  elseif item then
    name = item.kind == "job" and item.job.name or ("#" .. item.pipeline.id)
  end
  window().update(p.preview, rows, { title = title("preview", name) })
  -- A log is read from its end; anything else from its top.
  local line = (item and item.kind == "job" and extra and extra.log) and vim.api.nvim_buf_line_count(p.preview.buffer) or 1
  pcall(vim.api.nvim_win_set_cursor, p.preview.window, { line, 0 })
end

--- Show what the item under the cursor is, reading what it needs.
function M.preview()
  if not panel then return end
  local current = panel
  local item = selected()
  preview_generation = preview_generation + 1
  local mine = preview_generation
  if not item then return draw_preview(nil) end
  -- An issue or a merge request came whole in the list's answer.
  if item.record then return draw_preview(item) end
  local key = preview_key(item)
  local cached = preview_cache[identity(item)]
  if cached and cached.key == key then return draw_preview(item, cached) end
  -- What was there stays drawn until the new answer comes: a running job's
  -- log does not blink to "loading" every ten seconds.
  draw_preview(item, cached and cached.stale_ok and cached or nil)
  local function done(entry)
    entry.key, entry.stale_ok = key, true
    preview_cache[identity(item)] = entry
    if panel == current and mine == preview_generation then draw_preview(item, entry) end
  end
  if item.kind == "job" then
    ask(api.trace(current.project, item.job.id), function(answer)
      done({ log = answer.ok and parse.log(answer.data, view.LOG_LINES) or { answer.error } })
    end)
  else
    local entry, remaining = {}, 2
    local function finish()
      remaining = remaining - 1
      if remaining == 0 then done(entry) end
    end
    ask(api.pipeline(current.project, item.pipeline.id), function(answer)
      if answer.ok then entry.detail = parse.pipeline(answer.data) end
      finish()
    end)
    ask(api.jobs(current.project, item.pipeline.id), function(answer)
      entry.jobs = answer.ok and parse.jobs(answer.data) or {}
      if answer.ok and panel == current then current.state.jobs[item.pipeline.id] = entry.jobs end
      finish()
    end)
  end
end

local function preview_soon()
  preview_timer = require("ported.ui.tabbed_panel").debounce(preview_timer, M.PREVIEW_DEBOUNCE, function() M.preview() end)
end

M._render = render

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

local function anything_moving(state)
  for _, p in ipairs(state.pipelines or {}) do
    if parse.active(p.status) then return true end
  end
  return false
end

--- The record kind of the open tab, or nil on the pipelines tab.
local function tab_kind(p)
  p = p or panel
  return p and view.KIND_OF_TAB[p.state.tab or "pipelines"] or nil
end

local function schedule_poll()
  if not (panel and panel.poll) then return end
  poll_timer = poll_timer or assert(vim.uv.new_timer())
  poll_timer:stop()
  local moving = not tab_kind() and anything_moving(panel.state)
  poll_timer:start(moving and M.POLL_ACTIVE or M.POLL_IDLE, 0, vim.schedule_wrap(function()
    if panel and running == 0 then M.refresh() else schedule_poll() end
  end))
end

--- Read the open work tab's page, then draw. `done()` after.
local function refresh_work(kind, done)
  local current = panel
  if not current then return done and done() end
  local w = current.state.work[kind]
  local call = api.WORK[kind].list(current.project, { state = w.state, page = w.page,
    scope = w.mine and work.MINE_SCOPE[kind] or nil, search = w.search })
  ask(call, function(answer)
    if answer.ok then
      w.items, w.error = work.records(kind, answer.data), nil
      w.more = #w.items >= api.WORK_PER_PAGE
    else
      w.error = answer.error
    end
    if panel ~= current then return end
    render()
    schedule_poll()
    if done then done() end
  end)
end

--- Read what the open tab shows, then draw: the pipelines, and the jobs of
--- each one that is open; or the issues or merge requests. `done()` after.
function M.refresh(done)
  if not (panel and panel.project) then return done and done() end
  if tab_kind() then return refresh_work(tab_kind(), done) end
  local current = panel
  local state = current.state
  current.generation = (current.generation or 0) + 1
  local open = vim.tbl_keys(state.expanded)
  local remaining = 1 + #open
  local function finish()
    remaining = remaining - 1
    if remaining > 0 or panel ~= current then return end
    render()
    schedule_poll()
    if done then done() end
  end
  ask(api.pipelines(current.project, state.only_branch and state.branch and { ref = state.branch } or nil),
    function(answer)
      if answer.ok then
        state.pipelines, state.error = parse.pipelines(answer.data), nil
      else
        state.error = answer.error
      end
      finish()
    end)
  for _, id in ipairs(open) do
    ask(api.jobs(current.project, id), function(answer)
      if answer.ok then state.jobs[id] = parse.jobs(answer.data) end
      finish()
    end)
  end
end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

--- Make a call that changes something. `key` is the row's (`job:9`), `verb`
--- what it says while the call is out ("retrying"); `explain(answer)` says
--- what a failure means, when it means more than GitLab's words.
local function act(call, key, verb, success, explain)
  local current = panel
  if not current then return end
  current.state.pending = current.state.pending or {}
  current.state.pending[key] = verb
  render({ quiet = true })
  ask(call, function(answer)
    current.state.pending[key] = nil
    if answer.ok then notify(success) else
      notify(explain and explain(answer) or answer.error, vim.log.levels.WARN)
    end
    if panel == current then M.refresh() end
  end)
end

local function confirm(...) return require("ported.ui.tabbed_panel").confirm(...) end

--- The panel and the item under its cursor; nil when either is missing.
local function under_cursor()
  local current, item = panel, selected()
  if current and item then return current, item end
  return nil, nil
end

--- `<CR>`: a pipeline's jobs opened or closed under it; a job's whole log.
function M.toggle()
  local current, item = under_cursor()
  if not (current and item) then return end
  if item.kind == "job" then return M.log() end
  local state, id = current.state, item.pipeline.id
  if state.expanded[id] then
    state.expanded[id] = nil
    return render({ quiet = true })
  end
  state.expanded[id] = true
  render({ quiet = true })
  if state.jobs[id] then return end
  ask(api.jobs(current.project, id), function(answer)
    if answer.ok then state.jobs[id] = parse.jobs(answer.data) else
      state.jobs[id] = {}
      notify(answer.error, vim.log.levels.WARN)
    end
    if panel == current then render({ quiet = true }) end
  end)
end

--- Retry the job, or the failed jobs of the pipeline, under the cursor.
function M.retry()
  local current, item = under_cursor()
  if not (current and item) then return end
  if item.kind == "job" then
    return act(api.retry_job(current.project, item.job.id), "job:" .. item.job.id, "retrying",
      ("retried %s"):format(item.job.name))
  end
  act(api.retry_pipeline(current.project, item.pipeline.id), "pipeline:" .. item.pipeline.id, "retrying",
    ("retried the failed jobs of #%d"):format(item.pipeline.id))
end

--- Cancel the job or pipeline under the cursor, once asked.
function M.cancel(opts)
  local current, item = under_cursor()
  if not (current and item) then return end
  if item.kind == "job" then
    return confirm(("cancel %s?"):format(item.job.name), "cancel the job", function()
      if panel == current then
        act(api.cancel_job(current.project, item.job.id), "job:" .. item.job.id, "canceling",
          ("canceled %s"):format(item.job.name))
      end
    end, opts)
  end
  confirm(("cancel pipeline #%d?"):format(item.pipeline.id), "cancel the pipeline", function()
    if panel == current then
      act(api.cancel_pipeline(current.project, item.pipeline.id), "pipeline:" .. item.pipeline.id, "canceling",
        ("canceled #%d"):format(item.pipeline.id))
    end
  end, opts)
end

--- Start the manual job under the cursor.
function M.play()
  local current, item = under_cursor()
  if not (current and item and item.kind == "job") then return end
  if item.job.status ~= "manual" then
    return notify(("%s is not a manual job"):format(item.job.name), vim.log.levels.WARN)
  end
  act(api.play_job(current.project, item.job.id), "job:" .. item.job.id, "starting",
    ("started %s"):format(item.job.name))
end

local function url_of(item)
  if not item then return nil end
  if item.record then return item.record.web_url end
  return item.kind == "job" and item.job.web_url or item.pipeline.web_url
end

--- Open the item under the cursor in the browser.
function M.browse()
  local url = url_of(selected())
  if url then vim.ui.open(url) end
end

--- Copy the item's web address.
function M.yank()
  local url = url_of(selected())
  if not url then return end
  vim.fn.setreg("+", url)
  notify("copied " .. url)
end

--- The job under the cursor's whole log, in a buffer of its own in a new tab.
function M.log()
  local current, item = under_cursor()
  if not (current and item and item.kind == "job") then return end
  local job = item.job
  local name = ("gitlab-ci://job/%d/%s"):format(job.id, job.name)
  local existing = vim.fn.bufnr("^" .. vim.fn.escape(name, "\\/.*$^~[]") .. "$")
  local buffer = existing > 0 and existing or vim.api.nvim_create_buf(true, true)
  if existing <= 0 then
    vim.api.nvim_buf_set_name(buffer, name)
    vim.bo[buffer].buftype, vim.bo[buffer].bufhidden, vim.bo[buffer].swapfile = "nofile", "hide", false
    vim.bo[buffer].filetype = "gitlabcilog"
  end
  -- Read again each time: a log opened before may have grown since.
  vim.bo[buffer].modifiable = true
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "loading the log of " .. job.name .. "…" })
  require("ported.window_manager").open_tab(buffer)
  vim.keymap.set("n", "q", "<Cmd>tabclose<CR>", { buffer = buffer, nowait = true, desc = "Close the log" })
  ask(api.trace(current.project, job.id), function(answer)
    if not vim.api.nvim_buf_is_valid(buffer) then return end
    local lines = answer.ok and parse.log(answer.data) or { answer.error }
    vim.bo[buffer].modifiable = true
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
    vim.bo[buffer].modifiable = false
    for _, win in ipairs(vim.fn.win_findbuf(buffer)) do
      pcall(vim.api.nvim_win_set_cursor, win, { #lines, 0 })
    end
  end)
  return buffer
end

--- Show only this branch's pipelines, or every branch's again.
function M.toggle_branch()
  if not panel then return end
  local state = panel.state
  if not state.branch then return notify("HEAD is not on a branch", vim.log.levels.WARN) end
  state.only_branch = not state.only_branch
  state.pipelines = nil
  render({ quiet = true })
  M.refresh()
end

--- `/`: narrow the pipelines to what matches; on a work tab, search GitLab.
function M.filter(value)
  if tab_kind() then return M.search(value) end
  ctl.filter(value)
end

-- ---------------------------------------------------------------------------
-- Tabs
-- ---------------------------------------------------------------------------

--- The keys of each tab, beside the panel's own.
local TAB_KEYS = {
  pipelines = {
    ["<CR>"] = { function() M.toggle() end, "jobs / log" },
    L = { function() M.log() end, "whole log" },
    r = { function() M.retry() end, "retry" },
    x = { function() M.cancel() end, "cancel" },
    p = { function() M.play() end, "play manual" },
    b = { function() M.toggle_branch() end, "this branch" },
  },
  work = {
    ["<CR>"] = { function() M.edit_work() end, "edit" },
    e = function() M.edit_work() end,
    n = { function() M.new_work() end, "new" },
    c = { function() M.close_or_reopen() end, "close / reopen" },
    D = { function() M.delete() end, "delete" },
    s = { function() M.cycle_state() end, "open / closed / all" },
    m = { function() M.toggle_mine() end, "mine" },
    ["]p"] = { function() M.page(1) end, "next page" },
    ["[p"] = function() M.page(-1) end,
  },
}
M._tab_keys = TAB_KEYS

M.tab = ctl.tab
local cycle, scroll = ctl.cycle, ctl.scroll

-- ---------------------------------------------------------------------------
-- Issues and merge requests
-- ---------------------------------------------------------------------------

--- The panel and the record under its cursor, on a work tab.
local function record_under_cursor()
  local current, item = under_cursor()
  if current and item and item.record then return current, item.record end
  return nil, nil
end

local ref_of = work.ref

--- Read the open work tab again from its first page, after `change(w)`.
local function reload_work(change)
  local p, kind = panel, tab_kind()
  if not (p and kind) then return end
  local w = p.state.work[kind]
  change(w)
  w.items, w.error = nil, nil
  p.fresh_tab = true
  render({ quiet = true })
  M.refresh()
end

--- `c`: close the issue or merge request under the cursor, or reopen it.
function M.close_or_reopen()
  local current, r = record_under_cursor()
  if not (current and r) then return end
  local event, why = work.state_event(r)
  if not event then return notify(why, vim.log.levels.WARN) end
  act(api.WORK[r.kind].update(current.project, r.iid, { state_event = event }), r.kind .. ":" .. r.iid,
    event == "close" and "closing" or "reopening",
    ("%s %s %s"):format(event == "close" and "closed" or "reopened", NOUN[r.kind], ref_of(r)))
end

--- `D`: delete the issue or merge request under the cursor, for good, once
--- its number is typed back. `opts.typed` is a spec's answer.
function M.delete(opts)
  local current, r = record_under_cursor()
  if not (current and r) then return end
  local function go(typed)
    if typed == nil then return end
    if vim.trim(typed) ~= tostring(r.iid) then
      return notify(("not deleted: %q is not %d"):format(vim.trim(typed), r.iid))
    end
    if panel ~= current then return end
    act(api.WORK[r.kind].delete(current.project, r.iid), r.kind .. ":" .. r.iid, "deleting",
      ("deleted %s %s"):format(NOUN[r.kind], ref_of(r)),
      function(answer) return work.explain("delete", answer, {}) end)
  end
  if opts and opts.typed then return go(opts.typed) end
  require("ported.ui.prompt").open({
    prompt = ("delete %s for good — GitLab keeps no copy. Type %d to confirm (c closes it instead)"):format(
      ref_of(r), r.iid) }, go)
end

--- `s`: list the next state (open, closed, merged, all).
function M.cycle_state()
  local kind = tab_kind()
  if not kind then return end
  reload_work(function(w)
    w.state = work.next_state(kind, w.state)
    w.page = 1
  end)
end

--- `m`: only the ones assigned to you (issues) or opened by you (merge
--- requests), or everyone's again.
function M.toggle_mine()
  reload_work(function(w) w.mine, w.page = not w.mine, 1 end)
end

--- `]p` / `[p`: the next or the previous page.
function M.page(step)
  local p, kind = panel, tab_kind()
  if not (p and kind) then return end
  local w = p.state.work[kind]
  local page = (w.page or 1) + step
  if page < 1 or (step > 0 and not w.more) then
    return notify(step > 0 and "this is the last page" or "this is the first page")
  end
  reload_work(function(x) x.page = page end)
end

--- `/` on a work tab: GitLab's search over titles and descriptions, every
--- page of it rather than the one that is loaded. Empty shows all again.
function M.search(value)
  local function with(v)
    if v == nil or not tab_kind() then return end
    reload_work(function(w)
      w.search = vim.trim(v) ~= "" and vim.trim(v) or nil
      w.page = 1
    end)
  end
  if value then return with(value) end
  local p, kind = panel, tab_kind()
  if not (p and kind) then return end
  require("ported.ui.prompt").open({ prompt = "search " .. NOUN[kind] .. "s", default = p.state.work[kind].search or "" },
    with)
end

--- Read what the form completes with and looks names up in, once a
--- session per project; `done(lists)` when every list has an answer.
local function read_lookups(current, done)
  local path = current.project.path
  local have = lookups[path] or {}
  lookups[path] = have
  local wanted = {
    labels = { api.labels, function(data) return vim.tbl_map(function(l) return l.name end, data) end },
    members = { api.members, function(data)
      local ids = {}
      for _, m in ipairs(data) do ids[m.username] = m.id end
      return ids
    end },
    milestones = { api.milestones, function(data)
      local ids = {}
      for _, m in ipairs(data) do ids[m.title] = m.id end
      return ids
    end },
    branches = { api.branches, function(data) return vim.tbl_map(function(b) return b.name end, data) end },
  }
  local remaining = 1
  local function finish()
    remaining = remaining - 1
    if remaining == 0 and done then done(have) end
  end
  for name, how in pairs(wanted) do
    if not have[name] then
      remaining = remaining + 1
      ask(how[1](current.project), function(answer)
        -- A list that could not be read is empty, not missing, so it is
        -- not asked for again on every key; `R` in the panel starts over.
        have[name] = answer.ok and type(answer.data) == "table" and how[2](answer.data) or {}
        finish()
      end, current)
    end
  end
  finish()
end

--- The ids for the names `needs` holds: what was read once, and a search
--- for any member that is not in the first hundred.
local function find_ids(current, needs, done)
  read_lookups(current, function(have)
    local found = { members = vim.tbl_extend("force", {}, have.members or {}), milestones = have.milestones or {} }
    local missing = vim.tbl_filter(function(name) return not found.members[name] end, needs.assignees or {})
    local remaining = 1 + #missing
    local function finish()
      remaining = remaining - 1
      if remaining == 0 then done(found) end
    end
    for _, name in ipairs(missing) do
      ask(api.members(current.project, name), function(answer)
        for _, m in ipairs(answer.ok and answer.data or {}) do
          if m.username == name then found.members[name], have.members[name] = m.id, m.id end
        end
        finish()
      end, current)
    end
    finish()
  end)
end

local function form_buffer() return require("ported.ui.form_buffer") end

-- `:w` in an edit form, as steps over one `write`: `{ current, kind, old,
-- plan, handle, entry }`. The text's own mistakes come back at once
-- (`form.plan`); then, for an edit, the item is read again (`check_fresh`)
-- — a change made on GitLab since the form opened stops the write unless it
-- was `:w!` — the names become ids (`resolve_ids`), and the one PUT or POST
-- goes (`send`). Any step that fails marks the form (`fail`), which stays
-- open until GitLab says yes.

--- Mark the form's lines and say why; the write may be tried again.
local function fail(write, errors, message)
  write.entry.sending = false
  if vim.api.nvim_buf_is_valid(write.handle.buffer) then
    form_buffer().show_errors(write.handle.buffer, errors, "gitlab")
  end
  notify(message, vim.log.levels.WARN)
end

--- The PUT or the POST; on yes the form closes and the list is read again.
local function send(write, fields)
  local api_of, plan = api.WORK[write.kind], write.plan
  local call = write.old and api_of.update(write.current.project, write.old.iid, fields)
    or api_of.create(write.current.project, fields)
  ask(call, function(answer)
    if not answer.ok then
      local action = write.old and "update" or ("create_" .. write.kind)
      local message, errors = work.failure(action, answer, plan.at, { source = plan.record.source })
      return fail(write, errors, message)
    end
    write.entry.sending = false
    write.handle.close()
    local iid = write.old and write.old.iid or (type(answer.data) == "table" and answer.data.iid or nil)
    notify(("%s %s %s"):format(write.old and "saved" or "opened", NOUN[write.kind],
      work.ref({ kind = write.kind, iid = iid })))
    if panel == write.current then M.refresh() end
  end, write.current)
end

--- The plan's names as ids, then `send`.
local function resolve_ids(write)
  local plan = write.plan
  if next(plan.needs) == nil then return send(write, plan.fields) end
  find_ids(write.current, plan.needs, function(found)
    local ready, missing = form.resolve(plan.fields, plan.needs, found, plan.at)
    if #missing > 0 then return fail(write, missing, missing[1].message) end
    send(write, ready)
  end)
end

--- Read the item again; `go()` when it is as the form found it.
local function check_fresh(write, go)
  local old = write.old
  ask(api.WORK[write.kind].get(write.current.project, old.iid), function(answer)
    if not answer.ok then return fail(write, { { lnum = 1, message = answer.error } }, answer.error) end
    local now = type(answer.data) == "table" and work.record(write.kind, answer.data) or nil
    if form.stale(write.kind, old, now) then
      local message = ("%s changed on GitLab since this form opened — :w! overwrites it, :q and e reads it again")
        :format(work.ref(old))
      return fail(write, { { lnum = 1, message = message } }, message)
    end
    go()
  end, write.current)
end

--- `ui.form_buffer`'s submit: the mistakes now, nil to close, or false
--- while GitLab is asked.
local function submit_work(current, kind, old, lines, info, handle)
  local plan = form.plan(kind, old, lines)
  if plan.errors then return plan.errors end
  if plan.nothing then
    notify("nothing changed")
    return nil
  end
  local entry = forms[handle.buffer]
  if entry.sending then
    notify("still sending the last :w")
    return false
  end
  entry.sending = true
  local write = { current = current, kind = kind, old = old, plan = plan, handle = handle, entry = entry }
  if old and not info.bang then
    check_fresh(write, function() resolve_ids(write) end)
  else
    resolve_ids(write)
  end
  return false
end

--- Open the edit form for `old` (nil: a new one of `kind`).
local function open_work_form(current, kind, old, defaults)
  local record = old or form.blank(kind, defaults)
  local handle
  handle = form_buffer().open({
    name = ("gitlab://%s/%s"):format(current.project.path, old and (kind .. "/" .. old.iid) or ("new-" .. kind)),
    title = title(NOUN[kind], old and ref_of(old) or "new"),
    lines = form.render(kind, record),
    omnifunc = "v:lua.require'gitlab_ci'.omnifunc",
    source = "gitlab",
    notify = notify,
    submit = function(lines, info) return submit_work(current, kind, old, lines, info, handle) end,
    closed = function()
      if panel and valid(panel.list) then pcall(vim.api.nvim_set_current_win, panel.list.window) end
    end,
  })
  forms[handle.buffer] = { kind = kind, current = current }
  vim.api.nvim_create_autocmd("BufWipeout", { buffer = handle.buffer, once = true,
    callback = function() forms[handle.buffer] = nil end })
  -- The lists `<C-x><C-o>` offers, read while the form is being typed in.
  read_lookups(current)
  return handle
end

--- `n`: a new issue or merge request; a merge request from this branch.
function M.new_work()
  local current, kind = panel, tab_kind()
  if not (current and kind and current.project) then return end
  local defaults = kind == "merge_request"
    and { source = current.state.branch or "", target = current.state.default_branch or "main" } or nil
  return open_work_form(current, kind, nil, defaults)
end

--- `e` and `<CR>`: edit the issue or merge request under the cursor.
function M.edit_work()
  local current, r = record_under_cursor()
  if not (current and r) then return end
  return open_work_form(current, r.kind, r)
end

--- `<C-x><C-o>` in an edit form: the field names before a colon; after
--- one, the project's labels, members, milestones or branches.
function M.omnifunc(findstart, base)
  local buffer = vim.api.nvim_get_current_buf()
  local entry = forms[buffer]
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_get_current_line()
  local before = line:sub(1, cursor[2])
  local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
  local field = form.field_at(lines, cursor[1])
  local naming = field ~= "description" and not before:find(":", 1, true)
  if findstart == 1 then
    if naming then return (before:find("[%w_]*$") or #before + 1) - 1 end
    local from = 0
    for index = #before, 1, -1 do
      local c = before:sub(index, index)
      if c == "," or c == ":" then from = index break end
    end
    return from + #(before:sub(from + 1):match("^[%s@]*"))
  end
  if not entry then return {} end
  local have = lookups[entry.current.project.path] or {}
  local lists = {
    labels = have.labels, branches = have.branches,
    members = have.members and vim.fn.sort(vim.tbl_keys(have.members)) or nil,
    milestones = have.milestones and vim.fn.sort(vim.tbl_keys(have.milestones)) or nil,
  }
  return form.complete(entry.kind, not naming and field or nil, base, lists)
end

-- ---------------------------------------------------------------------------
-- The token
-- ---------------------------------------------------------------------------

--- Keep `secret` as the token for `host` (the current project's when nil)
--- in the system's keychain; ask for it, hidden, when `secret` is nil.
--- `done(ok)` after.
function M.store_token(secret, host, done)
  local function with_host(h)
    if not h then return done and done(false) end
    if not secret then
      local ok, typed = pcall(vim.fn.inputsecret, ("GitLab token for %s (read_api; api to retry): "):format(h))
      secret = ok and vim.trim(typed or "") or ""
      if secret == "" then return done and done(false) end
    end
    token.store(h, secret, function(ok, err)
      if ok then
        notify(("stored the token for %s in the keychain"):format(h))
        if panel and panel.project and panel.project.host == h then
          panel.token, panel.state.token_source = secret, "keychain"
          M.refresh()
        end
      else
        notify(("could not store the token: %s"):format(err or "?"), vim.log.levels.ERROR)
      end
      if done then done(ok) end
    end)
  end
  if host then return with_host(host) end
  if panel and panel.project then return with_host(panel.project.host) end
  M.project(vim.fn.getcwd(), function(project, _, err)
    if not project then notify(err, vim.log.levels.WARN) end
    with_host(project and project.host)
  end)
end

--- Delete the token for `host` (the current project's when nil).
function M.forget_token(host, done)
  local function with_host(h)
    if not h then return done and done(false) end
    token.forget(h, function(ok, err)
      notify(ok and ("deleted the token for %s"):format(h) or ("nothing deleted: %s"):format(err or "?"))
      if done then done(ok) end
    end)
  end
  if host then return with_host(host) end
  M.project(vim.fn.getcwd(), function(project) with_host(project and project.host) end)
end

-- ---------------------------------------------------------------------------
-- Opening and closing
-- ---------------------------------------------------------------------------

function M.close()
  if not panel then return end
  local closing = panel
  panel = nil
  preview_cache = {}
  ctl.close(closing, poll_timer, preview_timer)
end

--- Open the panel on the project `opts.cwd` (else the current file's
--- folder, else the working directory) is in.
--- @param opts { cwd: string|nil, poll: boolean|nil, tab: string|nil, done: fun()|nil }|nil
function M.open(opts)
  opts = opts or {}
  if panel then M.close() end
  local cwd = opts.cwd
  if not cwd then
    local name = vim.api.nvim_buf_get_name(0)
    cwd = (name ~= "" and vim.bo.buftype == "") and vim.fs.dirname(name) or vim.fn.getcwd()
  end

  local global = {
    o = { function() M.browse() end, "browser" },
    y = { function() M.yank() end, "copy url" },
    ["/"] = { function() M.filter() end, "filter / search" },
    R = { function() M.refresh() end, "refresh" },
    T = { function() M.store_token() end, "token" },
  }
  global = vim.tbl_extend("keep", global, require("ported.ui.tabbed_panel").keys(function() return panel end, {
    cycle = function(step_by) cycle(step_by) end,
    scroll = scroll,
    preview = "scroll preview",
    tab_keys = TAB_KEYS,
    taken = global,
  }))

  local tabbed = require("ported.ui.tabbed_panel")
  -- The bar is as tall as the tallest tab's keys need, so it never jumps.
  local bar_width = tabbed.layout(M.LIST_SHARE, 1).bar.width
  local bar_height = 1
  for _, keys in pairs(TAB_KEYS) do
    bar_height = math.max(bar_height, #window().hint_rows(vim.tbl_extend("force", {}, keys, global), bar_width))
  end
  local rects = tabbed.layout(M.LIST_SHARE, bar_height)
  local state = { expanded = {}, jobs = {}, tab = opts.tab or "pipelines",
    work = { issue = { page = 1, state = "opened" }, merge_request = { page = 1, state = "opened" } } }

  local preview = window().panel({ {} }, {
    name = "GitlabCIPreview", filetype = "gitlabci", rect = rects.preview, enter = false,
    title = title("preview"), footer = false, focusable = false,
  })
  local bar = window().panel({ { { "" } } }, {
    name = "GitlabCIKeys", filetype = "gitlabci", rect = rects.bar, enter = false,
    border = "none", footer = false, focusable = false,
  })
  local list = window().panel(view.rows(state, rects.list.width, M._now()), {
    name = "GitlabCIPanel", filetype = "gitlabci", rect = rects.list, title = title("gitlab"),
    cursorline = true, navigate = false, keys = global, footer = false,
    on_close = function() M.close() end,
  })
  local current = { state = state, items = {}, rects = rects, list = list, preview = preview, bar = bar,
    cwd = cwd, poll = opts.poll ~= false, global_hints = global }
  panel = current
  ctl.bind_tab()

  local group = vim.api.nvim_create_augroup("GitlabCIPanel", { clear = true })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group, buffer = list.buffer, desc = "Show the pipeline or job under the cursor",
    callback = function() preview_soon() end,
  })
  require("ported.ui.resize").follow("gitlab panel", function()
    if panel then M.open({ cwd = panel.cwd, poll = panel.poll, tab = panel.state.tab }) end
  end)

  state.busy = "finding the project"
  render({ quiet = true })
  M.project(cwd, function(project, branch, err, default_branch)
    if panel ~= current then return end
    state.busy = nil
    if not project then
      state.error = err
      return render({ quiet = true })
    end
    current.project, state.remote, state.branch, state.default_branch = project, project, branch, default_branch
    token.get(project.host, function(found, source)
      if panel ~= current then return end
      current.token, state.token_source = found, source or false
      M.refresh(opts.done)
    end)
  end)
  return current
end

function M.setup()
  require("ported.core.command").register({
    { name = "GitlabCI", callback = function(args) M.open({ cwd = args.args ~= "" and args.args or nil }) end,
      opts = { nargs = "?", complete = "dir", force = true,
        desc = "This project's GitLab pipelines, issues and merge requests" } },
    { name = "GitlabToken", callback = function(args)
        if args.bang then return M.forget_token(args.args ~= "" and args.args or nil) end
        M.store_token(nil, args.args ~= "" and args.args or nil)
      end,
      opts = { nargs = "?", bang = true, force = true,
        desc = "Store the GitLab token in the system keychain (! deletes it); [host]" } },
  })
end

return M
