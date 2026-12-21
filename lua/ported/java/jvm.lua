--- The JVM the language server runs on.
---
--- jdtls's launcher passes `-Xms1G`, `--add-modules=ALL-SYSTEM` and two
--- `--add-opens`, and nothing else: no collector, no sizing policy, no
--- logging configuration. The JVM's defaults are chosen for a long-running
--- server with a machine to itself, which a language server sharing a laptop
--- with the editor is not. Measured on a 201-class Gradle project with
--- lombok, four cold starts each, median:
---
---     resident                 1491 MB  ->  1270 MB
---     time to first diagnostic 5190 ms  ->  5239 ms
---
--- so this is a memory change and not a latency one; the latency is in
--- `dap_main`, which `lua/plugins/java.lua` turns off. A heap ceiling was
--- measured too and is deliberately absent: `-Xmx2G` moved resident memory
--- by 23 MB, inside the run-to-run spread, and an invented ceiling is the
--- kind of setting that turns into a stall on somebody's larger project.
local M = {}

--- Passed to the launcher as `--jvm-arg=<each>`.
M.args = {
  -- G1 is the default and it is the wrong trade here: it keeps a large heap
  -- and collects it lazily, which is right when nothing else wants the
  -- memory. These three are what Red Hat ships with vscode-java, and they
  -- buy the memory back by letting the collector run more often —
  -- `GCTimeRatio=4` allows it a fifth of the time, and the adaptive weight
  -- makes it size the heap on recent behaviour rather than on peak.
  "-XX:+UseParallelGC",
  "-XX:GCTimeRatio=4",
  "-XX:AdaptiveSizePolicyWeight=90",
  -- jdtls opens several hundred jars. Memory-mapping each one keeps it
  -- mapped for the life of the server.
  "-Dsun.zip.disableMemoryMapping=true",
  -- Eclipse's .project, .classpath and .settings/ kept in the workspace,
  -- not written into the project (plan/project-private-state.md). Read by
  -- jdtls's resources layer at start, as vscode-java passes it: the setting
  -- of the same name alone still wrote them (java_jdtls_drive_spec).
  "-Djava.import.generatesMetadataFilesAtProjectRoot=false",
  -- Everything below is about keeping stdout clean, and it is not
  -- theoretical: stdout *is* the LSP connection, and anything the JVM prints
  -- there is read as a frame. Turning on a shared class archive to try to
  -- shorten startup put this on stdout —
  --
  --     [0.765s][warning][cds] Skipping org/objectweb/asm/Type: Old class
  --     has been linked
  --
  -- — and the server then never finished `initialize`: no client attached at
  -- all, which reads as a language server that hangs. Unified logging goes
  -- to stdout whenever anything turns it on, so it is turned off and then
  -- turned back on pointed at stderr. The order matters: `disable` clears
  -- every configuration including a redirect before it, so the redirect has
  -- to come second or it is wiped.
  "-Xlog:disable",
  "-Xlog:all=warning:stderr:uptime,level,tags",
}

--- `cmd` with the arguments above appended, once.
---
--- Idempotent because a plugin's `opts` function is not guaranteed to run
--- exactly once, and `cmd` is a list that is mutated in place: a second pass
--- appending a second `-Xlog:disable` is harmless, but a second pass is also
--- how a list grows without bound across reloads. An argument already there
--- — including one the caller put there on purpose — is left alone.
---
---@param cmd string[] The launcher and its arguments; not modified.
---@return string[]
function M.apply(cmd)
  local out, present = {}, {}
  for _, arg in ipairs(cmd or {}) do
    out[#out + 1] = arg
    present[arg] = true
  end
  for _, arg in ipairs(M.args) do
    local flag = "--jvm-arg=" .. arg
    if not present[flag] then
      out[#out + 1] = flag
      present[flag] = true
    end
  end
  return out
end

return M
