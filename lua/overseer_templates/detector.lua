-- =============================================================================
-- lua/overseer_templates/detector.lua
-- Centralized Java project and build-tool detection for Overseer task runners.
-- =============================================================================

local M = {}

local home_dir = vim.fs.normalize(vim.fn.expand("~"))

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

---@param root string
---@return string|nil
function M.get_maven_bin(root)
  if is_windows() then
    local wrapper = vim.fs.joinpath(root, "mvnw.cmd")
    if vim.uv.fs_stat(wrapper) then
      return wrapper
    end
  else
    local wrapper = vim.fs.joinpath(root, "mvnw")
    if vim.uv.fs_stat(wrapper) then
      return wrapper
    end
  end
  if vim.fn.executable("mvn") == 1 then
    return "mvn"
  end
  return nil
end

---@param root string
---@return string|nil
function M.get_gradle_bin(root)
  if is_windows() then
    local wrapper = vim.fs.joinpath(root, "gradlew.bat")
    if vim.uv.fs_stat(wrapper) then
      return wrapper
    end
  else
    local wrapper = vim.fs.joinpath(root, "gradlew")
    if vim.uv.fs_stat(wrapper) then
      return wrapper
    end
  end
  if vim.fn.executable("gradle") == 1 then
    return "gradle"
  end
  return nil
end

return M
