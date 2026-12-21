--- kv/codec.lua
--- Keys and envelopes: what a `kv` value is called, and what it is stored
--- as. Pure.
---
--- A key is `nvim:v1:<namespace>:<first 16 hex of sha256(key)>`.
---   • `v1` is the format of the envelope. Changing the format changes the
---     prefix, so old entries are abandoned rather than misread.
---   • Hashing keeps whatever the caller keys by — a path with spaces, `%`,
---     a newline — out of the protocol and out of file names. Sixteen hex
---     digits are 64 bits: a collision among a few thousand keys is about
---     one in 10^12.
---
--- An envelope is the JSON `{"e": <expires, epoch seconds>, "v": <value>}`.
--- The expiry travels with the value, so every tier — this editor's memory,
--- the disk, Redis — agrees on when it stops being good, whatever that tier
--- does about garbage.
local M = {}

M.VERSION = "v1"

--- @param namespace string  letters, digits, `_`, `-`
--- @param key string        anything
--- @param digest fun(s: string): string  hex sha256
--- @return string
function M.key(namespace, key, digest)
  if type(namespace) ~= "string" or not namespace:find("^[%w_%-]+$") then
    error("kv: a namespace is a plain word, not " .. vim.inspect(namespace))
  end
  return ("nvim:%s:%s:%s"):format(M.VERSION, namespace, digest(key):sub(1, 16))
end

--- The bytes to store, or nil for a value JSON cannot hold.
--- @param value any  not nil
--- @param expires number  epoch seconds
--- @return string|nil
function M.wrap(value, expires)
  if value == nil then return nil end
  local ok, payload = pcall(vim.json.encode, { e = expires, v = value })
  return ok and payload or nil
end

local DECODE_OPTIONS = { luanil = { object = true, array = true } }

--- The value in `payload`, as of `now`.
---
--- `state` says why there is no value: `expired` is an honest miss;
--- `corrupt` is bytes that should not be there and are worth deleting.
--- @param payload string
--- @param now number
--- `expires` comes back with a hit, so a copy can be kept for exactly as
--- long as the original is good.
--- @return any value, "hit"|"expired"|"corrupt" state, number|nil expires
function M.unwrap(payload, now)
  local ok, envelope = pcall(vim.json.decode, payload, DECODE_OPTIONS)
  if not ok or type(envelope) ~= "table" or type(envelope.e) ~= "number" or envelope.v == nil then
    return nil, "corrupt"
  end
  if now >= envelope.e then return nil, "expired" end
  return envelope.v, "hit", envelope.e
end

return M
