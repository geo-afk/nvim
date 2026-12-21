--- GitLab's answers as the panel's records. Pure.
---
--- Times become seconds since the epoch (UTC), so the view can say "3m ago"
--- against any clock a spec hands it; a job's log loses the terminal colours,
--- the collapsible-section markers and the text a `\r` drew over, which is
--- what GitLab's own page does before it shows one.
local M = {}

--- Days since 1970-01-01 of a proleptic Gregorian date, with no time zone
--- in it: one calendar for the configuration (it was written five times).
local days_from_civil = require("ported.increment.civil").to_days

--- An ISO 8601 time (`2026-11-24T19:39:04.123Z`, or with `+hh:mm`) as whole
--- seconds since the epoch, or nil.
--- @param iso string|nil
--- @return integer|nil
function M.time(iso)
  if type(iso) ~= "string" then return nil end
  local y, mo, d, h, mi, s, rest = iso:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)$")
  if not y then return nil end
  local offset = 0
  local sign, oh, om = rest:match("([+-])(%d%d):?(%d%d)$")
  if sign then
    offset = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "+" and 1 or -1)
  end
  local days = days_from_civil(tonumber(y) or 0, tonumber(mo) or 0, tonumber(d) or 0)
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s) - offset
end

--- How long ago, in one unit: `4s`, `2m`, `3h`, `3d`.
--- @param seconds number
function M.ago(seconds)
  if seconds < 0 then return "now" end
  if seconds < 60 then return ("%ds"):format(seconds) end
  if seconds < 3600 then return ("%dm"):format(math.floor(seconds / 60)) end
  if seconds < 86400 then return ("%dh"):format(math.floor(seconds / 3600)) end
  return ("%dd"):format(math.floor(seconds / 86400))
end

--- How long something took: `45s`, `1m 05s`, `1h 02m`.
--- @param seconds number|nil
--- @return string|nil
function M.duration(seconds)
  if type(seconds) ~= "number" then return nil end
  local s = math.floor(seconds)
  if s < 60 then return ("%ds"):format(s) end
  if s < 3600 then return ("%dm %02ds"):format(math.floor(s / 60), s % 60) end
  return ("%dh %02dm"):format(math.floor(s / 3600), math.floor((s % 3600) / 60))
end

local ACTIVE = { created = true, waiting_for_resource = true, preparing = true, pending = true, running = true }

--- Whether a pipeline or job in this state may still change by itself.
function M.active(status) return ACTIVE[status or ""] == true end

local function words(value)
  return type(value) == "string" and (value:gsub("_", " ")) or nil
end

--- `merge_request_event` is a merge request.
local function source_of(source)
  local said = words(source)
  return said and (said:gsub(" event$", "")) or nil
end

local function pipeline_record(p)
  return {
    id = p.id, iid = p.iid, sha = p.sha, short = type(p.sha) == "string" and p.sha:sub(1, 8) or nil,
    ref = p.ref, status = p.status, source = source_of(p.source),
    created = M.time(p.created_at), updated = M.time(p.updated_at), web_url = p.web_url,
  }
end

--- The pipelines list.
--- @param data table[]
function M.pipelines(data)
  local out = {}
  for _, p in ipairs(type(data) == "table" and data or {}) do out[#out + 1] = pipeline_record(p) end
  return out
end

--- One pipeline's detail: the list's record and who started it, when it ran
--- and how long it took and waited.
function M.pipeline(p)
  local record = pipeline_record(p)
  record.user = type(p.user) == "table" and (p.user.username or p.user.name) or nil
  record.started = M.time(p.started_at)
  record.finished = M.time(p.finished_at)
  record.duration = type(p.duration) == "number" and p.duration or nil
  record.queued = type(p.queued_duration) == "number" and p.queued_duration or nil
  return record
end

local function runner_record(r)
  if type(r) ~= "table" or not r.id then return nil end
  local paused = r.paused
  if paused == nil and r.active ~= nil then paused = not r.active end
  local online = r.online
  if online == nil and type(r.status) == "string" then online = r.status == "online" end
  return { id = r.id, description = r.description, shared = r.is_shared == true,
    online = online, paused = paused == true }
end

--- A pipeline's jobs in the order they run: stage by stage — a stage's
--- jobs are made before the next stage's, so the lowest id in a stage says
--- where it comes — and by name within one.
--- @param data table[]
function M.jobs(data)
  local out, first = {}, {}
  for _, j in ipairs(type(data) == "table" and data or {}) do
    local stage = j.stage or ""
    first[stage] = math.min(first[stage] or math.huge, j.id or math.huge)
    out[#out + 1] = {
      id = j.id, name = j.name or ("job " .. tostring(j.id)), stage = stage, status = j.status,
      duration = type(j.duration) == "number" and j.duration or nil,
      queued = type(j.queued_duration) == "number" and j.queued_duration or nil,
      created = M.time(j.created_at), started = M.time(j.started_at), finished = M.time(j.finished_at),
      runner = runner_record(j.runner), failure = words(j.failure_reason),
      allow_failure = j.allow_failure == true, tags = j.tag_list, web_url = j.web_url,
    }
  end
  table.sort(out, function(a, b)
    if a.stage ~= b.stage then return first[a.stage] < first[b.stage] end
    if a.name ~= b.name then return a.name < b.name end
    return (a.id or 0) < (b.id or 0)
  end)
  return out
end

--- The project's runners, the project's own first, then by id.
function M.runners(data)
  local out = {}
  for _, r in ipairs(type(data) == "table" and data or {}) do out[#out + 1] = runner_record(r) end
  table.sort(out, function(a, b)
    if a.shared ~= b.shared then return not a.shared end
    return a.id < b.id
  end)
  return out
end

--- A job's log as the lines a person would read: no colour or erase codes,
--- no section markers, and of a line drawn over with `\r` only what was left.
--- `last` keeps only that many lines from the end.
--- @param raw string
--- @param last integer|nil
--- @return string[]
function M.log(raw, last)
  local lines = vim.split(raw or "", "\n", { plain = true })
  if lines[#lines] == "" then lines[#lines] = nil end
  local from = last and math.max(1, #lines - last + 1) or 1
  local out = {}
  for index = from, #lines do
    local line = lines[index]
    local only_marker = line:sub(1, 12) == "section_end:" and line:match("^section_end:%d+:[^\r]*\r") ~= nil
    -- `\r\n` ends a line; any other `\r` starts drawing over it. Both
    -- patterns are anchored: an unanchored `.*()\r` retries from every
    -- byte, and a 240-byte line cost 160 µs.
    if line:find("\r", 1, true) then
      while line:byte(-1) == 13 do line = line:sub(1, -2) end
      local last_cr = line:match("^.*()\r")
      if last_cr then line = line:sub(last_cr + 1) end
    end
    if line:find("\27", 1, true) then
      line = line:gsub("\27%[[%d;?]*[%a@]", ""):gsub("\27[%]P][^\7\27]*[\7]?", ""):gsub("\27", "")
    end
    if not (only_marker and line == "") then out[#out + 1] = line end
  end
  return out
end

return M
