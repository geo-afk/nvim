--- How the Spring Boot language server is started, which files it is given,
--- and how they are described to it.
---
--- The command is the one the VS Code extension builds (its `dist/extension.js`,
--- 2.2.0), less the socket: VS Code connects over a port, and the server
--- speaks stdio when it is given none — its banner is off and its logging is
--- not on stdout, which was checked by starting it.
---
--- Pure.
local M = {}

--- The server will not start on less, and says so (VS Code checks first).
M.JAVA_MINIMUM = 21

M.HEAP = "1024m"

--- What the files the server reads are called in the protocol. VS Code gives
--- these ids by file name; Neovim's own filetypes are `jproperties` and
--- `yaml`, which the server would not recognise as Spring's.
M.PROPERTIES = "spring-boot-properties"
M.YAML = "spring-boot-properties-yaml"

--- The server's start command.
--- @param java string  a java executable, 21 or newer
--- @param jar string  the server's -exec jar
--- @param opts {heap: string|nil, vmargs: string[]|nil, log_level: string|nil}|nil
--- @return string[]
function M.cmd(java, jar, opts)
  opts = opts or {}
  local vmargs = opts.vmargs or {}
  local argv = { java }
  vim.list_extend(argv, vmargs)

  local sized = false
  for _, arg in ipairs(vmargs) do
    if arg:sub(1, 4) == "-Xmx" then sized = true end
  end
  if not sized then argv[#argv + 1] = "-Xmx" .. (opts.heap or M.HEAP) end

  vim.list_extend(argv, {
    "-Dsts.lsp.client=vscode",
    "-Dlogging.level.root=" .. (opts.log_level or "error"),
    "-Xlog:jni+resolve=off",
    "-Dspring.config.location=classpath:/application.properties",
    "-Djdk.util.zip.disableZip64ExtraFieldValidation=true",
    -- The server embeds an MCP endpoint, served only when asked for; without
    -- this it would start a web server on a port nobody uses.
    "-Dspring.main.web-application-type=NONE",
    "-jar", jar,
  })
  return argv
end

local function basename(path)
  return (path or ""):match("[^/\\]*$") or ""
end

--- Whether a file name is one Spring Boot reads its configuration from:
--- `application*` or `bootstrap*`, as the extension's filename patterns say.
local function config_name(path, extensions)
  local name = basename(path)
  if not (name:match("^application") or name:match("^bootstrap")) then return false end
  for _, extension in ipairs(extensions) do
    if name:sub(-#extension - 1) == "." .. extension then return true end
  end
  return false
end

local function is_properties(path) return config_name(path, { "properties" }) end
local function is_yaml(path) return config_name(path, { "yml", "yaml" }) end

--- The language id a buffer is opened with.
--- @param filetype string
--- @param path string
--- @return string
function M.language_id(filetype, path)
  if filetype == "jproperties" and is_properties(path) then return M.PROPERTIES end
  if filetype == "yaml" and is_yaml(path) then return M.YAML end
  return filetype
end

--- Whether a buffer is the server's business: Java, and Spring Boot's own
--- configuration files. Any other YAML — a CI workflow, a compose file — is
--- left to the YAML server.
--- @param filetype string
--- @param path string
--- @return boolean
function M.wanted(filetype, path)
  if type(path) ~= "string" or path == "" then return false end
  if filetype == "java" then return true end
  if filetype == "jproperties" then return is_properties(path) end
  if filetype == "yaml" then return is_yaml(path) end
  return false
end

--- Whether a project is a Spring Boot one, from its build files' text: the
--- same rule the Spring run/test/debug workflow uses (`java.spring_project`).
M.is_spring = require("ported.java.spring_project").is_spring

--- The client's capabilities with `workspace.executeCommand` declared.
---
--- Neovim declares none, and the server reads that as "this client cannot
--- run commands": it leaves its command list null and then adds to it in
--- `JdtLsProjectCache.initialize` — a NullPointerException on every start,
--- found by starting it. A copy; `base` is not changed.
--- @param base table
--- @return table
function M.capabilities(base)
  return vim.tbl_deep_extend("force", vim.deepcopy(base or {}), {
    workspace = { executeCommand = { dynamicRegistration = false } },
  })
end

return M
