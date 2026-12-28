local fn = vim.fn
local opt = vim.opt
local utils = require("utils")

vim.o.cmdheight = 0 -- Hide command line unless needed

-- ── UI / appearance ───────────────────────────────────────────────────────────
opt.number = true
opt.signcolumn = "yes:2"
opt.relativenumber = true
opt.cursorline = true
opt.wrap = false
opt.scrolloff = 8
opt.sidescrolloff = 8
opt.termguicolors = true
opt.showmode = false
opt.laststatus = 3
opt.winborder = "rounded"
opt.guicursor = { -- from old: fine‑tuned cursor shapes
  "n-sm:block",
  "v:hor50",
  "i-c-ci-cr-ve:ver10-InsertCursor",
  "o-r:hor50",
}

opt.statuscolumn = "%l%s"
opt.shortmess = table.concat({ -- Use abbreviations and short messages in command menu line.
  "f", -- Use "(3 of 5)" instead of "(file 3 of 5)".
  "i", -- Use "[noeol]" instead of "[Incomplete last line]".
  "l", -- Use "999L, 888C" instead of "999 lines, 888 characters".
  "m", -- Use "[+]" instead of "[Modified]".
  "n", -- Use "[New]" instead of "[New File]".
  "r", -- Use "[RO]" instead of "[readonly]".
  "w", -- Use "[w]", "[a]" instead of "written", "appended".
  "x", -- Use "[dos]", "[unix]", "[mac]" instead of "[dos format]", "[unix format]", "[mac format]".
  "o", -- Overwrite message for writing a file with subsequent message.
  "O", -- Message for reading a file overwrites any previous message.
  "s", -- Disable "search hit BOTTOM, continuing at TOP" such messages.
  "t", -- Truncate file message at the start if it is too long.
  "T", -- Truncate other messages in the middle if they are too long.
  "I", -- Don't give the :intro message when starting.
  "c", -- Don't give ins-completion-menu messages.
  "F", -- Don't give the file info when editing a file.
  "W", -- Don't give "written" or "[w]" when writing a file.
})

-- [0.12-new] 'pumborder' adds a border around the completion popup menu.
opt.pumborder = "rounded"
opt.pummaxwidth = 50

-- ── Completion ────────────────────────────────────────────────────────────────
opt.autocomplete = false -- blink.cmp handles completion
opt.completeopt = "menuone,noselect,popup,nearest"
opt.complete = ".,w,b,u,t,i,F,o"

-- ── Indentation ───────────────────────────────────────────────────────────────
opt.tabstop = 2
opt.shiftwidth = 2
opt.softtabstop = 2
opt.expandtab = true
opt.smartindent = true

-- ── Search ────────────────────────────────────────────────────────────────────
opt.ignorecase = true
opt.smartcase = true
opt.inccommand = "split" -- from old: live substitution preview

-- [0.12-new] 'maxsearchcount' caps searchcount() results
opt.maxsearchcount = 999

-- ── Files / persistence ───────────────────────────────────────────────────────
local data_dir = fn.stdpath("data")
local undo_dir = data_dir .. "/undo"

opt.backup = false
opt.writebackup = false
opt.swapfile = false
opt.undofile = utils.ensure_writable_dir(undo_dir)
opt.undodir = undo_dir
opt.sessionoptions = "blank,buffers,curdir,folds,help,tabpages,winsize,localoptions,skiprtp"
opt.autowriteall = true

-- [0.12-changed] 'shada' default excludes /tmp etc.
opt.shada = "!,'100,<50,s10,h,r/tmp,r/private"
if not utils.ensure_writable_dir(data_dir) then
  opt.shadafile = "NONE"
end

-- quickfix stack size
opt.chistory = 10
opt.lhistory = 10

-- ── Diff ─────────────────────────────────────────────────────────────────────
opt.diffopt = "internal,filler,closeoff,indent-heuristic,inline:char"

