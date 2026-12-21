--- Which certificate of a chain a server sent is the one to trust.
---
--- Not the server's own: it renews every few months and the trust would
--- quietly lapse with it. The highest certificate the server sent is the CA
--- that signs the next one too — the root when it is included, else the top
--- intermediate. Servers send chains in any order, so "highest" is found by
--- issuer, not by position.
---
--- Pure: certificates as cacert.x509 parses them.
local M = {}

--- @param chain table[]
--- @return table|nil cert, string kind_or_error  "root" | "intermediate" | "leaf" | "self-signed"
function M.choose(chain)
  if #chain == 0 then return nil, "the server sent no certificates" end
  if #chain == 1 then
    local only = chain[1]
    return only, only.subject_id == only.issuer_id and (only.ca and "root" or "self-signed") or "leaf"
  end
  for _, cert in ipairs(chain) do
    if cert.subject_id == cert.issuer_id then return cert, "root" end
  end
  local subjects = {}
  for _, cert in ipairs(chain) do subjects[cert.subject_id] = true end
  local top
  for _, cert in ipairs(chain) do
    -- issued by something not in the chain: nothing above it was sent
    if not subjects[cert.issuer_id] and (not top or (cert.ca and not top.ca)) then top = cert end
  end
  top = top or chain[#chain]
  return top, top.ca and "intermediate" or "leaf"
end

return M
