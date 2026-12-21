--- The names a new JVM project is made of: its directory, its package, and
--- where that package lives. Spring (java.spring_project) and Kotlin
--- Multiplatform (kmp.project) generate projects from the same rules.
local M = {}

--- `com.example.<name>`, with whatever a package segment cannot hold as `_`.
--- @param name string
--- @return string
function M.default_package(name)
  local suffix = name:lower():gsub("[^%w_]", "_")
  return "com.example." .. suffix
end

--- A package as the directory path under a source root: `a.b.c` → `a/b/c`.
--- Returns gsub's count as well, as the copies this replaces did.
--- @param package_name string
--- @return string, integer
function M.package_path(package_name)
  return package_name:gsub("%.", "/")
end

--- At least two dot-separated identifiers: `com.example`, not `example`.
--- @param package_name string
--- @return boolean
function M.valid_package(package_name)
  local segments = 0
  for segment in package_name:gmatch("[^.]+") do
    if not segment:match("^[%a_][%w_]*$") then return false end
    segments = segments + 1
  end
  return segments >= 2
end

--- Validate a Gradle-safe project directory/name.
--- @param name string
--- @return boolean, string|nil
function M.validate_name(name)
  if type(name) ~= "string" or not name:match("^[%a_][%w_-]*$") then
    return false, "Project names may contain letters, numbers, underscores, and hyphens, and must start with a letter or underscore."
  end
  return true
end

return M
