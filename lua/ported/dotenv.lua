--- Minimal .env loader. Parsing is pure; applying values is explicit.
local autocmd = require("ported.core.autocmd")
local M = {}

local function parse(line)
  if line:match("^%s*$") or line:match("^%s*#") then
    return nil
  end
  local key, value = line:match("^%s*export%s+([%a_][%w_]*)%s*=%s*(.-)%s*$")
  if not key then
    key, value = line:match("^%s*([%a_][%w_]*)%s*=%s*(.-)%s*$")
  end
  if not key then
    return nil
  end
  local quote = value:match("^(['\"])")
  if quote and value:sub(-1) == quote then
    value = value:sub(2, -2)
  end
  return key, value
end

local function read(path)
  local file, err = io.open(path, "r")
  if not file then
    return nil, err
  end
  local entries = {}
  for line in file:lines() do
    local key, value = parse(line)
    if key then
      entries[key] = value
    end
  end
  file:close()
  return entries
end

function M.load(path)
  local entries, err = read(path)
  if not entries then
    return false, err
  end
  for key, value in pairs(entries) do
    vim.env[key] = value
  end
  return true
end

function M.load_cwd()
  local path = vim.fs.joinpath(vim.fn.getcwd(), ".env")
  if vim.uv.fs_stat(path) then
    local ok, err = M.load(path)
    if not ok then
      require("ported.errors").report("Config", "Unable to load " .. path .. ": " .. tostring(err), vim.log.levels.WARN)
    end
    return ok, err
  end
  return false
end

function M.setup()
  M.load_cwd()
  autocmd.register(autocmd.group("Dotenv"), {
    {
      event = { "VimEnter", "DirChanged" },
      desc = "Load .env for current working directory",
      opts = { callback = M.load_cwd },
    },
  })
end

return M
