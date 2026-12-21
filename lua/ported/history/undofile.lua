--- Neovim's undo file, read only as far as the question "which text was it
--- written for?".
---
--- An undo file is used only while the file's text still hashes to what the
--- file's header holds. When another program changes a file nobody has
--- open, the next open says "File contents changed, cannot use undo info"
--- and the history is gone. `outside.bridge` finds the old text in file
--- history, which names each save by this hash (`M.hash`), and puts one step
--- on top instead; this module is the arithmetic both need. Pure.
---
--- The header (undo.c, `u_write_undo`): the magic, a two-byte version, the
--- SHA-256 of the text, then the line count as four big-endian bytes. The hash
--- is over every line followed by a NUL byte; an empty file is one empty line.
local M = {}

M.MAGIC = "Vim\159UnDo\229"
--- The one version 0.12 writes. Another one is not guessed at.
M.VERSION = 3
M.HEADER_BYTES = #M.MAGIC + 2 + 32 + 4

---@class UndoHeader
---@field version integer
---@field hash string  64 hex digits
---@field count integer  the lines of the text it was written for

local function hex(bytes)
  return (bytes:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

--- The header at the start of `bytes`, or nil and why.
--- @param bytes string|nil
--- @return UndoHeader|nil, string|nil
function M.header(bytes)
  if type(bytes) ~= "string" or #bytes < M.HEADER_BYTES then return nil, "too short to be an undo file" end
  if bytes:sub(1, #M.MAGIC) ~= M.MAGIC then return nil, "not an undo file" end
  local at = #M.MAGIC + 1
  local version = bytes:byte(at) * 256 + bytes:byte(at + 1)
  if version ~= M.VERSION then return nil, "undo file version " .. version end
  local hash = hex(bytes:sub(at + 2, at + 33))
  local b1, b2, b3, b4 = bytes:byte(at + 34, at + 37)
  return { version = version, hash = hash, count = ((b1 * 256 + b2) * 256 + b3) * 256 + b4 }
end

--- What `u_compute_hash` computes for a buffer holding `lines`.
--- @param lines string[]
--- @return string
function M.hash(lines)
  if #lines == 0 then lines = { "" } end
  return vim.fn.sha256(table.concat(lines, "\0") .. "\0")
end

--- The lines a buffer reading `text` holds, as Neovim's default 'fileformats'
--- and 'fileencodings' decide them for UTF-8: a BOM dropped, CRLF when every
--- line has one, the last newline not a line of its own. Nil for what a read
--- would convert (NUL bytes, text that is not UTF-8): a guess there would
--- only miss, and a miss costs nothing, so it is not attempted.
--- @param text string
--- @return string[]|nil
function M.lines(text)
  if type(text) ~= "string" or text:find("%z") then return nil end
  if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end
  if not M.utf8(text) then return nil end
  if text == "" then return { "" } end
  local lines = vim.split(text, "\n", { plain = true })
  if lines[#lines] == "" then lines[#lines] = nil end
  -- Only lines that end in a newline vote: a last line without one keeps
  -- what it has, as Neovim keeps it.
  local ended = text:sub(-1) == "\n" and #lines or #lines - 1
  local dos = ended > 0
  for index = 1, ended do
    if lines[index]:sub(-1) ~= "\r" then dos = false break end
  end
  if dos then
    for index = 1, ended do lines[index] = lines[index]:sub(1, -2) end
  end
  return lines
end

--- Whether `text` is well-formed UTF-8.
--- @param text string
--- @return boolean
function M.utf8(text)
  -- Most source is ASCII: one search says so without a loop.
  if not text:find("[\128-\255]") then return true end
  local at, size = 1, #text
  while at <= size do
    local c = text:byte(at)
    local more
    if c < 0x80 then more = 0
    elseif c >= 0xC2 and c <= 0xDF then more = 1
    elseif c >= 0xE0 and c <= 0xEF then more = 2
    elseif c >= 0xF0 and c <= 0xF4 then more = 3
    else return false end
    -- The second byte is narrower after E0, ED, F0 and F4: no overlong
    -- forms, no surrogates, nothing past U+10FFFF.
    local low, high = 0x80, 0xBF
    if c == 0xE0 then low = 0xA0 elseif c == 0xED then high = 0x9F
    elseif c == 0xF0 then low = 0x90 elseif c == 0xF4 then high = 0x8F end
    for next = at + 1, at + more do
      local d = text:byte(next)
      if not d or d < low or d > high then return false end
      low, high = 0x80, 0xBF
    end
    at = at + more + 1
  end
  return true
end

--- Whether `lines` are the text `header` was written for.
--- @param header UndoHeader
--- @param lines string[]
--- @return boolean
function M.matches(header, lines)
  return math.max(#lines, 1) == header.count and M.hash(lines) == header.hash
end

--- The first of `candidates` whose text the undo file was written for.
--- `candidates` yields texts; it is a function so a store is read only as far
--- as it has to be.
--- @param header UndoHeader
--- @param candidates fun(): string|nil
--- @param limit integer|nil  how many to read at most
--- @return string[]|nil lines
function M.pick(header, candidates, limit)
  limit = limit or math.huge
  local seen = {}
  local tried = 0
  for text in candidates do
    if tried >= limit then break end
    if not seen[text] then
      seen[text] = true
      tried = tried + 1
      local lines = M.lines(text)
      if lines and M.matches(header, lines) then return lines end
    end
  end
  return nil
end

--- The smallest set of line replacements turning `old` into `new`, last
--- first, so each can be applied without moving the ones still to come.
--- One undo step made of these puts the cursor on the change when undone,
--- where one whole-buffer replacement would put it on line one.
--- @param old string[]
--- @param new string[]
--- @return table[]  { start, finish, lines }: replace old[start+1 .. finish] (0-based, end-exclusive)
function M.edits(old, new)
  -- No lines is not one empty line: a buffer never has none, but the law
  -- holds for every list.
  local a = #old == 0 and "" or table.concat(old, "\n") .. "\n"
  local b = #new == 0 and "" or table.concat(new, "\n") .. "\n"
  local hunks = vim.text.diff(a, b, { result_type = "indices", algorithm = "histogram" }) --[[@as integer[][] ]]
  local out = {}
  for index = #hunks, 1, -1 do
    local start_a, count_a, start_b, count_b = unpack(hunks[index])
    -- A pure insertion is placed after start_a; a change starts at it.
    local from = count_a == 0 and start_a or start_a - 1
    out[#out + 1] = {
      start = from, finish = from + count_a,
      lines = vim.list_slice(new, start_b + (count_b == 0 and 1 or 0), start_b + count_b - 1),
    }
    if count_b == 0 then out[#out].lines = {} end
  end
  return out
end

--- `old` with `edits` applied: the oracle for `M.edits`.
--- @param old string[]
--- @param edits table[]
--- @return string[]
function M.apply(old, edits)
  local out = vim.deepcopy(old)
  for _, edit in ipairs(edits) do
    for _ = edit.start + 1, edit.finish do table.remove(out, edit.start + 1) end
    for offset, line in ipairs(edit.lines) do table.insert(out, edit.start + offset, line) end
  end
  return out
end

return M
