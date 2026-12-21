--- What a process started for a Java project is given on top of the editor's
--- environment: the project's JDK (java.toolchain) and its own certificates
--- (java.certs). One answer for every place that starts one — the runner's
--- jobs and the terminal's shells — so a build in the panel and the same
--- build typed in a terminal run on the same JDK and trust the same CAs.
---
--- Never the reason a process fails to start: a part that errors is left out
--- and said once.
local M = {}

local said = {}

local function part(name, cwd, path)
  local ok, result = pcall(function() return require(name).env(cwd, path) end)
  if ok then return result end
  local message = tostring(result)
  if not said[message] then
    said[message] = true
    require("ported.errors").report("Java environment", ("%s failed: %s"):format(name, message), vim.log.levels.WARN)
  end
end

--- @param cwd string|nil  where the process starts (default: the editor's)
--- @return table<string, string>|nil  nil when nothing is added
function M.for_cwd(cwd)
  cwd = cwd or vim.fn.getcwd()
  local out = {}
  -- The JDK's PATH is built from the PATH this child would otherwise have:
  -- the project's own (lua/mise/) where that differs from the editor's, so
  -- choosing the JDK does not take the project's node or python away again.
  local mise = package.loaded["mise"]
  local project = mise and mise.additions(cwd)
  for name, value in pairs(part("ported.java.toolchain", cwd, project and project.PATH or vim.env.PATH) or {}) do
    out[name] = value
  end
  for name, value in pairs(part("ported.java.certs", cwd) or {}) do out[name] = value end
  return next(out) and out or nil
end

--- A run's lines with java.certs in mind: the line each JVM prints about the
--- JAVA_TOOL_OPTIONS this editor gave it is left out — it is noise on every
--- run of a project with certificates, and it repeats once per forked JVM —
--- and a handshake that failed for want of a certificate is answered, once
--- per run (`memo`), with the command that fixes it.
--- @param lines string[]
--- @param memo table  the run's own, kept for as long as it runs
--- @return string[]
function M.lines(lines, memo)
  local kept, certs = lines, package.loaded["ported.java.certs"]
  for index, line in ipairs(lines) do
    if certs and line:find("^Picked up JAVA_TOOL_OPTIONS") and require("ported.java.certs.options").picked_up(line, certs.injected) then
      if kept == lines then kept = vim.list_slice(lines, 1, index - 1) end
    else
      if kept ~= lines then kept[#kept + 1] = line end
      if not memo.certificate_told and (line:find("PKIX", 1, true) or line:find("certification path", 1, true)) then
        local failure = require("ported.java.certs.hint").failure(line)
        if failure then
          memo.certificate_told = true
          require("ported.errors").report("Java certificates", failure.host
            and ("%s presented a certificate no trusted CA signed. :JavaCerts fetch %s trusts it for this project"):format(failure.host, failure.host)
            or "A server presented a certificate no trusted CA signed. :JavaCerts add {file} or :JavaCerts fetch {host} trusts it for this project",
            vim.log.levels.WARN)
        end
      end
    end
  end
  return kept
end

--- Every runner job gets the project's JDK and certificates, and its lines
--- read through `M.lines`. The runner is told rather than asking: it must
--- not require a feature that requires it.
function M.setup()
  require("ported.runner").extend("java", { env = M.for_cwd, lines = M.lines })
end

return M
