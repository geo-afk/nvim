--- Inline annotation: one framework for marking up a buffer being read.
---
--- `ui.canvas` renders panels — its own buffer, built from rows of segments.
--- This is the other half of the same job: marks laid over a buffer someone is
--- editing. Three modules had each written it, and the copies agreed on the
--- shape while drifting on every detail: the same viewport scope, the same
--- clear-and-repaint, the same debounce, the same autocmds — and three
--- separate copies of the arithmetic that rebases a slice's rows onto the
--- buffer's, two of them inline in a loop as `first + index - 2`. That one is
--- worth having in a single tested place: it is invisible until a mark lands a
--- screen away from the text it describes.
---
--- A module supplies the pure part, `scan(lines, context) -> marks`, and the
--- framework owns the rest: the namespace, which lines are worth painting,
--- clearing, applying, debouncing, the autocmds and the toggle.
---
--- A mark is `{ row, col, opts }`. `row` is zero-based *within the slice the
--- scan was given*, `col` is a byte column, and `opts` goes to
--- `nvim_buf_set_extmark` untouched — so the framework stays out of the
--- question of what a mark means, and a module is free to paint a highlight,
--- inline virtual text, or both.
local M = {}

-- ---------------------------------------------------------------------------
-- Pure core
-- ---------------------------------------------------------------------------

--- Move marks from slice rows onto buffer rows.
---
--- The scan numbers its rows from zero within the slice it was handed; an
--- extmark wants the buffer's own zero-based row. Returns a new list, because
--- a scan may reasonably hold on to what it returned.
---
--- @param marks {row:integer, col:integer, opts:table}[]
--- @param first integer one-based buffer line the slice starts at
--- @return {row:integer, col:integer, opts:table}[]
function M.rebase(marks, first)
  local offset = (tonumber(first) or 1) - 1
  local rebased = {}
  for index, mark in ipairs(marks or {}) do
    local opts = mark.opts
    -- A mark that ends on another row ends on that row of the buffer too.
    -- Only `row` was moved, so a highlight running to the end of its line
    -- ended on the slice's row number. Copied, because the opts are the
    -- caller's.
    if opts and opts.end_row and offset ~= 0 then
      local copy = {}
      for key, value in pairs(opts) do copy[key] = value end
      copy.end_row = opts.end_row + offset
      opts = copy
    end
    rebased[index] = { row = mark.row + offset, col = mark.col, opts = opts }
  end
  return rebased
end

