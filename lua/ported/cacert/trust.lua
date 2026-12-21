--- The issuance graph of a set of CA certificates, and chain validation on it.
---
--- Trust is a matrix computation. `issued[i][j]` is set when certificate i can
--- sign certificate j — the names match, and i is a CA whose key may sign
--- certificates. That is a `utils.digraph` like a Makefile's targets or a
--- binary's functions: nodes numbered, rows kept as bitsets, so folding one
--- row into another is a `bor` per thirty-two certificates. Its closure says
--- who can transitively vouch for whom; the union of the anchors' rows of the
--- closure is everything that chains to a root. That is built once, and after
--- it every question — trusted? how deep? what sits under this root? — is a
--- bit test or a walk over a row.
---
--- Pure. A store is a value: `with` and `without` build another, and nothing
--- here reads a file, a clock or a signature. The one effectful step of
--- `validate` — "did this key sign that certificate?" — is passed in.
local bitset = require("ported.utils.bitset")
local digraph = require("ported.utils.digraph")
local x509 = require("ported.cacert.x509")

local M = {}

local function build(certs)
  local size = #certs
  local index, names, by_subject = {}, {}, {}
  for position, cert in ipairs(certs) do
    index[cert.fingerprint] = position
    names[position] = cert.fingerprint
    local same = by_subject[cert.subject_id]
    if not same then
      same = {}
      by_subject[cert.subject_id] = same
    end
    same[#same + 1] = position
  end

  local rows = {}
  for position = 1, size do rows[position] = bitset.new(size) end
  for to, cert in ipairs(certs) do
    for _, from in ipairs(by_subject[cert.issuer_id] or {}) do
      if from ~= to and x509.can_sign_certs(certs[from]) then bitset.set(rows[from], to) end
    end
  end

  local graph = { size = size, names = names, index = index, rows = rows }

  local anchors = bitset.new(size)
  for position, cert in ipairs(certs) do
    if cert.ca and x509.self_issued(cert) then bitset.set(anchors, position) end
  end

  -- One traversal from every anchor at once, not a transitive closure.
  --
  -- The question is "what do the anchors reach", and the closure answers a
  -- bigger one — what *everything* reaches — at O(n³/32) and n bitsets of n
  -- bits. On four thousand certificates that was 46 ms and 2 MB where this
  -- is under one; on twenty thousand it is minutes. `make.graph` was changed
  -- for the same reason and the measurement is in the CHANGELOG; this is the
  -- same mistake in the other place that made it.
  --
  -- The anchors are unioned in because `reachable_from` is not reflexive: a
  -- root is trusted by being a root, not by reaching itself.
  local trusted = bitset.copy(anchors)
  local anchor_list = {}
  for anchor in bitset.each(anchors) do anchor_list[#anchor_list + 1] = anchor end
  if #anchor_list > 0 then bitset.union(trusted, digraph.reachable_from(graph, anchor_list)) end

  return {
    certs = certs, index = index, by_subject = by_subject,
    graph = graph, anchors = anchors, trusted = trusted,
  }
end

--- A store of `certs`. The first of any repeated fingerprint wins; order is kept.
--- @param certs table[]  parsed certificates (see cacert.x509)
--- @return table
function M.new(certs)
  local seen, unique = {}, {}
  for _, cert in ipairs(certs) do
    if not seen[cert.fingerprint] then
      seen[cert.fingerprint] = true
      unique[#unique + 1] = cert
    end
  end
  return build(unique)
end

function M.with(store, cert)
  local certs = vim.list_extend({}, store.certs)
  certs[#certs + 1] = cert
  return M.new(certs)
end

function M.without(store, fingerprint)
  local kept = {}
  for _, cert in ipairs(store.certs) do
    if cert.fingerprint ~= fingerprint then kept[#kept + 1] = cert end
  end
  return M.new(kept)
end

function M.size(store) return #store.certs end

--- The issuance graph, in the shape `utils.digraph` takes.
function M.graph(store) return store.graph end

local function fingerprints(store, set, skip)
  local out = {}
  for position in bitset.each(set) do
    if position ~= skip then out[#out + 1] = store.certs[position].fingerprint end
  end
  return out
end

function M.anchors(store) return fingerprints(store, store.anchors) end

function M.is_anchor(store, fingerprint)
  local position = store.index[fingerprint]
  return position ~= nil and bitset.test(store.anchors, position)
end

function M.is_trusted(store, fingerprint)
  local position = store.index[fingerprint]
  return position ~= nil and bitset.test(store.trusted, position)
end

--- Everything this certificate can transitively issue, in store order.
---
--- Walked when asked rather than read out of a closure kept for the life of
--- the store: one traversal is O(n + e), and the closure that could answer it
--- by lookup costs O(n³/32) to build and n² bits to hold whether anybody asks
--- or not. A store is built once per bundle and this is asked of one
--- certificate at a time.
function M.descendants(store, fingerprint)
  local position = store.index[fingerprint]
  if not position then return {} end
  return fingerprints(store, digraph.reachable_from(store.graph, { position }), position)
end

--- Every certificate that can transitively issue this one, in store order.
---
--- The same walk with the edges reversed, which is what a column of the
--- closure was: who reaches *here* rather than what is reached from here.
function M.ancestors(store, fingerprint)
  local position = store.index[fingerprint]
  if not position then return {} end
  local reversed = digraph.transpose(store.graph)
  return fingerprints(store, digraph.reachable_from(reversed, { position }), position)
end

--- Issuing hops from the nearest anchor — 0 for an anchor — or -1 when the
--- certificate is unknown or does not chain to one.
---
--- A breadth-first search done as set algebra: the next frontier is the union
--- of the frontier's rows, less what has been seen.
function M.depth(store, fingerprint)
  local target = store.index[fingerprint]
  if not target or not bitset.test(store.trusted, target) then return -1 end

  local size = #store.certs
  local seen, frontier = bitset.copy(store.anchors), bitset.copy(store.anchors)
  local level = 0
  while true do
    if bitset.test(frontier, target) then return level end

    local reached = bitset.new(size)
    for position in bitset.each(frontier) do bitset.union(reached, store.graph.rows[position]) end
    local fresh = bitset.new(size)
    for position in bitset.each(reached) do
      if not bitset.test(seen, position) then
        bitset.set(fresh, position)
        bitset.set(seen, position)
      end
    end
    if bitset.count(fresh) == 0 then return -1 end
    frontier = fresh
    level = level + 1
  end
end

-- ---------------------------------------------------------------------------
-- Validation
-- ---------------------------------------------------------------------------

local function fail(kind, detail) return nil, { kind = kind, detail = detail } end

--- CA certificates between the leaf and `chain[last]`: indices 2..last.
local function cas_below(chain, last)
  local count = 0
  for position = 2, last do
    if chain[position].ca then count = count + 1 end
  end
  return count
end

--- Validate a leaf-first chain at `now`.
---
--- Checks, in order: every certificate's dates; then each link — the issuer's
--- name, that it is a CA allowed to sign certificates, that it has not been
--- told how many CAs may follow it and been exceeded, and the signature; then
--- that the top of the chain is, or is signed by, an anchor in the store.
--- @param store table
--- @param chain table[]  leaf first
--- @param now number  epoch seconds
--- @param verify fun(child: table, issuer: table): boolean  did issuer's key sign child?
--- @return string|nil anchor  the fingerprint of the anchor that vouches for the chain
--- @return table|nil error  { kind, detail }
function M.validate(store, chain, now, verify)
  if #chain == 0 then return fail("empty_chain", "no certificates supplied") end

  for _, cert in ipairs(chain) do
    if now < cert.not_before then return fail("not_yet_valid", cert.subject) end
    if now > cert.not_after then return fail("expired", cert.subject) end
  end

  for position = 1, #chain - 1 do
    local child, issuer = chain[position], chain[position + 1]
    if child.issuer_id ~= issuer.subject_id then
      return fail("broken_link", ("%s is issued by %s, not %s"):format(child.subject, child.issuer, issuer.subject))
    end
    if not x509.can_sign_certs(issuer) then return fail("not_a_ca", issuer.subject) end
    if cas_below(chain, position) > issuer.path_len then return fail("path_length", issuer.subject) end
    if not verify(child, issuer) then return fail("bad_signature", child.subject) end
  end

  local top = chain[#chain]
  if M.is_anchor(store, top.fingerprint) then return top.fingerprint end

  local tried = false
  for _, position in ipairs(store.by_subject[top.issuer_id] or {}) do
    local anchor = store.certs[position]
    if bitset.test(store.anchors, position) and x509.can_sign_certs(anchor) and x509.valid_at(anchor, now) then
      if cas_below(chain, #chain) > anchor.path_len then return fail("path_length", anchor.subject) end
      tried = true
      if verify(top, anchor) then return anchor.fingerprint end
    end
  end
  if tried then return fail("bad_signature", top.subject) end
  return fail("untrusted_root", top.issuer)
end

return M
