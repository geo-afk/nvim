--- How big a language server's hover and signature windows may be.
---
--- Neovim sizes them to the documentation, and documentation is long: `K` on
--- `nvim_buf_set_extmark` opened 98 columns by 19 rows on a 100 by 30 screen,
--- and every line above the cursor was under it — the code the question was
--- about included. A hover is a reading measure wide at most, and less than
--- half the screen tall; what does not fit scrolls, and `K` again enters it.
local M = {}

--- The widest a hover is drawn: a reading measure, as code is.
M.MEASURE = 80
--- The share of the screen it may take across and down. Across is wide
--- enough for the measure on an ordinary terminal: documentation arrives
--- hard-wrapped near 80 columns, and at 70 every line of lua_ls's wrapped
--- again into a ragged second line of one or two words.
M.WIDTH_SHARE = 0.8
M.HEIGHT_SHARE = 0.4
--- Below these it stops being readable, whatever the screen.
M.MIN_WIDTH = 20
M.MIN_HEIGHT = 5

--- The float options for a screen of `columns` by `lines`.
--- @param columns integer
--- @param lines integer
--- @return {max_width: integer, max_height: integer}
function M.size(columns, lines)
  local width = math.min(M.MEASURE, math.floor(columns * M.WIDTH_SHARE))
  local height = math.floor(lines * M.HEIGHT_SHARE)
  return {
    max_width = math.max(M.MIN_WIDTH, width),
    max_height = math.max(M.MIN_HEIGHT, height),
  }
end

--- `K`: the hover, sized to leave the code in view.
function M.show()
  return vim.lsp.buf.hover(M.size(vim.o.columns, vim.o.lines))
end

--- `gK`: the signature, the same way.
function M.signature()
  return vim.lsp.buf.signature_help(M.size(vim.o.columns, vim.o.lines))
end

return M
