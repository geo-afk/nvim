-- =============================================================================
-- lua/overseer_templates/detector.lua
-- Centralized Java project and build-tool detection for Overseer task runners.
-- =============================================================================

local M = {}

local home_dir = vim.fs.normalize(vim.fn.expand("~"))
local build_cache = {}

local JAVA_MARKERS = {
  "mvnw",
  "mvnw.cmd",
  "gradlew",
  "gradlew.bat",
  "pom.xml",
  "build.gradle",
  "build.gradle.kts",
  "settings.gradle",
  "settings.gradle.kts",
}

local MAVEN_MARKERS = {
  "pom.xml",
  "mvnw",
  "mvnw.cmd",
}

local GRADLE_MARKERS = {
  "build.gradle",
  "build.gradle.kts",
  "settings.gradle",
  "settings.gradle.kts",
  "gradlew",
  "gradlew.bat",
}

local function is_windows()
  return vim.uv.os_uname().sysname:lower():find("windows", 1, true) ~= nil
end

---Resolve effective directory to search (from opts, active buffer, or cwd)
---@param opts? overseer.SearchParams
---@return string
function M.get_dir(opts)
  if opts and opts.dir and opts.dir ~= "" then
    return vim.fs.normalize(opts.dir)
  end
  local buf = vim.api.nvim_buf_get_name(0)
  if buf ~= "" and vim.bo.buftype == "" then
    return vim.fs.normalize(vim.fn.fnamemodify(buf, ":p:h"))
  end
  return vim.fs.normalize(vim.fn.getcwd())
end

---Resolve effective filetype
---@param opts? overseer.SearchParams
---@return string
function M.get_filetype(opts)
  if opts and opts.filetype and opts.filetype ~= "" then
    return opts.filetype
  end
  return vim.bo.filetype or ""
end

---Search upwards from start_dir for project root markers without escaping beyond repo or home dir
---@param start_dir string
---@param markers string[]
---@return string|nil
function M.find_root(start_dir, markers)
  if not start_dir or start_dir == "" then
    start_dir = vim.fn.getcwd()
  end
  start_dir = vim.fs.normalize(start_dir)

  local git_root = vim.fs.root(start_dir, { ".git" })
  local stop_dir = git_root or home_dir

  local found = vim.fs.find(markers, {
    upward = true,
    path = start_dir,
    stop = vim.fs.dirname(stop_dir),
    type = "file",
    limit = 1,
  })

  if #found > 0 then
    local root = vim.fs.normalize(vim.fs.dirname(found[1]))
    if root == home_dir and start_dir ~= home_dir then
      return nil
    end
    return root
  end

  return nil
end

---Detect whether the current buffer/directory belongs to a Java project or file.
---@param opts? overseer.SearchParams
---@return boolean matched
---@return string|nil root_dir
function M.is_java(opts)
  local dir = M.get_dir(opts)
  local ft = M.get_filetype(opts)
  local root = M.find_root(dir, JAVA_MARKERS)
  if root then
    return true, root
  end
  if ft == "java" or ft == "xml" or ft == "groovy" or ft == "gradle" then
    return true, dir
  end
  local buf = vim.api.nvim_buf_get_name(0)
  if buf:match("%.java$") then
    return true, dir
  end
  return false, nil
end

---@param opts? overseer.SearchParams
---@return string|nil
function M.get_maven_root(opts)
  return M.find_root(M.get_dir(opts), MAVEN_MARKERS)
end

---@param opts? overseer.SearchParams
---@return string|nil
function M.get_gradle_root(opts)
  return M.find_root(M.get_dir(opts), GRADLE_MARKERS)
end

---Clear cached build-tool detection results (called on DirChanged / build-file save).
function M.clear_cache()
  build_cache = {}
end

---Detect active Java/Maven/Gradle state for the current buffer/directory (cached by dir+ft).
---@param opts? overseer.SearchParams
---@return { is_java: boolean, has_maven: boolean, has_gradle: boolean, maven_root: string|nil, gradle_root: string|nil }
function M.detect_state(opts)
  local dir = M.get_dir(opts)
  local ft = M.get_filetype(opts)
  local buf = vim.api.nvim_buf_get_name(0)
  local is_java_file = ft == "java" or buf:match("%.java$") ~= nil
  local cache_key = dir .. "|" .. (is_java_file and "1" or "0")

  local cached = build_cache[cache_key]
  if cached then
    return cached
  end

  local maven_root = M.find_root(dir, MAVEN_MARKERS)
  local gradle_root = M.find_root(dir, GRADLE_MARKERS)
  local has_maven = maven_root ~= nil
  local has_gradle = gradle_root ~= nil
  local is_java = has_maven or has_gradle or is_java_file

  local state = {
    is_java = is_java,
    has_maven = has_maven,
    has_gradle = has_gradle,
    maven_root = maven_root,
    gradle_root = gradle_root,
  }
  build_cache[cache_key] = state
  return state
end

local function find_windows_tool(bin_name, wrapper_name, root)
  if is_windows() then
    local wrapper = vim.fs.joinpath(root, wrapper_name .. ".cmd")
    if vim.uv.fs_stat(wrapper) then
      return wrapper
    end
    local bat_wrapper = vim.fs.joinpath(root, wrapper_name .. ".bat")
    if vim.uv.fs_stat(bat_wrapper) then
      return bat_wrapper
    end
  else
    local wrapper = vim.fs.joinpath(root, wrapper_name)
    if vim.uv.fs_stat(wrapper) then
      return wrapper
    end
  end

  if vim.fn.executable(bin_name) == 1 then
    return bin_name
  end

  if is_windows() then
    local local_app = vim.env.LOCALAPPDATA or ""
    local user_profile = vim.env.USERPROFILE or ""
    local candidates = {}
    for _, ext in ipairs({ ".cmd", ".bat", ".exe" }) do
      if local_app ~= "" then
        candidates[#candidates + 1] = vim.fs.joinpath(local_app, "mise", "shims", bin_name .. ext)
      end
      if user_profile ~= "" then
        candidates[#candidates + 1] = vim.fs.joinpath(user_profile, "scoop", "shims", bin_name .. ext)
      end
      candidates[#candidates + 1] = vim.fs.joinpath("C:/ProgramData/chocolatey/bin", bin_name .. ext)
    end
    for _, p in ipairs(candidates) do
      if vim.uv.fs_stat(p) then
        return p
      end
    end
  end

  return nil
end

---@param root string
---@return string|nil
function M.get_maven_bin(root)
  return find_windows_tool("mvn", "mvnw", root)
end

---@param root string
---@return string|nil
function M.get_gradle_bin(root)
  return find_windows_tool("gradle", "gradlew", root)
end

return M
