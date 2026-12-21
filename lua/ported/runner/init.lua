-- Lightweight task runner shim for java/* modules (tests, spring_workflow, spring_dashboard, maven, environment, style).
-- Runs commands asynchronously via vim.fn.jobstart in a clean split output buffer,
-- parses errors with runner.parse, and writes quickfix lists cleanly.
local M = {}

local registry = {}
local extensions = {}
local last_win = nil
local last_buf = nil

---@param tasks table[]
function M.register(tasks)
  for _, task in ipairs(tasks or {}) do
    registry[#registry + 1] = task
  end
end

---@param name string
---@param spec table
function M.extend(name, spec)
  extensions[name] = vim.tbl_extend("force", extensions[name] or {}, spec or {})
end

---@return table[]
function M.tasks()
  return registry
end

---@param items table[]
---@param title? string
function M.set_quickfix(items, title)
  vim.fn.setqflist({}, " ", {
    title = title or "Runner",
    items = items or {},
  })
end

---@param text string
---@param cwd? string
---@param title? string
---@return integer
function M.quickfix_from(text, cwd, title)
  local ok_parse, parse = pcall(require, "ported.runner.parse")
  if not ok_parse or type(parse.parse) ~= "function" or type(parse.to_quickfix) ~= "function" then
    return 0
  end
  local ok_parsed, parsed = pcall(parse.parse, text or "")
  if not ok_parsed or type(parsed) ~= "table" then
    return 0
  end
  local ok_items, items = pcall(parse.to_quickfix, parsed, cwd)
  if not ok_items or type(items) ~= "table" then
    return 0
  end
  if #items > 0 and title then
    M.set_quickfix(items, title)
  end
  return #items
end

---@param location { file?: string, path?: string, line?: integer, column?: integer }
---@param opts? { cwd?: string, command?: string }
---@param fallback? fun()
function M.open_location(location, opts, fallback)
  local path = location and (location.path or location.file)
  if not path or path == "" then
    if fallback then
      fallback()
    end
    return
  end
  if opts and opts.cwd and not path:match("^[/\\]") and not path:match("^%a:[/\\]") then
    path = vim.fs.joinpath(opts.cwd, path)
  end
  if vim.fn.filereadable(path) == 1 then
    vim.cmd({ cmd = "edit", args = { path }, magic = { file = false } })
    if location.line then
      pcall(vim.api.nvim_win_set_cursor, 0, { location.line, (location.column or 1) - 1 })
    end
  elseif fallback then
    fallback()
  end
end

local function ensure_output_buf(focus)
  if not (last_buf and vim.api.nvim_buf_is_valid(last_buf)) then
    last_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[last_buf].buftype = "nofile"
    vim.bo[last_buf].bufhidden = "hide"
    vim.bo[last_buf].swapfile = false
    vim.bo[last_buf].filetype = "runner"
    vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = last_buf, silent = true, desc = "Close runner output" })
  end
  if not (last_win and vim.api.nvim_win_is_valid(last_win)) then
    local prev = vim.api.nvim_get_current_win()
    local height = math.max(10, math.floor(vim.o.lines * 0.28))
    vim.cmd("botright " .. height .. "split")
    last_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(last_win, last_buf)
    pcall(vim.api.nvim_set_option_value, "number", false, { win = last_win })
    pcall(vim.api.nvim_set_option_value, "relativenumber", false, { win = last_win })
    pcall(vim.api.nvim_set_option_value, "signcolumn", "no", { win = last_win })
    pcall(vim.api.nvim_set_option_value, "winfixheight", true, { win = last_win })
    if not focus and vim.api.nvim_win_is_valid(prev) then
      vim.api.nvim_set_current_win(prev)
    end
  elseif focus then
    vim.api.nvim_set_current_win(last_win)
  end
  return last_buf
end

local function append_lines(buf, lines)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) or #lines == 0 then
    return
  end
  vim.bo[buf].modifiable = true
  local count = vim.api.nvim_buf_line_count(buf)
  local first_empty = count == 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
  vim.api.nvim_buf_set_lines(buf, first_empty and 0 or count, -1, false, lines)
  vim.bo[buf].modifiable = false
  if last_win and vim.api.nvim_win_is_valid(last_win) and vim.api.nvim_win_get_buf(last_win) == buf then
    pcall(vim.api.nvim_win_set_cursor, last_win, { vim.api.nvim_buf_line_count(buf), 0 })
  end
end

--- Run a command asynchronously and invoke optional `on_line`/`on_exit` callbacks.
---@param command string|string[]
---@param opts? { cwd?: string, focus?: boolean, on_line?: fun(line: string), on_exit?: fun(code: integer, status: string), replay?: fun(), env?: table }
---@return integer job_id
function M.run(command, opts)
  opts = opts or {}
  local cwd = opts.cwd or vim.fn.getcwd()
  local buf = ensure_output_buf(opts.focus == true)

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
    "$ " .. (type(command) == "table" and table.concat(command, " ") or tostring(command)),
    "",
  })
  vim.bo[buf].modifiable = false

  if opts.replay then
    vim.keymap.set("n", "r", opts.replay, { buffer = buf, silent = true, desc = "Rerun" })
  end

  local env = vim.fn.environ()
  for _, ext in pairs(extensions) do
    if type(ext.env) == "function" then
      local ok_e, extra = pcall(ext.env, cwd)
      if ok_e and type(extra) == "table" then
        env = vim.tbl_extend("force", env, extra)
      end
    end
  end
  if type(opts.env) == "table" then
    env = vim.tbl_extend("force", env, opts.env)
  end

  local argv = type(command) == "table" and command or require("ported.runner.dispatch").merged(command, vim.o.shell)
  local output = {}
  local stopped = false

  local job_id = vim.fn.jobstart(argv, {
    cwd = cwd,
    env = env,
    stdout_buffered = false,
    stderr_buffered = false,
    on_stdout = function(_, data)
      if not data then
        return
      end
      local lines = {}
      for _, raw in ipairs(data) do
        local line = (raw or ""):gsub("\r$", "")
        if line ~= "" then
          lines[#lines + 1] = require("ported.ui.ansi").strip(line)
          output[#output + 1] = line
          if opts.on_line then
            pcall(opts.on_line, line)
          end
        end
      end
      if #lines > 0 then
        vim.schedule(function()
          append_lines(buf, lines)
        end)
      end
    end,
    on_exit = function(_, code)
      local status = stopped and "stopped" or (code == 0 and "success" or "failed")
      vim.schedule(function()
        append_lines(buf, { "", ("[exit %d — %s]"):format(code, status) })
        if code ~= 0 and not stopped then
          M.quickfix_from(table.concat(output, "\n"), cwd, "Runner")
        end
        if opts.on_exit then
          pcall(opts.on_exit, code, status)
        end
      end)
    end,
  })

  if job_id and job_id > 0 then
    vim.keymap.set("n", "x", function()
      stopped = true
      pcall(vim.fn.jobstop, job_id)
    end, { buffer = buf, silent = true, desc = "Stop job" })
  end

  return job_id
end

return M
