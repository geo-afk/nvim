local ui_text = require("ui.text")

local M = {}

local HL_PATTERN = "%%#.-#"
local STATUSLINE_CODES = {
  ["%%="] = "",
  ["%%<"] = "",
  ["%%%-?%d*%.?%d*[T*]"] = "",
  ["%%0?%d*[%-%+ #]*%.?%d*[bBcCdDefFgGhHiIlLmMnNoOpPrRsStTvVwWXYyZzqQaA]"] = "",
}

local function normalize(segment)
  if type(segment) ~= "string" then
    return ""
  end
  return segment:gsub("^%s+", ""):gsub("%s+$", "")
end

function M.clean(segment)
  return normalize(segment)
end

function M.join(segments, separator)
  local parts = {}
  local sep = separator or " "

  for _, segment in ipairs(segments) do
    local cleaned = normalize(segment)
    if cleaned ~= "" then
      if #parts > 0 then
        parts[#parts + 1] = sep
      end
      parts[#parts + 1] = cleaned
    end
  end

  return table.concat(parts)
end

function M.statusline_width(segment)
  local cleaned = segment or ""
  cleaned = cleaned:gsub(HL_PATTERN, "")
  for pattern, replacement in pairs(STATUSLINE_CODES) do
    cleaned = cleaned:gsub(pattern, replacement)
  end
  cleaned = cleaned:gsub("%%%%", "%%")
  return vim.fn.strdisplaywidth(cleaned)
end

function M.compact_branch(branch, max_width)
  if not branch or branch == "" then
    return ""
  end
  local text = branch:gsub("^feature/", "feat/"):gsub("^bugfix/", "fix/"):gsub("^hotfix/", "hot/")
  if vim.fn.strdisplaywidth(text) <= max_width then
    return text
  end
  local prefix, rest = text:match("^([^/]+)/(.+)$")
  if prefix and rest then
    local allowed = math.max(3, max_width - #prefix - 4)
    return prefix .. "/" .. ui_text.truncate(rest, allowed)
  end
  return ui_text.truncate(text, max_width)
end

return M
