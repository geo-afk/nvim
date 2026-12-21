--- What the trust store looks like: picker items, a certificate's detail
--- panel, a verdict on a chain. Canvas rows measured in cells and carrying
--- highlight groups, like every other panel in this configuration.
---
--- Pure. The window and the picker are cacert/init.lua's.
local canvas = require("ported.ui.canvas")
local plural = require("ported.ui.format").plural
local glyphs = require("ported.ui.glyphs")
local keyusage = require("ported.cacert.keyusage")
local text = require("ported.ui.text")
local trust = require("ported.cacert.trust")

local M = {}

local LABEL = 13

--- "0a1b2c" -> "0A:1B:2C", the way openssl prints a fingerprint.
function M.colon(hex)
  return (hex:upper():gsub("(%x%x)", "%1:"):gsub(":$", ""))
end

--- Epoch seconds as an ISO date, in UTC.
function M.date(epoch) return os.date("!%Y-%m-%d", epoch) end

--- One sentence per way validation can fail.
local EXPLANATIONS = {
  empty_chain = "The chain has no certificates in it.",
  not_yet_valid = "A certificate in the chain is not valid yet.",
  expired = "A certificate in the chain has expired.",
  broken_link = "A certificate was not issued by the next one in the chain.",
  not_a_ca = "A certificate issues others but is not allowed to.",
  path_length = "A CA has more CA certificates below it than its path length allows.",
  bad_signature = "A signature does not verify against its issuer's key.",
  untrusted_root = "The chain ends at a root that is not in the trust store.",
}

function M.explain(kind) return EXPLANATIONS[kind] or ("Validation failed: " .. tostring(kind):gsub("_", " ")) end

local function expired(cert, now) return cert.not_after < now end

--- "144 certificates · 144 anchors · 2 expired"
function M.summary(store, now)
  local gone = 0
  for _, cert in ipairs(store.certs) do
    if expired(cert, now) then gone = gone + 1 end
  end
  local parts = {
    plural(#store.certs, "certificate"),
    plural(#trust.anchors(store), "anchor"),
  }
  if gone > 0 then parts[#parts + 1] = ("%d expired"):format(gone) end
  return table.concat(parts, " · ")
end

--- Picker items, sorted by subject.
function M.items(store, now)
  local items = {}
  for _, cert in ipairs(store.certs) do
    local depth = trust.depth(store, cert.fingerprint)
    local parts = { cert.fingerprint:sub(1, 16), depth >= 0 and ("depth %d"):format(depth) or "untrusted" }
    parts[#parts + 1] = (expired(cert, now) and "expired " or "expires ") .. M.date(cert.not_after)
    items[#items + 1] = {
      label = cert.subject ~= "" and cert.subject or "(no subject)",
      detail = table.concat(parts, " · "),
      detail_group = expired(cert, now) and "UiWarning" or nil,
      cert = cert,
    }
  end
  table.sort(items, function(left, right)
    local a, b = left.label:lower(), right.label:lower()
    if a ~= b then return a < b end
    return left.cert.fingerprint < right.cert.fingerprint
  end)
  return items
end

local function field(rows, label, value, group)
  rows[#rows + 1] = canvas.row({
    { "  " },
    { text.pad_right(label, LABEL), "UiMuted" },
    { value, group or "UiText" },
  })
end

local function role(cert)
  if not cert.ca then return "end entity" end
  if cert.path_len == math.huge then return "CA · no path limit" end
  return ("CA · pathlen %d"):format(cert.path_len)
end

--- Everything a trust decision used, about one certificate.
function M.detail_rows(store, cert, now, width)
  local rows = {}
  field(rows, "subject", cert.subject, "UiTitle")
  field(rows, "issuer", cert.issuer)
  rows[#rows + 1] = canvas.blank()

  local colon = M.colon(cert.fingerprint)
  for line = 0, 3 do
    field(rows, line == 0 and "SHA-256" or "", colon:sub(line * 24 + 1, line * 24 + 23), "UiAccent")
  end
  rows[#rows + 1] = canvas.blank()

  local state = now < cert.not_before and "  not yet valid" or expired(cert, now) and "  expired" or ""
  field(rows, "valid", ("%s → %s%s"):format(M.date(cert.not_before), M.date(cert.not_after), state),
    state ~= "" and "UiWarning" or nil)
  field(rows, "role", role(cert))
  local usage = cert.key_usage == keyusage.ALL and "unrestricted" or table.concat(keyusage.names(cert.key_usage), ", ")
  field(rows, "key usage", usage)
  rows[#rows + 1] = canvas.blank()

  local depth = trust.depth(store, cert.fingerprint)
  if depth < 0 then
    field(rows, "trust", "untrusted — no chain to an anchor", "UiError")
  elseif trust.is_anchor(store, cert.fingerprint) then
    local count = #trust.descendants(store, cert.fingerprint)
    field(rows, "trust", ("anchor · depth 0 · vouches for %d"):format(count), "UiSuccess")
  else
    field(rows, "trust", ("trusted · depth %d · %d above it"):format(depth, #trust.ancestors(store, cert.fingerprint)),
      "UiSuccess")
  end

  local fitted = {}
  for index, row in ipairs(rows) do fitted[index] = canvas.fit(row, width) end
  return fitted
end

--- A verdict on a chain: each certificate, then trusted or not and why.
--- @param anchor string|nil  the fingerprint that vouched for the chain
--- @param err table|nil  { kind, detail }
function M.verdict_rows(store, chain, anchor, err, now)
  local marks = glyphs.set("mark")
  local rows = {}
  local good = anchor ~= nil
  rows[#rows + 1] = canvas.row({
    { good and (" " .. marks.check .. " trusted") or (" " .. marks.cross .. " not trusted"),
      good and "UiSuccess" or "UiError" },
  })
  rows[#rows + 1] = canvas.blank()

  for position, cert in ipairs(chain) do
    local bad = err and err.detail == cert.subject
    rows[#rows + 1] = canvas.row({
      { "  " },
      { (bad and marks.cross or good and marks.check or marks.dot) .. " ",
        bad and "UiError" or good and "UiSuccess" or "UiMuted" },
      { ("%d  "):format(position), "UiMuted" },
      { cert.subject, "UiText" },
      { "  " .. M.date(cert.not_after), expired(cert, now) and "UiWarning" or "UiMuted" },
    })
  end

  if anchor then
    local position = store.index[anchor]
    local root = position and store.certs[position]
    rows[#rows + 1] = canvas.row({
      { "  " },
      { marks.check .. " ", "UiSuccess" },
      -- The anchor was `⚓`, which every terminal that can draw it draws two
      -- cells wide — in a row whose other marks are one, so the subject
      -- beside it started a column over from the subjects above it.
      { marks.anchor .. " ", "UiAccent" },
      { root and root.subject or "?", "UiText" },
      { "  " .. anchor:sub(1, 16), "UiMuted" },
    })
  else
    rows[#rows + 1] = canvas.blank()
    -- No anchor means validation failed, and a failure normally carries its
    -- reason — but the reason is the caller's to pass, and `explain` has a
    -- sentence for one that did not arrive. Which is the better of the two
    -- answers available: a panel that says "validation failed" without
    -- saying why, or a panel that raises while drawing the bad news.
    rows[#rows + 1] = canvas.row({ { "  " .. M.explain(err and err.kind), "UiError" } })
    if err and err.detail and err.detail ~= "" then
      rows[#rows + 1] = canvas.row({ { "  at " .. err.detail, "UiMuted" } })
    end
  end
  return rows
end

return M
