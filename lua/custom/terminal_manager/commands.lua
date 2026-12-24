--------------------------------------------------------------------------------
-- custom/terminal_manager/commands.lua
-- What was run in each terminal: the command, how it ended, how long it took,
-- its folder and its output.
--
-- A shell marks its prompt with OSC 133 (see shell/init.lua):
--   A  a prompt starts          C  the command starts, output follows
--   B  the prompt ends          D  it ended; "D;<exit code>"
-- and names its folder with OSC 7 or OSC 9;9.
--------------------------------------------------------------------------------

local state = require("custom.terminal_manager.state")
local utils = require("custom.terminal_manager.utils")

local M = {}

local api = vim.api
local ns = api.nvim_create_namespace("TermManagerCommands")
local MAX = 200 -- commands remembered per terminal
-- A mark arrives before the text around it is in the buffer, which Neovim
-- writes every 10 ms.
local WRITTEN = 40

---@class TermCommand
---@field text string
---@field cwd string|nil
---@field started integer hrtime
---@field ms number|nil how long it took; nil while it runs
---@field code integer|nil exit code; nil when the shell did not say
---@field prompt integer|nil extmark: first row of its prompt
---@field line integer|nil extmark: the row what was typed starts on
---@field col integer|nil and the cell
---@field from integer|nil extmark: first row of output
---@field to integer|nil extmark: row after the output

-- ── Marks ─────────────────────────────────────────────────────────────────────

local function mark(buf, row)
  row = math.max(0, math.min(row, api.nvim_buf_line_count(buf) - 1))
  -- Gone with its line, once the scrollback is full.
  local opts = { right_gravity = false, invalidate = true, undo_restore = false }
  local ok, id = pcall(api.nvim_buf_set_extmark, buf, ns, row, 0, opts)
  return ok and id or nil
end

local function position(buf, id)
  if not id then
    return nil
  end
  return api.nvim_buf_get_extmark_by_id(buf, ns, id, {})[1]
end

local function forget_marks(buf, rec)
  for _, key in ipairs({ "prompt", "line", "from", "to", "sign" }) do
    if rec[key] then
      pcall(api.nvim_buf_del_extmark, buf, ns, rec[key])
      rec[key] = nil
    end
  end
end

