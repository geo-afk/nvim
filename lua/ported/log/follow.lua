--- A log file that is still being written, shown as it is written.
---
--- `tail -f`, inside the buffer: what a program appends appears, and is
--- coloured the moment it is drawn (the provider reads appends as appends).
--- A window whose cursor was on the last line follows; a window whose reader
--- scrolled up to read a stack trace is not dragged off it.
---
--- The file is read from where it was last read, never again from the top:
--- a file event is only a wake-up, and the bytes past the remembered offset
--- are the news. A file that got shorter was truncated, and one with a new
--- inode at the same name was rotated; either is read again whole, and
--- followed on from there. A line the writer has not finished yet waits
--- until it is: half a line is not a line.
---
--- Three things this refuses to do:
---   * leave the buffer modified — the configuration saves modified buffers
---     when their window is left, and that would write the log back over
---     the program writing it;
---   * pour the file over a buffer the reader edited — following stops, and
---     says so;
---   * let `:checktime` read the file again behind its back (see `start`);
---   * trust the file events alone — macOS coalesces them, and a rotation
---     is a rename on one inode and a creation on another. A stat a second
---     catches whatever the events missed.
local M = {}

local notify = require("ported.errors").notifier("Log")

--- How often the file is looked at whatever the events say, in ms.
M.POLL_MS = 1000

--- buffer -> what is being followed.
local followed = {}

-- ---------------------------------------------------------------------------
-- Bytes into lines (pure)
-- ---------------------------------------------------------------------------

