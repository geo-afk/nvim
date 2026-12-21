--- Pure Java project metadata and toolchain requirements.
---
--- Parsers consume text and return values; filesystem access is injected into
--- `detect`. The result is deliberately small so the LSP setup can compute it
--- once per client and avoid rereading build files for every Java buffer.
local bit = require("bit")
local M = {}

M.EVIDENCE = {
  pom = bit.lshift(1, 0),
  gradle = bit.lshift(1, 1),
  java_version = bit.lshift(1, 2),
  mise = bit.lshift(1, 3),
}

local FILES = {
  { name = "pom.xml", kind = "pom", evidence = M.EVIDENCE.pom },
  { name = "build.gradle", kind = "gradle", evidence = M.EVIDENCE.gradle },
  { name = "build.gradle.kts", kind = "gradle", evidence = M.EVIDENCE.gradle },
  { name = "gradle.properties", kind = "gradle", evidence = M.EVIDENCE.gradle },
  { name = ".java-version", kind = "java_version", evidence = M.EVIDENCE.java_version },
  { name = ".tool-versions", kind = "mise", evidence = M.EVIDENCE.mise },
  { name = "mise.toml", kind = "mise", evidence = M.EVIDENCE.mise },
}

local function major(value)
  if type(value) ~= "string" then return nil end
  local old = value:match("^%s*1%.(%d+)")
  local number = tonumber(old or value:match("^%s*[vV]?(%d+)"))
    or tonumber(value:match("(%d+)"))
  return number and number > 0 and number or nil
end

local function append(values, value)
  local parsed = major(value)
  if parsed then values[#values + 1] = parsed end
end

local function matches(text, pattern, values)
  for value in text:gmatch(pattern) do append(values, value) end
end

--- Parse one project file.
---@param text string
---@param kind string
---@return {minimum: integer|nil, values: integer[]}
function M.parse(text, kind)
  local values = {}
  if type(text) ~= "string" or text == "" then return { minimum = nil, values = values } end

  if kind == "pom" then
    matches(text, "<maven%.compiler%.release>%s*([%d%.]+)", values)
    matches(text, "<maven%.compiler%.source>%s*([%d%.]+)", values)
    matches(text, "<maven%.compiler%.target>%s*([%d%.]+)", values)
    matches(text, "<java%.version>%s*([%d%.]+)", values)
    matches(text, "<java%.compiler%.version>%s*([%d%.]+)", values)
  elseif kind == "gradle" then
    matches(text, "JavaLanguageVersion%.of%(%s*(%d+)", values)
    matches(text, "VERSION_(%d+)", values)
    matches(text, "[Jj]vmToolchain%(%s*(%d+)", values)
    matches(text, "sourceCompatibility%s*=%s*[\"']?%s*(%d+)", values)
    matches(text, "targetCompatibility%s*=%s*[\"']?%s*(%d+)", values)
    matches(text, "java%.version%s*=%s*[\"']?%s*(%d+)", values)
  elseif kind == "java_version" then
    append(values, text:match("^%s*([^#%s]+)"))
  elseif kind == "mise" then
    -- `.tool-versions` uses `java temurin-17`, while `mise.toml` uses
    -- `java = "temurin-17"`; accept both without depending on a TOML parser.
    local java = text:match("^%s*java%s+([^#%s=]+)")
      or text:match("\n%s*java%s+([^#%s=]+)")
      or text:match("java%s*[=:]%s*[\"']?([^\"'%s,]+)")
    append(values, java and java:match("([%d]+[%.]?[%d]*)") or nil)
  end

  local minimum
  for _, value in ipairs(values) do
    if not minimum or value > minimum then minimum = value end
  end
  return { minimum = minimum, values = values }
end

--- Combine the parsed files into one immutable-style requirement record.
---@param files table<string, {text:string, kind:string, evidence:integer}>
---@return {minimum: integer|nil, preferred: integer|nil, evidence: integer, sources: table[]}
function M.from_files(files)
  local minimum
  local evidence = 0
  local sources = {}
  for name, file in pairs(files or {}) do
    local parsed = M.parse(file.text, file.kind)
    if parsed.minimum then
      minimum = math.max(minimum or 0, parsed.minimum)
      evidence = bit.bor(evidence, file.evidence or 0)
      sources[#sources + 1] = { name = name, kind = file.kind, minimum = parsed.minimum }
    end
  end
  table.sort(sources, function(a, b) return a.name < b.name end)
  return {
    minimum = minimum,
    -- The highest declared value is the safest default when source and target
    -- differ; the runtime selector may still choose a lower compatible JDK.
    preferred = minimum,
    evidence = evidence,
    sources = sources,
  }
end

--- Read the small set of build metadata files at `root`.
---@param root string
---@param read fun(path:string): string|nil
---@return table requirement
function M.detect(root, read)
  local files = {}
  if type(root) ~= "string" or root == "" or type(read) ~= "function" then
    return M.from_files(files)
  end
  for _, spec in ipairs(FILES) do
    local text = read(vim.fs.joinpath(root, spec.name))
    if text then
      files[spec.name] = { text = text, kind = spec.kind, evidence = spec.evidence }
    end
  end
  return M.from_files(files)
end

--- What `build_root` asks of a file system. A class, not an inline type:
--- inline, lua_ls reads a field after `fun(): T` as a second return.
--- @class java.project.FileSystem
--- @field exists fun(path: string): boolean
--- @field read fun(path: string): string|nil

--- `build_root`'s file system: the disk's.
--- @type java.project.FileSystem
M.DISK = {
  exists = function(path) return vim.uv.fs_stat(path) ~= nil end,
  read = function(path) return require("ported.utils.file").read(path) end,
}

local BUILD_FILES = { "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "build.xml" }
local GRADLE_SETTINGS = { "settings.gradle", "settings.gradle.kts" }

--- The nearest directory at or above `dir` holding one of `names`.
local function nearest(dir, names, exists)
  while dir do
    for _, name in ipairs(names) do
      if exists(dir .. "/" .. name) then return dir end
    end
    local above = vim.fs.dirname(dir)
    if not above or above == dir then return nil end
    dir = above
  end
end

--- Where the build a file belongs to starts: the top of a Maven reactor that
--- lists its module, the directory of the Gradle settings file above it, or
--- the nearest build file's directory. Nil for a file in no build.
---
--- This is jdtls's workspace root, and the Spring server's. nvim-jdtls's own
--- `lsp/jdtls.lua`, which shadows lspconfig's, finds a root by `.git`,
--- `gradlew` and `mvnw` alone, so a project with neither a wrapper nor a
--- repository got the open file's directory — "a non-project file, only
--- syntax errors are reported" — and one inside a larger repository got the
--- repository. A module's siblings resolve only from the build's top.
--- @param path string|nil  a file, or a directory
--- @param fs java.project.FileSystem
--- @return string|nil
function M.build_root(path, fs)
  if type(path) ~= "string" or path == "" then return nil end
  local start = fs.exists(path .. "/") and path or vim.fs.dirname(path)
  local dir = nearest(start, BUILD_FILES, fs.exists)
  if not dir then return nil end
  if fs.exists(dir .. "/pom.xml") then return (require("ported.java.maven").reactor(dir, fs.read)) end
  return nearest(dir, GRADLE_SETTINGS, fs.exists) or dir
end

return M
