--------------------------------------------------------------------------------
-- custom/terminal_manager/sessions.lua
-- The terminals of a project, remembered when Neovim closes: their names,
-- profiles and folders.  They come back in the list the next time a terminal is
-- opened there; a shell starts only when its terminal is shown.
--------------------------------------------------------------------------------

local state = require("custom.terminal_manager.state")

local M = {}

local MAX_PROJECTS = 50
local looked = false

local function path()
  return vim.fs.joinpath(vim.fn.stdpath("data"), "custom_terminal_manager", "sessions.json")
end

local function project()
  return vim.fs.normalize(vim.fn.getcwd(-1, -1))
end

local function read()
  local f = io.open(path(), "r")
  if not f then
    return {}
  end
  local raw = f:read("*a")
  f:close()
  local ok, data = pcall(vim.json.decode, raw, { luanil = { object = true } })
  return ok and type(data) == "table" and data or {}
end

local function write(data)
  local file = path()
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  local temp = ("%s.%d"):format(file, vim.uv.os_getpid())
  local f = io.open(temp, "w")
  if not f then
    return
  end
  f:write(vim.json.encode(data))
  f:close()
  if not vim.uv.fs_rename(temp, file) then
    vim.uv.fs_unlink(temp)
  end
end

--- Whether there is more to a list than the terminal one gets anyway.
local function worth_keeping(terminals, root)
  if #terminals ~= 1 then
    return #terminals > 0
  end
  local t = terminals[1]
  return not t.name:match("^terminal %d+$") or (t.cwd ~= nil and t.cwd ~= root)
end

--- Remember this project's terminals.  Does nothing when none were used.
function M.save()
  if not looked or not require("custom.terminal_manager").config.restore then
    return
  end
  local root = project()
  local terminals = {}
  for _, t in ipairs(state.terminals) do
    local profile = t.profile or {}
    local cwd = t.cwd or profile.cwd
    terminals[#terminals + 1] = {
      name = t.name,
      profile = profile.name,
      cwd = cwd and cwd ~= "" and cwd ~= "git_dir" and vim.fs.normalize(vim.fn.expand(cwd)) or nil,
      active = t.id == state.active_id or nil,
    }
  end

  local data = read()
  if worth_keeping(terminals, root) then
    data[root] = { at = os.time(), terminals = terminals }
  elseif data[root] then
    data[root] = nil
  else
    return
  end

  local roots = vim.tbl_keys(data)
  table.sort(roots, function(a, b)
    return (data[a].at or 0) > (data[b].at or 0)
  end)
  for i = MAX_PROJECTS + 1, #roots do
    data[roots[i]] = nil
  end
  -- An empty table would be written as a list.
  write(next(data) and data or vim.empty_dict())
end

--- Bring this project's terminals back, once, before the first is opened.
function M.restore()
  if looked then
    return
  end
  looked = true
  if not require("custom.terminal_manager").config.restore or #state.terminals > 0 then
    return
  end
  local saved = read()[project()]
  local profiles = require("custom.terminal_manager.profiles")
  for _, entry in ipairs(saved and saved.terminals or {}) do
    if type(entry.name) == "string" then
      local id = state.next_id
      state.next_id = id + 1
      state.terminals[#state.terminals + 1] = {
        id = id,
        name = entry.name,
        profile = profiles.find_profile(entry.profile) or profiles.default_profile(),
        cwd = entry.cwd and vim.fn.isdirectory(entry.cwd) == 1 and entry.cwd or nil,
      }
      if entry.active then
        state.active_id = id
      end
    end
  end
end

return M
