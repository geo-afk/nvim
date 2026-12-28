-- =============================================================================
--  lua/custom/java_hover_view.lua  ·  How Java documentation is laid out
--
--  The order is IntelliJ's quick documentation: where it belongs, the
--  declaration, the description, a table of sections (Params, Returns, ...),
--  and where it comes from, greyed. Keys are on the border, not in the text.
--
--  The text is laid out here, not by a Markdown filetype: paragraphs are filled
--  to the width of the window, and what is copied from it has no markup.
-- =============================================================================

local M = {}

local NS = vim.api.nvim_create_namespace("custom.java_hover.view")
local TEXT_WIDTH = 88

for group, link in pairs({
  JavaHoverMuted = "Comment",
  JavaHoverLabel = "Keyword",
  JavaHoverHeading = "Title",
  JavaHoverCode = "@type",
  JavaHoverLink = "@markup.link",
  JavaHoverRule = "FloatBorder",
  JavaHoverKey = "Special",
}) do
  vim.api.nvim_set_hl(0, group, { link = link, default = true })
end
vim.api.nvim_set_hl(0, "JavaHoverStrong", { bold = true, default = true })
vim.api.nvim_set_hl(0, "JavaHoverEmphasis", { italic = true, default = true })

local width_of = vim.fn.strdisplaywidth

-- ── Inline markup ─────────────────────────────────────────────────────────────

---@alias JavaHoverSpan { [1]: string, [2]: string|nil }  text, highlight group

