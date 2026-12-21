--- Image ids: unique in one editor, and unlikely to meet another editor's.
---
--- The terminal keeps images by id for every program writing to it, so two
--- editors in two tmux panes of one Ghostty share one id space; an id one
--- of them deletes must not be one the other is showing. The top byte comes
--- from the process id and the low sixteen bits count, which keeps every id
--- inside the 24 bits a placeholder's colour carries (no third mark) and
--- never 0, which kitty reads as "no id".
---
--- Two editors collide only when their pids agree modulo 255.
local bit = require("bit")
local bor, lshift = bit.bor, bit.lshift

local M = {}

M.PER_EDITOR = 65535

--- The id for the `counter`th image of process `pid`.
--- @param pid integer
--- @param counter integer  0, 1, 2, ...
--- @return integer
function M.make(pid, counter)
  local editor = pid % 255 + 1                -- 1..255
  local serial = counter % M.PER_EDITOR + 1   -- 1..65535
  return bor(lshift(editor, 16), serial)
end

return M