--- Drop every item that overlaps one already kept.
---
--- Two shapes of the same need. A chained expression (`a & b & c`) yields
--- adjacent-pair items sharing a literal, and the first reading of it is the
--- one to keep; overlapping colour matches instead have a priority, and the
--- strongest reading wins. Touching at a boundary is not overlapping.
---
--- Never sorts the caller's list: the copy this replaces sorted in place, so
--- asking which colour won also reordered the detector's output.
---
--- Every inline annotator calls this once per visible line, and almost every
--- line yields nothing or one item — so a list too short to overlap itself is
--- handed straight back rather than copied and sorted 240 times a tick to
--- resolve a conflict that cannot exist.
---
--- @param items {start_col:integer, end_col:integer, priority:number|nil}[]
--- @param opts? {by_priority?: boolean}
--- @return table[]
function M.non_overlapping(items, opts)
  if items == nil then return {} end
  if #items <= 1 then return items end

  local ordered = {}
  for index, item in ipairs(items or {}) do ordered[index] = item end

  if opts and opts.by_priority then
    table.sort(ordered, function(left, right)
      return (left.priority or 0) > (right.priority or 0)
    end)
  end

  local accepted = {}
  for _, item in ipairs(ordered) do
    local overlap = false
    for _, other in ipairs(accepted) do
      if item.start_col < other.end_col and item.end_col > other.start_col then
        overlap = true
        break
      end
    end
    if not overlap then accepted[#accepted + 1] = item end
  end
  return accepted
end

--- Whether a buffer in this state is worth painting.
---
--- Pure, and separate, because the three copies of this rule disagreed:
--- two capped the file size and one did not, and only two could be switched
--- off. Stating it as data makes the difference between annotators a
--- configuration value instead of a discrepancy nobody noticed.
---
--- @param state {enabled:boolean, valid:boolean, buftype:string, large_file:boolean, size:number|nil, max_bytes:number|nil}
--- @return boolean
function M.is_eligible(state)
  if not state.enabled or not state.valid then return false end
  if state.buftype ~= "" then return false end
  if state.large_file then return false end
  if state.max_bytes and state.size and state.size > state.max_bytes then return false end
  return true
end

-- ---------------------------------------------------------------------------
-- Boundary
-- ---------------------------------------------------------------------------

--- What an annotator is made of.
---
--- A class rather than an inline table in the `@param`: the inline form spans
--- lines, which luadoc does not read, so every `config.scan` below was an
--- undefined field and the fields themselves documented nothing the editor
--- could offer back.
---
--- @class ui.annotate.Config
--- @field name string namespace and autocmd group
--- @field scan fun(lines: string[], context: table): table[]
--- @field events? string[] defaults to the usual four
--- @field debounce_ms? integer defaults to 80
--- @field max_bytes? integer skip files larger than this
--- @field toggleable? boolean give it an on/off switch
--- @field safe? boolean lose a rejected mark, not the render
--- @field eligible? fun(buffer: integer): boolean a further rule of its own
--- @field group? string autocmd group, when it differs from the namespace's name
--- @field desc? string autocmd description

--- Build an annotator.
---
--- @param config ui.annotate.Config
--- @return table
function M.new(config)
  assert(type(config) == "table", "ui.annotate.new needs a config")
  assert(type(config.name) == "string" and config.name ~= "", "an annotator needs a name")
  assert(type(config.scan) == "function", "an annotator needs a scan")

  local viewport = require("ported.utils.viewport")
  local annotator = {
    name = config.name,
    namespace = vim.api.nvim_create_namespace(config.name),
    enabled = true,
  }

  local events = config.events or { "BufEnter", "TextChanged", "TextChangedI", "WinScrolled" }
  local description = config.desc or ("Annotate: " .. config.name)

  local function buffer_or_current(buffer)
    if not buffer or buffer == 0 then return vim.api.nvim_get_current_buf() end
    return buffer
  end

  --- The editor-facing half of `is_eligible`: read the state, then ask.
  local function eligible(buffer)
    if not vim.api.nvim_buf_is_valid(buffer) then return false end
    local size
    if config.max_bytes then
      local name = vim.api.nvim_buf_get_name(buffer)
      local stat = name ~= "" and vim.uv.fs_stat(name) or nil
      size = stat and stat.size or nil
    end
    if not M.is_eligible({
      enabled = annotator.enabled,
      valid = true,
      buftype = vim.bo[buffer].buftype,
      large_file = vim.b[buffer].large_file and true or false,
      size = size,
      max_bytes = config.max_bytes,
    }) then
      return false
    end

    -- A module's own rule narrows the standard ones; it cannot widen them.
    -- `qol.todo` declines the note system's generated reports, which is its
    -- own business rather than something this framework should know about.
    if config.eligible then return config.eligible(buffer) == true end
    return true
  end

  --- Take this annotator's marks down. Never touches another's: a namespace
  --- per annotator is what makes three of them able to paint one buffer.
  function annotator.clear(buffer)
    buffer = buffer_or_current(buffer)
    if not vim.api.nvim_buf_is_valid(buffer) then return end
    vim.api.nvim_buf_clear_namespace(buffer, annotator.namespace, 0, -1)
  end

  --- Repaint the part of `buffer` the reader can see.
  function annotator.render(buffer)
    buffer = buffer_or_current(buffer)
    if not eligible(buffer) then return end

    local first, last = viewport.range(buffer)
    local lines = vim.api.nvim_buf_get_lines(buffer, first - 1, last, false)
    local marks = config.scan(lines, {
      buffer = buffer,
      filetype = vim.bo[buffer].filetype,
      first = first,
      last = last,
    })

    -- Clear after scanning, not before: a scan that errors leaves the
    -- previous paint standing rather than blanking the buffer's annotations.
    vim.api.nvim_buf_clear_namespace(buffer, annotator.namespace, 0, -1)
    for _, mark in ipairs(M.rebase(marks, first)) do
      if config.safe then
        pcall(vim.api.nvim_buf_set_extmark, buffer, annotator.namespace, mark.row, mark.col, mark.opts)
      else
        vim.api.nvim_buf_set_extmark(buffer, annotator.namespace, mark.row, mark.col, mark.opts)
      end
    end
  end

  --- Repaint, but not more often than the annotator asked for — per buffer.
  ---
  --- Every buffer asked for inside one debounce is painted when it fires. The
  --- debounce keeps only its latest call, and one served every buffer, so a
  --- file opened into a new split was never painted: the split resized the
  --- window beside it, that window's WinScrolled asked for *its* buffer a
  --- moment later, and the new file's repaint was the one dropped.
  local pending = {}
  local flush = require("ported.utils.debounce")(config.debounce_ms or 80, function()
    local buffers = pending
    pending = {}
    for buffer in pairs(buffers) do
      if vim.api.nvim_buf_is_valid(buffer) then annotator.render(buffer) end
    end
  end)
  function annotator.schedule(buffer)
    if not buffer then return end
    pending[buffer] = true
    flush()
  end

  --- Switch the annotator on or off, repainting or clearing to match.
  --- @return boolean the new state
  function annotator.toggle(buffer)
    buffer = buffer_or_current(buffer)
    annotator.enabled = not annotator.enabled
    if annotator.enabled then annotator.render(buffer) else annotator.clear(buffer) end
    return annotator.enabled
  end

  --- Register the render events, plus anything else the module needs in the
  --- same group — a `ColorScheme` hook belongs beside the annotator it
  --- refreshes rather than in a second group of its own.
  --- @param extra? table[] further `core.autocmd` definitions
  function annotator.setup(extra)
    local autocmd = require("ported.core.autocmd")
    local definitions = {
      {
        event = events,
        desc = description,
        opts = { callback = function(args) annotator.schedule(args.buf) end },
      },
    }
    for _, definition in ipairs(extra or {}) do definitions[#definitions + 1] = definition end
    autocmd.register(autocmd.group(config.group or config.name), definitions)

    -- What is on screen now is painted now. The events only cover what
    -- happens from here on, and a file opened from the command line has had
    -- its BufReadPost and BufEnter before the module that paints it loaded:
    -- tagged comments, colours and bit annotations all waited for the first
    -- edit or scroll. Scheduled, so setup itself stays as cheap as it was;
    -- rendered directly, because the debounce keeps one buffer per window of
    -- time and a split would lose all but the last.
    vim.schedule(function()
      local seen = {}
      for _, window in ipairs(vim.api.nvim_list_wins()) do
        local buffer = vim.api.nvim_win_get_buf(window)
        if not seen[buffer] then
          seen[buffer] = true
          annotator.render(buffer)
        end
      end
    end)
  end

  return annotator
end

return M
