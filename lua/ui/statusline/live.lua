-- statusline/live.lua
-- The "live" style. The middle says where the cursor is, and gives way to what
-- is going on while something is: a macro, a selection, a search, the debugger.
--
-- The tabline has the file's name, its unsaved mark and its close button, so
-- none of them is here. In a panel (the explorer, the terminals) the bar goes
-- on telling of the file last worked in, and names the panel in the mode's
-- place.

local M = {}

local api = vim.api
local config = require("ui.statusline.config")
local glyphs = require("ui.glyphs")
local meter = require("ui.meter")
local text = require("ui.text")
local git = require("ui.statusline.components.git")
local mode = require("ui.statusline.components.mode")
local scope = require("ui.statusline.scope")
local utils = require("ui.statusline.utils")

local GAP = 2

-- What a panel is called. Others go by their filetype.
local PANELS = {
  explorer = "EXPLORER",
  TermManagerSidebar = "TERMINALS",
  qf = "LIST",
  help = "HELP",
  checkhealth = "HEALTH",
}

M.redraw_fn = function() end

-- ─── what the bar is about ────────────────────────────────────────────────

--- The buffer the bar tells of, and the panel the cursor is in, if any.
---@return integer|nil buf, string|nil panel
local function subject(win)
  local buf = api.nvim_win_get_buf(win)
  local bo = vim.bo[buf]
  if bo.buftype == "" and bo.filetype ~= "explorer" then
    return buf, nil
  end
  local panel
  -- A float is a prompt or a picker: the mode says more than its filetype.
  if api.nvim_win_get_config(win).relative == "" and bo.buftype ~= "terminal" then
    panel = PANELS[bo.filetype] or bo.filetype:upper()
    panel = panel ~= "" and text.truncate(panel, 16) or nil
  end
  local last = require("ui.tabline.buffers").active()
  return last and vim.bo[last].buftype == "" and last or nil, panel
end

