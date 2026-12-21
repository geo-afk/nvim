--- The bridge between the Spring Boot language server and jdtls.
---
--- The Spring server knows nothing about a project's types or classpath by
--- itself. It asks the client — `sts/javaType`, `sts/javadoc`,
--- `sts/addClasspathListener` and nine more — and the client asks jdtls,
--- which has the Spring extension's jars loaded (`spring_tools.package`) and
--- answers them as `sts.java.*` workspace commands. Classpath changes come
--- back the other way: jdtls calls the client command whose id the Spring
--- server gave in `sts/addClasspathListener`, and the client hands that call
--- to the Spring server as a `workspace/executeCommand` of the same name.
---
--- In VS Code all of this is the extension's client code plus the Java
--- extension's. The table is that client's (dist/extension.js, 2.2.0): each
--- question goes to jdtls whole, as the command's one argument; a listener
--- goes by its callback id alone.
---
--- Answers are waited for without blocking: Neovim runs a server's request
--- handler inside a coroutine (vim/lsp/rpc.lua), so a handler can ask jdtls,
--- yield, and return jdtls's answer as its own when it comes.
local M = {}

--- Each Spring question, and the jdtls command that answers it.
M.COMMANDS = {
  ["sts/javaType"] = "sts.java.type",
  ["sts/javadocHoverLink"] = "sts.java.javadocHoverLink",
  ["sts/javaLocation"] = "sts.java.location",
  ["sts/javadoc"] = "sts.java.javadoc",
  ["sts/javaSearchTypes"] = "sts.java.search.types",
  ["sts/javaSearchPackages"] = "sts.java.search.packages",
  ["sts/javaSubTypes"] = "sts.java.hierarchy.subtypes",
  ["sts/javaSuperTypes"] = "sts.java.hierarchy.supertypes",
  ["sts/javaCodeComplete"] = "sts.java.code.completions",
  ["sts/project/gav"] = "sts.project.gav",
  ["sts/addClasspathListener"] = "sts.java.addClasspathListener",
  ["sts/removeClasspathListener"] = "sts.java.removeClasspathListener",
}

local LISTENERS = {
  ["sts/addClasspathListener"] = true,
  ["sts/removeClasspathListener"] = true,
}

--- What the Spring server is told to start or stop asking for classpaths
--- with. VS Code sends it once the Java extension is in its standard mode.
M.ENABLE_CLASSPATH = "sts.vscode-spring-boot.enableClasspathListening"

--- Client commands jdtls's Spring extension calls that are VS Code's to act
--- on, and need nothing here but an answer. `vscode-spring-boot.ls.start` is
--- "start the Spring server now", sent when jdtls sees a Spring project; the
--- server here is started when a file of one is opened.
M.ACKNOWLEDGED = {
  ["vscode-spring-boot.ls.start"] = true,
}

--- How long jdtls is given for one answer. A type lookup is milliseconds; a
--- jdtls still importing a project can take a while to get to it.
M.TIMEOUT = 30000

local codes = vim.lsp.protocol.ErrorCodes

--- An error the RPC layer will send: Neovim asserts that a response error's
--- code is one the protocol names.
local function response_error(code, message)
  if not codes[code] then code = codes.InternalError end
  return { code = code, message = message }
end

--- The jdtls command that answers a Spring question, or nil when it is not one.
--- @param method string
--- @param params table|nil
--- @return {command: string, arguments: table}|nil
function M.command(method, params)
  local command = M.COMMANDS[method]
  if not command then return nil end
  if LISTENERS[method] then
    return { command = command, arguments = { (params or {}).callbackCommandId } }
  end
  return { command = command, arguments = { params or vim.empty_dict() } }
end

