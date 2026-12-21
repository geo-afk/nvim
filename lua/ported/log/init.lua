--- A log viewer.
---
--- Every logger writes a different shape and they all end up in the same
--- terminal: JSON from the service, logfmt from the proxy, syslog from the
--- host, a stack trace from whichever of them fell over. `log.format`
--- reads thirteen of those shapes, `log.level` makes severity a bitmask,
--- and `log.analyse` collapses the lines into the few dozen things that
--- actually happened.
---
--- This is the adapter. It colours a log buffer in the theme's own colours
--- (through `log.provider`, which paints only the rows on screen, at any
--- size, as the log grows), and it answers the three questions a log is
--- opened to answer: what is in here, what went wrong, and what is it doing
--- over and over.
---
---   :LogView      what this file is — formats, levels, sources, shape
---   :LogPatterns  the same lines collapsed into patterns, commonest first
---   :LogFilter    only the lines at a level, or matching a word
---
--- Everything that decides anything is pure and lives in the three modules
--- above. This file reads buffers, paints extmarks and draws panels.
local analyse = require("ported.log.analyse")
local bit = require("bit")
local bitset = require("ported.utils.bitset")
local canvas = require("ported.ui.canvas")
local command = require("ported.core.command")
local format = require("ported.log.format")
local level = require("ported.log.level")
local safe = require("ported.core.safe")
local text = require("ported.ui.text")
local window = require("ported.ui.window")

local M = {}

--- Filename patterns that are a log without being told.
M.PATTERNS = { "*.log", "*.log.*", "*_log", "*.out", "messages", "syslog" }

--- Filetypes that are a log, whatever the buffer is called: the editor's
--- own `log`, and the logs this configuration opens itself.
M.FILETYPES = { "log", "gitlabcilog" }

local notify = require("ported.errors").notifier("Log")

-- ---------------------------------------------------------------------------
-- Colour
-- ---------------------------------------------------------------------------

--- One group per level, plus the parts of a line that are not the message.
M.GROUPS = {
  [level.TRACE] = "LogTrace",
  [level.DEBUG] = "LogDebug",
  [level.INFO] = "LogInfo",
  [level.NOTICE] = "LogNotice",
  [level.WARN] = "LogWarn",
  [level.ERROR] = "LogError",
  [level.FATAL] = "LogFatal",
  [level.UNKNOWN] = "LogUnknown",
}

--- Derived from the theme's own tokens, the same way `asm.disasm` and
--- `hexview.buffer` are: a log is part of the editor, not a separate tool
--- with its own opinions about red.
---
--- The severities borrow the diagnostic colours, because that is what they
--- are — a reader already knows what this editor's error red looks like,
--- and a log that agrees costs nothing to learn.
--- @param theme table
--- @return table[]
function M.highlights(theme)
  local t = require("ported.theme.vocab").tokens(theme)
  local contrast = require("ported.theme.contrast")
  return {
    { M.GROUPS[level.TRACE], { fg = t.fg_faint } },
    { M.GROUPS[level.DEBUG], { fg = t.comment } },
    { M.GROUPS[level.INFO], { fg = t.info_fg } },
    { M.GROUPS[level.NOTICE], { fg = t.accent } },
    { M.GROUPS[level.WARN], { fg = t.warning_fg, bold = true } },
    { M.GROUPS[level.ERROR], { fg = t.error_fg, bold = true } },
    -- A fatal is the last line the program wrote. It gets the background.
    { M.GROUPS[level.FATAL], { fg = t.on_error, bg = t.error_fg, bold = true } },
    { M.GROUPS[level.UNKNOWN], { fg = t.fg_dim } },
    { "LogTimestamp", { fg = t.fg_faint } },
    { "LogSource", { fg = t.namespace } },
    { "LogMessage", { fg = t.fg } },
    -- The line of an ordinary INFO: dimmed, so the warnings are the bright
    -- thing on the screen — but still body text. `fg_dim` is solved to about
    -- 4.5:1, and on `dusklow` lands a hair under it; there the line is not
    -- dimmed rather than illegible.
    { "LogQuiet", { fg = contrast.ratio(t.fg_dim, t.bg) >= contrast.LEVELS.AA and t.fg_dim or t.fg } },
    -- What a message says (`log.tokens`), in the colours code already uses
    -- for the same kinds of thing: a number is the editor's number colour.
    -- Keys are labels, so they are the quietest thing on the line.
    { "LogNumber", { fg = t.number } },
    { "LogDuration", { fg = t.constant } },
    -- A size is the other quantity with a unit, and reads as one.
    { "LogSize", { fg = t.constant } },
    { "LogId", { fg = t.string_special } },
    { "LogUrl", { fg = t.func, underline = true } },
    { "LogPath", { fg = t.type } },
    { "LogString", { fg = t.string } },
    { "LogKey", { fg = t.fg_faint } },
    { "LogIp", { fg = t.constant_builtin } },
    { "LogConstant", { fg = t.boolean } },
    { "LogMethod", { fg = t.keyword, bold = true } },
    -- A status reads as an outcome, in the outcome colours.
    { "LogStatusOk", { fg = t.success_fg } },
    { "LogStatusRedirect", { fg = t.info_fg } },
    { "LogStatusClient", { fg = t.warning_fg } },
    { "LogStatusServer", { fg = t.error_fg, bold = true } },
    { "LogContinuation", { fg = t.fg_dim, italic = true } },
  }
