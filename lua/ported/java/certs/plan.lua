--- How a project's trust store is built: as data, so it can be read and
--- tested before anything runs.
---
--- `-Djavax.net.ssl.trustStore` *replaces* the JDK's roots rather than adding
--- to them, so a store holding only the project's certificate would break
--- every download from Maven Central. The store is therefore a copy of the
--- JDK's `cacerts` with the project's certificates imported into it.
---
--- It is content-addressed: its name carries a digest of the JDK's store and
--- of the entries, so a new JDK or a changed list is simply a different file,
--- built from scratch. Nothing is ever imported into an existing store, which
--- is what makes keytool's "alias already exists" impossible, and the JDK's
--- own `cacerts` is only ever read.
---
--- The build writes to a temporary name and renames at the end, so a reader
--- never sees a half-built store under the real one.
local M = {}

M.PASSWORD = "changeit"
M.SUFFIX = ".truststore"

--- @param dir string
--- @param key string  java.workspace.key of the project
function M.prefix(dir, key) return ("%s/%s-"):format(dir, key) end

--- @param source_id string  identity of the JDK store: path, size, mtime
--- @param entries table[]
function M.digest(source_id, entries)
  local parts = { "v1", source_id }
  for _, entry in ipairs(entries) do parts[#parts + 1] = entry.fingerprint .. ":" .. entry.alias end
  return vim.fn.sha256(table.concat(parts, "\n"))
end

--- @param opts { keytool: string?, source: string?, source_id: string, entries: table[], dir: string, key: string, nonce: string }
--- @return { digest: string, path: string, steps: table[], cleanup: string[] }|nil plan
--- @return string|nil error  a sentence
function M.build(opts)
  if #opts.entries == 0 then return nil, "this project trusts no certificates of its own" end
  if not opts.keytool then return nil, "keytool was not found (it comes with every JDK; is one on PATH or in JAVA_HOME?)" end
  if not opts.source then return nil, "the JDK's cacerts was not found, so there are no public roots to start from" end
  -- JAVA_TOOL_OPTIONS is split at whitespace by the JVM.
  if opts.dir:find("%s") then
    return nil, ("the trust store directory has a space in it, which JAVA_TOOL_OPTIONS cannot carry: %s (set vim.g.java_certs_dir)")
      :format(opts.dir)
  end

  local digest = M.digest(opts.source_id, opts.entries)
  local path = M.prefix(opts.dir, opts.key) .. digest:sub(1, 12) .. M.SUFFIX
  local tmp = ("%s.%s.tmp"):format(path, opts.nonce)
  local steps = { { op = "copy", from = opts.source, to = tmp } }
  local cleanup = { tmp }
  for _, entry in ipairs(opts.entries) do
    local pem = ("%s.%s.pem"):format(tmp, entry.alias)
    cleanup[#cleanup + 1] = pem
    steps[#steps + 1] = { op = "write", path = pem, text = entry.pem }
    steps[#steps + 1] = {
      op = "run",
      argv = { opts.keytool, "-importcert", "-noprompt", "-alias", entry.alias, "-file", pem,
        "-keystore", tmp, "-storepass", M.PASSWORD },
    }
  end
  steps[#steps + 1] = { op = "rename", from = tmp, to = path }
  for index = 2, #cleanup do steps[#steps + 1] = { op = "remove", path = cleanup[index] } end
  return { digest = digest, path = path, steps = steps, cleanup = cleanup }
end

return M
