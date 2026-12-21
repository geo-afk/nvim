--- What a trust decision needs to know about a certificate, read from its DER.
---
--- Not a full X.509 decoder: names, validity, BasicConstraints and KeyUsage,
--- the four things chain building looks at. Signatures are not checked here —
--- RSA and ECDSA are not something to hand-roll — and `der` is kept so the
--- boundary can hand the bytes to a library that does.
---
--- Names are compared as the raw DER of the Name, byte for byte. RFC 5280
--- asks for a normalised comparison; in practice CAs re-use the exact bytes
--- of a subject as the next certificate's issuer, which is what OpenSSL's
--- own fast path relies on too.
local bit = require("bit")
local der = require("ported.cacert.der")
local keyusage = require("ported.cacert.keyusage")
local sha256 = require("ported.cacert.sha256")

local M = {}

local OID = {
  basic_constraints = "2.5.29.19",
  key_usage = "2.5.29.15",
}

local ATTRIBUTES = {
  ["2.5.4.3"] = "CN", ["2.5.4.6"] = "C", ["2.5.4.7"] = "L", ["2.5.4.8"] = "ST", ["2.5.4.10"] = "O",
  ["2.5.4.11"] = "OU", ["2.5.4.5"] = "serialNumber", ["1.2.840.113549.1.9.1"] = "emailAddress",
  ["0.9.2342.19200300.100.1.25"] = "DC",
}

--- Abort with `message`; `M.parse` turns it back into a returned error.
local function must(value, message)
  if value == nil or value == false then error(message, 0) end
  return value
end

-- ---------------------------------------------------------------------------
-- Time
-- ---------------------------------------------------------------------------

--- Days since 1970-01-01 of a proleptic Gregorian date, with no time zone
--- in it: one calendar for the configuration (it was written five times).
local days_from_civil = require("ported.increment.civil").to_days

--- A UTCTime (YYMMDDHHMMSSZ, tag 0x17) or GeneralizedTime (YYYYMMDDHHMMSSZ,
--- tag 0x18) as epoch seconds. A two-digit year is 19YY from 50 and 20YY
--- below it (RFC 5280 §4.1.2.5).
--- @param tag integer
--- @param text string
--- @return integer|nil seconds, string|nil error
function M.parse_time(tag, text)
  local year, rest
  if tag == 0x17 then
    local yy
    yy, rest = text:match("^(%d%d)(%d+Z)$")
    if not yy then return nil, "malformed UTCTime" end
    year = tonumber(yy) >= 50 and 1900 + tonumber(yy) or 2000 + tonumber(yy)
  elseif tag == 0x18 then
    local yyyy
    yyyy, rest = text:match("^(%d%d%d%d)(%d+Z)$")
    if not yyyy then return nil, "malformed GeneralizedTime" end
    year = tonumber(yyyy)
  else
    return nil, "not a time"
  end
  local month, day, hour, minute, second = rest:match("^(%d%d)(%d%d)(%d%d)(%d%d)(%d%d)Z$")
  if not month then return nil, "malformed time" end
  -- Digits, matched above: tonumber cannot fail.
  return days_from_civil(year or 0, tonumber(month) or 0, tonumber(day) or 0) * 86400
    + tonumber(hour) * 3600 + tonumber(minute) * 60 + tonumber(second)
end

local function read_time(data, node)
  return must(M.parse_time(node.tag, der.content(data, node)))
end

-- ---------------------------------------------------------------------------
-- Names
-- ---------------------------------------------------------------------------

