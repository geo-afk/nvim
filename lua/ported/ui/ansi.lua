-- ANSI escape stripper, SGR span parser, segment splitter, and highlight ensurer
-- for `runner.parse`, `runner.report`, `runner`, and `java.spring_dashboard`.
local text = require("ported.ui.text")

local M = {}

local BASE_COLORS = {
  [30] = { hex = "#414868", cterm = 0 },
  [31] = { hex = "#f7768e", cterm = 1 },
  [32] = { hex = "#9ece6a", cterm = 2 },
  [33] = { hex = "#e0af68", cterm = 3 },
  [34] = { hex = "#7aa2f7", cterm = 4 },
  [35] = { hex = "#bb9af7", cterm = 5 },
  [36] = { hex = "#7dcfff", cterm = 6 },
  [37] = { hex = "#c0caf5", cterm = 7 },
  [90] = { hex = "#565f89", cterm = 8 },
  [91] = { hex = "#ff7a93", cterm = 9 },
  [92] = { hex = "#b9f27c", cterm = 10 },
  [93] = { hex = "#ff9e64", cterm = 11 },
  [94] = { hex = "#7da6ff", cterm = 12 },
  [95] = { hex = "#bb9af7", cterm = 13 },
  [96] = { hex = "#0db9d7", cterm = 14 },
  [97] = { hex = "#ffffff", cterm = 15 },
}

local specs = {}
local defined = {}
local autocmd_registered = false

local function register_colorscheme_reset()
  if autocmd_registered then
    return
  end
  if not (vim and vim.api and vim.api.nvim_create_autocmd and vim.api.nvim_create_augroup) then
    return
  end
  autocmd_registered = true
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("PortedUiAnsi", { clear = true }),
    desc = "Re-apply ANSI highlight groups after colorscheme changes",
    callback = function()
      defined = {}
    end,
  })
end

local function xterm256(n)
  if n < 0 or n > 255 then
    return nil
  end
  if n < 8 then
    local base = BASE_COLORS[30 + n]
    return { hex = base.hex, cterm = n, id = "c" .. n }
  end
  if n < 16 then
    local base = BASE_COLORS[90 + (n - 8)]
    return { hex = base.hex, cterm = n, id = "c" .. n }
  end
  if n < 232 then
    local idx = n - 16
    local r = math.floor(idx / 36)
    local g = math.floor(idx / 6) % 6
    local b = idx % 6
    local function ch(v)
      return v == 0 and 0 or (55 + v * 40)
    end
    local hex = string.format("#%02x%02x%02x", ch(r), ch(g), ch(b))
    return { hex = hex, cterm = n, id = "c" .. n }
  end
  local v = 8 + (n - 232) * 10
  local hex = string.format("#%02x%02x%02x", v, v, v)
  return { hex = hex, cterm = n, id = "c" .. n }
end

local function rgb_color(r, g, b)
  if not (r and g and b) then
    return nil
  end
  r = math.max(0, math.min(255, r))
  g = math.max(0, math.min(255, g))
  b = math.max(0, math.min(255, b))
  local id = string.format("%02x%02x%02x", r, g, b)
  return { hex = "#" .. id, id = id }
end

local function reset_state(state)
  state.fg = nil
  state.bg = nil
  state.bold = false
  state.faint = false
  state.italic = false
  state.underline = false
  state.reverse = false
end

