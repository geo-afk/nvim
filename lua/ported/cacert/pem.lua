--- PEM certificate bundles, as in curl's cacert.pem: anything outside a
--- BEGIN/END CERTIFICATE pair is commentary, and a bundle may carry hundreds.
---
--- Pure: text in, DER byte strings out, and an error as a value.
local M = {}

local BEGIN, END = "-----BEGIN CERTIFICATE-----", "-----END CERTIFICATE-----"

--- @param der string
--- @return string
function M.encode(der)
  local body = vim.base64.encode(der)
  local lines = { BEGIN }
  for start = 1, #body, 64 do lines[#lines + 1] = body:sub(start, start + 63) end
  lines[#lines + 1] = END
  return table.concat(lines, "\n") .. "\n"
end

--- Every certificate in `text`, in order, as raw DER.
--- @param text string
--- @return string[]|nil ders, string|nil error  an error names the certificate by position
function M.decode(text)
  local ders, body = {}, nil
  for raw in (text .. "\n"):gmatch("([^\n]*)\n") do
    local line = vim.trim(raw)
    if body == nil then
      if line == BEGIN then body = {} end
    elseif line == END then
      local ok, der = pcall(vim.base64.decode, table.concat(body))
      if not ok then return nil, ("invalid base64 in certificate #%d"):format(#ders + 1) end
      ders[#ders + 1] = der
      body = nil
    else
      body[#body + 1] = line
    end
  end
  if body ~= nil then return nil, "unterminated certificate block" end
  return ders
end

return M
