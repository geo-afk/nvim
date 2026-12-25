-- =============================================================================
-- statusline/components/git.lua
-- The branch and the changed files of the repository of the file being edited,
-- fetched in the background and drawn from the last answer.
-- =============================================================================

local M = {}
local hl = require("ui.statusline.highlights").hl
local utils = require("ui.statusline.utils")

-- Injected by init.lua after setup (avoids circular require and gives us
-- the same debounced, surgical redraw path as every other component).
M.redraw_fn = function() end

-- ---------------------------------------------------------------------------
-- Cache: { [root] = { branch, state, added, modified, removed, ts } }
-- ---------------------------------------------------------------------------
M.cache = {}

local REFRESH_THROTTLE_MS = 1500
local uv = vim.uv

-- ---------------------------------------------------------------------------
-- Async helpers
-- ---------------------------------------------------------------------------
local function async_cmd(cmd, cwd, cb)
  local stdout = uv.new_pipe(false)
  local chunks = {}
  local handle
  handle = uv.spawn(cmd[1], {
    args = vim.list_slice(cmd, 2),
    cwd = cwd,
    stdio = { nil, stdout, nil },
  }, function(code)
    stdout:close()
    handle:close()
    vim.schedule(function()
      cb(code == 0 and table.concat(chunks) or nil)
    end)
  end)

  if not handle then
    stdout:close()
    vim.schedule(function()
      cb(nil)
    end)
    return
  end

  stdout:read_start(function(_, data)
    if data then
      chunks[#chunks + 1] = data
    end
  end)
end

--- `git status --porcelain=v2 --branch`, counted.
---@param raw string
---@return { branch: string|nil, added: integer, modified: integer, removed: integer, ahead: integer, behind: integer }
function M.parse(raw)
  local out = { added = 0, modified = 0, removed = 0, ahead = 0, behind = 0 }
  for line in raw:gmatch("[^\r\n]+") do
    local kind = line:sub(1, 1)
    if kind == "#" then
      out.branch = line:match("^# branch%.head (.+)$") or out.branch
      local ahead, behind = line:match("^# branch%.ab %+(%d+) %-(%d+)")
      if ahead then
        out.ahead, out.behind = tonumber(ahead), tonumber(behind)
      end
    elseif kind == "?" then
      out.added = out.added + 1
    elseif kind == "1" or kind == "2" or kind == "u" then
      -- "1 XY …", X in the index and Y in the working tree; "u" is a conflict.
      local xy = kind == "u" and "" or line:sub(3, 4)
      local what = xy:find("A") and "added" or xy:find("D") and "removed" or "modified"
      out[what] = out[what] + 1
    end
  end
  return out
end

-- What git leaves in its folder while something is under way.
local UNDER_WAY = {
  { "rebase-merge", "REBASE" },
  { "rebase-apply", "REBASE" },
  { "MERGE_HEAD", "MERGE" },
  { "CHERRY_PICK_HEAD", "PICK" },
  { "REVERT_HEAD", "REVERT" },
  { "BISECT_LOG", "BISECT" },
}

---@param root string
---@return string|nil
local function state_of(root)
  local dir = root .. "/.git"
  local stat = uv.fs_stat(dir)
  if stat and stat.type == "file" then
    -- A worktree or a submodule: the file says where the folder is.
    local ok, lines = pcall(vim.fn.readfile, dir, "", 1)
    local at = ok and lines[1] and lines[1]:match("^gitdir: (.+)$")
    if not at then
      return nil
    end
    dir = (at:match("^%a:[/\\]") or at:match("^/")) and at or root .. "/" .. at
  end
  for _, mark in ipairs(UNDER_WAY) do
    if uv.fs_stat(dir .. "/" .. mark[1]) then
      return mark[2]
    end
  end
  return nil
end

--- The repository of a buffer's file, else of the working directory: what
--- lazygit opens too. "" when there is none.
local roots = {} ---@type table<string, string> by file name
---@param bufnr integer
---@return string
function M.root(bufnr)
  local name = vim.bo[bufnr].buftype == "" and vim.api.nvim_buf_get_name(bufnr) or ""
  local key = name ~= "" and name or vim.fn.getcwd()
  if not roots[key] then
    roots[key] = vim.fs.root(key, ".git") or (name ~= "" and vim.fs.root(vim.fn.getcwd(), ".git")) or ""
  end
  return roots[key]
end

local refresh

-- Spawning git costs a few ms of main-thread time on Windows; before the
-- first screen, queue the request and run it on the first tick after
-- VimEnter (the result arrives asynchronously either way).
local pending_cwds = nil
local function refresh_after_enter(cwd)
  if not pending_cwds then
    pending_cwds = {}
    vim.api.nvim_create_autocmd("VimEnter", {
      once = true,
      callback = function()
        vim.schedule(function()
          local cwds = pending_cwds
          pending_cwds = nil
          for c in pairs(cwds) do
            refresh(c)
          end
        end)
      end,
    })
  end
  pending_cwds[cwd] = true
end

refresh = function(cwd)
  if vim.v.vim_did_enter == 0 then
    refresh_after_enter(cwd)
    return
  end
  local entry = M.cache[cwd] or {}
  M.cache[cwd] = entry
  if entry.queued then
    return
  end
  -- Too soon, or still asking: once more when that is over.  Dropping it left
  -- the counts of before a save on the screen.
  local wait = entry.ts and REFRESH_THROTTLE_MS - (uv.now() - entry.ts) or 0
  if entry.asking or wait > 0 then
    entry.queued = true
    if not entry.asking then
      vim.defer_fn(function()
        entry.queued = false
        refresh(cwd)
      end, wait)
    end
    return
  end

  entry.ts, entry.asking = uv.now(), true
  -- Without the optional locks: a git command of the user's must not find the
  -- index locked by this one.
  local command = { "git", "--no-optional-locks", "status", "--porcelain=v2", "--branch" }
  async_cmd(command, cwd, function(raw)
    local new = M.parse(raw or "")
    entry.state = raw and state_of(cwd) or nil
    if new.branch == "(detached)" then
      new.branch, entry.state = "HEAD", entry.state or "DETACHED"
    end
    entry.branch, entry.added, entry.modified, entry.removed = new.branch, new.added, new.modified, new.removed
    entry.ahead, entry.behind = new.ahead, new.behind
    entry.asking = false
    if entry.queued then
      entry.queued = false
      refresh(cwd)
    end
    M.redraw_fn()
  end)
end

-- ---------------------------------------------------------------------------
-- Public
-- ---------------------------------------------------------------------------
---@param bufnr integer|nil the current buffer by default
function M.update(bufnr)
  local root = M.root(bufnr or vim.api.nvim_get_current_buf())
  if root ~= "" then
    refresh(root)
  end
end

--- Forget which repository each file is in.
function M.forget_roots()
  roots = {}
end

--- The last answer about a buffer's repository; nil before there is one.
---@param bufnr integer
---@return table|nil
function M.of(bufnr)
  local root = M.root(bufnr)
  if root == "" then
    return nil
  end
  local entry = M.cache[root]
  if not entry then
    refresh(root)
  end
  return entry and entry.branch and entry or nil
end

local function diff_parts(entry)
  local parts = {}
  if entry.added > 0 then
    parts[#parts + 1] = hl("StatusLineGitAdd") .. " " .. entry.added .. hl("StatusLine")
  end
  if entry.modified > 0 then
    parts[#parts + 1] = hl("StatusLineGitMod") .. "󰦒 " .. entry.modified .. hl("StatusLine")
  end
  if entry.removed > 0 then
    parts[#parts + 1] = hl("StatusLineGitDel") .. " " .. entry.removed .. hl("StatusLine")
  end
  return parts
end

function M.variants(ctx)
  local entry = M.of(ctx.bufnr)
  if not entry then
    return {}
  end

  local state = entry.state and (hl("StatusLineGitMod") .. " " .. entry.state .. hl("StatusLine")) or ""
  local diffs = diff_parts(entry)
  local full_branch = hl("StatusLineGitBranch") .. " " .. entry.branch .. hl("StatusLine")
  local compact_branch = hl("StatusLineGitBranch")
    .. " "
    .. utils.compact_branch(entry.branch, 18)
    .. hl("StatusLine")
  local icon = hl("StatusLineGitBranch") .. "" .. hl("StatusLine")
  local diff_full = utils.join(diffs, " ")
  local diff_icon = (#diffs > 0) and (hl("StatusLineGitMod") .. "±" .. hl("StatusLine")) or ""

  return {
    { name = "full", text = utils.join({ full_branch, state, diff_full }, " ") },
    { name = "compact", text = utils.join({ compact_branch, state, diff_icon }, " ") },
    { name = "icon", text = utils.join({ icon, diff_icon }, " ") },
  }
end

return M
