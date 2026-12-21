--- `git log --numstat`, read.
---
--- Pure. One header line per commit — `--<hash>--<date>--<author>--`, a
--- shape no numstat line can take — then one `added<TAB>deleted<TAB>path`
--- line per file the commit touched. Binary files say `-` for both counts:
--- they changed, by no number of lines. This is code-maat's `git2` input,
--- with the author name last so a name with spaces needs no quoting.
local M = {}

--- The arguments after `git` that produce what `parse` reads.
---
--- `core.quotepath=off` keeps non-ASCII paths as they are; renames are not
--- followed (`--no-renames`) because a rename shows as one path disappearing
--- and another appearing, which is what a per-path count should see.
--- `--no-merges`: a merge repeats its branch's changes as one changeset, and
--- would couple every file the branch touched.
--- @param opts {since?: string, limit?: integer}
--- @return string[]
function M.args(opts)
  local args = {
    "-c", "core.quotepath=off", "log", "--numstat", "--no-renames", "--no-merges",
    "--format=--%h--%ad--%aN--", "--date=short", "--no-color",
  }
  if opts.since then args[#args + 1] = "--since=" .. opts.since end
  if opts.limit then args[#args + 1] = "-n" args[#args + 1] = tostring(opts.limit) end
  return args
end

local ESCAPES = { n = "\n", t = "\t", ['"'] = '"', ["\\"] = "\\" }

--- git still quotes a path holding a control character, a quote or a
--- backslash, C-style, whatever `quotepath` says.
local function unquote(path)
  if path:sub(1, 1) ~= '"' or path:sub(-1) ~= '"' or #path < 2 then return path end
  local inner = path:sub(2, -2)
  inner = inner:gsub("\\(%d%d%d)", function(octal) return string.char(tonumber(octal, 8)) end)
  return (inner:gsub("\\(.)", function(char) return ESCAPES[char] or char end))
end

--- @param text string
--- @return {hash:string, date:string, author:string, files:{path:string, added:integer, deleted:integer}[]}[]
function M.parse(text)
  local commits, current = {}, nil
  for line in (text or ""):gmatch("[^\n]*") do
    local hash, date, author = line:match("^%-%-([^%-]+)%-%-(.-)%-%-(.*)%-%-$")
    if hash then
      current = { hash = hash, date = date, author = author, files = {} }
      commits[#commits + 1] = current
    elseif current then
      local added, deleted, path = line:match("^([%d%-]+)\t([%d%-]+)\t(.+)$")
      if added then
        current.files[#current.files + 1] = {
          path = unquote(path),
          added = tonumber(added) or 0,
          deleted = tonumber(deleted) or 0,
        }
      end
    end
  end
  return commits
end

return M