--- What follows the prompt, up to the output: the command as the screen shows
--- it, for a shell that does not say.
local function typed(buf, rec, last)
  local row = position(buf, rec.line)
  if not row then
    return ""
  end
  local lines = api.nvim_buf_get_lines(buf, row, math.max(row + 1, last), false)
  -- The shell counts cells, not bytes.
  local width, rest = 0, {}
  for _, char in ipairs(vim.fn.split(lines[1] or "", "\\zs")) do
    if width >= rec.col then
      rest[#rest + 1] = char
    end
    width = width + vim.fn.strdisplaywidth(char)
  end
  lines[1] = table.concat(rest)
  -- A prompt on the right side is not part of it.
  lines[1] = lines[1]:gsub("%s%s%s%s+%S.*$", "")
  return vim.trim(table.concat(lines, "\n"))
end

-- ── Showing how it ended ──────────────────────────────────────────────────────

---@param ms number
---@return string
function M.duration(ms)
  local s = ms / 1000
  if s < 1 then
    return ("%dms"):format(ms)
  elseif s < 60 then
    return ("%.1fs"):format(s)
  elseif s < 3600 then
    return ("%dm %02ds"):format(math.floor(s / 60), math.floor(s % 60))
  end
  return ("%dh %02dm"):format(math.floor(s / 3600), math.floor(s % 3600 / 60))
end

--- A symbol, a highlight and words: colour is never the only sign.
---@param rec TermCommand
---@return string symbol
---@return string highlight
---@return string words
function M.result(rec)
  if not rec.ms then
    return "▸", "TermManagerRunning", "running"
  end
  local took = M.duration(rec.ms)
  if not rec.code then
    return "·", "TermManagerWinbarHint", took
  elseif rec.code == 0 then
    return "✓", "TermManagerPassed", took
  end
  return "✗", "TermManagerFailed", ("exit %d · %s"):format(rec.code, took)
end

local function decorate(buf, rec)
  if not require("custom.terminal_manager").config.command_marks then
    return
  end
  local row = position(buf, rec.line)
  if not row then
    return
  end
  local symbol, hl, words = M.result(rec)
  local opts = { id = rec.sign, sign_text = symbol, sign_hl_group = hl, invalidate = true, undo_restore = false }
  -- Beside the command only what is worth reading: a failure, or a long run.
  if rec.ms and ((rec.code or 0) ~= 0 or rec.ms >= 2000) then
    opts.virt_text = { { "  " .. words, hl } }
  end
  local ok, id = pcall(api.nvim_buf_set_extmark, buf, ns, row, 0, opts)
  rec.sign = ok and id or rec.sign
end

local function visible(buf)
  return #vim.fn.win_findbuf(buf) > 0
end

local function announce(t, rec)
  local after = require("custom.terminal_manager").config.notify_after
  if not after or rec.ms < after * 1000 or visible(t.buf) then
    return
  end
  local _, _, words = M.result(rec)
  local failed = (rec.code or 0) ~= 0
  vim.notify(
    ("%s: `%s` %s (%s)"):format(t.name, rec.text:match("^[^\n]*"), failed and "failed" or "finished", words),
    failed and vim.log.levels.WARN or vim.log.levels.INFO
  )
end

-- ── Following the shell ───────────────────────────────────────────────────────

local function refresh()
  require("custom.terminal_manager.sidebar").render()
  require("custom.terminal_manager.winbar").update_all()
end

local function percent_decode(s)
  return (s:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

---@param sequence string
---@return string|nil
function M.parse_cwd(sequence)
  local path = sequence:match("^\27%]9;9;(.+)$")
  if path then
    path = path:gsub('^"(.*)"$', "%1")
  else
    path = sequence:match("^\27%]7;file://[^/]*(/.*)$")
    path = path and percent_decode(path)
  end
  -- "/C:/x" is C:/x.
  return path and vim.fs.normalize((path:gsub("^/(%a:)", "%1"))) or nil
end

local function finish(t, rec, code, row)
  rec.ms = (vim.uv.hrtime() - rec.started) / 1e6
  rec.code = code
  rec.to = mark(t.buf, row)
  local buf, list = t.buf, t.commands
  list[#list + 1] = rec
  if #list > MAX then
    forget_marks(buf, table.remove(list, 1))
  end
  decorate(buf, rec)
  if rec.text ~= "" then
    announce(t, rec)
    return
  end
  vim.defer_fn(function()
    if t.buf ~= buf or not utils.buf_ok(buf) then
      return
    end
    rec.text = typed(buf, rec, position(buf, rec.from) or row)
    if rec.text ~= "" then
      announce(t, rec)
    else
      forget_marks(buf, rec)
      for i = #list, 1, -1 do
        if list[i] == rec then
          table.remove(list, i)
          break
        end
      end
    end
    refresh()
  end, WRITTEN)
end

--- Take in one sequence a terminal's shell sent.
---@param t table terminal entry
---@param sequence string
---@param cursor { [1]: integer, [2]: integer } 1-based row, column
function M.on_request(t, sequence, cursor)
  local cwd = M.parse_cwd(sequence)
  if cwd then
    if t.cwd ~= cwd then
      t.cwd = cwd
      vim.schedule(refresh)
    end
    return
  end

  local kind, rest = sequence:match("^\27%]133;([ABCD])(.*)$")
  if not kind then
    return
  end
  local buf, row = t.buf, cursor[1] - 1
  t.commands = t.commands or {}
  local now = t.pending

  -- Neovim now and then hands over the next prompt's A before the D that came
  -- first. The command then waits for its D here, until B at the latest.
  local late = t.late
  if late and (kind == "D" or kind == "B") then
    t.late = nil
    finish(t, late.rec, kind == "D" and tonumber(rest:match("^;(%-?%d+)")) or nil, late.row)
    vim.schedule(refresh)
    if kind == "D" then
      return
    end
  end

  if kind == "A" then
    if now and now.started then
      t.late = { rec = now, row = row }
    elseif now then
      forget_marks(buf, now)
    end
    -- A screen that was cleared starts over from here: what is written on
    -- these rows is no longer what the old marks meant.
    for i = #t.commands, 1, -1 do
      local rec = t.commands[i]
      local from, to = position(buf, rec.from), position(buf, rec.to)
      if from and to then
        if from <= to and to <= row then
          break
        end
        forget_marks(buf, rec)
      end
    end
    -- Neovim's own, which [[ and ]] go by.
    local prompts = api.nvim_get_namespaces()["nvim.terminal.prompt"]
    if prompts and row + 1 < api.nvim_buf_line_count(buf) then
      api.nvim_buf_clear_namespace(buf, prompts, row + 1, -1)
    end
    t.pending = { text = "", prompt = mark(buf, row) }
  elseif kind == "B" then
    if now and not now.started then
      if now.line then
        pcall(api.nvim_buf_del_extmark, buf, ns, now.line)
      end
      now.line, now.col = mark(buf, row), cursor[2]
    end
  elseif kind == "C" then
    if now and not now.started then
      now.text = vim.trim(percent_decode(rest:match(";cmdline_url=([^;]*)") or ""))
      now.started = vim.uv.hrtime()
      now.cwd = t.cwd
      now.from = mark(buf, row)
      -- Clearing the screen at the prompt (Ctrl-L) moves the prompt up and
      -- leaves its marks where it was.
      local prompt = position(buf, now.prompt)
      if not prompt or prompt > row then
        for _, key in ipairs({ "prompt", "line" }) do
          if now[key] then
            pcall(api.nvim_buf_del_extmark, buf, ns, now[key])
          end
          now[key] = mark(buf, math.max(0, row - 1))
        end
      end
      decorate(buf, now)
      vim.defer_fn(function()
        if t.buf == buf and utils.buf_ok(buf) and not now.ms then
          if now.text == "" then
            now.text = typed(buf, now, position(buf, now.from) or row)
          end
          refresh()
        end
      end, WRITTEN)
    end
  elseif kind == "D" then
    t.pending = nil
    if now and now.started then
      finish(t, now, tonumber(rest:match("^;(%-?%d+)")), row)
      vim.schedule(refresh)
    elseif now then
      forget_marks(buf, now)
    end
  end
end

--- Follow the shell about to start in `t.buf`.
---@param t table terminal entry
function M.attach(t)
  local buf = t.buf
  t.commands = t.commands or {}
  t.pending, t.late = nil, nil
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local group = api.nvim_create_augroup("TermManagerCommands_" .. buf, { clear = true })
  api.nvim_create_autocmd("TermRequest", {
    group = group,
    buffer = buf,
    desc = "terminal: follow commands",
    callback = function(ev)
      if t.buf == buf and utils.buf_ok(buf) then
        M.on_request(t, ev.data.sequence, ev.data.cursor)
      end
    end,
  })
  -- Marks belong to the buffer; what was run is worth keeping.
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      t.pending = nil
      for _, rec in ipairs(t.commands or {}) do
        rec.prompt, rec.line, rec.from, rec.to, rec.sign = nil, nil, nil, nil, nil
      end
      pcall(api.nvim_del_augroup_by_id, group)
    end,
  })
end

-- ── Asking ────────────────────────────────────────────────────────────────────

--- The command running in `t`, if any.
---@param t table|nil
---@return TermCommand|nil
function M.running(t)
  local now = t and t.pending
  return now and now.started and now or nil
end

--- Whether the shell says it is waiting at its prompt.
---@param t table|nil
---@return boolean
function M.at_prompt(t)
  local now = t and t.pending
  return now ~= nil and now.line ~= nil and not now.started
end

---@param t table|nil
---@return TermCommand|nil
function M.last(t)
  return t and t.commands and t.commands[#t.commands] or nil
end

--- The command whose prompt or output is at `row` (0-based).
---@param t table
---@param row integer
---@return TermCommand|nil
function M.at(t, row)
  local all = vim.list_extend({}, t.commands or {})
  all[#all + 1] = M.running(t)
  for i = #all, 1, -1 do
    local top = position(t.buf, all[i].prompt)
    if top and top <= row then
      local bottom = position(t.buf, all[i].to)
      return (not bottom or row < math.max(bottom, top + 1)) and all[i] or nil
    end
  end
  return nil
end

--- First and last row (0-based) of what `rec` printed.
---@return integer|nil, integer|nil
function M.output_range(t, rec)
  if not utils.buf_ok(t.buf) then
    return nil
  end
  local from = position(t.buf, rec.from)
  local to = position(t.buf, rec.to) or (not rec.ms and api.nvim_buf_line_count(t.buf)) or nil
  if not from or not to then
    return nil
  end
  local lines = api.nvim_buf_get_lines(t.buf, from, to, false)
  local last = #lines
  while last > 0 and not lines[last]:find("%S") do
    last = last - 1
  end
  if last == 0 then
    return nil
  end
  return from, from + last - 1
end

--- What `rec` printed; nil when it printed nothing or it was cleared away.
---@return string[]|nil
function M.output(t, rec)
  local from, to = M.output_range(t, rec)
  if not from then
    return nil
  end
  return vim.tbl_map(function(line)
    return (line:gsub("%s+$", ""))
  end, api.nvim_buf_get_lines(t.buf, from, to + 1, false))
end

--- The terminal shown in `buf`.
---@param buf integer
---@return table|nil
function M.term_of(buf)
  for _, t in ipairs(state.terminals) do
    if t.buf == buf then
      return t
    end
  end
  return nil
end

--- Select what the command at the cursor printed; `whole`: its prompt too.
---@param buf integer
---@param whole boolean
function M.select(buf, whole)
  local t = M.term_of(buf)
  local rec = t and M.at(t, api.nvim_win_get_cursor(0)[1] - 1)
  if not rec then
    return
  end
  local from, to = M.output_range(t, rec)
  if whole then
    from = position(buf, rec.prompt)
    to = to or position(buf, rec.line)
  end
  if not from or not to then
    return
  end
  if api.nvim_get_mode().mode:match("^[vV\22]") then
    vim.cmd("normal! \27")
  end
  api.nvim_win_set_cursor(0, { from + 1, 0 })
  vim.cmd("normal! V")
  api.nvim_win_set_cursor(0, { to + 1, 0 })
end

--- Every command of every terminal, the newest first; one run twice in the
--- same folder is listed once.
---@return { t: table, rec: TermCommand }[]
function M.recent()
  local all, seen, out = {}, {}, {}
  for _, t in ipairs(state.terminals) do
    for _, rec in ipairs(t.commands or {}) do
      if rec.text ~= "" then
        all[#all + 1] = { t = t, rec = rec }
      end
    end
  end
  table.sort(all, function(a, b)
    return a.rec.started > b.rec.started
  end)
  for _, entry in ipairs(all) do
    local key = entry.rec.text .. "\0" .. (entry.rec.cwd or "")
    if not seen[key] then
      seen[key] = true
      out[#out + 1] = entry
    end
  end
  return out
end

return M
