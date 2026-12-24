--------------------------------------------------------------------------------
-- custom/terminal_manager/shell/init.lua
-- Start a shell so that it says where its prompts, commands and output are.
--
-- The scripts beside this file read the user's own startup file first and only
-- wrap the prompt it set.  Nushell and fish send the marks by themselves; any
-- other shell runs exactly as configured, and the features that need marks are
-- not there.
--------------------------------------------------------------------------------

local M = {}

local cached = {} ---@type table<string, string|false>

local function script(name)
  if cached[name] == nil then
    local found = vim.api.nvim_get_runtime_file("lua/custom/terminal_manager/shell/" .. name, false)[1]
    cached[name] = found and vim.fs.normalize(found) or false
  end
  return cached[name] or nil
end

--- Arguments that leave PowerShell at a prompt.  With any other, the profile
--- decides what runs and nothing is added.
local QUIET = { ["-nologo"] = true, ["-noprofile"] = true, ["-nop"] = true, ["-login"] = true, ["-l"] = true, ["-noexit"] = true }

---@param cmd string|string[] what a profile starts
---@return string|string[] cmd
---@return table<string, string>|nil env variables to add
function M.wrap(cmd)
  local argv = type(cmd) == "table" and vim.deepcopy(cmd) or { cmd }
  local name = vim.fs.basename(vim.fs.normalize(argv[1] or "")):lower():gsub("%.exe$", "")

  if name == "pwsh" or name == "powershell" then
    local file = script("integration.ps1")
    local noexit = false
    for i = 2, #argv do
      if not QUIET[argv[i]:lower()] then
        return cmd
      end
      noexit = noexit or argv[i]:lower() == "-noexit"
    end
    if file then
      if not noexit then
        argv[#argv + 1] = "-NoExit"
      end
      -- A machine that allows no scripts still gets its shell.
      vim.list_extend(argv, { "-Command", ("try { . '%s' } catch { }"):format((file:gsub("'", "''"))) })
      return argv
    end
  elseif name == "bash" then
    -- system32\bash.exe is Linux in WSL, where this path does not exist.
    if vim.fn.exepath(argv[1]):lower():find("system32", 1, true) then
      return cmd
    end
    local file = script("integration.bash")
    local login = #argv == 2 and (argv[2] == "-l" or argv[2] == "--login")
    if file and (#argv == 1 or login or (#argv == 2 and argv[2] == "-i")) then
      return { argv[1], "--init-file", file, "-i" }, login and { NVIM_TERM_LOGIN = "1" } or nil
    end
  end
  return cmd
end

return M