local function bmp_to_utf8(text)
  local out = {}
  for index = 1, #text - 1, 2 do
    out[#out + 1] = vim.fn.nr2char(text:byte(index) * 256 + text:byte(index + 1), true)
  end
  return table.concat(out)
end

--- "CN=Test Root, O=Acme, C=US": the attributes of a Name, most specific first.
local function display_name(data, name)
  local parts = {}
  for _, rdn in ipairs(must(der.children(data, name))) do
    for _, attribute in ipairs(must(der.children(data, rdn))) do
      local pair = must(der.children(data, attribute))
      if #pair >= 2 and pair[1].tag == 0x06 then
        local oid = der.oid(der.content(data, pair[1]))
        local value = der.content(data, pair[2])
        if pair[2].tag == 0x1e then value = bmp_to_utf8(value) end
        parts[#parts + 1] = (ATTRIBUTES[oid] or oid) .. "=" .. value
      end
    end
  end
  local reversed = {}
  for index = #parts, 1, -1 do reversed[#reversed + 1] = parts[index] end
  return table.concat(reversed, ", ")
end

-- ---------------------------------------------------------------------------
-- Extensions
-- ---------------------------------------------------------------------------

--- @return boolean ca, number path_len
local function read_basic_constraints(value)
  local seq = must(der.read(value, 1))
  local ca, path_len = false, math.huge
  for _, child in ipairs(must(der.children(value, seq))) do
    if child.tag == 0x01 then
      ca = der.content(value, child) ~= "\0"
    elseif child.tag == 0x02 then
      path_len = der.integer(der.content(value, child))
    end
  end
  return ca, ca and path_len or -1
end

local function read_key_usage(value)
  local node = must(der.read(value, 1))
  must(node.tag == 0x03, "KeyUsage is not a BIT STRING")
  return keyusage.from_bit_string(der.bit_string(der.content(value, node)))
end

local function read_extensions(data, wrapper, out)
  local list = must(der.children(data, wrapper))[1]
  must(list, "empty extensions")
  for _, extension in ipairs(must(der.children(data, list))) do
    local parts = must(der.children(data, extension))
    local oid = parts[1] and der.oid(der.content(data, parts[1]))
    local value = parts[#parts] and der.content(data, parts[#parts])
    if oid == OID.basic_constraints then
      out.ca, out.path_len = read_basic_constraints(value)
    elseif oid == OID.key_usage then
      out.key_usage = read_key_usage(value)
    end
  end
end

-- ---------------------------------------------------------------------------
-- The certificate
-- ---------------------------------------------------------------------------

local function parse_unchecked(data)
  local cert = must(der.read(data, 1))
  must(cert.tag == 0x30 and cert.next == #data + 1, "not a single DER SEQUENCE")
  local top = must(der.children(data, cert))
  must(#top == 3, "a certificate has three parts")

  local tbs = must(der.children(data, top[1]))
  local at = (tbs[1] and tbs[1].tag == 0xA0) and 2 or 1
  -- serial, signature algorithm, issuer, validity, subject, public key
  local issuer, validity, subject = tbs[at + 2], tbs[at + 3], tbs[at + 4]
  must(tbs[at + 5], "truncated TBSCertificate")
  must(issuer.tag == 0x30 and subject.tag == 0x30 and validity.tag == 0x30, "malformed names or validity")

  local window = must(der.children(data, validity))
  must(#window == 2, "validity needs two times")

  local out = {
    fingerprint = sha256.hex(data),
    subject_id = der.raw(data, subject),
    issuer_id = der.raw(data, issuer),
    subject = display_name(data, subject),
    issuer = display_name(data, issuer),
    not_before = read_time(data, window[1]),
    not_after = read_time(data, window[2]),
    ca = false,
    path_len = -1,
    key_usage = keyusage.ALL,
    der = data,
  }
  for index = at + 6, #tbs do
    if tbs[index].tag == 0xA3 then read_extensions(data, tbs[index], out) end
  end
  return out
end

--- @param data string  DER
--- @return table|nil cert, string|nil error
function M.parse(data)
  local ok, result = pcall(parse_unchecked, data)
  if ok then return result end
  return nil, "not an X.509 certificate: " .. tostring(result)
end

--- Inclusive at both ends, like the rest of the world.
function M.valid_at(cert, time) return time >= cert.not_before and time <= cert.not_after end

function M.self_issued(cert) return cert.subject_id == cert.issuer_id end

--- A CA, and one whose key may sign certificates.
function M.can_sign_certs(cert)
  return cert.ca and bit.band(cert.key_usage, keyusage.KEY_CERT_SIGN) ~= 0
end

return M
