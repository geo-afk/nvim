-- nvim-cmdline/core/parse.lua
-- Pure parsers for the ex-command forms the preview understands.
--
-- Lifted out of preview.lua unchanged (Phase 2 of docs/cmdline-eval.md): they
-- are string -> table functions with no Neovim state, so they belong where
-- they can be tested without opening a buffer.  preview.lua now calls these.

local M = {}

---@class SubstParsed
---@field range string
---@field pattern string
---@field replacement string
---@field flags string
---@field delimiter string

---@param input string
---@return SubstParsed|nil
function M.parse_substitute(input)
  if type(input) ~= "string" then
    return nil
  end

  local range, rest = input:match("^([%%%.%$%d,'<>%+%-]*)%s*s%a*(.*)$")
  if not rest or rest == "" then
    return nil
  end

  local delim = rest:sub(1, 1)
  if delim == "" or delim:match("[%w%s]") then
    return nil
  end

  local parts = {}
  local current = ""
  local i = 2
  while i <= #rest do
    local ch = rest:sub(i, i)
    if ch == "\\" and i < #rest then
      current = current .. ch .. rest:sub(i + 1, i + 1)
      i = i + 2
    elseif ch == delim then
      parts[#parts + 1] = current
      current = ""
      i = i + 1
    else
      current = current .. ch
      i = i + 1
    end
  end
  if current ~= "" or #parts == 0 then
    parts[#parts + 1] = current
  end

  return {
    range = range or "",
    pattern = parts[1] or "",
    replacement = parts[2] or "",
    flags = parts[3] or "",
    delimiter = delim,
  }
end

---@class GlobalParsed
---@field range string
---@field pattern string
---@field invert boolean
---@field cmd string

function M.parse_global(input)
  if type(input) ~= "string" then
    return nil
  end
  local range, gv, rest = input:match("^([%%%.%$%d,'<>%+%-]*)%s*([gv])%a*(.*)$")
  if not gv then
    return nil
  end
  if not rest or rest == "" then
    return nil
  end
  local delim = rest:sub(1, 1)
  if delim == "" or delim:match("[%w%s]") then
    return nil
  end
  local pattern = rest:match("^.(.-)%" .. delim .. "(.*)$") or rest:sub(2)
  return {
    range = range or "",
    pattern = pattern,
    invert = gv == "v",
    cmd = "",
  }
end

function M.parse_delete_yank(input)
  if type(input) ~= "string" then
    return nil
  end
  local range, verb = input:match("^([%%%.%$%d,'<>%+%-]+)%s*([dy])%a*%s*$")
  if not range or not verb then
    return nil
  end
  return { range = range, verb = verb }
end


return M
