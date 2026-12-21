--- The one effectful step of chain validation: did this issuer's key sign
--- that certificate?
---
--- RSA and ECDSA verification are not something to hand-roll in Lua, so the
--- answer comes from the `openssl` on PATH — or `vim.g.cacert_openssl`. Only
--- the *signature* is delegated: names, dates, CA flags, path lengths and the
--- trust graph are decided in Lua (cacert.trust) and openssl is told to stay
--- out of them (`-partial_chain` makes the issuer a trust anchor whatever its
--- own issuer, `-no_check_time` leaves dates to us).
---
--- When there is no openssl the answer is "no", never "yes": a chain that
--- cannot be verified must not validate.
local pem = require("ported.cacert.pem")

local M = {}

local cache = {}

--- Path of the openssl to run, or nil.
--- @return string|nil
function M.executable()
  local exe = vim.fn.exepath(vim.g.cacert_openssl or "openssl")
  return exe ~= "" and exe or nil
end

function M.available() return M.executable() ~= nil end

--- Forget every answer, for a changed binary or a test.
function M.reset() cache = {} end

local function write(path, body)
  local file, err = io.open(path, "wb")
  if not file then return false, err end
  file:write(body)
  file:close()
  return true
end

--- Run openssl on the pair, in a throwaway directory removed afterwards.
local function run(exe, child, issuer)
  local base = vim.fn.tempname()
  local dir = vim.fn.fnamemodify(base, ":h") .. "/cacert-" .. vim.fn.fnamemodify(base, ":t")
  vim.fn.mkdir(dir, "p")
  local ok, verdict = pcall(function()
    assert(write(dir .. "/child.pem", pem.encode(child.der)))
    assert(write(dir .. "/issuer.pem", pem.encode(issuer.der)))
    local done = vim.system({
      exe, "verify", "-partial_chain", "-no_check_time",
      "-CAfile", dir .. "/issuer.pem", dir .. "/child.pem",
    }, { text = true }):wait(10000)
    -- Exit status alone is not trusted: older openssl printed the failure and
    -- still exited 0, so success is the exit code *and* the "OK" it prints.
    return done.code == 0 and (done.stdout or ""):match(": OK%s*$") ~= nil
  end)
  vim.fn.delete(dir, "rf")
  return ok and verdict == true
end

--- True when `issuer`'s public key signed `child`. Memoised per pair; the
--- absence of openssl is not memoised, so installing it takes effect at once.
--- @param child table  a parsed certificate with `der` and `fingerprint`
--- @param issuer table
--- @return boolean
function M.verify(child, issuer)
  local key = child.fingerprint .. issuer.fingerprint
  if cache[key] ~= nil then return cache[key] end
  local exe = M.executable()
  if not exe then return false end
  local result = run(exe, child, issuer)
  cache[key] = result
  return result
end

return M
