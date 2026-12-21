--- How the JVMs are told about a project's trust store.
---
--- `JAVA_TOOL_OPTIONS` rather than `MAVEN_OPTS` or `org.gradle.jvmargs`: every
--- JVM reads it, so it reaches Surefire's forks and Gradle's test workers,
--- which the build tools' own variables do not. Each JVM that reads it says so
--- on stderr ("Picked up JAVA_TOOL_OPTIONS: …"); `picked_up` recognises that
--- line so the runner can leave it out.
---
--- Pure.
local M = {}

local PASSWORD = require("ported.java.certs.plan").PASSWORD
local CHOSEN = "%-Djavax%.net%.ssl%.trustStore="

--- @param store string
--- @return string[]
function M.flags(store)
  return { "-Djavax.net.ssl.trustStore=" .. store, "-Djavax.net.ssl.trustStorePassword=" .. PASSWORD }
end

--- The project's flags after whatever was already exported.
--- @param existing string|nil  $JAVA_TOOL_OPTIONS
--- @param store string
--- @return string|nil value, "own"|nil why  "own": a trust store was already chosen, and that choice stands
function M.merge(existing, store)
  existing = vim.trim(existing or "")
  if existing:find(CHOSEN) then return nil, "own" end
  local flags = table.concat(M.flags(store), " ")
  return existing == "" and flags or (existing .. " " .. flags)
end

--- For jdtls's launcher, which passes `--jvm-arg=` on to its JVM and has no
--- reason to announce it on a channel the editor logs as an error.
--- @param store string
--- @return string[]
function M.jvm_args(store)
  return vim.tbl_map(function(flag) return "--jvm-arg=" .. flag end, M.flags(store))
end

--- @param line string
--- @param injected table<string, true>  values this editor exported
function M.picked_up(line, injected)
  local value = line:match("^Picked up JAVA_TOOL_OPTIONS: (.*)$")
  return value ~= nil and injected[value] == true
end

return M
