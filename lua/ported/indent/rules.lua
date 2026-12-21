--- How a file is indented: spaces, two wide, unless its format needs tabs.
---
--- Pure — a filetype in, a table of option values out — so what the Tab key
--- does in each kind of file is tested without an editor.
local M = {}

local SPACES = { expandtab = true, tabstop = 2, shiftwidth = 2, softtabstop = -1 }

-- Formats where a tab character is the syntax or the convention, and the
-- width it is shown at: not vim's default of eight.
local TABS = { expandtab = false, tabstop = 4, shiftwidth = 4, softtabstop = 0 }
local NEEDS_TABS = {
  make = true,
  go = true,
  gomod = true,
  gitconfig = true,
  tsv = true,
}

--- @param filetype string|nil
--- @return boolean
function M.needs_tabs(filetype)
  return NEEDS_TABS[filetype or ""] == true
end

--- @param filetype string|nil
--- @return table<string, boolean|number>  a fresh table each call
function M.for_filetype(filetype)
  return vim.deepcopy(M.needs_tabs(filetype) and TABS or SPACES)
end

--- The defaults, for files with no filetype.
function M.default()
  return M.for_filetype(nil)
end

--- The widest indent step a file is believed to use.
M.MAX_STEP = 8

--- How a file is already indented: `{ tabs = true }`, `{ width = n }` for
--- its narrowest step of spaces, or nil when nothing in it is indented.
---
--- Mostly tabs is tabs, whatever a stray line says. A comment's continuation
--- star — ` * text` under `/**` — is not a step: it is one space past the
--- comment's own indent, and would read every four-space file as one wide.
--- Continuation lines are wider than a step and so never the narrowest —
--- unless nothing else is indented: an array aligned under its `{` at
--- column 41 read as a file "41 wide", every format then pushed the code out
--- to match, and the next read agreed. No one indents by more than
--- `MAX_STEP`, so a wider run is alignment and says nothing.
--- @param lines string[]
--- @return {tabs: boolean}|{width: integer}|nil
function M.detect(lines)
  local tabs, spaced, narrowest = 0, 0, nil
  for _, line in ipairs(lines) do
    local lead = line:match("^[ \t]+")
    if lead and line:find("%S") and not line:find("^%s*%*") then
      if lead:find("\t", 1, true) then
        tabs = tabs + 1
      else
        spaced = spaced + 1
        if #lead <= M.MAX_STEP and (not narrowest or #lead < narrowest) then narrowest = #lead end
      end
    end
  end
  if tabs > 0 and tabs >= spaced then return { tabs = true } end
  return narrowest and { width = narrowest } or nil
end

return M
