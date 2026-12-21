--- Moving through a log by what happened in it.
---
--- A log is read by jumping, not scrolling: to the next error, past the
--- stack trace under it, to every other line about the same request. These
--- keys are set on a coloured log and taken away when it stops being one;
--- everywhere else `]e`, `]]` and `*` are whatever they were.
---
---   ]e [e   the next / previous error (or fatal)
---   ]w [w   the next / previous warning, or worse
---   ]] [[   the next / previous record, past stack traces and blank lines
---   *       the next line with the token under the cursor — a whole uuid,
---           address or path, not the keyword Vim would take
---
--- The answers come from `log.index` (where the problems and records are)
--- and `log.tokens` (what is under the cursor); this places the cursor.
local index = require("ported.log.index")
local level = require("ported.log.level")

local M = {}

local notify = require("ported.errors").notifier("Log")

local ERRORS = level.at_least(level.ERROR)
local WARNINGS = level.at_least(level.WARN)

--- The keys, in the order the help lists them.
M.KEYS = {
  { "]e", "error", 1, "Next error in this log" },
  { "[e", "error", -1, "Previous error in this log" },
  { "]w", "warning", 1, "Next warning or worse in this log" },
  { "[w", "warning", -1, "Previous warning or worse in this log" },
  { "]]", "record", 1, "Next record in this log, past stack traces" },
  { "[[", "record", -1, "Previous record in this log, past stack traces" },
}

local NOUNS = { error = "error", warning = "warning or worse", record = "record" }

--- Move `count` steps of `kind` in direction `step` from the cursor.
--- @param buffer number
--- @param kind string  "error", "warning" or "record"
--- @param step number  1 or -1
--- @param count number|nil
--- @return number|nil  the row landed on
function M.jump(buffer, kind, step, count)
  local state = require("ported.log.provider").state(buffer)
  if not state then return nil end
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local target = row
  for _ = 1, math.max(1, count or 1) do
    local next_row
    if kind == "record" then
      next_row = index.next_record(state, target, step)
    else
      next_row = index.next_problem(state, target, step, kind == "error" and ERRORS or WARNINGS)
    end
    if not next_row then break end
    target = next_row
  end
  if target == row then
    notify(("No %s %s"):format(NOUNS[kind], step > 0 and "below" or "above"), vim.log.levels.INFO)
    return nil
  end
  -- Through the jump list, so `''` and <C-o> come back.
  vim.cmd("normal! m'")
  vim.api.nvim_win_set_cursor(0, { target, 0 })
  vim.cmd("normal! zv")
  return target
end

--- `*`, for a log: the whole token under the cursor, searched for as
--- literal text. Vim's own `*` everywhere a token is not.
function M.star()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_get_current_line()
  local span = require("ported.log.tokens").at(line, cursor[2])
  if not span or span.kind == "key" then
    vim.cmd("normal! *")
    return
  end
  local text = line:sub(span.from + 1, span.to)
  local pattern = "\\V" .. vim.fn.escape(text, "\\")
  vim.fn.setreg("/", pattern)
  vim.fn.histadd("/", pattern)
  vim.o.hlsearch = true
  vim.v.searchforward = 1
  vim.cmd("normal! n")
end

--- Put the keys on `buffer`.
--- @param buffer number
function M.attach(buffer)
  for _, key in ipairs(M.KEYS) do
    local lhs, kind, step, desc = key[1], key[2], key[3], key[4]
    vim.keymap.set("n", lhs, function() M.jump(buffer, kind, step, vim.v.count1) end,
      { buffer = buffer, silent = true, desc = desc })
  end
  vim.keymap.set("n", "*", M.star, { buffer = buffer, silent = true, desc = "Next line with the token under the cursor" })
end

--- Take them off again.
--- @param buffer number
function M.detach(buffer)
  if not vim.api.nvim_buf_is_valid(buffer) then return end
  for _, key in ipairs(M.KEYS) do pcall(vim.keymap.del, "n", key[1], { buffer = buffer }) end
  pcall(vim.keymap.del, "n", "*", { buffer = buffer })
end

return M
