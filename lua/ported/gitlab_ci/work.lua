--- GitLab's issues and merge requests as the panel's records. Pure.
---
--- One record for both, `kind` saying which, so the list, the preview and the
--- form handle them alike and differ only where GitLab does: a merge request
--- has branches, a merge state and a draft flag; an issue may be
--- confidential.
---
--- A merge request's draft is its title's prefix — `Draft:`, `[Draft]` or
--- `(Draft)`, which is what GitLab itself reads — so the record keeps the
--- title without it and says `draft` beside it, and the form puts the prefix
--- back when it sends the title (`gitlab_ci.form`).
local parse = require("ported.gitlab_ci.parse")

local M = {}

local function present(value)
  if value == nil or value == vim.NIL then return nil end
  return value
end

local function list(value)
  value = present(value)
  return type(value) == "table" and value or {}
end

local function username(user)
  user = present(user)
  return type(user) == "table" and present(user.username) or nil
end

local function words(value)
  value = present(value)
  return type(value) == "string" and (value:gsub("_", " ")) or nil
end

--- The prefixes GitLab reads as "draft", in any case, at the title's start.
local DRAFT_PREFIXES = { "^%s*[Dd][Rr][Aa][Ff][Tt]%s*:%s*", "^%s*%[[Dd][Rr][Aa][Ff][Tt]%]%s*",
  "^%s*%([Dd][Rr][Aa][Ff][Tt]%)%s*" }

--- A title without its draft prefix, and whether it had one.
--- @param title string
--- @return string bare, boolean had
function M.strip_draft(title)
  for _, pattern in ipairs(DRAFT_PREFIXES) do
    local from, to = title:find(pattern)
    if from then return title:sub(to + 1), true end
  end
  return title, false
end

--- The people a JSON answer assigns: `assignees`, else the old `assignee`.
local function assignees_of(item)
  local out = {}
  for _, user in ipairs(list(item.assignees)) do out[#out + 1] = username(user) end
  if #out == 0 and username(item.assignee) then out[1] = username(item.assignee) end
  return out
end

--- One issue or merge request as a record.
--- @param kind "issue"|"merge_request"
--- @param item table  GitLab's JSON for it
--- @return table
function M.record(kind, item)
  local title = present(item.title) or ""
  local draft = false
  if kind == "merge_request" then
    local had
    title, had = M.strip_draft(title)
    draft = had or present(item.draft) == true or present(item.work_in_progress) == true
  end
  local milestone = present(item.milestone)
  local state = present(item.state) or "opened"
  local updated_at = present(item.updated_at)
  local r = {
    kind = kind,
    iid = present(item.iid),
    title = title,
    state = state,
    labels = vim.list_slice(list(item.labels)),
    assignees = assignees_of(item),
    author = username(item.author),
    milestone = type(milestone) == "table" and (present(milestone.title) or "") or "",
    description = ((present(item.description) or ""):gsub("\r\n", "\n")),
    created = parse.time(present(item.created_at)),
    updated = parse.time(updated_at),
    updated_at = updated_at,
    web_url = present(item.web_url),
    notes = present(item.user_notes_count),
    locked = state == "locked" or present(item.discussion_locked) == true,
    draft = draft,
  }
  if kind == "issue" then
    r.confidential = present(item.confidential) == true
  else
    r.source, r.target = present(item.source_branch), present(item.target_branch)
    r.merge_status = words(present(item.detailed_merge_status) or present(item.merge_status))
    r.conflicts = present(item.has_conflicts) == true
    r.squash = present(item.squash) == true
    r.remove_source = present(item.force_remove_source_branch) == true
  end
  return r
end

--- A list answer as records, in GitLab's order.
--- @param kind "issue"|"merge_request"
--- @param items table[]|nil
--- @return table[]
function M.records(kind, items)
  local out = {}
  for _, item in ipairs(list(items)) do out[#out + 1] = M.record(kind, item) end
  return out
end

--- How GitLab refers to one: `#12` an issue, `!12` a merge request.
M.REF = { issue = "#", merge_request = "!" }

--- @param r { kind: string, iid: integer|nil }
--- @return string
function M.ref(r) return (M.REF[r.kind] or "#") .. tostring(r.iid or "?") end

--- The states a list steps through with `s`, in order; a merge request
--- has one more than an issue.
M.STATES = { issue = { "opened", "closed", "all" }, merge_request = { "opened", "merged", "closed", "all" } }

--- The state after `state` in `kind`'s list, round the end; an unknown
--- state starts again at the first.
--- @param kind "issue"|"merge_request"
--- @param state string|nil
--- @return string
function M.next_state(kind, state)
  local states = M.STATES[kind]
  for index, s in ipairs(states) do
    if s == state then return states[index % #states + 1] end
  end
  return states[1]
end

--- What "mine" asks GitLab for: the issues assigned to you, the merge
--- requests you opened.
M.MINE_SCOPE = { issue = "assigned_to_me", merge_request = "created_by_me" }

--- What `c` does to a record: GitLab's `state_event`, or nil and why not.
--- @param r { kind: string|nil, state: string }
--- @return "close"|"reopen"|nil event, string|nil why
function M.state_event(r)
  if r.state == "opened" then return "close" end
  if r.state == "closed" then return "reopen" end
  return nil, ("a %s merge request cannot be closed or reopened"):format(r.state)
end

local function said(answer)
  local parts = { answer.error or "" }
  for _, m in ipairs(answer.messages or {}) do parts[#parts + 1] = m end
  return table.concat(parts, "\n"):lower()
end

--- What a failed answer means for what was asked: `action` is
--- `create_merge_request`, `delete`, `update`…; `context` what the form held.
--- The two failures that have a next step get it; any other is what the
--- answer already said.
--- @param action string
--- @param answer { status: integer|nil, error: string|nil, messages: string[]|nil }
--- @param context { source: string|nil }
--- @return string sentence, string|nil field  the form's field it is about
function M.explain(action, answer, context)
  local text = said(answer)
  if action == "create_merge_request" and text:find("source", 1, true)
    and (text:find("invalid", 1, true) or text:find("not exist", 1, true) or text:find("doesn't exist", 1, true)) then
    return ("GitLab has no branch %s yet — `git push -u origin %s`, then :w again"):format(
      context.source or "?", context.source or "<branch>"), "source"
  end
  if action == "delete" and answer.status == 403 then
    return "only a project Owner can delete it (403) — c closes it instead"
  end
  return answer.error or "GitLab did not say why"
end

--- A refused write as the form shows it: the sentence, and the mistakes on
--- the lines they are about (`at` from `gitlab_ci.form.parse`) — an
--- explanation with a next step on its field's line, else each of GitLab's
--- `field: reason` lines on that field's, else the whole answer on line 1.
--- @param action string
--- @param answer table
--- @param at table<string, integer>
--- @param context { source: string|nil }
--- @return string message, { lnum: integer, message: string }[] errors
function M.failure(action, answer, at, context)
  local message, field = M.explain(action, answer, context)
  if field then return message, { { lnum = at[field] or 1, message = message } } end
  local placed = require("ported.gitlab_ci.form").place(answer.messages or {}, at)
  if #placed == 0 then placed = { { lnum = 1, message = message } } end
  return message, placed
end

return M
