-- custom/explorer/nesting.lua
--
-- File nesting, as VS Code and IntelliJ have it: files that come with
-- another file are folded under it ("package.json  ▸2" for its lock files,
-- a component's template and styles under its .ts).  <Tab> unfolds a row.
--
-- config.file_nesting.patterns is a list of { parent, children }:
--   parent    a Lua pattern for the file name; captures are %1, %2 …
--   children  names built from those captures; "*" matches any run of
--             characters
-- The first pattern that matches a file decides what goes under it.

local S = require("custom.explorer.state")

local M = {}

---@param name string
---@param template string
---@param captures string[]
---@return string pattern anchored Lua pattern
local function child_pattern(template, captures)
  local out = template:gsub("%%(%d)", function(n)
    return captures[tonumber(n)] or ""
  end)
  return "^" .. vim.pesc(out):gsub("%%%*", ".*") .. "$"
end

---The entries of one directory with companion files moved under their
---parent, as `entry.nested`.  The list given is left as it is: it is cached.
---@param entries table[] sorted: folders first
---@param patterns {[1]: string, [2]: string[]}[]
---@return table[]
function M.apply(entries, patterns)
  local parent_of, children_of = {}, {}
  for _, entry in ipairs(entries) do
    if entry.type ~= "directory" then
      for _, rule in ipairs(patterns) do
        local captures = { entry.name:match(rule[1]) }
        if #captures > 0 then
          for _, template in ipairs(rule[2]) do
            local pattern = child_pattern(template, captures)
            for _, other in ipairs(entries) do
              -- One level only: what is folded away folds nothing itself.
              if
                other ~= entry
                and other.type ~= "directory"
                and not parent_of[other]
                and not children_of[other]
                and not parent_of[entry]
                and other.name:match(pattern)
              then
                parent_of[other] = entry
                children_of[entry] = children_of[entry] or {}
                table.insert(children_of[entry], other)
              end
            end
          end
          break
        end
      end
    end
  end
  if next(parent_of) == nil then
    return entries
  end

  local out = {}
  for _, entry in ipairs(entries) do
    if children_of[entry] then
      local copy = vim.tbl_extend("force", {}, entry)
      copy.nested = children_of[entry]
      out[#out + 1] = copy
    elseif not parent_of[entry] then
      out[#out + 1] = entry
    end
  end
  return out
end

---The part of a file's name its companions share: "list.component" of
---"list.component.ts".
---@param name string
---@return string
function M.stem(name)
  return name:match("^(.+)%.[^.]+$") or name
end

---What tells a companion from its parent: "html", "spec", "lock".
---@param parent string
---@param child string
---@return string
function M.label(parent, child)
  local stem = M.stem(parent)
  if child:sub(1, #stem) ~= stem then
    return child
  end
  local rest = child:sub(#stem + 1):gsub("^[._-]", "")
  -- "spec.ts" beside a .ts and "test.go" beside a .go: the end says nothing.
  local ext = parent:sub(#stem + 1)
  local short = rest:sub(-#ext) == ext and #ext > 0 and rest:sub(1, -#ext - 1) or rest
  short = short:gsub("^(lock)%.%w+$", "%1")
  return #short > 1 and short or #rest > 0 and rest or child
end

---Whether the companions of `entry` are listed: unfolded by hand, or one of
---them is about to be revealed.
---@param entry table
---@return boolean
function M.is_open(entry)
  if S._reveal_target then
    for _, child in ipairs(entry.nested) do
      if child.path == S._reveal_target then
        S.open_nests[entry.path] = true
      end
    end
  end
  return S.open_nests[entry.path] == true
end

return M