-- ── Fills & list chars ────────────────────────────────────────────────────────
-- Merged: old fillchars + new 'foldinner' (0.12)
opt.fillchars = {
  fold = " ",
  foldopen = "",
  foldclose = "",
  foldsep = " ",
  diff = "╱",
  eob = " ",
  horiz = "━",
  horizup = "┻",
  horizdown = "┳",
  vert = "┃",
  vertleft = "┫",
  vertright = "┣",
  verthoriz = "╋",
  foldinner = "│", -- [0.12-new]
}

opt.list = true
opt.listchars = { -- from old, fully functional
  tab = "» ",
  trail = "·",
  nbsp = "␣",
  extends = "›",
  precedes = "‹",
  conceal = "",
}
opt.showbreak = "↪ " -- from old

-- ── Splits / windows ─────────────────────────────────────────────────────────
opt.splitright = true
opt.splitbelow = true
-- When closing a window, jump to last used one (from old)
vim.opt.tabclose:append("uselast")

-- ── Performance ───────────────────────────────────────────────────────────────
opt.updatetime = 250 -- old used 250 (faster than new's 300)
opt.timeoutlen = 300 -- old used 300 (new used 400)
opt.synmaxcol = 300

-- ── Clipboard ────────────────────────────────────────────────────────────────
if not vim.env.SSH_TTY then
  -- Provider detection probes clipboard tools along every PATH entry (~70 ms
  -- here, right before the first screen).  Windows builds ship win32yank
  -- next to nvim.exe, which detection would pick anyway: name it directly.
  if vim.g.clipboard == nil and fn.has("win32") == 1 then
    local bundled = vim.fs.joinpath(vim.fs.dirname(vim.v.progpath), "win32yank.exe")
    if vim.uv.fs_stat(bundled) then
      vim.g.clipboard = "win32yank"
    end
  end
  opt.clipboard = "unnamedplus"
end

-- ── Message options ───────────────────────────────────────────────────────────
opt.messagesopt = "hit-enter,history:500,progress:c"

-- ── 'exrc' (project-local config) ────────────────────────────────────────────
opt.exrc = true

-- ── Python 3 provider ────────────────────────────────────────────────────────
-- ftplugin/python.vim calls has('python3'); its detection runs every python on
-- PATH synchronously (~0.9 s here: the PATH pythons are Store stubs).  A
-- background probe after startup caches the answer per PATH; later starts use
-- it: "none" disables the provider (what detection would conclude anyway),
-- "ok" names the interpreter so detection skips the search.  The probe re-runs
-- every start, so installing pynvim is picked up on the next start.
do
  local cache = vim.fs.joinpath(fn.stdpath("cache"), "python3-provider")
  local path_key = fn.sha256(vim.env.PATH or "")
  if vim.g.python3_host_prog == nil and vim.g.loaded_python3_provider == nil then
    local f = io.open(cache, "r")
    if f then
      local key, state, exe = (f:read("*a") or ""):match("^(%x+)\t(%a+)\t?(.*)$")
      f:close()
      if key == path_key then
        if state == "none" then
          vim.g.loaded_python3_provider = 0
        elseif state == "ok" and exe ~= "" and vim.uv.fs_stat(exe) then
          vim.g.python3_host_prog = exe
        end
      end
    end
  end

  local function probe()
    -- By name, and it says itself where it is: exepath() blocks for 80 ms each.
    local candidates = { "python3", "python" }
    local function write(state, exe)
      pcall(function()
        local out = assert(io.open(cache, "w"))
        out:write(path_key .. "\t" .. state .. "\t" .. (exe or ""))
        out:close()
      end)
    end
    local function try(i)
      local exe = candidates[i]
      if not exe then
        write("none")
        return
      end
      local code = "import pynvim, sys; sys.stdout.write(sys.executable)"
      local started = pcall(vim.system, { exe, "-c", code }, { timeout = 10000 }, function(res)
        if res.code == 0 and res.stdout ~= "" then
          write("ok", res.stdout)
        else
          try(i + 1)
        end
      end)
      if not started then
        try(i + 1)
      end
    end
    try(1)
  end

  vim.api.nvim_create_autocmd("User", {
    pattern = "LoaderDeferredDone",
    once = true,
    callback = function()
      vim.defer_fn(probe, 3000)
    end,
  })
end

-- ── Deferred builtin plugins ─────────────────────────────────────────────────
-- matchit (~5.6 ms) is not needed for the first screen; load it once deferred
-- setup has finished.  Until then `%` uses the builtin pair jumping.
if vim.g.loaded_matchit == nil then
  vim.g.loaded_matchit = 1
  vim.api.nvim_create_autocmd("User", {
    pattern = "LoaderDeferredDone",
    once = true,
    callback = function()
      vim.g.loaded_matchit = nil
      pcall(vim.cmd.packadd, "matchit")
    end,
  })
end

-- ── Misc ─────────────────────────────────────────────────────────────────────
opt.mouse = "a"
opt.linebreak = true
opt.spelllang = "en_us"
opt.showtabline = 2 -- from old
opt.confirm = true -- ask to save on quit with unsaved changes

-- ── Wildmenu / wildchar ───────────────────────────────────────────────────────
opt.wildmode = "longest:full,full"
opt.wildignore = "*.o,*.pyc,*/.git/*,*/node_modules/*"

-- ── Plugin / framework globals ───────────────────────────────────────────────
vim.g.have_nerd_font = true -- from old

-- Disable built‑in netrw (old config)
vim.g.loaded_netrw = 1
vim.g.loaded_netrwPlugin = 1

-- ── Shell configuration ───────────────────────────────────────────────────────
-- Prefers PowerShell (pwsh / powershell) for Neovim's internal commands, external tools,
-- and :terminal to ensure proper escaping and compatibility with Windows paths.
opt.shelltemp = false
opt.shellquote = ""
opt.shellxquote = ""
opt.shellxescape = ""

-- executable() walks every PATH entry × PATHEXT (~22 ms for "pwsh" here), so
-- the choice is cached per PATH: one small read + one stat on later starts.
local function detect_powershell()
  local cache = vim.fs.joinpath(fn.stdpath("cache"), "shell-choice")
  local path_key = fn.sha256(vim.env.PATH or "")
  local f = io.open(cache, "r")
  if f then
    local key, name, exe = (f:read("*a") or ""):match("^(%x+)\t([%w_]+)\t(.+)$")
    f:close()
    if key == path_key and exe and vim.uv.fs_stat(exe) then
      return name
    end
  end
  for _, name in ipairs({ "pwsh", "powershell" }) do
    local exe = fn.exepath(name)
    if exe ~= "" then
      pcall(function()
        local out = assert(io.open(cache, "w"))
        out:write(path_key .. "\t" .. name .. "\t" .. exe)
        out:close()
      end)
      return name
    end
  end
  return nil
end

local powershell = detect_powershell()

if powershell then
  opt.shell = powershell
  opt.shellcmdflag =
    "-NoLogo -NoProfile -ExecutionPolicy RemoteSigned -Command [Console]::InputEncoding=[Console]::OutputEncoding=[System.Text.UTF8Encoding]::new();$PSDefaultParameterValues['Out-File:Encoding']='utf8';$PSStyle.OutputRendering='plaintext';Remove-Alias -Force -ErrorAction SilentlyContinue tee;"
  opt.shellredir = '2>&1 | %%{ "$_" } | Out-File %s; exit $LastExitCode'
  opt.shellpipe = '2>&1 | %%{ "$_" } | tee %s; exit $LastExitCode'
end

vim.filetype.add({
  filename = {
    [".env"] = "dotenv",
  },
  pattern = {
    ["[jt]sconfig.*.json"] = "jsonc",
    -- .env.local, .env.production, …
    -- (priority beats Neovim's own "env" pattern for these names)
    [".*/%.env%.[%w_.-]+"] = { "dotenv", { priority = 10 } },
  },
})
