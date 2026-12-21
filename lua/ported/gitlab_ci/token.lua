--- The GitLab token, kept in the system's own secret store.
---
--- macOS: the login keychain, through `security`. Linux and the BSDs: the
--- Secret Service (GNOME Keyring, KWallet), through `secret-tool`. Windows:
--- the Credential Manager, through PowerShell calling advapi32. One entry
--- per GitLab host, under the service `nvim-gitlab-ci`. `$GITLAB_TOKEN` is
--- the fallback when the store has none, for a machine with no store at all
--- (a container, CI).
---
--- The token is never an argument: every process on the machine can read
--- an argument list. `security -i` takes its command on stdin, `secret-tool
--- store` and the PowerShell script read the secret from stdin. What is
--- written into a command — the host, the token in `security -i`'s line — is
--- held to characters that cannot end a quote.
---
--- `plan` is pure; `get`, `store` and `forget` run it. A token read once is
--- kept in memory for the session, so a refresh every ten seconds does not
--- start a process to ask the keychain each time.
local M = {}
--- What a live edit of this file must not forget: lua/live/swap.lua.
M._keep = { "cache" }

M.SERVICE = "nvim-gitlab-ci"

--- @type table<string, { token: string, source: string }>
local cache = {}

--- What an account (a host, with its port) and a token may be made of.
local ACCOUNT = "^[%w%.%-:]+$"
local TOKEN = "^[%w%-%._~+/=]+$"

function M.valid(value) return type(value) == "string" and value:match(TOKEN) ~= nil end

--- `macos`, `linux` or `windows`, from `uname`'s sysname.
function M.system_of(sysname)
  if sysname == "Darwin" then return "macos" end
  if sysname == "Windows_NT" or (sysname or ""):find("^MINGW") then return "windows" end
  return "linux"
end

