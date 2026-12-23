-- custom/pack_manager/updates.lua
--
-- Which plugins have updates, and what is in them.
--
-- vim.pack knows the pending revision of a plugin (`rev_to`) from what has
-- been fetched.  Its own fetch waits for every plugin before returning, so
-- the fetching is done here, a few at a time, with the editor free meanwhile.
-- Nothing is changed on disk beyond Git's record of the remote; applying an
-- update stays with vim.pack.update() and its review.

local M = {}

local JOBS = 6
local TIMEOUT_MS = 60000
local MAX_COMMITS = 200

local function git(path, args, on_exit)
  local cmd = vim.list_extend({ "git", "-C", path }, args)
  vim.system(cmd, {
    text = true,
    timeout = TIMEOUT_MS,
    -- A private or renamed repository must fail, not ask for a password.
    env = { GIT_TERMINAL_PROMPT = "0", GCM_INTERACTIVE = "never" },
  }, vim.schedule_wrap(on_exit))
end

---Run `step(item, next)` over `items`, JOBS at a time.
local function each(items, step, done)
  local at, open = 0, 0
  if #items == 0 then
    done()
    return
  end
  local function advance()
    while open < JOBS and at < #items do
      at, open = at + 1, open + 1
      step(items[at], function()
        open = open - 1
        if at >= #items and open == 0 then
          done()
        else
          advance()
        end
      end)
    end
  end
  advance()
end

---Fetch every plugin.
---@param plugins {name: string, path: string}[]
---@param on_progress fun(done: integer, total: integer)
---@param on_done fun(failed: table<string, string>) by plugin name
function M.fetch(plugins, on_progress, on_done)
  local failed, finished = {}, 0
  each(plugins, function(plugin, next_one)
    git(plugin.path, { "fetch", "--quiet", "--tags", "--force", "origin" }, function(out)
      if out.code ~= 0 then
        local why = vim.trim(out.stderr or "")
        failed[plugin.name] = why ~= "" and why or ("git exited with " .. out.code)
      end
      finished = finished + 1
      on_progress(finished, #plugins)
      next_one()
    end)
  end, function()
    on_done(failed)
  end)
end

---What `git show-ref --head --dereference` says about a repository.
---@param text string
---@return {head: string|nil, default: string|nil, branches: table<string, string>, tags: table<string, string>}
function M.parse_refs(text)
  local refs = { branches = {}, tags = {} }
  for hash, name in text:gmatch("(%x+) ([^\r\n]+)") do
    local branch = name:match("^refs/remotes/origin/(.+)$")
    local tag = name:match("^refs/tags/(.+)$")
    if name == "HEAD" then
      refs.head = hash
    elseif branch == "HEAD" then
      refs.default = hash
    elseif branch then
      refs.branches[branch] = hash
    elseif tag then
      -- "v1^{}" is the commit an annotated tag points at, and comes second.
      refs.tags[(tag:gsub("%^{}$", ""))] = hash
    end
  end
  return refs
end

---The revision a plugin's `version` stands for, as vim.pack resolves it: the
---default branch, a branch, a tag or commit, or the newest tag in a range.
---@param version any
---@param refs table from parse_refs
---@return string|nil
function M.target(version, refs)
  if version == nil then
    return refs.default
  end
  if type(version) == "string" then
    return refs.branches[version] or refs.tags[version] or (version:match("^%x+$") and #version >= 7 and version or nil)
  end
  local best, hash
  for tag, commit in pairs(refs.tags) do
    local parsed = vim.version.parse(tag, { strict = false })
    if parsed and version:has(parsed) and (not best or vim.version.gt(parsed, best)) then
      best, hash = parsed, commit
    end
  end
  return hash
end

---Where every plugin stands: its revision, the pending one, what there is to
---choose from.  One Git process each, a few at a time.
---@param plugins {name: string, path: string, version: any}[]
---@param on_done fun(info: table<string, {rev: string|nil, rev_to: string|nil, branches: integer, tags: integer}>)
function M.inspect(plugins, on_done)
  local info = {}
  each(plugins, function(plugin, next_one)
    git(plugin.path, { "show-ref", "--head", "--dereference" }, function(out)
      if out.code == 0 then
        local refs = M.parse_refs(out.stdout or "")
        info[plugin.name] = {
          rev = refs.head,
          rev_to = M.target(plugin.version, refs),
          branches = vim.tbl_count(refs.branches),
          tags = vim.tbl_count(refs.tags),
        }
      end
      next_one()
    end)
  end, function()
    on_done(info)
  end)
end

---@class pack.Commit
---@field hash string
---@field subject string
---@field age string
---@field breaking boolean

---Conventional Commits mark a breaking change with "!" before the colon, or a
---"BREAKING CHANGE" footer.
---@param subject string
---@param body string
---@return boolean
function M.is_breaking(subject, body)
  return subject:match("^%a+%b()!:") ~= nil
    or subject:match("^%a+!:") ~= nil
    or body:match("BREAKING[ %-]CHANGE") ~= nil
end

---@param text string output of `git log` in the format below
---@return pack.Commit[]
function M.parse_log(text)
  local commits = {}
  for record in text:gmatch("([^\30]+)") do
    local hash, subject, age, body = record:match("^%s*(%x+)\31([^\31]*)\31([^\31]*)\31(.*)$")
    if hash then
      commits[#commits + 1] = { hash = hash, subject = subject, age = age, breaking = M.is_breaking(subject, body) }
    end
  end
  return commits
end

---The commits an update brings, newest first.
---@param plugin {path: string, rev: string, rev_to: string}
---@param cb fun(commits: pack.Commit[], err: string|nil)
function M.log(plugin, cb)
  git(plugin.path, {
    "log",
    "--max-count=" .. MAX_COMMITS,
    "--pretty=format:%h%x1f%s%x1f%cr%x1f%b%x1e",
    plugin.rev .. ".." .. plugin.rev_to,
  }, function(out)
    if out.code ~= 0 then
      cb({}, vim.trim(out.stderr or ""))
    else
      cb(M.parse_log(out.stdout or ""), nil)
    end
  end)
end

---Logs of every plugin with an update.
---@param plugins table[] as vim.pack.get() gives them
---@param on_done fun(logs: table<string, {commits: pack.Commit[], breaking: integer, err: string|nil}>)
function M.logs(plugins, on_done)
  local logs = {}
  each(plugins, function(plugin, next_one)
    M.log(plugin, function(commits, err)
      local breaking = 0
      for _, commit in ipairs(commits) do
        breaking = breaking + (commit.breaking and 1 or 0)
      end
      logs[plugin.spec.name] = { commits = commits, breaking = breaking, err = err }
      next_one()
    end)
  end, function()
    on_done(logs)
  end)
end

return M
