-- =============================================================================
--  custom/bigfile.lua  ·  files too large for the whole configuration
--
--  Neovim reads a 130 MB file in under a second.  What freezes it is what then
--  looks at the text: Treesitter parses all of it and every language server is
--  sent a copy.  So, by size on disk, before anything is read:
--
--    ASK_BYTES and up    nothing is read; the buffer says how large the file is
--                        and offers to open it, show its beginning or close it
--    LIGHT_BYTES and up  opened in light mode: the filetype is "bigfile", which
--    (or minified)       no parser, server, linter or formatter is set up for
--
--  :BigFileFull gives a light buffer its real filetype and all that goes with it.
-- =============================================================================
local api = vim.api
local M = {}

M.ASK_BYTES = 50 * 1024 * 1024
M.LIGHT_BYTES = 4 * 1024 * 1024
--- Smaller files are light too when their lines are this long on average.
M.LONG_LINE = 1000
M.LONG_LINE_BYTES = 256 * 1024
--- How much of the beginning is shown.
M.HEAD_BYTES = 1024 * 1024
M.HEAD_LINES = 10000

local SAMPLE_BYTES = 64 * 1024
local KEYS = { "o", "<CR>", "p", "q" }

local ns = api.nvim_create_namespace("bigfile")
local group

--- @return integer|nil size  of a regular file
local function size_of(path)
  if path == "" or path:find("^%a[%w+.-]+://") then
    return nil
  end
  local stat = vim.uv.fs_stat(path)
  return stat and stat.type == "file" and stat.size or nil
end

local function read_head(path, bytes)
  local file = io.open(path, "rb")
  if not file then
    return ""
  end
  local text = file:read(bytes) or ""
  file:close()
  return text
end

local function bytes_per_line(path)
  local text = read_head(path, SAMPLE_BYTES)
  local _, breaks = text:gsub("\n", "")
  return math.max(#text, 1) / math.max(breaks, 1)
end

local function megabytes(size)
  return ("%.1f MB"):format(size / 1024 / 1024)
end

local function count(n)
  if n >= 1e6 then
    return ("%.1f million"):format(n / 1e6)
  end
  return n >= 1e3 and ("%d thousand"):format(n / 1e3) or tostring(math.floor(n))
end

--- Whether something else reads this kind of file its own way (pictures, zips).
local function has_own_reader(path)
  path = path:gsub("\\", "/")
  for _, au in ipairs(api.nvim_get_autocmds({ event = "BufReadCmd" })) do
    if not au.buflocal then
      local subject = au.pattern:find("/", 1, true) and path or vim.fs.basename(path)
      if vim.fn.match(subject, vim.fn.glob2regpat(au.pattern)) >= 0 then
        return true
      end
    end
  end
  return false
end

-- ── Asking ───────────────────────────────────────────────────────────────────

--- Fill `buf` with text that stands in for the file and cannot be saved over it.
local function stand_in(buf, lines)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].swapfile = false
  vim.bo[buf].undofile = false
  vim.bo[buf].modifiable = true
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
end

local function release(buf)
  api.nvim_clear_autocmds({ group = group, event = "BufReadCmd", buffer = buf })
  for _, key in ipairs(KEYS) do
    pcall(vim.keymap.del, "n", key, { buffer = buf })
  end
end

--- Read the whole file into `buf`, in light mode.
function M.open(buf)
  release(buf)
  pcall(vim.treesitter.stop, buf)
  vim.bo[buf].modifiable = true
  vim.bo[buf].buftype = ""
  -- 0: the stand-in text must not be what `u` goes back to.
  local undoreload = vim.o.undoreload
  vim.o.undoreload = 0
  local ok, err = pcall(api.nvim_buf_call, buf, function()
    vim.cmd("edit!")
  end)
  vim.o.undoreload = undoreload
  if not ok then
    vim.notify("Could not open the file: " .. tostring(err), vim.log.levels.ERROR)
  end
end

