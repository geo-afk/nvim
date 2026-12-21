--- An issue or a merge request as the text of an edit form, that text read
--- back, and what an edit changed as the fields GitLab's API takes. Pure.
---
--- The text is a commit message's shape: `field: value` lines, a blank line,
--- then the description exactly as written — so a description is free to
--- hold `title: x`, `---` or `# Heading`, because nothing after the first
--- blank line is read as a field. `parse(render(r))` is `r` for every record;
--- `test/gitlab_ci_form_spec.lua` holds that over generated ones.
---
--- People and milestones are names in the text and ids in the API. `changes`
--- says which names need looking up (`needs`), the shell looks them up, and
--- `resolve` puts the ids in — a name nobody has is a mistake on its line,
--- not a 400 from GitLab.
local M = {}

--- The header's fields, in the order the form writes them.
M.FIELDS = {
  issue = { "title", "labels", "assignees", "milestone", "confidential" },
  merge_request = { "title", "source", "target", "labels", "assignees", "milestone", "draft", "squash", "remove_source" },
}

local BOOLEAN = { confidential = true, draft = true, squash = true, remove_source = true }
local LIST = { labels = true, assignees = true }

--- GitLab's names for the form's fields, where they differ: what a 422
--- names, and what a PUT sends.
local API_NAME = { source = "source_branch", target = "target_branch", assignees = "assignee_ids",
  milestone = "milestone_id", remove_source = "remove_source_branch" }

local trim = vim.trim

local function names_in(list)
  local out = {}
  for i, name in ipairs(list) do out[i] = name end
  return out
end

--- An empty record of `kind`, with `defaults` over it.
--- @param kind "issue"|"merge_request"
--- @param defaults table|nil
function M.blank(kind, defaults)
  local r = { title = "", labels = {}, assignees = {}, milestone = "", description = "" }
  if kind == "issue" then
    r.confidential = false
  else
    r.source, r.target, r.draft, r.squash, r.remove_source = "", "", false, false, true
  end
  return vim.tbl_extend("force", r, defaults or {})
end

local function value_text(field, value)
  if BOOLEAN[field] then return value and "yes" or "no" end
  if field == "assignees" then
    return table.concat(vim.tbl_map(function(name) return "@" .. name end, value or {}), ", ")
  end
  if field == "labels" then return table.concat(value or {}, ", ") end
  return value or ""
end

