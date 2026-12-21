--- Headers that come with the system, a toolchain or a package manager: a
--- place in one is where an error showed, never where it is fixed, and a
--- file no rename of the project's should write. The runner places a build
--- error by it (runner.parse.first_error); a rename leaves such files out.
local M = {}

M.PATTERNS = {
  "%.sdk/", "^/usr/include/", "^/usr/lib/", "^/usr/local/include/", "^/Library/Developer/",
  "^/Applications/Xcode[^/]*%.app/", "^/opt/homebrew/", "^/usr/local/Cellar/", "/include/c%+%+/",
}

--- Whether `path` is a header nobody working on the project edits.
--- @param path string
--- @return boolean
function M.is(path)
  for _, pattern in ipairs(M.PATTERNS) do
    if tostring(path):find(pattern) then return true end
  end
  return false
end

return M