--- Markdown inside a line, as pieces of text with a highlight.
---@param text string
---@return JavaHoverSpan[]
function M.inline(text)
  local out = {} ---@type JavaHoverSpan[]
  local plain = {}
  local function flush()
    if #plain > 0 then
      out[#out + 1] = { table.concat(plain) }
      plain = {}
    end
  end
  local function piece(content, group)
    flush()
    out[#out + 1] = { content, group }
  end

  local at = 1
  while at <= #text do
    local rest = text:sub(at)
    local escaped = rest:match("^\\(%p)")
    local ticks, code = rest:match("^(`+)(.-)`")
    local label, target = rest:match("^(%b[])(%b())")
    local strong = rest:match("^%*%*(%S.-)%*%*")
    local emphasis = rest:match("^%*(%S.-)%*") or rest:match("^_(%S.-)_%f[^%w_]")
    if escaped then
      plain[#plain + 1] = escaped
      at = at + 2
    elseif ticks and #ticks == 1 and code ~= "" then
      piece(code, "JavaHoverCode")
      at = at + #code + 2
    elseif label then
      local inner = vim.trim(label:sub(2, -2))
      local shown = {}
      for _, span in ipairs(M.inline(inner)) do
        shown[#shown + 1] = span[1]
      end
      -- Only an address that can be opened is a link: the others point into the
      -- files of the documentation, or to jdtls itself (jdt://).
      local group = target:match("^%(https?://") and "JavaHoverLink"
        or (target:match("^%(%a+://") and "JavaHoverCode" or nil)
      if group then
        piece(table.concat(shown), group)
      else
        plain[#plain + 1] = table.concat(shown)
      end
      at = at + #label + #target
    elseif strong then
      piece(strong:gsub("`", ""):gsub("\\(%p)", "%1"), "JavaHoverStrong")
      at = at + #strong + 4
    elseif emphasis and (at == 1 or text:sub(at - 1, at - 1):match("[%s%p]")) then
      piece(emphasis:gsub("`", ""):gsub("\\(%p)", "%1"), "JavaHoverEmphasis")
      at = at + #emphasis + 2
    else
      local char = rest:match("^[%z\1-\127\194-\244][\128-\191]*") or rest:sub(1, 1)
      plain[#plain + 1] = char
      at = at + #char
    end
  end
  flush()
  return out
end

--- Fill `spans` into lines of `width`: each a list of spans.
---@param spans JavaHoverSpan[]
---@param width integer
---@return JavaHoverSpan[][]
function M.fill(spans, width)
  -- Words, each of one or more spans: `Foo`, is one word.
  local words, word = {}, nil
  for _, span in ipairs(spans) do
    local at = 1
    while at <= #span[1] do
      local space = span[1]:match("^%s+", at)
      if space then
        word = nil
        at = at + #space
      else
        local part = span[1]:match("^%S+", at)
        if not word then
          word = { width = 0 }
          words[#words + 1] = word
        end
        word[#word + 1] = { part, span[2] }
        word.width = word.width + width_of(part)
        at = at + #part
      end
    end
  end

  local lines, line, used = {}, {}, 0
  for _, w in ipairs(words) do
    if used > 0 and used + 1 + w.width > width then
      lines[#lines + 1] = line
      line, used = {}, 0
    end
    if used > 0 then
      -- The space belongs to what is on both of its sides, so a link or a
      -- phrase in italics is not cut up.
      local before, after = line[#line][2], w[1][2]
      line[#line + 1] = { " ", before == after and before or nil }
      used = used + 1
    end
    vim.list_extend(line, w)
    used = used + w.width
  end
  if used > 0 then
    lines[#lines + 1] = line
  end
  return lines
end

-- ── Reading jdtls's Markdown ──────────────────────────────────────────────────

local LABELS = {
  ["Parameters"] = "Params",
  ["Type Parameters"] = "Type params",
  ["See Also"] = "See also",
  ["Impl Note"] = "Impl note",
  ["Implementation Note"] = "Impl note",
  ["Impl Spec"] = "Impl spec",
  ["Implementation Requirements"] = "Impl spec",
  ["API Note"] = "API note",
  ["@jls"] = "JLS",
  ["@jvms"] = "JVMS",
  ["@spec"] = "Spec",
}

-- What is a list of names reads better on one line.
local JOINED = { ["See also"] = " · ", ["Author"] = ", ", ["Since"] = ", ", ["Version"] = ", " }

-- What somebody looks for comes first, whatever order it was written in.
local ORDER = {
  ["Deprecated"] = 1,
  ["Type params"] = 2,
  ["Params"] = 3,
  ["Returns"] = 4,
  ["Throws"] = 5,
  ["API note"] = 6,
  ["Impl spec"] = 7,
  ["Impl note"] = 8,
  ["See also"] = 10,
  ["Since"] = 11,
  ["Version"] = 12,
  ["Author"] = 13,
}

local function dedent(lines)
  local indent
  for _, line in ipairs(lines) do
    if line:match("%S") then
      indent = math.min(indent or math.huge, #line:match("^%s*"))
    end
  end
  local out = {}
  for _, line in ipairs(lines) do
    out[#out + 1] = (line:sub((indent or 0) + 1):gsub("%s+$", ""))
  end
  while out[1] == "" do
    table.remove(out, 1)
  end
  while out[#out] == "" do
    table.remove(out)
  end
  return out
end

--- Blocks of a piece of Markdown: { kind, text | lines, depth }.
---@param lines string[]
---@return table[]
function M.blocks(lines)
  local out = {}
  local current -- the paragraph or list item that a line may go on with
  local index = 1

  local function code(content)
    content = dedent(content)
    if #content > 0 then
      out[#out + 1] = { kind = "code", lines = content }
    end
    current = nil
  end

  while index <= #lines do
    -- jdtls puts code examples into quotes.
    local line = lines[index]:gsub("^>%s?", "")
    local fence = line:match("^%s*(```+)")
    if fence then
      local content = {}
      index = index + 1
      while index <= #lines do
        local inside = lines[index]:gsub("^>%s?", "")
        if inside:match("^%s*```") then
          break
        end
        content[#content + 1] = inside
        index = index + 1
      end
      code(content)
    elseif line:match("^%s*$") then
      current = nil
    elseif not current and line:match("^%s%s%s%s+%S") then
      local content = {}
      while index <= #lines do
        local inside = lines[index]:gsub("^>%s?", "")
        if inside:match("%S") and not inside:match("^%s%s%s%s") then
          break
        end
        content[#content + 1] = inside
        index = index + 1
      end
      index = index - 1
      code(content)
    elseif line:match("^%s*[%-=][%-=][%-=]+%s*$") then
      -- The line under a heading; alone it is a rule, which nobody misses.
      if current and current.kind == "text" then
        current.kind = "heading"
      end
      current = nil
    elseif line:match("^#+%s") then
      out[#out + 1] = { kind = "heading", text = line:gsub("^#+%s*", "") }
      current = nil
    elseif line:match("^%s*[%*%-%+]%s+%S") or line:match("^%s*%d+%.%s+%S") then
      local indent, mark, text = line:match("^(%s*)(%S+)%s+(.*)$")
      current = { kind = "item", mark = mark:match("%d") and mark or "•", text = text, depth = math.floor(#indent / 2) }
      out[#out + 1] = current
    elseif current then
      current.text = current.text .. " " .. vim.trim(line)
    else
      current = { kind = "text", text = vim.trim(line) }
      out[#out + 1] = current
    end
    index = index + 1
  end

  -- A line that is all bold is a heading.
  for _, block in ipairs(out) do
    local title = block.kind == "text" and block.text:match("^%*%*([^%*]+)%*%*$")
    if title then
      block.kind, block.text = "heading", title
    end
  end
  return out
end

--- Take the sections (`* **Returns:**` and what is under it) out of the text.
---@param lines string[]
---@return string[] description, table[] sections  { label, items: string[][] }
function M.sections(lines)
  local description, sections, section, item = {}, {}, nil, nil
  local fenced = false
  for _, line in ipairs(lines) do
    if line:match("^[>%s]*```") then
      fenced = not fenced
    end
    local label = not fenced and line:match("^%* %*%*([^%*]+)%*%*%s*$")
    if label then
      label = label:gsub(":$", "")
      section = { label = LABELS[label] or label:gsub("^@", ""), items = {} }
      sections[#sections + 1] = section
      item = nil
    elseif not section then
      description[#description + 1] = line
    elseif line:match("^  %* ") and not fenced then
      item = { line:sub(5) }
      section.items[#section.items + 1] = item
    elseif line:match("^%S") and not fenced then
      section = nil -- the text goes on
      description[#description + 1] = line
    elseif item then
      item[#item + 1] = (line:gsub("^    ", "", 1))
    end
  end
  for at, s in ipairs(sections) do
    s.at = at
  end
  table.sort(sections, function(a, b)
    local x, y = ORDER[a.label] or 9, ORDER[b.label] or 9
    return x == y and a.at < b.at or x < y
  end)
  return description, sections
end

-- ── Java ──────────────────────────────────────────────────────────────────────

--- `java.io.Serializable` is Serializable in a declaration.
---@param text string
---@return string
function M.short_names(text)
  local count
  repeat
    text, count = text:gsub("%f[%w_%.]%l[%w_]*%.(%u)", "%1")
    if count == 0 then
      text, count = text:gsub("%f[%w_]%l[%w_]*%.(%u)", "%1")
    end
  until count == 0
  return text
end

--- Cut `text` at `separator` where no bracket is open.
---@param text string
---@param separator string  one character
---@return string[]
local function split_outside(text, separator)
  local out, depth, from = {}, 0, 1
  for at = 1, #text do
    local char = text:sub(at, at)
    if char:match("[%(<%[{]") then
      depth = depth + 1
    elseif char:match("[%)>%]}]") then
      depth = depth - 1
    elseif char == separator and depth == 0 then
      out[#out + 1] = text:sub(from, at - 1)
      from = at + 1
    end
  end
  out[#out + 1] = text:sub(from)
  return out
end

--- What jdtls says of a method, a field or a variable, taken apart:
--- `List<Long> java.util.stream.Stream.toList()` belongs to
--- java.util.stream.Stream and reads `List<Long> toList()`.
---@param signature string
---@return { text: string, owner: string|nil, name: string|nil, callable: boolean }
function M.signature(signature)
  signature = vim.trim((signature:gsub("%s+", " ")))
  local owner
  local variable, place = signature:match("^(.-) %- (.+)$")
  if variable then
    signature, owner = variable, place:gsub("%(.*$", "")
  end
  local open, depth = nil, 0
  for at = 1, #signature do
    local char = signature:sub(at, at)
    if char == "<" then
      depth = depth + 1
    elseif char == ">" then
      depth = depth - 1
    elseif char == "(" and depth == 0 then
      open = at
      break
    end
  end
  local value
  local head, tail = signature, ""
  if open then
    head, tail = signature:sub(1, open - 1), signature:sub(open)
  else
    head, value = signature:match("^(.-)( = .*)$")
    head, tail = head or signature, value or ""
  end
  local parts = split_outside(head, " ")
  local full = table.remove(parts)
  local segments = split_outside(full, ".")
  local name = table.remove(segments)
  if #segments > 0 and (open or #parts > 0) then
    owner = owner or (table.concat(segments, "."):gsub("<.*>", ""))
  elseif #segments > 0 then
    owner = table.concat(segments, ".")
  end
  parts[#parts + 1] = name
  return {
    text = M.short_names(table.concat(parts, " ") .. tail),
    owner = owner,
    name = name:match("^[%w_$]+"),
    callable = open ~= nil,
  }
end

--- A declaration over as many lines as it needs: its parameters one by one,
--- `extends`, `implements` and `throws` on lines of their own.
---@param text string
---@param width integer
---@return string[]
function M.declaration(text, width)
  text = M.short_names(vim.trim((text:gsub("%s+", " ")))):gsub("%(%s+", "("):gsub("%s+%)", ")")
  if width_of(text) <= width then
    return { text }
  end
  local lines = {}
  local rest = text
  local before, arguments, after = text:match("^([^%(]*)(%b())(.*)$")
  if before and not before:match("@[%w_.]+$") and #arguments > 2 then
    if width_of(before .. arguments) > width then
      lines[#lines + 1] = before .. "("
      local list = split_outside(arguments:sub(2, -2), ",")
      for at, argument in ipairs(list) do
        lines[#lines + 1] = "    " .. vim.trim(argument) .. (at < #list and "," or "")
      end
      rest = ")" .. after
    end
  end
  for _, word in ipairs({ "extends", "implements", "permits", "throws" }) do
    -- Not the `extends` of a type parameter: that one is inside < >.
    local at, from = nil, 1
    while true do
      local s = rest:find(" " .. word .. " ", from, true)
      if not s then
        break
      end
      local _, opened = rest:sub(1, s):gsub("<", "")
      local _, closed = rest:sub(1, s):gsub(">", "")
      if opened == closed then
        at = s
        break
      end
      from = s + 1
    end
    if at and width_of(rest) > width then
      lines[#lines + 1] = rest:sub(1, at - 1)
      rest = "    " .. rest:sub(at + 1)
    end
  end
  -- A long list of interfaces goes on below.
  while width_of(rest) > width do
    local cut
    for at = 1, #rest do
      if rest:sub(at, at + 1) == ", " and width_of(rest:sub(1, at)) <= width then
        cut = at
      end
    end
    if not cut then
      break
    end
    lines[#lines + 1] = rest:sub(1, cut)
    rest = "        " .. rest:sub(cut + 2)
  end
  lines[#lines + 1] = rest
  return lines
end

--- Highlights of Java code: { row, start_col, end_col, group }, from 0.
---@param lines string[]
---@param context "type"|"member"|"code"
---@return table[]
function M.highlight(lines, context)
  local wrap = ({
    type = { "", " {}" },
    member = { "class A {", ";}" },
    code = { "class A { void a() {", "}}" },
  })[context]
  local source = wrap[1] .. "\n" .. table.concat(lines, "\n") .. "\n" .. wrap[2]
  local out = {}
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, "java")
  local query = ok and vim.treesitter.query.get("java", "highlights")
  if not query then
    return out
  end
  local root = parser:parse()[1]:root()
  for id, node in query:iter_captures(root, source, 1, #lines + 1) do
    local name = query.captures[id]
    if name ~= "spell" and name:sub(1, 1) ~= "_" then
      local from, start_col, to, end_col = node:range()
      for row = math.max(from, 1), math.min(to, #lines) do
        out[#out + 1] = {
          row - 1,
          row == from and start_col or 0,
          row == to and end_col or #lines[row],
          "@" .. name .. ".java",
        }
      end
    end
  end
  return out
end

-- ── Layout ────────────────────────────────────────────────────────────────────

---@class JavaHoverDoc
---@field name string|nil
---@field kind string|nil              "interface", "method", ...
---@field owner string|nil             the package or the class it belongs to
---@field annotations string[]|nil
---@field declaration string|nil
---@field context "type"|"member"
---@field used_as string|nil           `List<Book>` where List<E> is declared
---@field body string[]                jdtls's Markdown
---@field members { label: string, list: { text: string, deprecated: boolean }[], total: integer }|nil
---@field source string|nil

--- Lines and highlights of a document.
---@param doc JavaHoverDoc
---@param width integer  of the text
---@return string[] lines, table[] marks  { row, start_col, end_col, group, priority }
function M.render(doc, width)
  local lines, marks, rules = {}, {}, {}

  local function add(spans, indent)
    local text = (" "):rep(1 + (indent or 0))
    for _, span in ipairs(spans) do
      if span[2] and span[1] ~= "" then
        marks[#marks + 1] = { #lines, #text, #text + #span[1], span[2] }
      end
      text = text .. span[1]
    end
    lines[#lines + 1] = (text:gsub("%s+$", ""))
  end
  local function blank()
    if #lines > 0 and lines[#lines] ~= "" and not rules[#lines] then
      lines[#lines + 1] = ""
    end
  end
  local function rule()
    if lines[#lines] == "" then
      table.remove(lines)
    end
    if #lines > 0 then
      lines[#lines + 1] = ""
      rules[#lines] = true
    end
  end
  local function java(code, context, indent)
    local first = #lines
    for _, line in ipairs(code) do
      add({ { line } }, indent)
    end
    local shift = 1 + (indent or 0)
    for _, mark in ipairs(M.highlight(code, context)) do
      marks[#marks + 1] = { first + mark[1], shift + mark[2], shift + mark[3], mark[4] }
    end
  end

  local function blocks(list, indent, room)
    for at, block in ipairs(list) do
      local before = list[at - 1]
      if before and not (block.kind == "item" and before.kind == "item") then
        blank()
      end
      if block.kind == "code" then
        java(block.lines, "code", indent + 2)
      elseif block.kind == "heading" then
        add({ { (block.text:gsub("[`%*]", "")), "JavaHoverHeading" } }, indent)
      elseif block.kind == "item" then
        local under = indent + block.depth * 2
        local mark = width_of(block.mark) + 1
        for row, spans in ipairs(M.fill(M.inline(block.text), room - block.depth * 2 - mark)) do
          if row == 1 then
            table.insert(spans, 1, { block.mark, "JavaHoverMuted" })
            table.insert(spans, 2, { " " })
            add(spans, under)
          else
            add(spans, under + mark)
          end
        end
      else
        for _, spans in ipairs(M.fill(M.inline(block.text), room)) do
          add(spans, indent)
        end
      end
    end
  end

  -- 1. Where it belongs, and the declaration.
  if doc.owner and doc.owner ~= "" then
    add({ { doc.owner, "JavaHoverMuted" } })
  end
  for _, annotation in ipairs(doc.annotations or {}) do
    java({ annotation }, "member")
  end
  if doc.declaration and doc.declaration ~= "" then
    java(M.declaration(doc.declaration, width), doc.context)
  end

  -- 2. The description.
  local description, sections = M.sections(doc.body or {})
  local text = M.blocks(description)
  if #text > 0 then
    rule()
    blocks(text, 0, width)
  end

  -- 3. The sections: a column of names, and what they say next to them.
  if doc.used_as then
    table.insert(sections, 1, { label = "Used as", items = { { "`" .. doc.used_as .. "`" } } })
  end
  local column = 0
  for _, section in ipairs(sections) do
    column = math.max(column, width_of(section.label))
  end
  if #sections > 0 then
    column = math.min(column, 14) + 2
    rule()
    local after_code = false
    for _, section in ipairs(sections) do
      if after_code then
        blank()
      end
      local row = #lines
      local items = section.items
      local separator = JOINED[section.label]
      if separator then
        local names = {}
        for _, item in ipairs(items) do
          names[#names + 1] = vim.trim(table.concat(item, " "))
        end
        items = { { table.concat(names, separator) } }
      end
      for _, item in ipairs(items) do
        local content = M.blocks(item)
        blocks(content, column, width - column)
        after_code = #content > 0 and content[#content].kind == "code"
      end
      -- The name goes into the room left free in its first line.
      if lines[row + 1] then
        local label = " " .. section.label
        local padded = label .. (" "):rep(column + 1 - width_of(label))
        local shift = #padded - (column + 1)
        lines[row + 1] = padded .. lines[row + 1]:sub(column + 2)
        for _, mark in ipairs(marks) do
          if mark[1] == row then
            mark[2], mark[3] = mark[2] + shift, mark[3] + shift
          end
        end
        marks[#marks + 1] = { row, 1, #label, "JavaHoverLabel" }
      end
    end
  end

  -- 4. What it has.
  if doc.members and #doc.members.list > 0 then
    rule()
    add({ { doc.members.label, "JavaHoverHeading" }, { "  " .. doc.members.total, "JavaHoverMuted" } })
    for _, member in ipairs(doc.members.list) do
      local shown = member.text
      if width_of(shown) > width - 2 then
        shown = vim.fn.strcharpart(shown, 0, width - 3) .. "…"
      end
      java({ shown }, doc.members.label == "Constants" and "code" or "member", 2)
      if member.deprecated then
        marks[#marks + 1] = { #lines - 1, 3, #lines[#lines], "DiagnosticDeprecated", 200 }
      end
    end
    if doc.members.total > #doc.members.list then
      add({ { ("… %d more"):format(doc.members.total - #doc.members.list), "JavaHoverMuted" } }, 2)
    end
  end

  -- 5. Where it comes from.
  if doc.source then
    rule()
    for _, spans in ipairs(M.fill({ { doc.source, "JavaHoverMuted" } }, width)) do
      add(spans)
    end
  end

  for row in pairs(rules) do
    marks[#marks + 1] = { row - 1, 0, -1, "JavaHoverRule" }
  end
  return lines, marks
end

-- ── Window ────────────────────────────────────────────────────────────────────

local ICONS = { annotation = "interface", record = "struct", constructor = "constructor" }

local function title_of(doc)
  local icon, group = "󰬷", "JavaHoverMuted"
  local ok, icons = pcall(require, "mini.icons")
  if ok and doc.kind then
    icon, group = icons.get("lsp", ICONS[doc.kind] or doc.kind)
  end
  local title = { { " " .. icon .. " ", group }, { doc.name or "Java", "FloatTitle" } }
  if doc.kind then
    title[#title + 1] = { " · " .. doc.kind, "JavaHoverMuted" }
  end
  title[#title + 1] = { " ", "FloatTitle" }
  return title
end

--- The keys, for the bottom border: as many as there is room for.
---@param room integer
---@param inside boolean  whether the cursor is in the window
---@param position string|nil  "35%"
function M.footer(room, inside, position)
  local keys = inside and { { "q", "close" }, { "gd", "definition" }, { "gri", "implementations" } }
    or { { "K", "enter" }, { "gd", "definition" }, { "gri", "implementations" } }
  local out, used = {}, position and width_of(position) + 3 or 0
  for _, key in ipairs(keys) do
    local size = width_of(key[1]) + width_of(key[2]) + 3 + (#out > 0 and 1 or 0)
    if used + size > room then
      break
    end
    if #out > 0 then
      out[#out + 1] = { "·", "JavaHoverMuted" }
    end
    out[#out + 1] = { " " .. key[1], "JavaHoverKey" }
    out[#out + 1] = { " " .. key[2] .. " ", "JavaHoverMuted" }
    used = used + size
  end
  if position and #out > 0 then
    out[#out + 1] = { "· " .. position .. " ", "JavaHoverMuted" }
  end
  return out
end

--- Show a document at the cursor.
---@param doc JavaHoverDoc
---@param opts { bufnr: integer, focus_id: string, on_close: fun()|nil }
---@return integer buffer, integer window
function M.open(doc, opts)
  local room = math.max(30, math.min(TEXT_WIDTH, vim.o.columns - 8))
  local lines, marks = M.render(doc, room)

  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, width_of(line))
  end
  width = math.max(math.min(width, room + 1) + 1, 44)
  local height = math.min(#lines, math.max(12, math.floor(vim.o.lines * 0.6)))

  local buffer = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  for _, mark in ipairs(marks) do
    if mark[4] == "JavaHoverRule" then
      vim.api.nvim_buf_set_extmark(buffer, NS, mark[1], 0, {
        virt_text = { { ("─"):rep(width), "JavaHoverRule" } },
        virt_text_pos = "overlay",
      })
    else
      pcall(vim.api.nvim_buf_set_extmark, buffer, NS, mark[1], mark[2], {
        end_col = math.min(mark[3], #lines[mark[1] + 1]),
        hl_group = mark[4],
        priority = mark[5],
      })
    end
  end
  vim.bo[buffer].modifiable = false
  vim.bo[buffer].bufhidden = "wipe"

  local source_window = vim.api.nvim_get_current_win()
  local shown = vim.b[opts.bufnr].lsp_floating_preview
  if shown and vim.api.nvim_win_is_valid(shown) then
    vim.api.nvim_win_close(shown, true)
  end
  local config = vim.lsp.util.make_floating_popup_options(width, height, { border = "rounded" })
  config.title, config.title_pos = title_of(doc), "left"
  config.footer, config.footer_pos = M.footer(width, false), "right"
  local window = vim.api.nvim_open_win(buffer, false, config)
  vim.wo[window].wrap = false
  vim.wo[window].foldenable = false
  vim.wo[window].cursorline = false
  vim.wo[window].scrolloff = 0
  vim.wo[window].winhighlight = "NormalFloat:NormalFloat,FloatFooter:FloatBorder"
  vim.w[window][opts.focus_id] = opts.bufnr
  vim.b[opts.bufnr].lsp_floating_preview = window

  local group = vim.api.nvim_create_augroup("java_hover_" .. window, { clear = true })
  local function close()
    pcall(vim.api.nvim_del_augroup_by_id, group)
    if vim.api.nvim_win_is_valid(window) then
      vim.api.nvim_win_close(window, true)
    end
    if opts.on_close then
      opts.on_close()
      opts.on_close = nil
    end
  end

  local function refresh()
    if not vim.api.nvim_win_is_valid(window) then
      return
    end
    local position
    local rows = vim.api.nvim_win_get_height(window)
    if #lines > rows then
      local top = vim.fn.line("w0", window)
      position = ("%d%%"):format(math.floor(100 * math.min(1, (top - 1) / (#lines - rows)) + 0.5))
    end
    local inside = vim.api.nvim_get_current_win() == window
    vim.api.nvim_win_set_config(window, { footer = M.footer(width, inside, position), footer_pos = "right" })
  end
  refresh()

  local function on(events, options)
    vim.api.nvim_create_autocmd(events, vim.tbl_extend("force", { group = group }, options))
  end
  on({ "CursorMoved", "CursorMovedI", "InsertCharPre" }, { buffer = opts.bufnr, callback = close })
  on("WinScrolled", { pattern = tostring(window), callback = refresh })
  on("WinClosed", { pattern = tostring(window), callback = vim.schedule_wrap(close) })
  on("WinEnter", {
    callback = function()
      local now = vim.api.nvim_get_current_win()
      if now == window or now == source_window then
        refresh()
      else
        vim.schedule(close)
      end
    end,
  })

  -- In the window the keys do what the border says, for the code under it.
  local function back(action)
    return function()
      close()
      if vim.api.nvim_win_is_valid(source_window) then
        vim.api.nvim_set_current_win(source_window)
        if action then
          action()
        end
      end
    end
  end
  for key, action in pairs({
    q = back(),
    ["<Esc>"] = back(),
    gd = back(vim.lsp.buf.definition),
    gri = back(vim.lsp.buf.implementation),
  }) do
    vim.keymap.set("n", key, action, { buffer = buffer, nowait = key ~= "gri", silent = true })
  end
  -- Half a page of text, whatever the global mapping does with the cursor.
  for _, key in ipairs({ "<C-d>", "<C-u>" }) do
    vim.keymap.set("n", key, key, { buffer = buffer, silent = true })
  end
  return buffer, window
end

return M
