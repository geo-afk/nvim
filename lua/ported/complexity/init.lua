--- complexity/init.lua
--- Public API for the code-complexity displayer.
--- Pipeline:
---   buffer lines
---     → parser        ({name,lnum,end_lnum}[])
---     → formula.analyze  ({name,lnum,cc,lines,rating,advice}[])
---     → extmarks.place   (inline annotation on each function's line)
---     → ui.open_window   (optional floating summary, :ComplexitySummary)
---     → draw_advice      (hint diagnostics, once :ComplexityAdvice asked)
local M = {}

local safe       = require("ported.core.safe")
local parsers    = require("ported.complexity.parsers")
local formula    = require("ported.complexity.formula")
local extmarks   = require("ported.complexity.extmarks")
local ui         = require("ported.complexity.ui")
local tick_cache = require("ported.utils.tick_cache")
local debounce   = require("ported.utils.debounce")

-- Extmarks are namespaced per-buffer already — they never "bleed" into
-- another buffer just by existing, so there's no correctness reason to
-- clear them on BufLeave (removed below). Keeping them alive across a
-- leave/re-enter is what makes this memoization actually pay off:
-- switching back to an unedited buffer costs one table lookup, not a full
-- re-parse.
local _seen_ticks = tick_cache.new()

-- ---------------------------------------------------------------------------
-- Advice as diagnostics
-- ---------------------------------------------------------------------------

local function advice_namespace()
  return vim.api.nvim_create_namespace("complexity_advice")
end

--- Draw `results`' findings as hint diagnostics, if this buffer asked for
--- them with :ComplexityAdvice. Hints rather than the badge alone: they come
--- with ]d, the diagnostic float and the location list for free.
--- @param buf integer
--- @param results complexity.Analysis[]
local function draw_advice(buf, results)
  if not vim.api.nvim_buf_is_valid(buf) or not vim.b[buf].complexity_advice then return end
  vim.diagnostic.set(advice_namespace(), buf, require("ported.complexity.advice").diagnostics(results))
end

-- ---------------------------------------------------------------------------
-- Main entry point
-- ---------------------------------------------------------------------------