--- The form's lines for `r`.
--- @param kind "issue"|"merge_request"
--- @param r table
--- @return string[]
function M.render(kind, r)
  local lines = {}
  for _, field in ipairs(M.FIELDS[kind]) do
    lines[#lines + 1] = field .. ": " .. value_text(field, r[field])
  end
  lines[#lines + 1] = ""
  if r.description and r.description ~= "" then
    vim.list_extend(lines, vim.split(r.description, "\n", { plain = true }))
  end
  return lines
end

local function known(kind)
  local set = {}
  for _, field in ipairs(M.FIELDS[kind]) do set[field] = true end
  return set
end

local function read_list(field, value)
  local out, seen = {}, {}
  local separators = field == "assignees" and "[^,%s]+" or "[^,]+"
  for piece in value:gmatch(separators) do
    local name = trim(piece)
    if field == "assignees" then name = name:gsub("^@", "") end
    local key = name:lower()
    if name ~= "" and not seen[key] then seen[key], out[#out + 1] = true, name end
  end
  return out
end

local YES = { yes = true, y = true, ["true"] = true, on = true, ["1"] = true }
local NO = { no = true, n = true, ["false"] = true, off = true, ["0"] = true, [""] = true }

--- The header line `line` as a field and its value, or nil when it is not
--- one. A field's name is read in any case.
--- @param line string
--- @return string|nil field, string value
local function field_of(line)
  local key, value = line:match("^%s*([%a_][%w_]*)%s*:(.*)$")
  if not key then return nil, "" end
  return key:lower(), trim(value)
end

--- Read the form back.
--- @param kind "issue"|"merge_request"
--- @param lines string[]
--- @return table record, { lnum: integer, message: string }[] errors, table<string, integer> at
function M.parse(kind, lines)
  local r = M.blank(kind, kind == "merge_request" and { remove_source = false } or nil)
  local errors, at = {}, {}
  local fields = known(kind)
  local function mistake(lnum, message) errors[#errors + 1] = { lnum = lnum, message = message } end
  local body_from
  for lnum, line in ipairs(lines) do
    if trim(line) == "" then
      body_from = lnum + 1
      break
    end
    if not line:match("^%s*#") then
      local field, value = field_of(line)
      if not field then
        mistake(lnum, "expected `field: value` — the description goes after a blank line")
      elseif not fields[field] then
        mistake(lnum, ("no field %q — the fields are %s"):format(field, table.concat(M.FIELDS[kind], ", ")))
      elseif at[field] then
        mistake(lnum, ("%s is given twice (first on line %d)"):format(field, at[field]))
      else
        at[field] = lnum
        if BOOLEAN[field] then
          local word = value:lower()
          if YES[word] then r[field] = true
          elseif NO[word] then r[field] = false
          else mistake(lnum, ("%s is yes or no, not %q"):format(field, value)) end
        elseif LIST[field] then
          r[field] = read_list(field, value)
        else
          r[field] = value
        end
      end
    end
  end
  if body_from and body_from <= #lines then
    at.description = body_from
    r.description = table.concat(vim.list_slice(lines, body_from), "\n")
  end
  if r.title == "" then
    mistake(at.title or 1, at.title and "the title is empty" or "the title is missing — `title: …` on line 1")
  end
  if kind == "merge_request" then
    if r.source == "" then
      mistake(at.source or 1, "the source branch is empty")
    elseif r.target ~= "" and r.source == r.target then
      mistake(at.source or 1, ("the source and target are both %s"):format(r.source))
    end
    if r.target == "" then mistake(at.target or 1, "the target branch is empty") end
  end
  table.sort(errors, function(a, b) return a.lnum < b.lnum end)
  return r, errors, at
end

--- The field the form's line `lnum` is in: a header field's name,
--- "description" after the blank line, nil on the blank line itself. What
--- `<C-x><C-o>` completes is decided by it.
--- @param lines string[]
--- @param lnum integer
--- @return string|nil
function M.field_at(lines, lnum)
  for index, line in ipairs(lines) do
    if trim(line) == "" then
      if index == lnum then return nil end
      if index < lnum then return "description" end
    end
    if index == lnum then return (field_of(line)) end
  end
  return nil
end

--- The labels to add and the ones to remove to go from `old` to `new`.
--- GitLab's labels ignore case, so a change of case alone is no change.
--- @param old string[]
--- @param new string[]
--- @return string[] add, string[] remove
function M.diff_labels(old, new)
  local function set(list)
    local s = {}
    for _, name in ipairs(list) do s[name:lower()] = true end
    return s
  end
  local before, after = set(old), set(new)
  local add, remove = {}, {}
  for _, name in ipairs(new) do if not before[name:lower()] then add[#add + 1] = name end end
  for _, name in ipairs(old) do if not after[name:lower()] then remove[#remove + 1] = name end end
  return add, remove
end

local function same_people(a, b)
  local add, remove = M.diff_labels(a or {}, b or {})
  return #add == 0 and #remove == 0
end

local function title_of(kind, r)
  if kind == "merge_request" and r.draft then return "Draft: " .. r.title end
  return r.title
end

--- What to send to go from `old` to `new` (`old` nil: a new one).
---
--- `fields` are GitLab's, ready to send; `needs` are names to turn into ids
--- first (`assignees`, `milestone`), for `resolve`; `errors` are changes
--- GitLab would refuse, on their lines (`at` from `parse`).
--- @param kind "issue"|"merge_request"
--- @param old table|nil
--- @param new table
--- @param at table<string, integer>|nil
--- @return table fields, table needs, { lnum: integer, message: string }[] errors
function M.changes(kind, old, new, at)
  local fields, needs, errors = {}, {}, {}
  at = at or {}
  if not old then
    fields.title = title_of(kind, new)
    if new.description ~= "" then fields.description = new.description end
    if #new.labels > 0 then fields.labels = table.concat(new.labels, ",") end
    if #new.assignees > 0 then needs.assignees = names_in(new.assignees) end
    if new.milestone ~= "" then needs.milestone = new.milestone end
    if kind == "issue" then
      if new.confidential then fields.confidential = true end
    else
      fields.source_branch, fields.target_branch = new.source, new.target
      if new.squash then fields.squash = true end
      if new.remove_source then fields.remove_source_branch = true end
    end
    return fields, needs, errors
  end
  if title_of(kind, old) ~= title_of(kind, new) then fields.title = title_of(kind, new) end
  if old.description ~= new.description then fields.description = new.description end
  local add, remove = M.diff_labels(old.labels, new.labels)
  if #add > 0 then fields.add_labels = table.concat(add, ",") end
  if #remove > 0 then fields.remove_labels = table.concat(remove, ",") end
  if not same_people(old.assignees, new.assignees) then needs.assignees = names_in(new.assignees) end
  if old.milestone ~= new.milestone then needs.milestone = new.milestone end
  if kind == "issue" then
    if old.confidential ~= new.confidential then fields.confidential = new.confidential end
  else
    if old.source ~= new.source then
      errors[#errors + 1] = { lnum = at.source or 1,
        message = ("an open merge request keeps its source branch (%s); open a new one from %s"):format(
          old.source, new.source) }
    end
    if old.target ~= new.target then fields.target_branch = new.target end
    if old.squash ~= new.squash then fields.squash = new.squash end
    if old.remove_source ~= new.remove_source then fields.remove_source_branch = new.remove_source end
  end
  return fields, needs, errors
end

--- What `:w` on `lines` would do, decided from the text alone: `{ errors }`
--- (the text's mistakes, or a change GitLab would refuse), `{ nothing =
--- true }` (an edit that changed nothing), or `{ fields, needs, at, record
--- }` to send once `needs` are ids.
--- @param kind "issue"|"merge_request"
--- @param old table|nil
--- @param lines string[]
--- @return table
function M.plan(kind, old, lines)
  local record, errors, at = M.parse(kind, lines)
  if #errors > 0 then return { errors = errors } end
  local fields, needs, refused = M.changes(kind, old, record, at)
  if #refused > 0 then return { errors = refused } end
  if old and next(fields) == nil and next(needs) == nil then return { nothing = true } end
  return { fields = fields, needs = needs, at = at, record = record }
end

--- `fields` with the looked-up ids of `needs` in: `found.members` maps a
--- username to its id, `found.milestones` a title to its id. A name with no
--- id is a mistake on its field's line.
--- @param fields table
--- @param needs { assignees: string[]|nil, milestone: string|nil }
--- @param found { members: table<string, integer>, milestones: table<string, integer> }
--- @param at table<string, integer>
--- @return table fields, { lnum: integer, message: string }[] errors
function M.resolve(fields, needs, found, at)
  local out, errors = vim.deepcopy(fields), {}
  if needs.assignees then
    local ids, missing = {}, {}
    for _, name in ipairs(needs.assignees) do
      local id = found.members[name] or found.members[name:lower()]
      if id then ids[#ids + 1] = id else missing[#missing + 1] = "@" .. name end
    end
    if #missing > 0 then
      errors[#errors + 1] = { lnum = at.assignees or 1,
        message = ("no project member %s — <C-x><C-o> lists them"):format(table.concat(missing, ", ")) }
    end
    out.assignee_ids = ids
  end
  if needs.milestone then
    if needs.milestone == "" then
      out.milestone_id = 0
    elseif found.milestones[needs.milestone] then
      out.milestone_id = found.milestones[needs.milestone]
    else
      errors[#errors + 1] = { lnum = at.milestone or 1,
        message = ("no open milestone %q — <C-x><C-o> lists them"):format(needs.milestone) }
    end
  end
  return out, errors
end

--- GitLab's rejections (`api.answer`'s `messages`, `field: what`) on the
--- lines of the fields they name; one about no field goes on line 1.
--- @param messages string[]
--- @param at table<string, integer>
--- @return { lnum: integer, message: string }[]
function M.place(messages, at)
  local by_api = {}
  for field, api in pairs(API_NAME) do by_api[api] = field end
  local out = {}
  for _, message in ipairs(messages) do
    local key = message:match("^([%w_]+):")
    local field = key and (by_api[key] or key)
    out[#out + 1] = { lnum = (field and at[field]) or 1, message = message }
  end
  return out
end

--- Which list each field completes from.
local COMPLETES = { labels = "labels", assignees = "members", milestone = "milestones",
  source = "branches", target = "branches" }

--- What `<C-x><C-o>` offers on a line of `field` (nil: before the colon,
--- where the field's name goes) for the text `base` already typed. `lists`
--- holds the project's names, each list nil until it has been read.
--- @param kind "issue"|"merge_request"
--- @param field string|nil
--- @param base string
--- @param lists { labels: string[]|nil, members: string[]|nil, milestones: string[]|nil, branches: string[]|nil }
--- @return { word: string, abbr: string|nil }[]
function M.complete(kind, field, base, lists)
  local prefix = base:lower()
  local function starts(name) return name:lower():sub(1, #prefix) == prefix end
  local out = {}
  if not field then
    for _, name in ipairs(M.FIELDS[kind]) do
      if starts(name) then out[#out + 1] = { word = name .. ": ", abbr = name } end
    end
    return out
  end
  if BOOLEAN[field] then return { { word = "yes" }, { word = "no" } } end
  for _, name in ipairs(lists[COMPLETES[field] or ""] or {}) do
    if starts(name) then out[#out + 1] = { word = field == "assignees" and ("@" .. name) or name } end
  end
  return out
end

--- Whether the item changed on GitLab since the form read it, in what the
--- form shows: `seen` is the record it opened on, `now` the one read again.
---
--- Not `updated_at`: GitLab moves it by itself — a comment, and a new merge
--- request's mergeability check moments after it is made (measured on
--- gitlab.com 2026-11-26, where an edit straight after creating a merge
--- request was refused as stale). The form's own text, rendered from each,
--- is exactly what a person could overwrite. Nothing to compare is not a
--- conflict.
--- @param kind "issue"|"merge_request"
--- @param seen table|nil
--- @param now table|nil
--- @return boolean
function M.stale(kind, seen, now)
  if not (seen and now) then return false end
  return not vim.deep_equal(M.render(kind, seen), M.render(kind, now))
end

return M
