-- Shell quoting and stderr-merged command wrapping for runner.jvm,
-- runner, java.test_target, and java.spring_dashboard.
local M = {}

M.quote = require("ported.utils.shell").single

local function ps_single(word)
  return "'" .. tostring(word or ""):gsub("'", "''") .. "'"
end

local function translate_double_subshell(raw)
  -- Convert POSIX `$(cat path)` inside a double-quoted argument to PowerShell.
  local converted = raw:gsub("%$%(%s*cat%s+([^%)]+)%)", function(target)
    local path = vim.trim(target):gsub("^'(.*)'$", "%1"):gsub('^"(.*)"$', "%1")
    return "$((Get-Content -Raw -LiteralPath " .. ps_single(path) .. ").Trim())"
  end)
  return '"' .. converted .. '"'
end

local function tokenize_posix(line)
  local commands = {}
  local words = {}
  local buf = nil
  local has_subshell = false
  local n = #line
  local i = 1

  local function finish_word()
    if buf ~= nil then
      words[#words + 1] = { text = buf, has_subshell = has_subshell }
      buf = nil
      has_subshell = false
    end
  end

  local function finish_command(op)
    finish_word()
    if #words > 0 then
      local envs = {}
      while words[1] and not words[1].has_subshell and words[1].text:match("^[%a_][%w_]*=") do
        local name, val = words[1].text:match("^([%a_][%w_]*)=(.*)$")
        envs[#envs + 1] = { name = name, value = val }
        table.remove(words, 1)
      end
      commands[#commands + 1] = { envs = envs, words = words, op = op }
      words = {}
    end
  end

  while i <= n do
    local c = line:sub(i, i)
    if c == "'" then
      local close = line:find("'", i + 1, true) or (n + 1)
      buf = (buf or "") .. line:sub(i + 1, close - 1)
      i = close + 1
    elseif c == '"' then
      local piece = {}
      local j = i + 1
      local sub = false
      while j <= n and line:sub(j, j) ~= '"' do
        local d = line:sub(j, j)
        if d == "\\" and j < n and line:sub(j + 1, j + 1):match('["\\$`]') then
          piece[#piece + 1] = line:sub(j + 1, j + 1)
          j = j + 2
        else
          if d == "$" and line:sub(j + 1, j + 1) == "(" then
            sub = true
          end
          piece[#piece + 1] = d
          j = j + 1
        end
      end
      buf = (buf or "") .. table.concat(piece)
      has_subshell = has_subshell or sub
      i = j + 1
    elseif c == "\\" and i < n then
      buf = (buf or "") .. line:sub(i + 1, i + 1)
      i = i + 2
    elseif c:match("%s") then
      finish_word()
      i = i + 1
    else
      local two = line:sub(i, i + 1)
      if two == "&&" or two == "||" then
        finish_command(two)
        i = i + 2
      elseif c == ";" or c == "|" then
        finish_command(c)
        i = i + 1
      else
        buf = (buf or "") .. c
        i = i + 1
      end
    end
  end
  finish_command(nil)
  return commands
end

local function ps_arg(word)
  if word.has_subshell then
    return translate_double_subshell(word.text)
  end
  return ps_single(word.text)
end

local function ps_statement(cmd)
  local parts = {}
  for _, env in ipairs(cmd.envs) do
    parts[#parts + 1] = "$env:" .. env.name .. " = " .. ps_single(env.value)
  end
  local words = cmd.words
  if #words > 0 then
    local head = words[1].text
    if head == "cd" and #words <= 2 then
      local target = words[2] and ps_arg(words[2]) or "~"
      parts[#parts + 1] = "Set-Location -LiteralPath " .. target
    elseif head == "exit" then
      local code = words[2] and tonumber(words[2].text) or 0
      parts[#parts + 1] = "exit " .. tostring(code)
    else
      local call = { "&", ps_arg(words[1]) }
      for idx = 2, #words do
        call[#call + 1] = ps_arg(words[idx])
      end
      parts[#parts + 1] = table.concat(call, " ")
    end
  end
  return table.concat(parts, "; ")
end

local function to_powershell(command)
  local commands = tokenize_posix(command)
  if #commands == 0 then
    return "exit 0"
  end

  local body = {}
  local i = 1
  local prev_op = nil
  while i <= #commands do
    local first = commands[i]
    local stmt
    if first.op == "|" then
      local pipe_parts = { ps_statement(first) }
      while commands[i].op == "|" and i < #commands do
        i = i + 1
        pipe_parts[#pipe_parts + 1] = ps_statement(commands[i])
      end
      stmt = table.concat(pipe_parts, " | ")
    else
      stmt = ps_statement(first)
    end

    local next_op = commands[i].op
    local unit = stmt .. "; $script:__ok = $?"
    if prev_op == "&&" then
      body[#body + 1] = "if ($script:__ok) { " .. unit .. " }"
    elseif prev_op == "||" then
      body[#body + 1] = "if (-not $script:__ok) { " .. unit .. " }"
    else
      body[#body + 1] = unit
    end
    prev_op = next_op
    i = i + 1
  end

  return table.concat({
    "[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new()",
    "$script:__ok = $true",
    "$global:LASTEXITCODE = 0",
    "& { " .. table.concat(body, "; ") .. " } 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.ToString() } else { $_ } }",
    "if (-not $script:__ok) { exit ($(if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) { $LASTEXITCODE } else { 1 })) }",
    "exit 0",
  }, "; ")
end

--- Wrap a command string so stderr is merged into stdout for pipe readers.
--- @param command string
--- @param shell? string
--- @return string[]
function M.merged(command, shell)
  local sh = shell or vim.o.shell or "sh"
  local lower = sh:lower()
  if lower:find("pwsh", 1, true) or lower:find("powershell", 1, true) then
    return { sh, "-NoLogo", "-NoProfile", "-Command", to_powershell(command) }
  end
  if lower:find("cmd", 1, true) then
    return { sh, "/c", command .. " 2>&1" }
  end
  return { sh, "-c", "exec 2>&1; " .. command }
end

return M
