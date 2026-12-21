--- A form as a buffer: `field: value` lines in a float that `:w` submits.
---
--- The most native form an editor has. Every key a person already knows
--- edits it; `:w` hands its lines to the caller, which answers with the
--- mistakes — shown as diagnostics on the lines that made them, the form
--- kept open — or with none, and the form closes. The Docker panel's
--- container forms and the database panel's new-row form are both one.
local plural = require("ported.ui.format").plural
local M = {}

local namespace = vim.api.nvim_create_namespace("ui.form_buffer")
vim.diagnostic.config({ virtual_text = true, underline = true, signs = false }, namespace)

M.NAMESPACE = namespace

--- Mark `errors` (`{ lnum, message }`, 1-based) on their lines of `buffer`;
--- an empty list clears them.
--- @param buffer integer
--- @param errors { lnum: integer, message: string }[]
--- @param source string|nil
function M.show_errors(buffer, errors, source)
  vim.diagnostic.set(namespace, buffer, vim.tbl_map(function(e)
    return { lnum = e.lnum - 1, col = 0, message = e.message, severity = vim.diagnostic.severity.ERROR,
      source = source }
  end, errors))
end

--- Colours for a form: comments, `[headings]`, field names; and what
--- `<C-x><C-o>` completes with, when the caller has an omnifunc.
--- @param buffer integer
--- @param omnifunc string|nil  a `v:lua` expression
function M.decorate(buffer, omnifunc)
  vim.api.nvim_buf_call(buffer, function()
    vim.cmd([[
      syntax clear
      syntax match UiFormComment /^\s*#.*$/
      syntax match UiFormHeading /^\s*\[.*\]\s*$/
      syntax match UiFormKey /^\s*[A-Za-z_][A-Za-z0-9_-]*\ze\s*:/
    ]])
  end)
  vim.api.nvim_set_hl(0, "UiFormComment", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "UiFormHeading", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "UiFormKey", { link = "Identifier", default = true })
  if omnifunc then vim.bo[buffer].omnifunc = omnifunc end
  vim.bo[buffer].commentstring = "# %s"
end

---@class UiFormOpts
---@field name string  the buffer's name
---@field title table|string
---@field lines string[]
---@field submit fun(lines: string[], info: { bang: boolean }): table[]|false|nil  the mistakes, nil to close,
--- or false when the answer comes later: the form stays open and the caller
--- shows mistakes (`show_errors`) or closes it (the handle's `close`) then.
--- `info.bang` is `:w!`.
---@field notify fun(message: string, level: integer)|nil
---@field omnifunc string|nil  a `v:lua` expression for `<C-x><C-o>`
---@field source string|nil  what the diagnostics say they come from
---@field closed fun()|nil  after a submit that closed the form

--- Open a form in a float.
--- @param opts UiFormOpts
--- @return { buffer: integer, window: integer, close: fun() }
function M.open(opts)
  local window = require("ported.ui.window")
  local geometry = require("ported.ui.geometry")
  local lines = opts.lines
  local buffer = vim.api.nvim_create_buf(false, false)
  pcall(vim.api.nvim_buf_set_name, buffer, opts.name)
  vim.bo[buffer].buftype = "acwrite"
  vim.bo[buffer].bufhidden = "wipe"
  vim.bo[buffer].swapfile = false
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  vim.bo[buffer].modified = false
  M.decorate(buffer, opts.omnifunc)
  local screen = geometry.screen()
  local rect = geometry.center_in(geometry.rect(0, 0, math.min(84, screen.width - 8),
    math.min(#lines + 2, screen.height - 6)), screen)
  local win = window.float(buffer, rect, { title = opts.title, enter = true, layer = "form",
    footer = " :w apply · :q leave" .. (opts.omnifunc and " · <C-x><C-o> complete " or " ") })
  -- A description is prose: its long lines wrap at a word, not off the edge.
  window.options(win, { signcolumn = "no", number = false, wrap = true, linebreak = true, breakindent = true })
  local function close()
    if vim.api.nvim_buf_is_valid(buffer) then vim.bo[buffer].modified = false end
    if vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, true) end
    if opts.closed then opts.closed() end
  end
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buffer,
    callback = function()
      local errors = opts.submit(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), { bang = vim.v.cmdbang == 1 })
      if errors == false then return end
      if errors and #errors > 0 then
        M.show_errors(buffer, errors, opts.source)
        if opts.notify then
          opts.notify(("%s to fix, marked on %s"):format(plural(#errors, "thing"),
            #errors == 1 and "its line" or "their lines"), vim.log.levels.WARN)
        end
        return
      end
      close()
    end,
  })
  -- The first field with no value: where the typing starts.
  for index, line in ipairs(lines) do
    if line:match("^[%w_-]+:%s*$") then
      pcall(vim.api.nvim_win_set_cursor, win, { index, #line })
      break
    end
  end
  return { buffer = buffer, window = win, close = close }
end

return M