--- The folder of a file in its repository, the last two of it, or the name of
--- the repository for a file at its root.
local function folder(buf)
  local name = api.nvim_buf_get_name(buf)
  if name == "" then
    return "[No Name]"
  end
  local dir = vim.fs.dirname(vim.fs.normalize(name))
  local root = git.root(buf)
  if root == "" then
    root = require("ui.project").of(buf).root
  end
  root = root ~= "" and vim.fs.normalize(root) or nil
  if root and dir == root then
    return vim.fs.basename(root)
  end
  if root and vim.startswith(dir, root .. "/") then
    dir = dir:sub(#root + 2)
  end
  local parts = vim.split(dir, "/", { plain = true, trimempty = true })
  return table.concat(parts, "/", math.max(1, #parts - 1))
end

-- ─── what is going on ─────────────────────────────────────────────────────

--- Counting characters reads the whole buffer.
local MANY_LINES = 20000

local function selection(win)
  local now = api.nvim_get_mode().mode:sub(1, 1)
  if not (now == "v" or now == "V" or now == "\22") or win ~= api.nvim_get_current_win() then
    return nil
  end
  local rows = math.abs(vim.fn.line("v") - vim.fn.line(".")) + 1
  local lines = rows == 1 and "1 line" or rows .. " lines"
  if now == "V" then
    return lines
  elseif now == "\22" then
    local columns = math.abs(vim.fn.virtcol("v") - vim.fn.virtcol(".")) + 1
    return ("%d %s %d"):format(rows, glyphs.get("mark.times"), columns)
  elseif api.nvim_buf_line_count(0) > MANY_LINES then
    return lines
  end
  local chars = vim.fn.wordcount().visual_chars or 0
  chars = chars == 1 and "1 char" or chars .. " chars"
  return rows == 1 and chars or lines .. ", " .. chars
end

-- A search too slow to count once is not counted again until the text changes.
local slow = nil

--- Only on a match: away from it, where the cursor is says more again.
local function search(win)
  if vim.v.hlsearch ~= 1 or win ~= api.nvim_get_current_win() then
    return nil
  end
  local pattern = vim.fn.getreg("/")
  local key = table.concat({ api.nvim_get_current_buf(), vim.b.changedtick, pattern }, ":")
  if pattern == "" or slow == key then
    return nil
  end
  local ok, count = pcall(vim.fn.searchcount, { maxcount = 999, timeout = 10 })
  if not ok or not count.total then
    return nil
  end
  if count.incomplete == 1 then
    slow = key
    return nil
  end
  if count.exact_match ~= 1 or count.total == 0 then
    return nil
  end
  local shown = pattern:gsub("^\\[vVmM]", ""):gsub("^\\<(.-)\\>$", "%1")
  local total = count.incomplete == 2 and "999+" or tostring(count.total)
  local current = count.current > 999 and "999+" or tostring(count.current)
  return ("/%s  %s of %s"):format(text.truncate(shown, 24), current, total)
end

local hooked = false

local function debugger()
  local dap = package.loaded["dap"]
  if not dap then
    return nil
  end
  if not hooked then
    hooked = true
    for _, event in ipairs({ "event_stopped", "event_continued", "event_terminated", "event_exited", "disconnect" }) do
      dap.listeners.after[event]["ui.statusline"] = function()
        M.redraw_fn()
      end
    end
  end
  local session = dap.session()
  if not session then
    return nil
  end
  local name = text.truncate(session.config and session.config.name or "debugging", 28)
  return (session.stopped_thread_id and "paused: " or "running: ") .. name
end

--- What there is to say instead of where the cursor is.
---@return { group: string, text: string }[]
local function live(win)
  local out = {}
  local function add(group, str)
    if str and #out < 2 then
      out[#out + 1] = { group = group, text = str }
    end
  end
  local register = vim.fn.reg_recording()
  add("StatusLineLiveMacro", register ~= "" and glyphs.get("recording") .. " recording @" .. register or nil)
  add("StatusLineLiveSelect", selection(win))
  add("StatusLineLiveSearch", search(win))
  add("StatusLineLiveDebug", debugger())
  return out
end

-- ─── drawing ──────────────────────────────────────────────────────────────

--- A run of text and the cells it takes.
local function run()
  local self = { parts = {}, width = 0 }
  --- What is added from here on answers a click, until the next one.
  function self.click(handler)
    self.parts[#self.parts + 1] = handler and "%@v:lua." .. handler .. "@" or "%X"
  end
  function self.add(group, str)
    if str ~= "" then
      self.separated = nil
      str = glyphs.plainly(str)
      self.parts[#self.parts + 1] = "%#" .. group .. "#" .. str:gsub("[\r\n]", " "):gsub("%%", "%%%%")
      self.width = self.width + api.nvim_strwidth(str)
    end
    return self
  end
  return self
end

local function separator(into)
  into.add("StatusLineSep", (" %s "):format(glyphs.tier() == "nerd" and "┇" or glyphs.get("buffer.divider")))
end

--- `room`: 3 everything, 2 without the counts, 1 a short branch, 0 the mode.
local function left(buf, panel, room)
  local out = run()
  local label, group = mode.short()
  out.add(group, " " .. (panel or label) .. " ")
  local repo = git.of(buf or api.nvim_get_current_buf())
  if room == 0 or not repo then
    return out
  end
  local branch = room > 1 and utils.compact_branch(repo.branch, 32) or utils.compact_branch(repo.branch, 12)
  out.add("StatusLineGitBranch", " " .. glyphs.get("git.branch") .. " " .. vim.trim(branch))
  if repo.state then
    out.add("StatusLineGitMod", " " .. repo.state)
  end
  if room >= 3 then
    for _, count in ipairs({
      { "StatusLineGitAdd", "git.ahead", repo.ahead },
      { "StatusLineGitDel", "git.behind", repo.behind },
      { "StatusLineGitAdd", "git.added", repo.added },
      { "StatusLineGitMod", "git.changed", repo.modified },
      { "StatusLineGitDel", "git.removed", repo.removed },
    }) do
      if count[3] > 0 then
        out.add(count[1], ("  %s %d"):format(glyphs.get(count[2]), count[3]))
      end
    end
  end
  return out
end

--- `room`: 2 everything, 1 without the folder, 0 nothing but what is going on.
local function middle(win, buf, panel, now, room)
  local out = run()
  if #now > 0 then
    for i, item in ipairs(now) do
      if i > 1 then
        out.add("StatusLine", " ")
      end
      out.add(item.group, " " .. item.text .. " ")
    end
    return out
  end
  if room == 0 then
    return out
  end

  local here = api.nvim_win_get_buf(win)
  if vim.bo[here].filetype == "qf" then
    -- The list says what it is a list of.
    local location = vim.fn.getwininfo(win)[1].loclist == 1
    local want = { title = 0, size = 0 }
    local list = location and vim.fn.getloclist(win, want) or vim.fn.getqflist(want)
    local label = require("ported.quickfix.format").label(location and "location" or "quickfix", list.title, list.size)
    return out.add("StatusLineLSPName", text.truncate(label, 60))
  elseif panel == PANELS.help then
    return out.add("StatusLineFilePath", vim.fs.basename(api.nvim_buf_get_name(here)))
  elseif not buf then
    return out
  end

  local around = not panel and here == buf and scope.at(win) or {}
  if room >= 2 or #around == 0 then
    out.add("StatusLineLSPName", text.elide_path(folder(buf), 30))
  end
  for i, part in ipairs(around) do
    if out.width > 0 then
      out.add("StatusLineSep", (" %s "):format(glyphs.get("buffer.more_right")))
    end
    out.add(i == #around and "StatusLineFilePath" or "StatusLineLSPName", text.elide_middle(part.name, 32))
    if part.kind == "function" then
      out.add("StatusLineLSPName", "()")
    end
  end
  return out
end

local BAR = 8 -- cells
local GAUGE = 2 -- cells across: one is too thin to read at a glance

--- How far into the file the cursor is. As wide on every line, so that
--- nothing beside it moves.
local function progress(into, line, lines, room)
  local share = lines > 1 and (line - 1) / (lines - 1) or 1
  local label = ("%d%%"):format(math.floor(share * 100))
  if vim.fn.line("w0") == 1 and vim.fn.line("w$") == lines then
    label = "All"
  elseif line == 1 then
    label = "Top"
  elseif line == lines then
    label = "End"
  end
  if room > 1 and config.options.progress == "gauge" then
    -- Something from the second line on, and full only on the last.
    local eighths = share >= 1 and 8 or math.min(7, math.ceil(share * 8))
    local level = glyphs.ramp()[eighths] or " "
    into.add("StatusLineProgressBar", level:rep(GAUGE))
    into.add("StatusLine", " ")
  elseif room > 1 and config.options.progress == "bar" then
    local done, edge, todo = meter.parts(share, BAR, { style = "block" })
    if glyphs.tier() ~= "ascii" then
      todo = (" "):rep(api.nvim_strwidth(todo)) -- the track is its background
    end
    into.add("StatusLineProgressBar", done .. edge .. todo)
    into.add("StatusLine", " ")
  elseif room > 1 and config.options.progress == "line" then
    local done, _, todo = meter.parts(share, BAR, { style = "gauge" })
    into.add("StatusLineProgress", done)
    into.add("StatusLineRulerEmpty", todo)
    into.add("StatusLine", " ")
  end
  into.add("StatusLineProgress", ("%3s "):format(label))
end

--- The servers this file should have and does not. A click tells more.
local function servers(into, buf, room)
  local problems = require("utils.lsp_problems").of(buf)
  if #problems == 0 then
    return
  end
  local first = problems[1]
  local what = first.name .. " " .. first.short
  if #problems > 1 then
    what = #problems .. " servers have problems"
  end
  into.click("StatuslineLspProblems")
  into.add(
    first.kind == "missing" and "StatusLineDiagWarn" or "StatusLineDiagError",
    glyphs.get("icon.server") .. " " .. (room > 1 and what or "!")
  )
  into.click()
  separator(into)
  into.separated = true
end

function _G.StatuslineLspProblems()
  vim.schedule(require("utils.lsp_problems").show)
end

--- `room`: 2 everything, 1 the errors and the line, 0 the line.
local function right(win, buf, room)
  local out = run()
  if not buf then
    return out
  end
  if room > 0 then
    servers(out, buf, room)
    local count = vim.diagnostic.count(buf)
    local errors, warnings = count[vim.diagnostic.severity.ERROR], count[vim.diagnostic.severity.WARN]
    if errors then
      out.add("StatusLineDiagError", ("%s %d "):format(glyphs.get("severity.error"), errors))
    end
    if warnings and room > 1 then
      out.add("StatusLineDiagWarn", ("%s %d "):format(glyphs.get("severity.warn"), warnings))
    end
  end
  if room > 1 then
    -- Only what is out of the ordinary: a new file would be UTF-8 and have
    -- the line endings of 'fileformat'.
    local bo = vim.bo[buf]
    local odd = {}
    if bo.fileencoding ~= "" and bo.fileencoding ~= "utf-8" then
      odd[#odd + 1] = bo.fileencoding:upper()
    end
    if bo.fileformat ~= vim.go.fileformat then
      odd[#odd + 1] = ({ unix = "LF", dos = "CRLF", mac = "CR" })[bo.fileformat]
    end
    if vim.o.paste then
      odd[#odd + 1] = "PASTE"
    end
    if #odd > 0 then
      out.add("StatusLineEncoding", table.concat(odd, " ") .. " ")
    end
  end
  if api.nvim_win_get_buf(win) == buf then
    if out.width > 0 and not out.separated then
      separator(out)
    end
    local cursor = api.nvim_win_get_cursor(win)
    local lines = api.nvim_buf_line_count(buf)
    -- The column on the screen, as the text is read: not bytes.
    local column = win == api.nvim_get_current_win() and vim.fn.charcol(".") or cursor[2] + 1
    out.add("StatusLine", ("%d:%d "):format(cursor[1], column))
    if room > 1 then
      progress(out, cursor[1], lines, room)
    end
  end
  return out
end

--- What is given up first when the row is short, a step at a time.
local STEPS = {
  { left = 3, middle = 2, right = 2 },
  { left = 2, middle = 2, right = 2 },
  { left = 2, middle = 1, right = 2 },
  { left = 2, middle = 1, right = 1 },
  { left = 1, middle = 1, right = 1 },
  { left = 0, middle = 1, right = 1 },
  { left = 0, middle = 0, right = 1 },
  { left = 0, middle = 0, right = 0 },
}

---@param win integer
---@return string
function M.render(win)
  local width = vim.o.laststatus == 3 and vim.o.columns or api.nvim_win_get_width(win)
  local buf, panel = subject(win)
  local now = live(win)

  local l, m, r
  for _, step in ipairs(STEPS) do
    l, m, r = left(buf, panel, step.left), middle(win, buf, panel, now, step.middle), right(win, buf, step.right)
    if l.width + m.width + r.width + 2 * GAP <= width then
      break
    end
  end

  -- Under the tabline's middle, which is that of the text beside the explorer.
  local offset = vim.o.laststatus == 3 and require("ui.tabline.render").offset() or 0
  local start = math.floor(offset + (width - offset - m.width) / 2)
  start = math.max(l.width + GAP, math.min(start, width - r.width - GAP - m.width))
  local blank = math.max(0, width - r.width - start - m.width)
  return table.concat(l.parts)
    .. "%#StatusLine#"
    .. (" "):rep(start - l.width)
    .. table.concat(m.parts)
    .. "%#StatusLine#"
    .. (" "):rep(blank)
    .. table.concat(r.parts)
end

return M