local function group_for(state)
  if not (state.fg or state.bg or state.bold or state.faint or state.italic or state.underline or state.reverse) then
    return nil
  end
  if state.faint and not (state.fg or state.bg or state.bold or state.italic or state.underline or state.reverse) then
    return "UiFaint"
  end
  local parts = { "UiAnsi" }
  if state.fg then
    parts[#parts + 1] = "f" .. state.fg.id
  end
  if state.bg then
    parts[#parts + 1] = "b" .. state.bg.id
  end
  local flags = (state.bold and "B" or "")
    .. (state.faint and "D" or "")
    .. (state.italic and "I" or "")
    .. (state.underline and "U" or "")
    .. (state.reverse and "R" or "")
  if flags ~= "" then
    parts[#parts + 1] = flags
  end
  local name = table.concat(parts, "_")
  if not specs[name] then
    specs[name] = {
      fg = state.fg and state.fg.hex or nil,
      ctermfg = state.fg and state.fg.cterm or nil,
      bg = state.bg and state.bg.hex or nil,
      ctermbg = state.bg and state.bg.cterm or nil,
      bold = state.bold or nil,
      italic = state.italic or nil,
      underline = state.underline or nil,
      reverse = state.reverse or nil,
      faint = state.faint or nil,
    }
  end
  return name
end

local function apply_sgr(state, seq)
  if seq == "" then
    reset_state(state)
    return nil
  end

  local codes = {}
  local has_colon = seq:find(":", 1, true) ~= nil
  for token in (seq .. ";"):gmatch("([^;]*);") do
    if has_colon and token:find(":", 1, true) then
      local sub = {}
      for part in (token .. ":"):gmatch("([^:]*):") do
        sub[#sub + 1] = tonumber(part)
      end
      local head = sub[1]
      if (head == 38 or head == 48) and sub[2] == 5 and sub[3] then
        local color = xterm256(sub[3])
        if head == 38 then state.fg = color else state.bg = color end
      elseif (head == 38 or head == 48) and sub[2] == 2 then
        -- ITU form may carry a colorspace slot: `38:2::R:G:B` or `38:2:R:G:B`.
        local r, g, b
        if #sub >= 6 then
          r, g, b = sub[4], sub[5], sub[6]
        else
          r, g, b = sub[3], sub[4], sub[5]
        end
        local color = rgb_color(r, g, b)
        if head == 38 then state.fg = color else state.bg = color end
      elseif head then
        codes[#codes + 1] = head
      end
    else
      codes[#codes + 1] = tonumber(token) or 0
    end
  end

  local i = 1
  while i <= #codes do
    local code = codes[i]
    if code == 0 then
      reset_state(state)
    elseif code == 1 then
      state.bold = true
    elseif code == 2 then
      state.faint = true
    elseif code == 3 then
      state.italic = true
    elseif code == 4 then
      state.underline = true
    elseif code == 7 then
      state.reverse = true
    elseif code == 22 then
      state.bold = false
      state.faint = false
    elseif code == 23 then
      state.italic = false
    elseif code == 24 then
      state.underline = false
    elseif code == 27 then
      state.reverse = false
    elseif code == 39 then
      state.fg = nil
    elseif code == 49 then
      state.bg = nil
    elseif BASE_COLORS[code] then
      local base = BASE_COLORS[code]
      state.fg = { hex = base.hex, cterm = base.cterm, id = "c" .. base.cterm }
    elseif (code >= 40 and code <= 47) or (code >= 100 and code <= 107) then
      local base = BASE_COLORS[code - 10]
      if base then
        state.bg = { hex = base.hex, cterm = base.cterm, id = "c" .. base.cterm }
      end
    elseif code == 38 or code == 48 then
      local mode = codes[i + 1]
      local color
      if mode == 5 and codes[i + 2] then
        color = xterm256(codes[i + 2])
        i = i + 2
      elseif mode == 2 and codes[i + 4] then
        color = rgb_color(codes[i + 2], codes[i + 3], codes[i + 4])
        i = i + 4
      end
      if color then
        if code == 38 then state.fg = color else state.bg = color end
      end
    end
    i = i + 1
  end

  return group_for(state)
end

local function char_length(byte)
  if byte >= 0xF0 then return 4 end
  if byte >= 0xE0 then return 3 end
  if byte >= 0xC0 then return 2 end
  return 1
end

local function push_span(spans, start_col, stop_col, group)
  if not group or stop_col <= start_col then
    return
  end
  local last = spans[#spans]
  if last and last.stop == start_col and last.group == group then
    last.stop = stop_col
  else
    spans[#spans + 1] = { start = start_col, stop = stop_col, group = group }
  end
end

local function ensure_group(group)
  local spec = specs[group]
  if not spec or defined[group] then
    return
  end
  register_colorscheme_reset()
  defined[group] = true
  local hl = {
    fg = spec.fg,
    ctermfg = spec.ctermfg,
    bg = spec.bg,
    ctermbg = spec.ctermbg,
    bold = spec.bold,
    italic = spec.italic,
    underline = spec.underline,
    reverse = spec.reverse,
  }
  if spec.faint and not hl.fg then
    local ok, faint_hl = pcall(vim.api.nvim_get_hl, 0, { name = "UiFaint", link = false })
    if ok and type(faint_hl) == "table" and faint_hl.fg then
      hl.fg = faint_hl.fg
    end
  end
  pcall(vim.api.nvim_set_hl, 0, group, hl)
end

--- Strip ANSI escape sequences and resolve carriage-return and backspace rewrites.
--- @param line string|nil
--- @return string
function M.strip(line)
  return text.strip_ansi(line)
end

--- Clean one line and extract its SGR colour spans.
--- @param line string|nil
--- @return { text: string, spans: { start: integer, stop: integer, group: string }[] }
function M.spans(line)
  local s = line == nil and "" or tostring(line)
  if not s:find("[\27\r\b]") then
    return { text = s, spans = {} }
  end

  local has_backspace = s:find("\b", 1, true) ~= nil
  local out, spans, col = {}, {}, 0
  local cells, cursor = {}, 1
  local state = {}
  reset_state(state)
  local cur_hl = nil
  local pending_cr = false

  local function flush_cr()
    if not pending_cr then
      return
    end
    pending_cr = false
    if has_backspace then
      cells, cursor = {}, 1
    else
      out, spans, col = {}, {}, 0
    end
  end

  local pos, len = 1, #s
  while pos <= len do
    local next_ctrl = s:find("[\27\r\b]", pos)
    local plain_end = next_ctrl and (next_ctrl - 1) or len
    if plain_end >= pos then
      flush_cr()
      local chunk = s:sub(pos, plain_end)
      if has_backspace then
        local idx, clen = 1, #chunk
        while idx <= clen do
          local last = math.min(clen, idx + char_length(chunk:byte(idx)) - 1)
          cells[cursor] = { chunk:sub(idx, last), cur_hl }
          cursor = cursor + 1
          idx = last + 1
        end
      else
        out[#out + 1] = chunk
        push_span(spans, col, col + #chunk, cur_hl)
        col = col + #chunk
      end
      pos = plain_end + 1
    end

    if pos > len then
      break
    end

    local byte = s:byte(pos)
    if byte == 13 then
      pending_cr = true
      pos = pos + 1
    elseif byte == 8 then
      if not pending_cr and has_backspace and cursor > 1 then
        cursor = cursor - 1
      end
      pos = pos + 1
    elseif byte == 27 then
      local next_byte = s:byte(pos + 1)
      if next_byte == 91 then -- '[' CSI
        local _, e2, seq, final = s:find("^%[([%d;:?]*)([A-Za-z])", pos + 1)
        if e2 then
          if final == "m" then
            cur_hl = apply_sgr(state, seq)
          end
          pos = e2 + 1
        else
          pos = pos + 2
        end
      elseif next_byte == 93 then -- ']' OSC
        local st = s:find("\27\\", pos + 2, true)
        local bel = s:find("\7", pos + 2, true)
        if st and (not bel or st < bel) then
          pos = st + 2
        elseif bel then
          pos = bel + 1
        else
          pos = len + 1
        end
      elseif next_byte and (next_byte == 40 or next_byte == 41) then -- '(' or ')' charset
        pos = math.min(len + 1, pos + 3)
      elseif next_byte and (next_byte == 61 or next_byte == 62 or next_byte == 60) then -- '=', '>', '<'
        pos = pos + 2
      else
        pos = pos + 1
      end
    end
  end

  if has_backspace then
    local text_parts = {}
    local byte_pos = 0
    for i = 1, #cells do
      local cell = cells[i]
      local ch = cell[1]
      text_parts[i] = ch
      push_span(spans, byte_pos, byte_pos + #ch, cell[2])
      byte_pos = byte_pos + #ch
    end
    return { text = table.concat(text_parts), spans = spans }
  end

  return { text = table.concat(out), spans = spans }
end

--- Split `line_text` into `{ piece, group }` segments using `spans` and a
--- fallback `default_group` for unstyled ranges.
--- @param line_text string|nil
--- @param spans { start: integer, stop: integer, group: string }[]|nil
--- @param default_group string|nil
--- @return { [1]: string, [2]: string|nil }[]
function M.segments(line_text, spans, default_group)
  local str = line_text == nil and "" or tostring(line_text)
  if not spans or #spans == 0 then
    return { { str, default_group } }
  end

  local out = {}
  local cursor = 0
  local len = #str
  for _, span in ipairs(spans) do
    local s = math.max(cursor, span.start or 0)
    local e = math.min(len, span.stop or len)
    if s > cursor then
      out[#out + 1] = { str:sub(cursor + 1, s), default_group }
    end
    if e > s then
      out[#out + 1] = { str:sub(s + 1, e), span.group or default_group }
    end
    cursor = math.max(cursor, e)
  end
  if cursor < len then
    out[#out + 1] = { str:sub(cursor + 1), default_group }
  end
  if #out == 0 then
    out[1] = { str, default_group }
  end
  return out
end

--- Backward-compatible alias returning `clean, spans`.
--- @param raw string|nil
--- @return string clean
--- @return table[] spans
function M.parse(raw)
  local marked = M.spans(raw)
  return marked.text, marked.spans
end

--- Ensure highlight groups referenced in canvas `rows` are defined in Neovim.
--- @param rows table[]
--- @return table[] rows
function M.ensure(rows)
  if type(rows) ~= "table" then
    return rows
  end
  if not (vim and vim.api and vim.api.nvim_set_hl) then
    return rows
  end
  for _, row in ipairs(rows) do
    if type(row) == "table" then
      for _, segment in ipairs(row) do
        local group = type(segment) == "table" and segment[2]
        if type(group) == "string" then
          ensure_group(group)
        end
      end
    end
  end
  return rows
end

return M