--- Show the beginning of the file, to read only.
function M.head(buf)
  local path = api.nvim_buf_get_name(buf)
  local text = read_head(path, M.HEAD_BYTES)
  local lines = vim.split(text, "\r?\n")
  if #lines > 1 then
    lines[#lines] = nil -- cut off part way, or empty after the last break
  end
  lines = vim.list_slice(lines, 1, M.HEAD_LINES)
  stand_in(buf, lines)
  local ft = vim.filetype.match({ filename = path })
  local lang = ft and vim.treesitter.language.get_lang(ft)
  if lang and bytes_per_line(path) < M.LONG_LINE then
    pcall(vim.treesitter.start, buf, lang)
  end
  vim.notify(("First %d lines, read only.  o opens the whole file, q closes it."):format(#lines))
end

--- Close the buffer and leave its windows open.
function M.close(buf)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    api.nvim_win_call(win, function()
      local last = vim.fn.bufnr("#")
      if last > 0 and last ~= buf and vim.fn.buflisted(last) == 1 then
        api.nvim_win_set_buf(win, last)
      else
        vim.cmd("enew")
      end
    end)
  end
  if api.nvim_buf_is_valid(buf) then
    api.nvim_buf_delete(buf, { force = true })
  end
end

local function ask(buf)
  local path = api.nvim_buf_get_name(buf)
  local size = size_of(path) or 0
  stand_in(buf, {
    "",
    "  " .. vim.fs.basename(path) .. " is very large",
    "",
    ("  %s, about %s lines.  It has not been read yet."):format(megabytes(size), count(size / bytes_per_line(path))),
    "",
    "  o   Open it in light mode (no Treesitter, language servers or linting)",
    ("  p   Look at the first %d lines, read only"):format(M.HEAD_LINES),
    "  q   Close it",
  })
  api.nvim_buf_set_extmark(buf, ns, 1, 0, { end_row = 2, hl_group = "DiagnosticWarn" })
  for row = 5, 7 do
    api.nvim_buf_set_extmark(buf, ns, row, 2, { end_col = 3, hl_group = "Special" })
  end
  local function map(key, action, desc)
    vim.keymap.set("n", key, function()
      action(buf)
    end, { buffer = buf, nowait = true, desc = "Large file: " .. desc })
  end
  map("o", M.open, "open")
  map("<CR>", M.open, "open")
  map("p", M.head, "show the beginning")
  map("q", M.close, "close")
end

--- Have `buf` ask before it is read, if its file is that large.  Only such
--- buffers get a BufReadCmd: every other file is read by Neovim as ever.
local function guard(buf)
  if not api.nvim_buf_is_valid(buf) or api.nvim_buf_is_loaded(buf) then
    return
  end
  api.nvim_clear_autocmds({ group = group, event = "BufReadCmd", buffer = buf })
  local size = size_of(api.nvim_buf_get_name(buf))
  if not size or size < M.ASK_BYTES then
    return
  end
  api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    buffer = buf,
    desc = "Ask before reading a very large file",
    callback = function(ev)
      if not has_own_reader(api.nvim_buf_get_name(ev.buf)) then
        ask(ev.buf)
      end
    end,
  })
end

-- ── Light mode ───────────────────────────────────────────────────────────────

local function is_light(path)
  local size = size_of(path)
  if not size then
    return false
  end
  return size >= M.LIGHT_BYTES or (size >= M.LONG_LINE_BYTES and bytes_per_line(path) >= M.LONG_LINE), size
end

local function before_read(ev)
  local buf, path = ev.buf, api.nvim_buf_get_name(ev.buf)
  local light = is_light(path)
  if not light then
    vim.b[buf].bigfile = nil
    return
  end
  vim.b[buf].bigfile = true
  vim.bo[buf].swapfile = false
  vim.bo[buf].undofile = false -- it hashes the whole text on every read and write
  -- A full path is looked up before any other filetype rule; nil goes on to them.
  vim.filetype.add({
    filename = {
      [path] = function(_, b)
        return b and vim.b[b].bigfile and "bigfile" or nil
      end,
    },
  })
end

local function after_read(ev)
  if not vim.b[ev.buf].bigfile then
    return
  end
  local size = size_of(api.nvim_buf_get_name(ev.buf)) or 0
  vim.schedule(function()
    vim.notify(
      ("Large file (%s): light mode, without Treesitter or language servers.  :BigFileFull turns them on."):format(
        megabytes(size)
      ),
      vim.log.levels.WARN
    )
  end)
end

--- Give a light buffer its real filetype.
function M.full(buf)
  if not vim.b[buf].bigfile then
    vim.notify("This buffer is not in light mode")
    return
  end
  vim.b[buf].bigfile = nil
  local ft = vim.filetype.match({ buf = buf, filename = api.nvim_buf_get_name(buf) })
  vim.bo[buf].filetype = ft or ""
end

function M.setup()
  group = api.nvim_create_augroup("BigFile", { clear = true })
  -- BufAdd too: a deleted buffer that is opened again asks again.
  api.nvim_create_autocmd({ "BufNew", "BufAdd" }, {
    group = group,
    desc = "Watch for very large files",
    callback = function(ev)
      guard(ev.buf)
    end,
  })
  api.nvim_create_autocmd("BufReadPre", { group = group, desc = "Light mode for large files", callback = before_read })
  api.nvim_create_autocmd("BufReadPost", { group = group, desc = "Say a file is in light mode", callback = after_read })
  api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "bigfile",
    desc = "Nothing that reads every line",
    callback = function()
      vim.opt_local.foldmethod = "manual"
      vim.opt_local.spell = false
    end,
  })
  api.nvim_create_user_command("BigFileFull", function()
    M.full(api.nvim_get_current_buf())
  end, { desc = "Treesitter, language servers and the rest for this large file" })
  -- Files named on the command line have their buffers before this runs.
  for _, buf in ipairs(api.nvim_list_bufs()) do
    guard(buf)
  end
end

return M
