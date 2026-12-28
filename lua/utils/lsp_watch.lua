-- utils/lsp_watch.lua
-- The file watcher of the language servers, on Windows.
--
-- Neovim's own runs on the main loop. For every change libuv asks Windows for
-- the long name of the file and Neovim asks for its state (stat), and while a
-- build writes those files each question takes milliseconds: rebuilding 3000
-- classes held the editor up for five seconds, in pieces of up to 0.2 s, and
-- changes were lost. It also said "file watcher failed: EPERM" for a file that
-- was being replaced just then, and never told the server of that one.
--
-- Here a thread per directory does the asking. It sends what changed over a
-- pipe, a file that changed ten times once, and looks again a little later at
-- one that is busy. Windows keeps few changes for us; when there were more it
-- says so, and the thread looks for the files that are new since (Neovim's own
-- does without them). The main loop only compares names with what the servers
-- asked for, a few milliseconds at a time.

local M = {}

local uv = vim.uv

local SLICE_MS = 4 -- of work at a time
local PAUSE_MS = 8 -- between two slices: keys are answered here

--- Runs in a thread, so it can use nothing from this file. Writes a line for
--- each change: "+" new, "-" gone, "~" changed, "!" an error, then the name.
--- Ends when the other side closes `stop_fd`.
---@param path string
---@param recursive boolean
---@param out_fd integer
---@param stop_fd integer
local function thread(path, recursive, out_fd, stop_fd)
  local uv = vim.uv
  local GATHER_MS, RETRY_MS, TRIES, SCAN_MS = 60, 150, 6, 400
  local SKIP = { [".git"] = true, [".hg"] = true, node_modules = true }
  local out, stop = uv.new_pipe(false), uv.new_pipe(false)
  out:open(out_fd)
  stop:open(stop_fd)
  local event, timer = uv.new_fs_event(), uv.new_timer()
  local renamed, order, tries = {}, {}, {}
  local waiting = false
  local overflow, since = false, os.time() -- since when all changes are known
  local told = {} -- name -> state of the file when it was last told of

  local function state(stat)
    return stat.mtime.sec .. "." .. stat.mtime.nsec .. "." .. stat.ctime.sec .. "." .. stat.ctime.nsec
  end

  local function note(name, is_rename)
    if renamed[name] == nil then
      order[#order + 1] = name
    end
    renamed[name] = renamed[name] or is_rename
  end

  --- Note the files under `dir` that changed since then.
  local function scan(dir)
    local entries = uv.fs_scandir(dir == "" and path or path .. "/" .. dir)
    while entries do
      local name, kind = uv.fs_scandir_next(entries)
      if not name then
        return
      end
      local below = dir == "" and name or dir .. "/" .. name
      if kind == "directory" then
        if recursive and not SKIP[name] then
          scan(below)
        end
      else
        local stat = uv.fs_stat(path .. "/" .. below)
        if stat and math.max(stat.mtime.sec, stat.ctime.sec) >= since - 1 then
          below = below:gsub("/", "\\")
          if told[below] ~= state(stat) then
            note(below, true)
          end
        end
      end
    end
  end

  local send
  local function later(delay)
    if not waiting then
      waiting = true
      timer:start(delay, 0, send)
    end
  end

  function send()
    waiting = false
    if overflow then
      overflow = false
      local now = os.time()
      scan("")
      since = now
    end
    local names, was_renamed, lines = order, renamed, {}
    order, renamed = {}, {}
    for _, name in ipairs(names) do
      local sign = "~"
      if was_renamed[name] then
        local stat, message, code = uv.fs_stat(path .. "/" .. name)
        if stat then
          sign = "+"
          told[name] = state(stat)
        elseif code == "ENOENT" then
          sign = "-"
          told[name] = nil
        elseif code == "EPERM" or code == "EBUSY" or code == "EACCES" then
          sign = nil
          tries[name] = (tries[name] or 0) + 1
          if tries[name] < TRIES then
            note(name, true)
          else
            tries[name] = nil
          end
        else
          sign, name = "!", message
        end
      end
      if sign then
        tries[name] = nil
        lines[#lines + 1] = sign .. name .. "\n"
      end
    end
    if #lines > 0 then
      out:write(table.concat(lines))
    end
    if #order > 0 then
      later(RETRY_MS)
    end
  end

  local function finish()
    for _, handle in ipairs({ event, timer, out, stop }) do
      if not handle:is_closing() then
        handle:close()
      end
    end
  end

  local _, err = event:start(path, { recursive = recursive }, function(failed, name, events)
    if failed then
      -- The directory is gone, say. libuv may repeat it for ever.
      event:stop()
      out:write("!" .. failed .. "\n")
    elseif name then
      note(name, events.rename == true)
      later(GATHER_MS)
    else
      overflow = true
      later(SCAN_MS)
    end
  end)
  if err then
    out:write("!" .. err .. "\n")
  end
  stop:read_start(function(_, data)
    if not data then
      finish()
    end
  end)
  uv.run()
end

--- A matcher for a glob, a compiled one, or a list of either; nil matches
--- nothing. Globs that make no sense are reported and left out.
---@param filter any
---@param on_error fun(err: string)
local function compile(filter, on_error)
  if type(filter) == "string" then
    local ok, pattern = pcall(vim.glob.to_lpeg, filter)
    if ok then
      return pattern
    end
    on_error(("Invalid glob %q: %s"):format(filter, pattern))
  elseif type(filter) == "table" then
    local all
    for _, item in ipairs(filter) do
      local pattern = compile(item, on_error)
      if pattern then
        all = all and all + pattern or pattern
      end
    end
    return all
  elseif filter ~= nil then
    return filter
  end
end

--- One directory that is watched, for everybody who wants to know of it.
---@class LspWatchRoot
---@field path string
---@field inbox uv.uv_pipe_t
---@field stop uv.uv_pipe_t      closing it ends the thread
---@field thread uv.luv_thread_t
---@field subscribers table<table, true>
---@field lines string[]
---@field at integer             the next in `lines`
---@field timer uv.uv_timer_t
---@field running boolean

local roots = {} ---@type table<string, LspWatchRoot>

---@param root LspWatchRoot
---@param text string
local function failed(root, text)
  if roots[root.path] == root then
    roots[root.path] = nil -- not to be joined by anybody else
  end
  for subscriber in pairs(root.subscribers) do
    subscriber.on_error(("%s (watching %s)"):format(text, root.path))
  end
end

--- Tell those who asked for it of one change.
---@param root LspWatchRoot
---@param line string
local function tell(root, line)
  local sign, name = line:sub(1, 1), line:sub(2)
  if sign == "!" then
    return failed(root, name)
  end
  local types = vim._watch.FileChangeType
  local change = sign == "+" and types.Created or sign == "-" and types.Deleted or types.Changed
  local path = root.path .. "/" .. name:gsub("\\", "/")
  for subscriber in pairs(root.subscribers) do
    if not (subscriber.exclude and subscriber.exclude:match(path)) then
      for _, rule in ipairs(subscriber.rules) do
        if
          (not rule.events or vim.list_contains(rule.events, change))
          and (rule.pattern == nil or rule.pattern:match(path))
        then
          subscriber.callback(path, change)
          break
        end
      end
    end
  end
end

--- Work off what the thread sent, unless that is under way.
---@param root LspWatchRoot
local function work(root)
  if root.running then
    return
  end
  root.running = true
  root.timer:start(0, PAUSE_MS, function()
    local started = uv.hrtime()
    repeat
      local line = root.lines[root.at]
      if not line then
        root.timer:stop()
        root.lines, root.at, root.running = {}, 1, false
        return
      end
      root.lines[root.at] = nil
      root.at = root.at + 1
      local ok, err = pcall(tell, root, line)
      if not ok then
        vim.schedule(function()
          vim.lsp.log.error("lsp_watch", err)
        end)
      end
    until uv.hrtime() - started > SLICE_MS * 1e6
  end)
end

---@param root LspWatchRoot
local function close(root)
  if roots[root.path] == root then
    roots[root.path] = nil
  end
  for _, handle in ipairs({ root.stop, root.inbox, root.timer }) do
    if not handle:is_closing() then
      handle:close()
    end
  end
end

---@param path string
---@param recursive boolean
---@return LspWatchRoot|nil, string|nil
local function open(path, recursive)
  local _, missing = uv.fs_stat(path)
  if missing then
    return nil, missing
  end
  -- Overlapped on our side, or a read would hold the main loop up.
  local changes = assert(uv.pipe({ nonblock = true }, { nonblock = true }))
  local ending = assert(uv.pipe({ nonblock = true }, { nonblock = true }))
  local root = {
    path = path,
    inbox = assert(uv.new_pipe(false)),
    stop = assert(uv.new_pipe(false)),
    timer = assert(uv.new_timer()),
    subscribers = {},
    lines = {},
    at = 1,
    running = false,
  }
  assert(root.inbox:open(changes.read))
  assert(root.stop:open(ending.write))
  local rest = ""
  root.inbox:read_start(function(_, data)
    if not data then
      return
    end
    rest = rest .. data
    local from = 1
    while true do
      local to = rest:find("\n", from, true)
      if not to then
        break
      end
      root.lines[#root.lines + 1] = rest:sub(from, to - 1)
      from = to + 1
    end
    rest = rest:sub(from)
    work(root)
  end)
  root.thread = assert(uv.new_thread(thread, path, recursive, changes.write, ending.read))
  roots[path] = root
  return root
end

--- Watch directories, as vim._watch.watch does.
---@param rules vim._watch.Rule[]
---@param opts table
---@param callback fun(path: string, change_type: integer)
---@return fun() cancel
function M.watch(rules, opts, callback)
  local on_error = opts.on_error
  local exclude = compile(opts.exclude_pattern, on_error)
  local by_path, single = {}, {}
  for _, rule in ipairs(rules) do
    local path = vim.fs.normalize(rule.path)
    local stat = uv.fs_stat(path)
    if stat and stat.type ~= "directory" then
      single[#single + 1] = rule
    else
      local pattern = compile(rule.pattern, on_error)
      if pattern or rule.pattern == nil then
        by_path[path] = by_path[path] or {}
        table.insert(by_path[path], { pattern = pattern, events = rule.events })
      end
    end
  end

  local joined, cancels = {}, {}
  for path, compiled in pairs(by_path) do
    local root, err = roots[path], nil
    if not root then
      root, err = open(path, (opts.uvflags or {}).recursive == true)
    end
    if root then
      local subscriber = { rules = compiled, exclude = exclude, callback = callback, on_error = on_error }
      root.subscribers[subscriber] = true
      joined[#joined + 1] = { root, subscriber }
    else
      on_error(("%s (watching %s)"):format(err, path))
    end
  end
  -- A single file is only asked about once a second: no crowd to expect.
  if #single > 0 then
    cancels[1] = vim._watch.watch(single, opts, callback)
  end

  return function()
    for _, pair in ipairs(joined) do
      local root, subscriber = pair[1], pair[2]
      root.subscribers[subscriber] = nil
      if not next(root.subscribers) then
        close(root)
      end
    end
    joined = {}
    for _, cancel in ipairs(cancels) do
      cancel()
    end
    cancels = {}
  end
end

--- How many directories are watched.
---@return integer
function M.active()
  return vim.tbl_count(roots)
end

function M.setup()
  if vim.fn.has("win32") ~= 1 then
    return
  end
  -- Not a public module: leave it alone if it is not what it was.
  local ok, watchfiles = pcall(require, "vim.lsp._watchfiles")
  -- `active` came with the version that hands over a list of rules.
  local known = vim._watch and vim._watch.active and vim._watch.FileChangeType
  if ok and known and watchfiles._watchfunc == vim._watch.watch then
    watchfiles._watchfunc = M.watch
  end
end

return M
