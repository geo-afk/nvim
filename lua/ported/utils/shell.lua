--- A line of shell as its commands, each a list of words.
---
--- Make echoes the commands it runs, and a compile database's `command` is
--- one such line: `cc -DNAME="\"a b\"" -c 'my file.c'` is four words, not
--- the six a split on spaces makes. Here so both readers share it —
--- `clangd.compdb` reading make's dry run and `runner.compile` reading a
--- database — without `runner` depending on `clangd`, which depends on
--- `runner`.
---
--- Pure: a string in, lists of words out. Only `answer` waits for the editor.
local M = {}

--- The shell's separators between commands on one line.
local SEPARATORS = { ["&&"] = true, ["||"] = true, [";"] = true, ["|"] = true, ["&"] = true }

--- A line of shell as its commands, each a list of words with the quoting
--- taken off. Enough of the shell for what make echoes: quotes, backslashes
--- and the separators; `$(...)` and redirections stay words.
--- @param line string
--- @return string[][]
function M.commands(line)
  local commands, words = {}, {}
  local word = nil
  local function finish_word()
    if word then words[#words + 1] = word end
    word = nil
  end
  local function finish_command()
    finish_word()
    -- `NAME=value` before the command is its environment, not its name.
    while words[1] and words[1]:match("^[%a_][%w_]*=") do table.remove(words, 1) end
    if #words > 0 then commands[#commands + 1] = words end
    words = {}
  end
  local i, n = 1, #line
  while i <= n do
    local c = line:sub(i, i)
    if c == "'" then
      local close = line:find("'", i + 1, true) or (n + 1)
      word = (word or "") .. line:sub(i + 1, close - 1)
      i = close + 1
    elseif c == '"' then
      local piece = {}
      local j = i + 1
      while j <= n and line:sub(j, j) ~= '"' do
        local d = line:sub(j, j)
        if d == "\\" and j < n and line:sub(j + 1, j + 1):match('["\\$`]') then
          piece[#piece + 1] = line:sub(j + 1, j + 1)
          j = j + 2
        else
          piece[#piece + 1] = d
          j = j + 1
        end
      end
      word = (word or "") .. table.concat(piece)
      i = j + 1
    elseif c == "\\" then
      word = (word or "") .. line:sub(i + 1, i + 1)
      i = i + 2
    elseif c:match("%s") then
      finish_word()
      i = i + 1
    else
      local two = line:sub(i, i + 1)
      if SEPARATORS[two] then
        finish_command()
        i = i + 2
      elseif SEPARATORS[c] then
        finish_command()
        i = i + 1
      else
        word = (word or "") .. c
        i = i + 1
      end
    end
  end
  finish_command()
  return commands
end

--- One word in POSIX single quotes, always, whatever is in it: inside
--- `'...'` every character is literal, so each `'` is spliced out and
--- re-entered as `'\''`. The form the runner writes into the commands it
--- shows, where every argument looking the same matters more than the
--- shortest line. For a line any login shell may read, `quote`. Nothing
--- is the empty word, `''`.
--- @param word string?
--- @return string
function M.single(word)
  return "'" .. tostring(word or ""):gsub("'", [['\'']]) .. "'"
end

--- The characters a word may hold and still be written bare. Narrower than
--- what sh allows: the word may be read by a login shell that is not sh —
--- `ssh` hands its command to whatever the account runs, fish and csh
--- included — and these mean nothing in any of them. `=` is not among them,
--- because a bare `NAME=value` in front of a command is an assignment.
local BARE = "^[%w_./:@,+-]+$"

--- One word, written so that a shell reads it back unchanged: bare when it
--- can be, in single quotes otherwise, each `'` and `\` closed, escaped
--- and reopened. Single quotes holding no backslash, and `\'` and `\\`
--- outside them, are the one quoting sh, bash, zsh, fish and csh agree on:
--- inside single quotes fish reads `\'` as a quote and `\\` as one
--- backslash, where sh reads both as written. A NUL cannot be carried in an
--- argument at all, so it is an error rather than a word quietly cut short.
--- @param word string
--- @return string
function M.quote(word)
  word = tostring(word)
  assert(not word:find("\0", 1, true), "a shell word cannot hold a NUL byte")
  if word:find(BARE) then return word end
  return "'" .. word:gsub("[\\']", "'\\%0'") .. "'"
end

--- A list of words as one line of shell — the inverse of `commands` for a
--- single command.
--- @param words string[]
--- @return string
function M.join(words)
  local quoted = {}
  for index, word in ipairs(words) do quoted[index] = M.quote(word) end
  return table.concat(quoted, " ")
end

--- The last line `text` holds, trailing blank lines left out: what a
--- program said last on stderr, which for curl, keytool and mise is the
--- reason it gave up. Worker-safe (no `vim.trim`).
--- @param text string|nil
--- @return string
function M.last_line(text)
  return (tostring(text or ""):gsub("%s+$", ""):match("[^\n]*$"))
end

--- What `vim.system` calls back with, as `done(stdout)` or `done(nil, why)`,
--- on the main loop. `name` is for a program that fails and says nothing.
--- @param name string
--- @param done fun(stdout: string|nil, why: string|nil)
function M.answer(name, done)
  return vim.schedule_wrap(function(result)
    if result.code == 0 then return done(result.stdout or "") end
    local why = vim.trim(result.stderr or "")
    done(nil, why ~= "" and why or (name .. " failed"))
  end)
end

return M