end

-- ---------------------------------------------------------------------------
-- Reading a buffer
-- ---------------------------------------------------------------------------

local function lines_of(buffer)
  return vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
end

--- Parse `buffer`, remembering the result until it changes.
---
--- Keyed on the buffer's change tick: the panels and the filter all want
--- the same parse, and a log is opened, looked at and filtered several
--- times without a byte of it moving.
--- @param buffer number|nil
--- @return table  { format, records, index }
function M.read(buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  local tick = vim.api.nvim_buf_get_changedtick(buffer)
  local cached = vim.b[buffer].log_parse_tick

  if cached ~= tick or not M._cache or M._cache.buffer ~= buffer then
    local parsed = format.parse(lines_of(buffer))
    parsed.index = analyse.index(parsed.records)
    parsed.buffer = buffer
    M._cache = parsed
    vim.b[buffer].log_parse_tick = tick
  end
  return M._cache
end

-- ---------------------------------------------------------------------------
-- Colouring
-- ---------------------------------------------------------------------------

--- Stop colouring, and keep it stopped: a buffer the reader said is not a
--- log is not coloured again when it is reloaded. `:LogPaint` undoes it.
--- @param buffer number|nil
function M.clear(buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buffer) then return end
  require("ported.log.provider").detach(buffer)
  require("ported.log.keys").detach(buffer)
  require("ported.log.follow").stop(buffer)
  vim.b[buffer].log_attached = nil
  vim.b[buffer].log_off = true
end

-- ---------------------------------------------------------------------------
-- What is in here
-- ---------------------------------------------------------------------------

local BLOCKS = { "\u{2581}", "\u{2582}", "\u{2583}", "\u{2584}", "\u{2585}", "\u{2586}", "\u{2587}", "\u{2588}" }

--- A bar per bucket, coloured by the worst thing in it.
local function sparkline(histogram)
  local peak = 1
  for _, bucket in ipairs(histogram) do peak = math.max(peak, bucket.total) end

  local segments = {}
  for _, bucket in ipairs(histogram) do
    local height = math.max(1, math.ceil(bucket.total / peak * #BLOCKS))
    local group = "LogInfo"
    if bucket.errors > 0 then
      group = "LogError"
    elseif bucket.warnings > 0 then
      group = "LogWarn"
    end
    segments[#segments + 1] = { BLOCKS[height], group }
  end
  return segments
end

--- What this file is.
--- @param buffer number|nil
function M.show_summary(buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  local parsed = M.read(buffer)
  if #parsed.records == 0 then return notify("Nothing to read in this buffer") end

  local summary = analyse.summary(parsed.records)
  local matrix = analyse.matrix(parsed.records)
  local width = math.max(56, math.min(90, math.floor(vim.o.columns * 0.8) - 4))

  local rows = {}
  local function row(segments) rows[#rows + 1] = canvas.row(segments) end
  local function field(label, value, group)
    row({ { "  " }, { text.pad_right(label, 14), "UiMuted" }, { " " },
      { tostring(value), group or "UiText" } })
  end

  local name = vim.fs.basename(vim.api.nvim_buf_get_name(buffer))
  row({ { " " .. (name ~= "" and name or "log"), "UiTitle" } })
  rows[#rows + 1] = canvas.blank()
  field("format", parsed.format, "UiInfo")
  field("lines", summary.lines, "UiNumber")
  field("patterns", summary.patterns, "UiNumber")

  rows[#rows + 1] = canvas.blank()
  row({ { "  levels", "UiSubtitle" } })
  for _, key in ipairs(level.ORDER) do
    local one = level[key:upper()]
    local count = summary.by_level[one]
    if count and count > 0 then
      row({ { "  " }, { text.pad_right(level.name(one), 10), M.GROUPS[one] },
        { tostring(count), "UiNumber" } })
    end
  end

  local histogram = analyse.histogram(parsed.records, math.min(width - 6, 60))
  if #histogram > 0 then
    rows[#rows + 1] = canvas.blank()
    row({ { "  over the file", "UiSubtitle" } })
    rows[#rows + 1] = canvas.concat(canvas.row({ { "  " } }), canvas.row(sparkline(histogram)))
  end

  if #matrix.sources > 0 then
    rows[#rows + 1] = canvas.blank()
    row({ { "  sources", "UiSubtitle" } })
    local ranked = {}
    for _, source in ipairs(matrix.sources) do
      ranked[#ranked + 1] = { name = source, total = matrix.totals[source] }
    end
    table.sort(ranked, function(left, right) return left.total > right.total end)

    for position, entry in ipairs(ranked) do
      if position > 10 then break end
      local worst, counts = level.UNKNOWN, matrix.counts[entry.name]
      for one in pairs(counts) do
        if one ~= level.UNKNOWN and level.severity(one) > level.severity(worst) then worst = one end
      end
      row({ { "  " }, { text.pad_right(entry.name, 26), M.GROUPS[worst] or "UiText" },
        { tostring(entry.total), "UiNumber" } })
    end
  end

  local fitted = {}
  for position, value in ipairs(rows) do fitted[position] = canvas.fit(value, width) end
  window.panel(fitted, { name = "LogSummary", title = require("ported.ui.title")("log"), filetype = "logsummary" })
end

-- ---------------------------------------------------------------------------
-- Patterns
-- ---------------------------------------------------------------------------

--- The lines collapsed into what actually happened, commonest first.
--- @param buffer number|nil
function M.show_patterns(buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  local parsed = M.read(buffer)
  local clusters = analyse.cluster(parsed.records)
  if #clusters == 0 then return notify("Nothing to collapse in this buffer") end

  local items = {}
  for _, cluster in ipairs(clusters) do
    items[#items + 1] = {
      label = cluster.template,
      detail = ("%d\u{00d7}  %s  lines %d\u{2013}%d"):format(
        cluster.count, level.name(cluster.worst), cluster.first, cluster.last),
      icon = level.name(cluster.worst):sub(1, 1),
      line = cluster.first,
      count = cluster.count,
    }
  end

  require("ported.ui.picker").open(items, {
    name = "LogPatterns",
    title = require("ported.ui.title")("log", #parsed.records .. " lines", #clusters .. " patterns"),
    prompt = "pattern",
    filter = true,
    empty = "no pattern matches",
    on_select = function(item)
      vim.api.nvim_win_set_cursor(0, { item.line, 0 })
      vim.cmd("normal! zz")
    end,
  })
end

-- ---------------------------------------------------------------------------
-- Filtering
-- ---------------------------------------------------------------------------

--- Read a filter query into a level mask and a word to search for.
---
--- A bare level name means *that level and above*, because that is what
--- anyone typing `warn` into a log filter means — nobody wants the
--- warnings without the errors. `=warn` is the exact level for when they
--- do. Anything that is not a level name is text to match.
---
---   `error`         errors and fatals
---   `=warn`         warnings, and nothing worse
---   `warn disk`     warnings and above, mentioning "disk"
---   `disk`          any level, mentioning "disk"
---
--- @param query string|nil
--- @return number mask, string|nil text
function M.parse_query(query)
  local mask, words = 0, {}
  for word in (query or ""):gmatch("%S+") do
    local exact = word:sub(1, 1) == "="
    local one = level.of(exact and word:sub(2) or word)
    if one then
      mask = bit.bor(mask, exact and one or level.at_least(one))
    else
      words[#words + 1] = word
    end
  end
  -- No level named means every level, including the lines nothing could
  -- be read from: a text search should not quietly skip the stack trace.
  if mask == 0 then mask = level.ALL end
  return mask, #words > 0 and table.concat(words, " ") or nil
end

--- Send the matching lines to the quickfix list.
--- @param query string|nil
--- @param buffer number|nil
function M.filter(query, buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  local parsed = M.read(buffer)
  local mask, wanted = M.parse_query(query)
  local chosen = analyse.select(parsed.index, mask, wanted)

  local items = {}
  local name = vim.api.nvim_buf_get_name(buffer)
  for number in bitset.each(chosen) do
    local record = parsed.records[number]
    items[#items + 1] = {
      bufnr = name == "" and buffer or nil,
      filename = name ~= "" and name or nil,
      lnum = number,
      col = 1,
      type = level.matches(level.at_least(level.ERROR), record.level) and "E"
        or (record.level == level.WARN and "W" or "I"),
      text = record.message ~= "" and record.message or record.line,
    }
  end

  if #items == 0 then
    return notify(("Nothing matches %s"):format(query and query ~= "" and query or "that"))
  end
  vim.fn.setqflist({}, " ", {
    title = ("Log: %s"):format(query and query ~= "" and query or level.names(mask)),
    items = items,
  })
  vim.cmd("copen")
  notify(("%d of %d lines"):format(#items, #parsed.records))
end

-- ---------------------------------------------------------------------------
-- Wiring
-- ---------------------------------------------------------------------------

--- Colour this buffer, from now on and as it grows, and say what it is.
--- Asked for by name, so a buffer cleared before is coloured again.
--- @param buffer number|nil
--- @return string format, number read  the lines read so far; the rest of a
---   large log is read in the background
function M.attach(buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  if buffer == 0 then buffer = vim.api.nvim_get_current_buf() end
  vim.b[buffer].log_off = nil
  local state = require("ported.log.provider").attach(buffer)
  require("ported.log.keys").attach(buffer)
  -- A log file is followed as it is written, `tail -f` style: one file
  -- watch and one stat a second, so there is no reason to wait to be asked.
  require("ported.log.follow").start(buffer)
  vim.b[buffer].log_attached = true
  return state.format, require("ported.log.index").count(state)
end

--- Colour a buffer that is a log by its name or filetype, unless the reader
--- cleared it.
local function auto_attach(buffer)
  if vim.api.nvim_buf_is_valid(buffer) and not vim.b[buffer].log_off then
    safe.call("Log colouring failed", M.attach, buffer)
  end
end

--- Filetypes whose text is read for whether it is a log: none, or plain text.
--- A file with a language is that language, whatever its lines look like.
local SNIFFED = { [""] = true, text = true }

--- Colour a file that has no log name but reads as a log (`log.format.
--- looks_like_log`) — what `;vc` used to be pressed for. Scheduled: the
--- filetype is set by an autocmd of its own on the same read.
local function attach_if_it_reads_as_a_log(buffer)
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(buffer) or vim.b[buffer].log_attached or vim.b[buffer].log_off
      or vim.bo[buffer].buftype ~= "" or not SNIFFED[vim.bo[buffer].filetype] then
      return
    end
    local format = require("ported.log.format")
    if format.looks_like_log(vim.api.nvim_buf_get_lines(buffer, 0, format.SAMPLE * 2, false)) then
      auto_attach(buffer)
    end
  end)
end

function M.setup()
  require("ported.ui.highlights").register("log", M.highlights)

  command.register({
    {
      name = "LogView",
      callback = function() safe.call("Log view failed", M.show_summary) end,
      opts = { force = true, desc = "What is in this log: format, levels, sources, shape" },
    },
    {
      name = "LogPatterns",
      callback = function() safe.call("Log patterns failed", M.show_patterns) end,
      opts = { force = true, desc = "The log collapsed into what actually happened" },
    },
    {
      name = "LogFilter",
      callback = function(args) safe.call("Log filter failed", M.filter, args.args) end,
      opts = { nargs = "*", force = true,
        desc = "Only the lines at a level, or matching a word: :LogFilter error disk" },
    },
    {
      name = "LogPaint",
      callback = function()
        safe.call("Log paint failed", function()
          local buffer = vim.api.nvim_get_current_buf()
          local kind = M.attach(buffer)
          local lines = vim.api.nvim_buf_line_count(buffer)
          notify(("%s \u{00b7} %d lines%s"):format(kind, lines,
            require("ported.log.provider").reading(buffer) and ", reading the rest" or ""))
        end)
      end,
      opts = { force = true, desc = "Colour the current buffer as a log" },
    },
    {
      name = "LogFollow",
      callback = function()
        local follow = require("ported.log.follow")
        local buffer = vim.api.nvim_get_current_buf()
        local name = vim.fs.basename(vim.api.nvim_buf_get_name(buffer))
        if follow.following(buffer) then
          follow.stop(buffer)
          notify("Stopped following " .. name)
        elseif follow.start(buffer) then
          notify("Following " .. name .. " as it is written")
        else
          notify("This buffer is not a file on disk: nothing to follow", vim.log.levels.WARN)
        end
      end,
      opts = { force = true, desc = "Follow this log file as it is written, or stop" },
    },
    {
      name = "LogClear",
      callback = function() M.clear() end,
      opts = { force = true, desc = "Stop colouring this buffer as a log" },
    },
  })

  local autocmd = require("ported.core.autocmd")
  autocmd.register(autocmd.group("LogView"), {
    {
      -- Read only: once coloured, a buffer is followed through every write,
      -- reload and append by the provider itself.
      event = "BufReadPost",
      desc = "Colour a log file",
      opts = {
        pattern = M.PATTERNS,
        callback = function(args) auto_attach(args.buf) end,
      },
    },
    {
      event = "BufReadPost",
      desc = "Colour a plain file that reads as a log",
      opts = { callback = function(args) attach_if_it_reads_as_a_log(args.buf) end },
    },
    {
      event = "FileType",
      desc = "Colour a log buffer",
      opts = {
        pattern = M.FILETYPES,
        callback = function(args) auto_attach(args.buf) end,
      },
    },
  })

  -- This module is set up after the first screen, by which time a log named
  -- on the command line has been read and its BufReadPost has gone by. An
  -- autocmd pattern with no slash matches the file's tail, so that is what
  -- the patterns are held against here too.
  local tails = {}
  for _, pattern in ipairs(M.PATTERNS) do tails[#tails + 1] = vim.regex(vim.fn.glob2regpat(pattern)) end
  local log_filetypes = {}
  for _, filetype in ipairs(M.FILETYPES) do log_filetypes[filetype] = true end
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    local tail = vim.fs.basename(vim.api.nvim_buf_get_name(buffer))
    if vim.api.nvim_buf_is_loaded(buffer) and log_filetypes[vim.bo[buffer].filetype] then
      auto_attach(buffer)
    elseif vim.api.nvim_buf_is_loaded(buffer) and tail ~= "" then
      for _, regex in ipairs(tails) do
        if regex:match_str(tail) then
          auto_attach(buffer)
          break
        end
      end
    end
    if vim.api.nvim_buf_is_loaded(buffer) then attach_if_it_reads_as_a_log(buffer) end
  end

  -- Remapped to <leader>l* to avoid colliding with target's <leader>v* workspace_manager keys.
  local keys = require("ported.core.keys")
  keys.set("n", "<leader>lv", function() M.show_summary() end, { desc = "What is in this log" })
  keys.set("n", "<leader>lp", function() M.show_patterns() end, { desc = "Log patterns" })
  -- No colour key: a buffer is coloured when its name, filetype or text says
  -- it is a log; `:LogPaint` colours anything else.
  keys.set("n", "<leader>lf", function()
    vim.ui.input({ prompt = "Filter (error, warn disk, …): " }, function(query)
      if query then M.filter(query) end
    end)
  end, { desc = "Filter this log" })
end

return M