--- The complete lines in `carry .. chunk`, and what is left after the last
--- newline: the start of a line still being written.
--- @param carry string
--- @param chunk string
--- @return string[] lines, string carry
function M.split(carry, chunk)
  local text = carry .. chunk
  local lines, from = {}, 1
  while true do
    local newline = text:find("\n", from, true)
    if not newline then break end
    local line = text:sub(from, newline - 1)
    if line:byte(-1) == 13 then line = line:sub(1, -2) end
    lines[#lines + 1] = line
    from = newline + 1
  end
  return lines, text:sub(from)
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- @return string|nil
local function read_range(path, offset, length)
  local fd = vim.uv.fs_open(path, "r", 0)
  if not fd then return nil end
  local data = vim.uv.fs_read(fd, length, offset)
  vim.uv.fs_close(fd)
  return type(data) == "string" and data or nil
end

--- What is left of the last line, when the file does not end in a newline:
--- the buffer already shows it, and the next bytes finish it.
local function tail_of(path, size, buffer)
  if size == 0 or read_range(path, size - 1, 1) == "\n" then return "", false end
  local count = vim.api.nvim_buf_line_count(buffer)
  return vim.api.nvim_buf_get_lines(buffer, count - 1, count, false)[1] or "", true
end

local check

--- How long after a watch starts the file is looked at once more, in ms.
---
--- A watch is not live the moment `start` returns: measured on macOS, a
--- write straight after it — the first line after a rotation, say — raised
--- no event at all, while writes a few hundred milliseconds later each did.
--- One look after the gap catches what fell into it, without waiting for
--- the poll.
M.SETTLE_MS = 250

local function watch(state, buffer)
  if state.event then state.event:stop() end
  state.event = vim.uv.new_fs_event()
  state.event:start(state.path, {}, function()
    vim.schedule(function() check(buffer) end)
  end)
  vim.defer_fn(function() check(buffer) end, M.SETTLE_MS)
end

--- Put `lines` on the end of the buffer, finishing its last line first if
--- the file was opened in the middle of one.
local function apply(state, buffer, lines)
  local count = vim.api.nvim_buf_line_count(buffer)
  local at_end = {}
  for _, window in ipairs(vim.fn.win_findbuf(buffer)) do
    if vim.api.nvim_win_get_cursor(window)[1] == count then at_end[#at_end + 1] = window end
  end

  local modifiable = vim.bo[buffer].modifiable
  vim.bo[buffer].modifiable = true
  if state.mid then
    vim.api.nvim_buf_set_lines(buffer, count - 1, count, false, lines)
  elseif count == 1 and vim.api.nvim_buf_get_lines(buffer, 0, 1, false)[1] == "" and state.was_empty then
    vim.api.nvim_buf_set_lines(buffer, 0, 1, false, lines)
  else
    vim.api.nvim_buf_set_lines(buffer, count, count, false, lines)
  end
  vim.bo[buffer].modifiable = modifiable
  vim.bo[buffer].modified = false
  state.mid, state.was_empty = false, false

  local last = vim.api.nvim_buf_line_count(buffer)
  for _, window in ipairs(at_end) do pcall(vim.api.nvim_win_set_cursor, window, { last, 0 }) end
end

--- Read the whole file again: it was truncated or replaced.
local function reload(state, buffer, stat)
  -- `:edit!` unloads the buffer on its way to reading it again, and an
  -- unload is otherwise how a closed log stops being followed.
  state.reloading = true
  vim.api.nvim_buf_call(buffer, function() vim.cmd("silent edit!") end)
  state.reloading = false
  state.offset, state.inode = stat.size, stat.ino
  state.carry, state.mid = tail_of(state.path, stat.size, buffer)
  state.was_empty = stat.size == 0
  watch(state, buffer)
end

check = function(buffer)
  local state = followed[buffer]
  if not state or not vim.api.nvim_buf_is_valid(buffer) then return end
  local stat = vim.uv.fs_stat(state.path)
  if not stat then return end -- rotated, and the new file is not there yet

  if vim.bo[buffer].modified then
    M.stop(buffer)
    notify(("Stopped following %s: this buffer has been edited"):format(vim.fs.basename(state.path)),
      vim.log.levels.WARN)
    return
  end

  if stat.ino ~= state.inode or stat.size < state.offset then
    reload(state, buffer, stat)
  elseif stat.size > state.offset then
    local data = read_range(state.path, state.offset, stat.size - state.offset)
    if not data then return end
    state.offset = state.offset + #data
    local lines
    lines, state.carry = M.split(state.carry, data)
    if #lines > 0 then apply(state, buffer, lines) end
  end
end

-- ---------------------------------------------------------------------------
-- Following
-- ---------------------------------------------------------------------------

--- Follow `buffer`'s file. False when it is not a file on disk.
--- @param buffer number
--- @return boolean
function M.start(buffer)
  if buffer == 0 then buffer = vim.api.nvim_get_current_buf() end
  if followed[buffer] then return true end
  local path = vim.api.nvim_buf_get_name(buffer)
  if path == "" or vim.bo[buffer].buftype ~= "" then return false end
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" then return false end

  local state = { path = path, offset = stat.size, inode = stat.ino, was_empty = stat.size == 0 }
  state.carry, state.mid = tail_of(path, stat.size, buffer)
  -- Appends are not edits anyone will want to undo, and a day of them is a
  -- day of undo history.
  state.undolevels = vim.bo[buffer].undolevels
  vim.bo[buffer].undolevels = -1
  -- Off for this buffer, so `FileChangedShell` below is asked: with
  -- 'autoread' on (Neovim's default) an unmodified buffer is reloaded
  -- without the event ever firing — traced, not assumed.
  state.autoread = vim.bo[buffer].autoread
  vim.bo[buffer].autoread = false

  followed[buffer] = state
  watch(state, buffer)
  state.poll = vim.uv.new_timer()
  state.poll:start(M.POLL_MS, M.POLL_MS, function()
    vim.schedule(function() check(buffer) end)
  end)
  state.autocmds = {
    vim.api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, {
      buffer = buffer,
      desc = "Stop following a log that is closed",
      callback = function()
        if not state.reloading then M.stop(buffer) end
      end,
    }),
    -- `:checktime` (window entered, focus back) sees a file newer than the
    -- buffer read — appends never tell it otherwise — and would read it all
    -- again: measured, the cursor was left behind, and the lines it reread
    -- were then appended a second time. An autocmd here means Neovim does
    -- nothing itself; the follower reads what is new.
    vim.api.nvim_create_autocmd("FileChangedShell", {
      buffer = buffer,
      desc = "A followed log reads its own changes",
      callback = function()
        vim.v.fcs_choice = ""
        vim.schedule(function() check(buffer) end)
      end,
    }),
  }
  return true
end

--- Stop following `buffer`.
--- @param buffer number
function M.stop(buffer)
  if buffer == 0 then buffer = vim.api.nvim_get_current_buf() end
  local state = followed[buffer]
  if not state then return end
  followed[buffer] = nil
  if state.event then state.event:stop() end
  if state.poll then
    state.poll:stop()
    state.poll:close()
  end
  for _, id in ipairs(state.autocmds or {}) do pcall(vim.api.nvim_del_autocmd, id) end
  if vim.api.nvim_buf_is_valid(buffer) then
    vim.bo[buffer].undolevels = state.undolevels
    vim.bo[buffer].autoread = state.autoread
  end
end

--- @param buffer number
--- @return boolean
function M.following(buffer)
  if buffer == 0 then buffer = vim.api.nvim_get_current_buf() end
  return followed[buffer] ~= nil
end

return M
