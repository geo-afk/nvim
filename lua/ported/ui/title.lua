--- A panel's title: ` name · detail · detail `.
---
--- Every float in this configuration says what it is in its top border, and
--- they used to say it seven ways — `" Tasks "`, `"Log: warn+"`,
--- `" a.out — 40 strings "`, `" 120 lines → 8 patterns "`. One shape reads
--- as one interface: the name in lowercase, then whatever qualifies it, each
--- part after a middle dot, padded so the border does not touch the words.
--- Empty parts are skipped, so a caller can pass an optional detail as is.
return function(name, ...)
  local parts = { tostring(name):lower() }
  for i = 1, select("#", ...) do
    local detail = select(i, ...)
    if detail ~= nil and tostring(detail) ~= "" then parts[#parts + 1] = tostring(detail) end
  end
  return " " .. table.concat(parts, " · ") .. " "
end
