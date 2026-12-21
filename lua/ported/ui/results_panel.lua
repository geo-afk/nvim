--- A floating list of results, one row per result under a few header lines,
--- each row in its result's colour, `<CR>` jumping to the result's line in
--- the buffer it came from.
---
--- complexity's summary (functions) and dep_size's (imports) are this panel
--- with different words and colours; each had its own copy of all of it,
--- character for character.
local M = {}

--- @class ui.results_panel.Config
--- @field name string  the panel buffer's name
--- @field filetype string
--- @field title string  what the title calls the panel
--- @field noun string  what one result is called: "function", "import"
--- @field hint string  what `<CR>` does, for the hint line
--- @field namespace string  for the row colours
--- @field header_lines integer  how many lines come before the first result
--- @field highlight fun(result: table): string  a result's row colour
--- @field max_height number|nil  of the screen; 0.7

--- @class ui.results_panel.Opts
--- @field results table[]|nil  in the order their rows were rendered
--- @field source_buf integer|nil  where `<CR>` jumps

--- @class ui.results_panel.Panel
--- @field open fun(lines: string[], opts: ui.results_panel.Opts|nil)
--- @field close fun()

--- @param config ui.results_panel.Config
--- @return ui.results_panel.Panel
function M.new(config)
  local panel = {}
  local win, buf

  --- Close the panel if it is open.
  function panel.close()
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    win, buf = nil, nil
  end

  --- Open (or refresh) the panel with `lines`. `results`, in the order their
  --- rows were rendered, colour the rows and, with `source_buf`, give `<CR>`
  --- a line to jump to.
  function panel.open(lines, opts)
    opts = opts or {}
    panel.close()

    local window = require("ported.ui.window")
    local navigate = require("ported.ui.navigate")
    local canvas = require("ported.ui.canvas")

    local results = opts.results or {}
    local keys = {}
    if opts.results and opts.source_buf then
      keys["<CR>"] = window.jump_to_line({
        rows = opts.results,
        buffer = opts.source_buf,
        header_lines = config.header_lines,
        hint = config.hint,
      })
    end

    -- Each row in its colour: what comes before the results is chrome — a
    -- heading, a line of facts — and is drawn quieter than the rows it
    -- introduces; each result's row is in its result's colour. The colour is
    -- the row's own, laid out with it, so a search that moves the row moves
    -- its colour too. (Painted afterwards by row number, it stayed on the
    -- row number.) Not `fn.map(lines, canvas.row)`: `map` hands its
    -- transform the index as a second argument, which `canvas.row` reads as
    -- a highlight group.
    local header, entries = {}, {}
    for index, line in ipairs(lines) do
      local result = results[index - config.header_lines]
      if index <= config.header_lines then
        header[#header + 1] = canvas.row(line, "UiMuted")
      elseif result then
        entries[#entries + 1] = { rows = { canvas.row(line, config.highlight(result)) }, value = result, text = line }
      else
        header[#header + 1] = canvas.row(line)
      end
    end
    local rows = vim.list_extend(vim.list_extend({}, header), vim.tbl_map(function(e) return e.rows[1] end, entries))

    local search
    if #entries > 0 then keys["/"] = { function() search.start() end, "search" } end
    local handle = window.panel(rows, {
      name = config.name,
      filetype = config.filetype,
      title = require("ported.ui.title")(config.title, require("ported.ui.format").plural(#results, config.noun)),
      keys = keys,
      max_height = config.max_height or 0.7,
      navigate = { stops = function()
        return navigate.span(config.header_lines + 1, #results)
      end },
      paste = #entries > 0 and function(pasted) search.paste(pasted) end or nil,
    })
    buf, win = handle.buffer, handle.window
    if #entries > 0 then
      search = require("ported.ui.picker").search_list(handle, {
        entries = entries,
        header = header,
        width = canvas.measure(rows),
        keys = keys,
        on_select = opts.source_buf and function(result) window.jump_to(opts.source_buf, result.lnum) end or nil,
        select_hint = config.hint,
        empty = "no " .. config.noun .. "s match",
      })
    end
  end

  return panel
end

return M