--- Run the full pipeline for `buf`.
--- @param opts? { buf?:number, summary?:boolean, quiet?:boolean }
function M.show(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  local ft  = vim.bo[buf].filetype

  local parser = parsers.for_filetype(ft)
  if not parser then
    if not opts.quiet then
      require("ported.errors").report("Complexity", string.format("unsupported filetype: %s", ft), vim.log.levels.WARN)
    end
    return
  end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local spans = parser(lines)

  if #spans == 0 then
    if not opts.quiet then
      require("ported.errors").report("Complexity", "no functions found", vim.log.levels.INFO)
    end
    extmarks.clear(buf)
    draw_advice(buf, {})
    return
  end

  local results = formula.analyze_all(lines, spans, ft)

  extmarks.place(buf, results)
  draw_advice(buf, results)

  if opts.summary then
    ui.open_window(ui.render_lines(results, ft), {
      results    = ui.sort_by_complexity(results),
      source_buf = buf,
    })
  end
end

--- `M.show` for the automatic pass, analysed on a worker thread: a 6000-line
--- C file took 58 ms on the main loop after every save. The answer is drawn
--- only if the buffer still holds the text that was sent.
--- @param buf integer
--- @param done? fun(placed: boolean)  called once the answer is handled
function M.show_async(buf, done)
  done = done or function() end
  local ft = vim.bo[buf].filetype
  if not parsers.for_filetype(ft) then return done(false) end
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  require("ported.utils.parallel").map({
    module = "ported.complexity.worker",
    fn = "analyze",
    inputs = { { lines = lines, ft = ft } },
    jobs = 1,
  }, function(answers)
    local results = answers[1]
    if type(results) ~= "table" or not vim.api.nvim_buf_is_valid(buf)
      or vim.api.nvim_buf_get_changedtick(buf) ~= tick then
      return done(false)
    end
    if #results == 0 then extmarks.clear(buf) else extmarks.place(buf, results) end
    draw_advice(buf, results)
    done(true)
  end)
end

--- Clear all complexity extmarks and advice from the buffer and forget its
--- memoized changedtick, so the next auto-show event re-analyzes it even
--- if the buffer itself hasn't changed since.
function M.clear(opts)
  local buf = (opts or {}).buf or vim.api.nvim_get_current_buf()
  extmarks.clear(buf)
  if vim.api.nvim_buf_is_valid(buf) then
    vim.b[buf].complexity_advice = nil
    vim.diagnostic.reset(advice_namespace(), buf)
  end
  tick_cache.forget(_seen_ticks, buf)
end

--- Annotate `buf` and put every finding on its line as a hint diagnostic;
--- the automatic pass keeps them current until :ComplexityClear.
--- @param opts? { buf?: integer }
function M.advise(opts)
  local buf = (opts or {}).buf or vim.api.nvim_get_current_buf()
  vim.b[buf].complexity_advice = true
  M.show({ buf = buf })
end

--- How far above the cursor a wrapped condition's header is looked for.
local LOGIC_LOOKBACK = 8

--- The condition the cursor is on, as `complexity.logic` reads it: the
--- header at or above the cursor whose condition reaches the cursor line.
--- @param buf integer
--- @return string|nil text, string|nil ft
local function condition_under_cursor(buf)
  local logic = require("ported.complexity.logic")
  local ft = vim.bo[buf].filetype
  local raw = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local clean = require("ported.complexity.text").clean_lines(raw, ft)
  local readable = setmetatable({}, {
    __index = function(_, i) return clean[i] and logic.readable(raw[i], clean[i]) or nil end,
  })
  local row = vim.api.nvim_win_get_cursor(0)[1]
  for lnum = row, math.max(1, row - LOGIC_LOOKBACK), -1 do
    local found = logic.condition_at(readable, lnum, ft)
    if found and found.end_lnum >= row then return found.text, ft end
  end
  return nil, ft
end

--- :ComplexityLogic [expr] — the condition under the cursor, or `expr`,
--- read as logic in a panel: its verdict, a shorter form, its truth table.
--- An expression typed with `&&`/`||`/`!` is read in C's spelling, any
--- other in the buffer's (Lua's words when the buffer has no filetype).
--- @param opts? { args?: string }
function M.logic(opts)
  local logic = require("ported.complexity.logic")
  local expr, ft = (opts or {}).args, nil
  if expr and expr:match("%S") then
    ft = (expr:find("&&", 1, true) or expr:find("||", 1, true) or expr:find("!", 1, true)) and "c"
      or (vim.bo.filetype == "python" and "python" or "lua")
  else
    expr, ft = condition_under_cursor(vim.api.nvim_get_current_buf())
    if not expr then
      vim.notify("ComplexityLogic: no if/elseif/while/until condition at the cursor", vim.log.levels.INFO)
      return
    end
  end
  local check = logic.check(expr, ft)
  if not check then
    local _, why = logic.parse(expr, ft)
    vim.notify(("ComplexityLogic: %s is not read as logic (%s)"):format(expr, why or "?"), vim.log.levels.INFO)
    return
  end
  local canvas = require("ported.ui.canvas")
  local rows = {}
  for i, line in ipairs(require("ported.complexity.ui").logic_lines(check, ft)) do rows[i] = canvas.row(line, "UiText") end
  require("ported.ui.window").panel(rows, {
    name = "ComplexityLogic",
    title = "logic",
    filetype = "complexitylogic",
    max_height = 0.7,
  })
end

-- ---------------------------------------------------------------------------
-- Setup
-- ---------------------------------------------------------------------------

-- One debounced callback per buffer, so rapid-fire autocmds on buffer A
-- (e.g. a formatter that saves twice in quick succession) don't get
-- coalesced together with buffer B's pending show and dropped.
local _debouncers = {}
local AUTO_SHOW_DEBOUNCE_MS = 200

--- The biggest file the automatic pass will read, matching every other
--- annotator in this configuration (indent, rainbow, bits, colors).
local AUTO_MAX_BYTES = 2 * 1024 * 1024