--- Run `start(done)` and return what `done(err, result)` is given.
---
--- On a coroutine (the RPC layer's, for a server's request) this yields until
--- the answer comes, so the editor goes on meanwhile; anywhere else it waits
--- with `vim.wait`. After `timeout` ms the answer is `timeout_error`.
--- @param start fun(done: fun(err: any, result: any))
--- @param timeout integer|nil
--- @param timeout_error table|nil
--- @return any err
--- @return any result
function M.await(start, timeout, timeout_error)
  timeout = timeout or M.TIMEOUT
  timeout_error = timeout_error or response_error(codes.RequestCancelled, "no answer in time")
  local co, is_main = coroutine.running()
  local answer, waiting = nil, false

  local function done(err, result)
    if answer then return end
    answer = { err, result }
    if waiting then
      waiting = false
      local ok, problem = coroutine.resume(co)
      if not ok then error(problem) end
    end
  end

  start(done)
  if answer then return answer[1], answer[2] end

  if co and not is_main then
    local timer = vim.defer_fn(function() done(timeout_error, nil) end, timeout)
    waiting = true
    coroutine.yield()
    if not timer:is_closing() then timer:stop(); timer:close() end
  else
    vim.wait(timeout, function() return answer ~= nil end, 5)
    if not answer then done(timeout_error, nil) end
  end
  local given = answer or { timeout_error }
  return given[1], given[2]
end

--- Turn a client's (err, result) into what a request handler returns.
local function respond(err, result)
  if err then
    return nil, response_error(err.code, err.message or tostring(err))
  end
  if result == nil then return vim.NIL end
  return result
end

--- @class spring_tools.BridgeDeps
--- @field jdtls fun(ctx: table): table|nil  the jdtls client for a Spring client's request
--- @field listen? fun(callback: string, spring_id: integer, added: boolean)  told of each classpath callback
--- @field timeout? integer  ms

--- A handler for one of the Spring server's questions.
--- @param method string  an `sts/*` method in `M.COMMANDS`
--- @param deps spring_tools.BridgeDeps
--- @return fun(err: any, params: table, ctx: table): any, table|nil
function M.handler(method, deps)
  return function(_, params, ctx)
    local asked = M.command(method, params)
    if not asked then
      return nil, response_error(codes.MethodNotFound, method .. " is not one of the Spring server's questions")
    end
    local jdtls = deps.jdtls(ctx)
    if not jdtls then
      return nil, response_error(codes.InternalError, "jdtls is not running for this project")
    end
    if LISTENERS[method] and deps.listen and params and params.callbackCommandId then
      deps.listen(params.callbackCommandId, ctx.client_id, method == "sts/addClasspathListener")
    end
    local timeout = deps.timeout or M.TIMEOUT
    local err, result = M.await(function(done)
      jdtls:request("workspace/executeCommand", asked, function(e, r) done(e, r) end)
    end, timeout, response_error(codes.RequestCancelled,
      ("jdtls did not answer %s within %d ms"):format(asked.command, timeout)))
    return respond(err, result)
  end
end

--- jdtls's `workspace/executeClientCommand` handler: a classpath callback
--- goes to the Spring server that asked for it, under the name it gave;
--- anything else goes to `fallback` (nvim-jdtls's handler), as before.
--- @param lookup fun(command: string): table|nil  the Spring client for a callback id
--- @param fallback function|nil
--- @param timeout integer|nil
--- @return function
function M.client_command_handler(lookup, fallback, timeout)
  return function(err, params, ctx, config)
    local command = params and params.command
    if M.ACKNOWLEDGED[command] then return vim.NIL end
    local spring = command and lookup(command)
    if not spring then
      if fallback then return fallback(err, params, ctx, config) end
      return nil, response_error(codes.MethodNotFound, ("Command %s not supported on client"):format(tostring(command)))
    end
    timeout = timeout or M.TIMEOUT
    local e, result = M.await(function(done)
      spring:request("workspace/executeCommand", { command = command, arguments = params.arguments or {} },
        function(request_err, request_result) done(request_err, request_result) end)
    end, timeout, response_error(codes.RequestCancelled,
      ("the Spring server did not answer %s within %d ms"):format(command, timeout)))
    return respond(e, result)
  end
end

--- The jdtls client that holds a Spring project: one rooted at the project,
--- or else the nearest one rooted above it (a module of a multi-module
--- build). Never one rooted beside it that merely shares a prefix.
--- @param root string
--- @param clients {root_dir: string|nil}[]
--- @return table|nil
function M.pick_jdtls(root, clients)
  local best, best_length
  for _, client in ipairs(clients or {}) do
    local dir = client.root_dir
    if type(dir) == "string" and dir ~= "" then
      dir = dir:gsub("/+$", "")
      if root == dir or root:sub(1, #dir + 1) == dir .. "/" then
        if not best or #dir > best_length then best, best_length = client, #dir end
      end
    end
  end
  return best
end

return M
