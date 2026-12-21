--- Where certificates come from: bundle files in the cacert.pem layout, and
--- the system's own bundle.
---
--- A system bundle is real-world data, so one certificate this parser cannot
--- read costs that certificate and not the other hundred and forty: loading
--- keeps what parses and reports what did not.
local pem = require("ported.cacert.pem")
local uf = require("ported.utils.file")
local x509 = require("ported.cacert.x509")

local M = {}

--- Where operating systems keep their roots, most common first.
---
--- `$SSL_CERT_FILE` leads, and is the one entry that is not a guess:
--- OpenSSL, curl, Python and Go all read it, so a machine that has moved its
--- bundle — a Nix store path, a container, a corporate build with its own
--- roots — has already said where to. Honouring it is both the portable
--- answer and the correct one.
---
--- Windows keeps its roots in a certificate store rather than a PEM file, so
--- there is no system bundle to name. What is often there is the one Git for
--- Windows ships, which is the same `cacert.pem` layout this parser reads.
--- @return string[]
function M.default_paths()
  local paths = {}
  local function consider(path)
    if path and path ~= "" then paths[#paths + 1] = path end
  end

  consider(vim.env.SSL_CERT_FILE)
  consider("/etc/ssl/cert.pem") -- macOS, OpenBSD, Alpine
  consider("/etc/ssl/certs/ca-certificates.crt") -- Debian, Ubuntu, Arch
  consider("/etc/pki/tls/certs/ca-bundle.crt") -- Fedora, RHEL
  consider("/etc/ssl/ca-bundle.pem") -- openSUSE
  consider("/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem")
  consider("/usr/local/etc/ssl/cert.pem") -- FreeBSD's security/ca_root_nss
  consider("/opt/homebrew/etc/openssl@3/cert.pem") -- Homebrew, Apple silicon
  consider("/usr/local/etc/openssl@3/cert.pem") -- Homebrew, Intel

  -- Git for Windows, under whichever Program Files the install chose.
  for _, program_files in ipairs({ vim.env.ProgramFiles, vim.env["ProgramFiles(x86)"] }) do
    if program_files and program_files ~= "" then
      consider(vim.fs.joinpath(program_files, "Git", "mingw64", "ssl", "certs", "ca-bundle.crt"))
    end
  end

  return paths
end

--- The explicit choice if it exists, else the first candidate that does.
--- @param candidates string[]
--- @param exists fun(path: string): boolean
--- @param explicit? string
--- @return string|nil
function M.choose(candidates, exists, explicit)
  if explicit and explicit ~= "" and exists(explicit) then return explicit end
  for _, path in ipairs(candidates) do
    if exists(path) then return path end
  end
end

--- The bundle to use when none is named: `vim.g.cacert_bundle`, else the system's.
--- @return string|nil
function M.default()
  return M.choose(M.default_paths(), function(path) return vim.uv.fs_stat(path) ~= nil end, vim.g.cacert_bundle)
end

--- Read every certificate in a PEM file.
--- @param path string
--- @return table[]? certs
--- @return table[]|string skipped  { index, error } for each block that did not
---   parse; or the error, as one line, when certs is nil. Never nothing: every
---   path here answers one or the other.
function M.load(path)
  local body, err = uf.bytes(path)
  if not body then return nil, ("cannot read %s: %s"):format(path, err or "unknown error") end

  local ders, perr = pem.decode(body)
  if not ders then return nil, ("%s: %s"):format(path, perr) end

  local certs, skipped = {}, {}
  for index, der in ipairs(ders) do
    local cert, cerr = x509.parse(der)
    if cert then
      certs[#certs + 1] = cert
    else
      skipped[#skipped + 1] = { index = index, error = cerr }
    end
  end
  return certs, skipped
end

return M