--- Whether the *automatic* pass should read this buffer at all.
---
--- Unlike every other annotator here, this one is not viewport-scoped: it
--- parses and analyses the whole buffer, because a function's complexity is a
--- property of the whole function and half of one on screen has no number.
--- That is defensible, and it is exactly why this pass needs the size rule the
--- others get from `ui.annotate`. It had none, so opening a 4 MB file — one
--- already in large-file mode, with its swap file, LSP and both highlighters
--- turned off for being too big — still spent 2.1 s analysing it on BufEnter,
--- and 0.4 s on a file of 0.8 MB.
---
--- `ui.annotate.is_eligible` is that rule, stated once and spec'd; this reads
--- the facts it asks about. `:Complexity` typed by hand is unaffected: a
--- command someone ran is a request, not a guess.
function M.auto_eligible(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  local stat = name ~= "" and vim.uv.fs_stat(name) or nil
  return require("ported.ui.annotate").is_eligible({
    enabled   = true,
    valid     = true,
    buftype   = vim.bo[buf].buftype,
    large_file = vim.b[buf].large_file and true or false,
    size      = stat and stat.size or nil,
    max_bytes = AUTO_MAX_BYTES,
  })
end

--- @param buf number
--- @return function  a debounced, zero-arg trigger for `buf`
local function auto_show_debounced(buf)
  if not _debouncers[buf] then
    _debouncers[buf] = debounce(AUTO_SHOW_DEBOUNCE_MS, function()
      if not vim.api.nvim_buf_is_valid(buf) then return end
      local ft = vim.bo[buf].filetype
      if not parsers.for_filetype(ft) then return end
      if not M.auto_eligible(buf) then return end

      local tick = vim.api.nvim_buf_get_changedtick(buf)
      if not tick_cache.changed(_seen_ticks, buf, tick) then return end

      M.show_async(buf)
    end)
  end
  return _debouncers[buf]
end

function M.setup()
  require("ported.ui.highlights").register("complexity", require("ported.complexity.extmarks").highlights)

  -- :Complexity  — inline extmarks on every function's declaration line
  vim.api.nvim_create_user_command("Complexity", function()
    safe.call("Complexity", function() M.show({ summary = false }) end)
  end, { desc = "Annotate every function with its cyclomatic complexity" })

  -- :ComplexitySummary  — extmarks + floating summary window
  vim.api.nvim_create_user_command("ComplexitySummary", function()
    safe.call("ComplexitySummary", function() M.show({ summary = true }) end)
  end, { desc = "Annotate functions and open a floating complexity summary" })

  -- :ComplexityAdvice  — every improvement as a hint diagnostic
  vim.api.nvim_create_user_command("ComplexityAdvice", function()
    safe.call("ComplexityAdvice", M.advise)
  end, { desc = "Annotate functions and list how to simplify them as hint diagnostics" })

  -- :ComplexityLogic [expr]  — one condition as logic: verdict, shorter form, truth table
  vim.api.nvim_create_user_command("ComplexityLogic", function(cmd)
    safe.call("ComplexityLogic", function() M.logic({ args = cmd.args }) end)
  end, { nargs = "*", desc = "Read the condition under the cursor (or the one given) as logic" })

  -- :ComplexityClear  — remove all annotations
  vim.api.nvim_create_user_command("ComplexityClear", function()
    safe.call("ComplexityClear", M.clear)
  end, { desc = "Clear complexity extmark annotations from current buffer" })

  local group = vim.api.nvim_create_augroup("complexity_clear", { clear = true })

  -- Automatically show complexity on enter and save — debounced per buffer
  -- and skipped entirely when the buffer's changedtick hasn't moved since
  -- the last analysis (see auto_show_debounced above).
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost" }, {
    group    = group,
    callback = function(ev) auto_show_debounced(ev.buf)() end,
    desc     = "complexity: auto-show extmarks (debounced, memoized)",
  })

  -- Drop per-buffer state once the buffer itself is gone, so long sessions
  -- with many opened/closed buffers don't grow these tables unbounded.
  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group    = group,
    callback = function(ev)
      tick_cache.forget(_seen_ticks, ev.buf)
      _debouncers[ev.buf] = nil
    end,
    desc = "complexity: drop per-buffer cache on close",
  })
end

return M
