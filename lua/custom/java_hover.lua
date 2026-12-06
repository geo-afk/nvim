-- =============================================================================
--  lua/custom/java_hover.lua  ·  Rich, clean Java LSP hover popup for jdtls
--
--  Enhances raw eclipse.jdt.ls textDocument/hover output by:
--    1. Decoding verbose jdt:// URIs into clean Maven/JDK/file metadata
--    2. Fetching class/interface source (via java/classFileContents or disk)
--       and summarizing declaration headers, annotations, supertypes, and
--       key methods using Treesitter's Java parser
--    3. Formatting Javadoc tags cleanly and stripping noisy jdt:// links
--    4. Rendering in a rounded, focusable floating window with concealcursor=nc
-- =============================================================================

local M = {}

local MAX_CACHE_ENTRIES = 80
local MAX_SUMMARY_MEMBERS = 12

local source_cache = {}
local source_cache_order = {}

local HTML_ENTITIES = {
  ["&lt;"] = "<",
  ["&gt;"] = ">",
  ["&amp;"] = "&",
  ["&quot;"] = '"',
  ["&apos;"] = "'",
  ["&#39;"] = "'",
  ["&nbsp;"] = " ",
}

local function cache_put(key, val)
  if source_cache[key] == nil then
    source_cache_order[#source_cache_order + 1] = key
    if #source_cache_order > MAX_CACHE_ENTRIES then
      local oldest = table.remove(source_cache_order, 1)
      source_cache[oldest] = nil
    end
  end
  source_cache[key] = val
end

local function url_decode(str)
  if not str then
    return nil
  end
  return (str:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function decode_entities(text)
  return (text:gsub("&[%w#]+;", function(ent)
    return HTML_ENTITIES[ent] or ent
  end))
end

local function trim_line(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function compact_ws(s)
  return trim_line((s:gsub("%s+", " ")))
end

---Parse an eclipse.jdt.ls `jdt://` URI into structured artifact and source fields.
---@param uri string
---@return table|nil info
function M.parse_jdt_uri(uri)
  if type(uri) ~= "string" or not vim.startswith(uri, "jdt://") then
    return nil
  end

  local line = tonumber(uri:match("#(%d+)$"))
  local base_uri = uri:gsub("#%d+$", "")

  -- Format: jdt://contents/<container>/<package-or-module>/<File.java>?=<project>/...
  local path_part, query_part = base_uri:match("^jdt://contents/([^?]+)%??(.*)$")
  local container, pkg_path, file_name
  if path_part then
    local segments = vim.split(path_part, "/", { plain = true })
    container = url_decode(segments[1])
    if #segments >= 3 then
      file_name = url_decode(segments[#segments])
      local pkg_segs = {}
      for i = 2, #segments - 1 do
        pkg_segs[#pkg_segs + 1] = url_decode(segments[i])
      end
      pkg_path = table.concat(pkg_segs, ".")
    elseif #segments == 2 then
      file_name = url_decode(segments[2])
    end
  end

  local decoded_query = url_decode(query_part or "") or ""
  local project = decoded_query:match("^=([^/]+)/")
  local group_id = decoded_query:match("/maven%.groupId=/([^=]+)=/")
  local artifact_id = decoded_query:match("/maven%.artifactId=/([^=]+)=/")
  local version = decoded_query:match("/maven%.version=/([^=]+)=/")
  local scope = decoded_query:match("/maven%.scope=/([^=]+)=/")

  local artifact = nil
  if group_id and artifact_id then
    artifact = group_id .. ":" .. artifact_id .. (version and (":" .. version) or "")
  end

  local class_name = file_name and file_name:gsub("%.java$", ""):gsub("%.class$", "") or nil
  local fqn = (pkg_path and pkg_path ~= "" and class_name) and (pkg_path .. "." .. class_name) or class_name

  return {
    uri = uri,
    base_uri = base_uri,
    line = line,
    container = container,
    package = pkg_path,
    file = file_name,
    class_name = class_name,
    fqn = fqn,
    project = project,
    group_id = group_id,
    artifact_id = artifact_id,
    version = version,
    scope = scope,
    artifact = artifact,
  }
end

---Extract the primary Java symbol name and kind hint from a jdtls hover signature.
---@param signature string
---@return string|nil symbol_name
---@return boolean is_callable
local function parse_hover_signature(signature)
  if not signature or signature == "" then
    return nil, false
  end
  local first_line = signature:match("^([^\r\n]+)") or signature
  -- Strip generic parameters and trailing annotations/extends for matching
  local stripped = first_line:gsub("<[^>]*>", "")
  if stripped:find("%(") then
    -- Method or constructor signature: e.g. `Optional<T> CrudRepository.findById(ID id)`
    local before_paren = stripped:match("^(.-)%(")
    local method_name = before_paren and before_paren:match("([%w_$]+)%s*$") or nil
    return method_name, true
  end

  -- Field or Type: `org.springframework.data.repository.CrudRepository<Book, Long>`
  local ident = stripped:match("([%w_$]+)%s*$")
  return ident, false
end

---Convert a Treesitter node's text cleanly.
---@param node TSNode|nil
---@param source string
---@return string
local function node_text(node, source)
  if not node then
    return ""
  end
  return vim.treesitter.get_node_text(node, source) or ""
end

local TYPE_DECL_KINDS = {
  class_declaration = "class",
  interface_declaration = "interface",
  enum_declaration = "enum",
  record_declaration = "record",
  annotation_type_declaration = "@interface",
}

local function find_target_type_node(root, source, target_name)
  local first_public = nil
  local first_any = nil

  local function walk(node)
    local ntype = node:type()
    if TYPE_DECL_KINDS[ntype] then
      local name_node = node:field("name")[1]
      local name = node_text(name_node, source)
      if not first_any then
        first_any = node
      end
      if target_name and name == target_name then
        return node
      end
      for child in node:iter_children() do
        if child:type() == "modifiers" and node_text(child, source):find("public", 1, true) then
          first_public = first_public or node
          break
        end
      end
    end

    for child in node:iter_children() do
      local found = walk(child)
      if found then
        return found
      end
    end
    return nil
  end

  return walk(root) or first_public or first_any
end

local function extract_header_before_body(node, source)
  local body = node:field("body")[1]
  local start_row, start_col = node:start()
  local end_row, end_col
  if body then
    end_row, end_col = body:start()
  else
    end_row, end_col = node:end_()
  end

  local lines = vim.split(source:gsub("\r\n", "\n"), "\n", { plain = true })
  local slice = {}
  for r = start_row + 1, end_row + 1 do
    local line = lines[r] or ""
    if r == start_row + 1 and start_col > 0 then
      line = line:sub(start_col + 1)
    end
    if r == end_row + 1 then
      local adj_end = (r == start_row + 1) and (end_col - start_col) or end_col
      line = line:sub(1, math.max(0, adj_end))
    end
    slice[#slice + 1] = trim_line(line)
  end

  local annotations = {}
  local decl_parts = {}
  for _, l in ipairs(slice) do
    if l ~= "" then
      if l:match("^@") and #decl_parts == 0 then
        annotations[#annotations + 1] = l
      else
        decl_parts[#decl_parts + 1] = l
      end
    end
  end

  local decl = compact_ws(table.concat(decl_parts, " "))
  return annotations, decl
end

local function extract_method_signature(node, source)
  local body = node:field("body")[1]
  local full = node_text(node, source)
  if body then
    local s_byte = select(3, node:start())
    local b_byte = select(3, body:start())
    if b_byte > s_byte then
      full = source:sub(s_byte + 1, b_byte)
    end
  end
  full = full:gsub(";%s*$", "")
  -- Strip inline annotations like @Nullable / @Override to keep member list readable
  local lines = {}
  for _, raw in ipairs(vim.split(full:gsub("\r\n", "\n"), "\n", { plain = true })) do
    local t = trim_line(raw)
    if t ~= "" and not t:match("^@[%w_$.]+%s*$") then
      lines[#lines + 1] = t
    end
  end
  return compact_ws(table.concat(lines, " "))
end

---Inspect Java source with Treesitter and summarize the target type and its members.
---@param source string
---@param target_name? string
---@return table|nil summary `{ kind, name, annotations, declaration, members, total_members }`
function M.summarize_java_source(source, target_name)
  if type(source) ~= "string" or source == "" then
    return nil
  end

  local ok_parser, parser = pcall(vim.treesitter.get_string_parser, source, "java")
  if not ok_parser or not parser then
    return nil
  end

  local trees = parser:parse()
  local root = trees and trees[1] and trees[1]:root()
  if not root then
    return nil
  end

  local type_node = find_target_type_node(root, source, target_name)
  if not type_node then
    return nil
  end

  local name = node_text(type_node:field("name")[1], source)
  local annotations, declaration = extract_header_before_body(type_node, source)
  local body = type_node:field("body")[1]

  local members = {}
  if body then
    for child in body:iter_children() do
      local ctype = child:type()
      if ctype == "method_declaration" or ctype == "constructor_declaration" then
        local sig = extract_method_signature(child, source)
        if sig ~= "" and not sig:match("^private%s+") then
          members[#members + 1] = sig
        end
      elseif ctype == "enum_constant" then
        local cname = node_text(child:field("name")[1], source)
        if cname ~= "" then
          members[#members + 1] = cname
        end
      end
    end
  end

  return {
    kind = TYPE_DECL_KINDS[type_node:type()],
    name = name,
    annotations = annotations,
    declaration = declaration,
    members = members,
    total_members = #members,
  }
end

---Parse and clean raw jdtls markdown into structured sections.
---@param raw_md string
---@return table parsed `{ signature?: string, body_lines: string[], jdt_info?: table, file_loc?: string }`
function M.parse_hover_markdown(raw_md)
  local normalized = raw_md:gsub("\r\n", "\n")
  local lines = vim.split(normalized, "\n", { plain = true })

  local signature = nil
  local jdt_info = nil
  local file_loc = nil
  local body_lines = {}

  local idx = 1
  -- Extract leading ```java ... ``` signature block if present
  if lines[1] and lines[1]:match("^```java") then
    local sig_lines = {}
    idx = 2
    while idx <= #lines and not lines[idx]:match("^```%s*$") do
      sig_lines[#sig_lines + 1] = lines[idx]
      idx = idx + 1
    end
    idx = idx + 1 -- skip closing ```
    signature = trim_line(table.concat(sig_lines, "\n"))
  end

  while idx <= #lines do
    local line = lines[idx]

    -- Extract and replace jdtls "Source: *[jar](jdt://...)*" or "Source: [jar](file://...)"
    local jdt_uri = line:match("(jdt://[^%s%)>]+)")
    if jdt_uri and line:match("^%s*Source:") then
      jdt_info = M.parse_jdt_uri(jdt_uri)
    elseif line:match("^%s*Source:") and line:match("%(file://") then
      local label = line:match("%[([^%]]+)%]")
      local furi = line:match("%((file://[^%s%)>]+)%)")
      if furi then
        local fname = vim.uri_to_fname(furi:gsub("#%d+$", ""))
        local line_no = furi:match("#(%d+)$")
        local rel = vim.fn.fnamemodify(fname, ":.")
        file_loc = (rel ~= "" and rel or label or fname) .. (line_no and (":" .. line_no) or "")
      end
    else
      -- Replace inline jdt:// and file:// markdown links with readable code chips
      line = line:gsub("%[([^%]]+)%]%(jdt://[^%)]+%)", "`%1`")
      line = line:gsub("%[([^%]]+)%]%(file://[^%)]+%)", "`%1`")
      line = decode_entities(line)
      body_lines[#body_lines + 1] = line
    end

    idx = idx + 1
  end

  -- Trim leading/trailing blank lines from body
  while #body_lines > 0 and trim_line(body_lines[1]) == "" do
    table.remove(body_lines, 1)
  end
  while #body_lines > 0 and trim_line(body_lines[#body_lines]) == "" do
    table.remove(body_lines)
  end

  return {
    signature = signature,
    body_lines = body_lines,
    jdt_info = jdt_info,
    file_loc = file_loc,
  }
end

---Render enriched markdown lines from parsed jdtls hover + optional Treesitter summary.
---@param parsed table
---@param summary? table
---@return string[] lines
function M.format_enriched_hover(parsed, summary)
  local out = {}

  local function add_blank()
    if #out > 0 and out[#out] ~= "" then
      out[#out + 1] = ""
    end
  end

  -- 1. Header / Declaration
  out[#out + 1] = "```java"
  if summary and summary.declaration and summary.declaration ~= "" then
    for _, ann in ipairs(summary.annotations or {}) do
      out[#out + 1] = ann
    end
    out[#out + 1] = summary.declaration
    if parsed.signature and not parsed.signature:find(summary.name, 1, true) then
      out[#out + 1] = "// " .. parsed.signature:gsub("\n", " ")
    end
  elseif parsed.signature and parsed.signature ~= "" then
    for _, sline in ipairs(vim.split(parsed.signature, "\n", { plain = true })) do
      out[#out + 1] = sline
    end
  end
  out[#out + 1] = "```"

  -- 2. Resolved type arguments if parameterized (e.g. CrudRepository<Book, Long>)
  if parsed.signature and summary and summary.declaration then
    local sig_first = parsed.signature:match("^([^\r\n]+)") or ""
    if sig_first:find("<", 1, true) and sig_first ~= summary.declaration then
      add_blank()
      out[#out + 1] = ("**Instantiated:** `%s`"):format(sig_first)
    end
  end

  -- 3. Javadoc body (cleaned)
  if parsed.body_lines and #parsed.body_lines > 0 then
    add_blank()
    for _, l in ipairs(parsed.body_lines) do
      out[#out + 1] = l
    end
  end

  -- 4. API / Member summary when hovering a type
  if summary and summary.members and #summary.members > 0 then
    add_blank()
    local label = summary.kind == "enum" and "Constants" or "Methods"
    out[#out + 1] = ("**%s (%d):**"):format(label, summary.total_members)
    out[#out + 1] = "```java"
    local limit = math.min(#summary.members, MAX_SUMMARY_MEMBERS)
    for i = 1, limit do
      out[#out + 1] = summary.members[i]
    end
    if summary.total_members > limit then
      out[#out + 1] = ("// ... +%d more (press gd to view full source)"):format(summary.total_members - limit)
    end
    out[#out + 1] = "```"
  end

  -- 5. Clean Source / Maven / File Metadata
  local meta = {}
  if parsed.jdt_info then
    local info = parsed.jdt_info
    if info.fqn then
      meta[#meta + 1] = ("- **Type:** `%s`"):format(info.fqn)
    end
    if info.artifact then
      local scope_tag = info.scope and (" `[" .. info.scope .. "]`") or ""
      meta[#meta + 1] = ("- **Maven:** `%s`%s"):format(info.artifact, scope_tag)
    end
    if info.container then
      local loc = info.container
      if info.file then
        loc = loc .. " · `" .. info.file .. "`"
      end
      if info.line then
        loc = loc .. (" (line %d)"):format(info.line)
      end
      meta[#meta + 1] = ("- **Source:** `%s`"):format(loc:gsub("`", ""))
    end
  elseif parsed.file_loc then
    meta[#meta + 1] = ("- **Source:** `%s`"):format(parsed.file_loc)
  end

  if #meta > 0 then
    add_blank()
    out[#out + 1] = "---"
    vim.list_extend(out, meta)
  end

  add_blank()
  out[#out + 1] = "_`gd` definition  ·  `gi` implementations  ·  `<C-k>` focus/scroll  ·  `q` close_"

  return out
end

local function extract_raw_markdown(contents)
  if type(contents) == "string" then
    return contents
  end
  if type(contents) ~= "table" then
    return ""
  end
  if contents.kind then
    return contents.value or ""
  end
  local md_lines = vim.lsp.util.convert_input_to_markdown_lines(contents)
  return table.concat(md_lines, "\n")
end

local function show_hover_float(lines, range, bufnr, client)
  local hover_ns = vim.api.nvim_create_namespace("custom.java_hover")
  if range and vim.api.nvim_buf_is_valid(bufnr) then
    local start_idx = vim.lsp.util._get_line_byte_from_position(bufnr, range.start, client.offset_encoding)
    local end_idx = vim.lsp.util._get_line_byte_from_position(bufnr, range["end"], client.offset_encoding)
    pcall(vim.hl.range, bufnr, hover_ns, "LspReferenceTarget", { range.start.line, start_idx }, {
      range["end"].line,
      end_idx,
    }, { priority = vim.hl.priorities.user })
  end

  local float_buf, float_win = vim.lsp.util.open_floating_preview(lines, "markdown", {
    border = "rounded",
    focusable = true,
    focus_id = "textDocument/hover",
    title = "  Java Documentation ",
    title_pos = "center",
    max_width = math.min(96, math.max(56, math.floor(vim.o.columns * 0.72))),
    max_height = math.min(34, math.max(16, math.floor(vim.o.lines * 0.65))),
  })

  if float_win and vim.api.nvim_win_is_valid(float_win) then
    -- Keep markdown code fences and bold markers concealed even when navigating inside the float.
    pcall(vim.api.nvim_set_option_value, "conceallevel", 2, { scope = "local", win = float_win })
    pcall(vim.api.nvim_set_option_value, "concealcursor", "nc", { scope = "local", win = float_win })

    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(float_win),
      once = true,
      callback = function()
        if vim.api.nvim_buf_is_valid(bufnr) then
          vim.api.nvim_buf_clear_namespace(bufnr, hover_ns, 0, -1)
        end
        return true
      end,
    })
  end

  return float_buf, float_win
end

local function focus_existing_hover(bufnr)
  local existing = vim.b[bufnr].lsp_floating_preview
  if existing and vim.api.nvim_win_is_valid(existing) and vim.w[existing]["textDocument/hover"] == bufnr then
    if vim.api.nvim_get_current_win() == existing then
      vim.cmd("wincmd p")
    else
      vim.api.nvim_set_current_win(existing)
      vim.cmd("stopinsert")
    end
    return true
  end
  return false
end

local function resolve_definition_source(client, bufnr, def_params, target_name, cb)
  client:request("textDocument/definition", def_params, function(err, result)
    if err or not result then
      cb(nil, nil)
      return
    end

    local loc = vim.islist(result) and result[1] or result
    local uri = loc and (loc.targetUri or loc.uri) or nil
    if not uri then
      cb(nil, nil)
      return
    end

    local range = loc.targetRange or loc.range
    local line_no = range and range.start and (range.start.line + 1) or nil

    if vim.startswith(uri, "jdt://") then
      local base = uri:gsub("#%d+$", "")
      if source_cache[base] then
        cb(source_cache[base], { jdt_info = M.parse_jdt_uri(uri .. (line_no and ("#" .. line_no) or "")) })
        return
      end
      client:request("java/classFileContents", { uri = base }, function(cf_err, cf_res)
        if not cf_err and type(cf_res) == "string" and cf_res ~= "" then
          cache_put(base, cf_res)
          cb(cf_res, { jdt_info = M.parse_jdt_uri(uri .. (line_no and ("#" .. line_no) or "")) })
        else
          cb(nil, { jdt_info = M.parse_jdt_uri(uri .. (line_no and ("#" .. line_no) or "")) })
        end
      end, bufnr)
      return
    end

    if vim.startswith(uri, "file://") then
      local fname = vim.uri_to_fname(uri)
      local rel = vim.fn.fnamemodify(fname, ":.")
      local file_loc = (rel ~= "" and rel or fname) .. (line_no and (":" .. line_no) or "")
      local ok_read, flines = pcall(vim.fn.readfile, fname)
      local src = (ok_read and type(flines) == "table") and table.concat(flines, "\n") or nil
      cb(src, { file_loc = file_loc, target_name = target_name })
      return
    end

    cb(nil, nil)
  end, bufnr)
end

---Invoke enhanced Java hover on the current cursor position.
---@param bufnr? integer
function M.hover(bufnr)
  bufnr = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()

  if focus_existing_hover(bufnr) then
    return
  end

  local clients = vim.lsp.get_clients({ bufnr = bufnr, name = "jdtls" })
  local client = clients[1]
  if not client or not client:supports_method("textDocument/hover", bufnr) then
    vim.lsp.buf.hover({ border = "rounded", focusable = true })
    return
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local params = vim.lsp.util.make_position_params(0, client.offset_encoding)

  client:request("textDocument/hover", params, function(err, result)
    if not vim.api.nvim_buf_is_valid(bufnr) or vim.api.nvim_get_current_buf() ~= bufnr then
      return
    end
    local now_cursor = vim.api.nvim_win_get_cursor(0)
    if now_cursor[1] ~= cursor[1] or now_cursor[2] ~= cursor[2] then
      return
    end

    if err or not result or not result.contents then
      vim.notify("No information available", vim.log.levels.INFO)
      return
    end

    local raw_md = extract_raw_markdown(result.contents)
    if vim.trim(raw_md) == "" then
      vim.notify("No information available", vim.log.levels.INFO)
      return
    end

    local parsed = M.parse_hover_markdown(raw_md)
    local symbol_name, is_callable = parse_hover_signature(parsed.signature)

    local function finish(source_text, extra_meta)
      if not vim.api.nvim_buf_is_valid(bufnr) or vim.api.nvim_get_current_buf() ~= bufnr then
        return
      end
      if extra_meta then
        parsed.jdt_info = parsed.jdt_info or extra_meta.jdt_info
        parsed.file_loc = parsed.file_loc or extra_meta.file_loc
      end

      local summary = nil
      if source_text and not is_callable then
        summary = M.summarize_java_source(source_text, symbol_name)
      end

      local lines = M.format_enriched_hover(parsed, summary)
      show_hover_float(lines, result.range, bufnr, client)
    end

    if parsed.jdt_info and parsed.jdt_info.base_uri and not is_callable then
      local base = parsed.jdt_info.base_uri
      if source_cache[base] then
        finish(source_cache[base])
        return
      end

      client:request("java/classFileContents", { uri = base }, function(cf_err, cf_res)
        if not cf_err and type(cf_res) == "string" and cf_res ~= "" then
          cache_put(base, cf_res)
          finish(cf_res)
        else
          finish(nil)
        end
      end, bufnr)
      return
    end

    -- For workspace types (or callables without a Source line), enrich via definition.
    if (not parsed.jdt_info and not parsed.file_loc) or not is_callable then
      resolve_definition_source(client, bufnr, params, symbol_name, finish)
      return
    end

    finish(nil)
  end, bufnr)
end

return M