local function windows_script(op, target, account)
  local lines = {
    "$ErrorActionPreference = 'Stop'",
    "Add-Type -TypeDefinition @\"",
    "using System; using System.Runtime.InteropServices; using System.Text;",
    "using FILETIME = System.Runtime.InteropServices.ComTypes.FILETIME;",
    "public static class NvimCred {",
    "  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]",
    "  struct CREDENTIAL { public int Flags; public int Type; public string TargetName; public string Comment;",
    "    public FILETIME LastWritten; public int CredentialBlobSize; public IntPtr CredentialBlob; public int Persist;",
    "    public int AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName; }",
    "  [DllImport(\"advapi32.dll\", CharSet = CharSet.Unicode, SetLastError = true)]",
    "  static extern bool CredReadW(string target, int type, int flags, out IntPtr cred);",
    "  [DllImport(\"advapi32.dll\", CharSet = CharSet.Unicode, SetLastError = true)]",
    "  static extern bool CredWriteW(ref CREDENTIAL cred, int flags);",
    "  [DllImport(\"advapi32.dll\", CharSet = CharSet.Unicode, SetLastError = true)]",
    "  static extern bool CredDeleteW(string target, int type, int flags);",
    "  [DllImport(\"advapi32.dll\")] static extern void CredFree(IntPtr cred);",
    "  public static string Read(string t) { IntPtr p; if (!CredReadW(t, 1, 0, out p)) return null;",
    "    try { var c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));",
    "      return Marshal.PtrToStringUni(c.CredentialBlob, c.CredentialBlobSize / 2); } finally { CredFree(p); } }",
    "  public static bool Write(string t, string user, string secret) { var b = Encoding.Unicode.GetBytes(secret);",
    "    var c = new CREDENTIAL(); c.Type = 1; c.TargetName = t; c.UserName = user; c.Persist = 2;",
    "    c.CredentialBlobSize = b.Length; c.CredentialBlob = Marshal.AllocHGlobal(b.Length);",
    "    try { Marshal.Copy(b, 0, c.CredentialBlob, b.Length); return CredWriteW(ref c, 0); }",
    "    finally { Marshal.FreeHGlobal(c.CredentialBlob); } }",
    "  public static bool Delete(string t) { return CredDeleteW(t, 1, 0); }",
    "}",
    "\"@",
  }
  local target_q, account_q = "'" .. target .. "'", "'" .. account .. "'"
  if op == "read" then
    lines[#lines + 1] = ("$v = [NvimCred]::Read(%s); if ($v -eq $null) { exit 1 }; [Console]::Out.Write($v)")
      :format(target_q)
  elseif op == "write" then
    lines[#lines + 1] = ("$s = [Console]::In.ReadToEnd(); if (-not [NvimCred]::Write(%s, %s, $s)) { exit 1 }")
      :format(target_q, account_q)
  else
    lines[#lines + 1] = ("if (-not [NvimCred]::Delete(%s)) { exit 1 }"):format(target_q)
  end
  return table.concat(lines, "\n")
end

--- The command that reads, writes or deletes the token of `account` on
--- `system`: `{ argv, stdin }`, or nil and why not.
--- @param system "macos"|"linux"|"windows"
--- @param op "read"|"write"|"delete"
--- @param account string
--- @param secret string|nil  for "write"
--- @return { argv: string[], stdin: string|nil }|nil, string|nil
function M.plan(system, op, account, secret)
  if type(account) ~= "string" or not account:match(ACCOUNT) then
    return nil, "not a host name: " .. vim.inspect(account)
  end
  if op == "write" and not M.valid(secret) then
    return nil, "that does not look like a GitLab token (letters, digits and - _ . ~ + / = only)"
  end
  local service = M.SERVICE
  if system == "macos" then
    if op == "read" then
      return { argv = { "security", "find-generic-password", "-s", service, "-a", account, "-w" } }
    elseif op == "write" then
      return { argv = { "security", "-i" },
        stdin = ('add-generic-password -U -s "%s" -a "%s" -w "%s"\n'):format(service, account, secret) }
    end
    return { argv = { "security", "delete-generic-password", "-s", service, "-a", account } }
  elseif system == "windows" then
    local argv = { "powershell", "-NoProfile", "-NonInteractive", "-Command",
      windows_script(op, service .. ":" .. account, account) }
    return { argv = argv, stdin = op == "write" and secret or nil }
  end
  if op == "read" then
    return { argv = { "secret-tool", "lookup", "service", service, "account", account } }
  elseif op == "write" then
    return { argv = { "secret-tool", "store", "--label=GitLab token (" .. account .. ")",
      "service", service, "account", account }, stdin = secret }
  end
  return { argv = { "secret-tool", "clear", "service", service, "account", account } }
end

-- The boundary. Each is replaceable by a spec.
M._system = function(...) return vim.system(...) end
M._os = function() return M.system_of(vim.uv.os_uname().sysname) end
M._env = function() return vim.env.GITLAB_TOKEN end

--- Run `op`; `callback(result)` on the main loop, a result of code -1 when
--- the program is not there.
local function run(op, account, secret, callback)
  local plan, err = M.plan(M._os(), op, account, secret)
  if not plan then return vim.schedule(function() callback({ code = -1, stderr = err }) end) end
  local ok, spawn_err = pcall(M._system, plan.argv, { text = true, stdin = plan.stdin }, function(result)
    vim.schedule(function() callback(result) end)
  end)
  if not ok then
    vim.schedule(function()
      callback({ code = -1, stderr = ("%s is not installed (%s)"):format(plan.argv[1], tostring(spawn_err)) })
    end)
  end
end

--- The token for `account`, and where it came from (`"keychain"` or
--- `"GITLAB_TOKEN"`); nil when there is none. `callback` on the main loop.
--- @param account string
--- @param callback fun(token: string|nil, source: string|nil)
function M.get(account, callback)
  local held = cache[account]
  if held then return vim.schedule(function() callback(held.token, held.source) end) end
  run("read", account, nil, function(result)
    local found = result.code == 0 and vim.trim(result.stdout or "") or ""
    local source = "keychain"
    if found == "" then
      found, source = M._env() or "", "GITLAB_TOKEN"
    end
    if found == "" then return callback(nil, nil) end
    cache[account] = { token = found, source = source }
    callback(found, source)
  end)
end

--- Keep `secret` for `account` in the store. `callback(ok, error)`.
function M.store(account, secret, callback)
  run("write", account, secret, function(result)
    local ok = result.code == 0
    if ok then cache[account] = { token = secret, source = "keychain" } end
    callback(ok, not ok and vim.trim(result.stderr or "") or nil)
  end)
end

--- Delete `account`'s token from the store. `callback(ok, error)`.
function M.forget(account, callback)
  cache[account] = nil
  run("delete", account, nil, function(result)
    callback(result.code == 0, result.code ~= 0 and vim.trim(result.stderr or "") or nil)
  end)
end

--- Forget what was read, so the next `get` asks the store again: after a
--- 401, the token in memory is the one that was refused.
function M.clear_cache(account)
  if account then cache[account] = nil else cache = {} end
end

return M
