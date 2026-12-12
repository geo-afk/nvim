-- =============================================================================
-- lua/custom/autoclose/ts.lua
-- Treesitter integration for smart editing
-- =============================================================================

local M = {}

---Safe retrieval of Treesitter node at cursor
---@param bufnr? number
---@return TSNode|nil
function M.get_node(bufnr)
  bufnr = bufnr or 0
  local ok, parser = pcall(vim.treesitter.get_parser, bufnr)
  if not ok or not parser then
    return nil
  end

  local ok_node, node = pcall(vim.treesitter.get_node, { bufnr = bufnr })
  if ok_node and node then
    return node
  end
  return nil
end

-- Code embedded in a string or template (`${ }`, f-string `{ }`, …): the
-- cursor is in code again, so outer string/comment ancestors do not count.
local INTERPOLATION = { "interpolation", "substitution", "template_substitution", "embedded" }

local function is_interpolation(ntype)
  for _, t in ipairs(INTERPOLATION) do
    if ntype:find(t, 1, true) then
      return true
    end
  end
  return false
end

---Check if a node type or any of its ancestors are in the check list.
---Names match literally (substring, not a Lua pattern); the walk stops at an
---interpolation node.
---@param node TSNode|nil
---@param types string[]
---@return boolean
function M.has_ancestor_type(node, types)
  local current = node
  while current do
    local ntype = current:type()
    for _, t in ipairs(types) do
      if ntype == t or ntype:find(t, 1, true) then
        return true
      end
    end
    if is_interpolation(ntype) then
      return false
    end
    current = current:parent()
  end
  return false
end

---Verify if the cursor resides inside a comment node
---@param ignored_nodes string[]
---@param node? TSNode
---@return boolean
function M.in_comment(ignored_nodes, node)
  node = node or M.get_node()
  return M.has_ancestor_type(node, ignored_nodes)
end

---Verify if the cursor resides inside a string/literal node
---@param ignored_quote_nodes string[]
---@param node? TSNode
---@return boolean
function M.in_string(ignored_quote_nodes, node)
  node = node or M.get_node()
  return M.has_ancestor_type(node, ignored_quote_nodes)
end

local OPEN_CLOSE = {
  ["("] = ")",
  ["["] = "]",
  ["{"] = "}",
  ['"'] = '"',
  ["'"] = "'",
  ["`"] = "`",
  ["<"] = ">",
}

---The delimiter children of `node`, if its first and last children are a
---matching delimiter pair (or an opening/closing tag pair).
---@param node TSNode
---@param bufnr integer
---@return TSNode|nil first, TSNode|nil last
local function delimiters(node, bufnr)
  local n = node:child_count()
  if n < 2 then
    return nil, nil
  end
  local first, last = node:child(0), node:child(n - 1)
  if not (first and last) then
    return nil, nil
  end
  local ok1, ft = pcall(vim.treesitter.get_node_text, first, bufnr)
  local ok2, lt = pcall(vim.treesitter.get_node_text, last, bufnr)
  if ok1 and ok2 and OPEN_CLOSE[ft] and OPEN_CLOSE[ft] == lt then
    return first, last
  end
  local ftype, ltype = first:type(), last:type()
  local is_open_tag = ftype:find("start_tag", 1, true) or ftype:find("opening_element", 1, true)
  local is_close_tag = ltype:find("end_tag", 1, true) or ltype:find("closing_element", 1, true)
  if is_open_tag and is_close_tag then
    return first, last
  end
  return nil, nil
end

---Nearest ancestor (or self) delimited by a real pair: (), [], {}, quotes,
---<> or an element's opening/closing tags.
---@param node? TSNode
---@param bufnr? integer
---@return TSNode|nil node, TSNode|nil open, TSNode|nil close
function M.get_pair_node(node, bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  node = node or M.get_node(bufnr)
  local current = node
  while current do
    local first, last = delimiters(current, bufnr)
    if first then
      return current, first, last
    end
    current = current:parent()
  end
  return nil, nil, nil
end

---Get language parser active under the cursor for mixed language support
---@return string
function M.get_lang()
  local node = M.get_node()
  if not node then
    return vim.bo.filetype
  end

  local tree = node:tree()
  if tree then
    local lang = tree:lang()
    if lang and lang ~= "" then
      return lang
    end
  end

  return vim.bo.filetype
end

return M
