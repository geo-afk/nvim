-- utils/lsp_problems.lua
-- The language servers a file should have and does not: not installed, which
-- Neovim only writes to its log, or ended by themselves, which it says once.
-- The statusline shows them while they last; :LspProblems tells the whole of it.

local M = {}

local api = vim.api

---@class LspProblem
---@field name string
---@field kind "missing"|"crashed"|"config"
---@field reason string      a sentence
---@field short string       a word or two
---@field at integer         vim.uv.now() when it was found
---@field filetypes table<string, boolean>|nil  nil: every file

local problems = {} ---@type table<string, LspProblem>

--- How long a server that is not installed stays so without another look, ms.
--- A look walks the whole of PATH.
local RECHECK = 10000

local function changed()
  vim.schedule(function()
    api.nvim_exec_autocmds("User", { pattern = "LspProblemsChanged", modeline = false })
  end)
end

local function set_of(filetypes)
  if not filetypes then
    return nil
  end
  local set = {}
  for _, ft in ipairs(filetypes) do
    set[ft] = true
  end
  return set
end

---@param name string
---@param problem { kind: string, reason: string, short: string, filetypes: string[]|nil }
function M.record(name, problem)
  problems[name] = {
    name = name,
    kind = problem.kind,
    reason = problem.reason,
    short = problem.short,
    filetypes = set_of(problem.filetypes),
    at = vim.uv.now(),
  }
  changed()
end

---@param name string
function M.clear(name)
  if problems[name] then
    problems[name] = nil
    changed()
  end
end

--- What is wrong with the servers for a buffer, the crashed ones first.
---@param buf integer
---@return LspProblem[]
function M.of(buf)
  if not next(problems) then
    return {}
  end
  local ft, out = vim.bo[buf].filetype, {}
  for _, problem in pairs(problems) do
    if not problem.filetypes or problem.filetypes[ft] then
      out[#out + 1] = problem
    end
  end
  table.sort(out, function(a, b)
    if a.kind ~= b.kind then
      return a.kind < b.kind
    end
    return a.name < b.name
  end)
  return out
end

--- For `on_exit` of every client: one that ends without being told to.
---@param code integer
---@param signal integer
---@param client_id integer
function M.on_exit(code, signal, client_id)
  local client = vim.lsp.get_client_by_id(client_id)
  -- 15 is being asked to end, by the system or on the way out of Neovim.
  if not client or client._is_stopping or signal == 15 then
    return
  end
  if client.initialized and code == 0 and signal == 0 then
    return
  end
  local how = signal ~= 0 and "signal " .. signal or "exit code " .. code
  local filetypes = client.config.filetypes
  M.record(client.name, {
    kind = "crashed",
    reason = (client.initialized and "stopped working" or "ended while starting") .. ", with " .. how,
    short = client.initialized and "crashed" or "failed to start",
    filetypes = filetypes,
  })
end

--- Whether the server would have started for this file: some are only for
--- projects with a file of theirs, and one that is not wanted is not missing.
---@param config vim.lsp.Config
---@param buf integer
---@return boolean
local function wanted(config, buf)
  if type(config.root_dir) == "function" then
    local called = false
    pcall(config.root_dir, buf, function()
      called = true
    end)
    return called
  end
  if config.workspace_required and not config.root_dir then
    return config.root_markers ~= nil and vim.fs.root(buf, config.root_markers) ~= nil
  end
  return true
end

--- Look whether the servers for this file are installed.
---@param buf integer
function M.check(buf)
  if not api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" or not vim.bo[buf].buflisted then
    return
  end
  local ft = vim.bo[buf].filetype
  if ft == "" then
    return
  end
  for _, config in ipairs(vim.lsp.get_configs({ enabled = true, filetype = ft })) do
    local name, cmd = config.name, config.cmd
    local known = problems[name]
    local recent = known and known.kind == "missing" and vim.uv.now() - known.at < RECHECK
    if name and type(cmd) == "table" and not recent and #vim.lsp.get_clients({ name = name }) == 0 then
      if vim.fn.executable(cmd[1]) == 1 then
        if known and known.kind == "missing" then
          M.clear(name)
        end
      elseif wanted(config, buf) then
        M.record(name, {
          kind = "missing",
          reason = ("is not installed: there is no %s on the PATH"):format(cmd[1]),
          short = "not installed",
          filetypes = config.filetypes,
        })
      end
    end
  end
end

--- Say what is wrong, and what can be done about it.
function M.show()
  local all = vim.tbl_values(problems)
  if #all == 0 then
    vim.notify("Language servers: no problems")
    return
  end
  table.sort(all, function(a, b)
    return a.name < b.name
  end)
  local lines, kinds = {}, {}
  for _, problem in ipairs(all) do
    lines[#lines + 1] = problem.name .. " " .. problem.reason
    kinds[problem.kind] = true
  end
  if kinds.missing then
    lines[#lines + 1] = ":Mason installs servers."
  end
  if kinds.crashed then
    lines[#lines + 1] = ":lsp restart tries again; what they said is in " .. vim.lsp.log.get_filename()
  end
  vim.notify(table.concat(lines, "\n"), vim.log.levels.WARN)
end

function M.setup()
  local group = api.nvim_create_augroup("LspProblems", { clear = true })
  local function later(buf)
    -- After the file is on the screen, and after the servers had their start.
    vim.defer_fn(function()
      M.check(buf)
    end, 500)
  end
  api.nvim_create_autocmd("FileType", {
    group = group,
    desc = "look for language servers that are not installed",
    callback = function(args)
      later(args.buf)
    end,
  })
  api.nvim_create_autocmd("LspAttach", {
    group = group,
    desc = "a language server that works has no problem",
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if client then
        M.clear(client.name)
      end
    end,
  })
  api.nvim_create_user_command("LspProblems", M.show, {
    force = true,
    desc = "Language servers that are missing or have crashed",
  })
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      later(buf)
    end
  end
end

return M
