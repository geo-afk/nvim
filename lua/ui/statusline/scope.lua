-- statusline/scope.lua
-- What the cursor is in: the function and the type around it, or the section
-- of a Markdown file. Read from the tree the highlighter keeps, so nothing is
-- parsed for it; without a highlighter (a very large file) there is none.

local M = {}

-- What counts, by node type: a function, or something functions are in.
local KINDS = {}
for _, name in ipairs({
  "function_declaration", "function_definition", "function_item", "function_expression", "arrow_function",
  "generator_function_declaration", "method_declaration", "method_definition", "constructor_declaration",
  "func_literal", "lambda_expression",
}) do
  KINDS[name] = "function"
end
for _, name in ipairs({
  "class_declaration", "class_definition", "abstract_class_declaration", "class_specifier", "struct_specifier",
  "interface_declaration", "enum_declaration", "record_declaration", "struct_item", "enum_item", "trait_item",
  "impl_item", "type_spec",
}) do
  KINDS[name] = "type"
end

local function first_line(node, buf)
  local ok, str = pcall(vim.treesitter.get_node_text, node, buf)
  str = ok and str:match("^[^\r\n]*") or ""
  return str ~= "" and str or nil
end

local function field(node, name)
  return node:field(name)[1]
end

--- A function without a name of its own has that of what it is given to:
--- `M.run = function() end`, `const run = () => {}`, `{ run = function() end }`.
local function given_to(node, buf)
  local up = node:parent()
  for _ = 1, 3 do
    if not up then
      return nil
    end
    local kind = up:type()
    if kind == "variable_declarator" or kind == "field" or kind == "public_field_definition" then
      local name = field(up, "name")
      return name and first_line(name, buf)
    elseif kind == "pair" then
      local key = field(up, "key")
      return key and first_line(key, buf)
    elseif kind == "assignment_statement" or kind == "assignment_expression" then
      local left = field(up, "left") or up:named_child(0)
      return left and first_line(left, buf)
    elseif kind ~= "expression_list" and kind ~= "parenthesized_expression" then
      return nil -- an argument, a callback: what is around it says more
    end
    up = up:parent()
  end
end

local function name_of(node, buf)
  local own = field(node, "name") or (node:type() == "impl_item" and field(node, "type"))
  if own then
    return first_line(own, buf)
  end
  -- C and C++ keep it in the declarator, with the arguments.
  local declarator = field(node, "declarator")
  if declarator then
    local str = first_line(declarator, buf)
    return str and str:match("^[%*&%s]*([%w_:~]+)")
  end
  return given_to(node, buf)
end

local function read(buf, row, col)
  if not vim.treesitter.highlighter.active[buf] then
    return {}
  end
  local ok, node = pcall(vim.treesitter.get_node, { bufnr = buf, pos = { row, col } })
  local out = {}
  while ok and node and #out < 2 do
    local kind = KINDS[node:type()]
    local name
    if kind then
      name = name_of(node, buf)
    elseif node:type() == "section" then
      local heading = node:named_child(0)
      name = heading and heading:type() == "atx_heading" and first_line(heading, buf)
      name = name and vim.trim((name:gsub("^#+", "")))
      if name then
        return { { name = name, kind = "section" } }
      end
    end
    if name then
      table.insert(out, 1, { name = name, kind = kind })
    end
    node = node:parent()
  end
  return out
end

local cache = { key = nil, value = {} }

--- From the outside in, two at most.
---@param win integer
---@return { name: string, kind: "function"|"type"|"section" }[]
function M.at(win)
  local buf = vim.api.nvim_win_get_buf(win)
  local cursor = vim.api.nvim_win_get_cursor(win)
  local row = cursor[1] - 1
  -- By the line's first word: a cursor in the indent is in what is around.
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  local col = math.max(#line:match("^%s*"), cursor[2])
  col = math.min(col, math.max(0, #line - 1))
  local key = table.concat({ buf, vim.api.nvim_buf_get_changedtick(buf), row, col }, ":")
  if cache.key ~= key then
    cache.key, cache.value = key, read(buf, row, col)
  end
  return cache.value
end

return M
