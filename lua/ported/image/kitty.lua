--- The kitty graphics protocol, as strings.
---
--- Every command is an APC: `ESC _ G <key=value,...> [; payload] ESC \`.
--- Three are used:
---   transmit  the PNG, base64, in chunks of at most 4096 bytes (`m=1` on all
---             but the last); stored by the terminal under an image id
---   place     a *virtual* placement (`U=1`) of `cols`×`rows` cells: nothing
---             is drawn until cells holding U+10EEEE placeholders that name
---             the image appear in the text (`image/placeholder.lua`)
---   delete    the image and its data (`d=I`), when no window shows it
--- `q=2` on each, so the terminal never answers: an answer would arrive as
--- typed input in whatever has focus.
---
--- Inside tmux a command is wrapped in a passthrough DCS, with every ESC in
--- it doubled; tmux must have `allow-passthrough on`.
---
--- Pure: `image/init.lua` hands the strings to `nvim_ui_send`.
local M = {}

M.CHUNK = 4096

local function apc(control, payload)
  if payload then return "\27_G" .. control .. ";" .. payload .. "\27\\" end
  return "\27_G" .. control .. "\27\\"
end

--- The commands that send `b64` (a base64 PNG) as image `id`.
--- @param id integer
--- @param b64 string
--- @return string[]
function M.transmit(id, b64)
  assert(type(b64) == "string" and #b64 > 0, "nothing to transmit")
  assert(#b64 % 4 == 0, "base64 payload length must be a multiple of 4")
  local out, total = {}, #b64
  for start = 1, total, M.CHUNK do
    local chunk = b64:sub(start, start + M.CHUNK - 1)
    local more = start + M.CHUNK <= total and 1 or 0
    if start == 1 then
      out[#out + 1] = apc(("a=t,f=100,t=d,i=%d,q=2,m=%d"):format(id, more), chunk)
    else
      out[#out + 1] = apc(("m=%d"):format(more), chunk)
    end
  end
  return out
end

--- A virtual placement of image `id` over `cols`×`rows` cells, as
--- placement `placement` (1 by default): a second `place` with the same one
--- replaces the first rather than adding one.
---
--- Several images on screen at once want a placement id each. The protocol
--- keys a placement by image *and* placement id, so `p=1` on every image is
--- valid — but Rio 0.5.32 drew only the image placed last when several
--- shared `p=1` (a PDF's pages: each page vanished as the next was placed),
--- and one image alone drew fine. Distinct ids cost a correct terminal
--- nothing.
--- @param placement? integer  1 to 2^32-1
function M.place(id, cols, rows, placement)
  return apc(("a=p,U=1,i=%d,p=%d,c=%d,r=%d,q=2"):format(id, placement or 1, cols, rows))
end

--- Delete image `id` and free its data.
function M.delete(id)
  return apc(("a=d,d=I,i=%d,q=2"):format(id))
end

--- `s` wrapped for tmux's passthrough.
--- @param s string
--- @return string
function M.tmux(s)
  return "\27Ptmux;" .. s:gsub("\27", "\27\27") .. "\27\\"
end

--- The inverse of `tmux`, or nil for anything it did not write.
function M.untmux(s)
  local inner = s:match("^\27Ptmux;(.*)\27\\$")
  if not inner then return nil end
  return (inner:gsub("\27\27", "\27"))
end

--- An APC command taken apart: `{ keys = { a = "t", ... }, payload = s|nil }`,
--- or nil for anything that is not one. The specs read what was sent with it.
function M.parse(s)
  local body = s:match("^\27_G(.-)\27\\$")
  if not body then return nil end
  local control, payload = body:match("^([^;]*);(.*)$")
  control = control or body
  local keys = {}
  for key, value in control:gmatch("(%a)=([^,]*)") do keys[key] = value end
  return { keys = keys, payload = payload }
end

return M
