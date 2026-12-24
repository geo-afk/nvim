local augroup = vim.api.nvim_create_augroup
local autocmd = vim.api.nvim_create_autocmd

local G = augroup("nvim12_config", { clear = true })
local QC = augroup("QuickClose", { clear = true })
local RS = augroup("ResizeSplits", { clear = true })
local AQ = augroup("AutoQuickfix", { clear = true })

-- ── Angular: project setup ────────────────────────────────────────────────────
autocmd("FileType", {
  group = G,
  pattern = { "typescript", "html" },
  callback = function(ev)
    local utils = require("utils")
    if not utils.is_angular_project(ev.buf) then
      return
    end

    -- Toggle .ts ↔ .html
    vim.keymap.set("n", "<leader>at", function()
      local name = vim.api.nvim_buf_get_name(0)
      if name:match("%.ts$") then
        vim.cmd("edit " .. name:gsub("%.ts$", ".html"))
      elseif name:match("%.html$") then
        vim.cmd("edit " .. name:gsub("%.html$", ".ts"))
      end
    end, { buffer = ev.buf, desc = "Toggle Angular .ts ↔ .html" })

    -- Start Treesitter for Angular templates
    if ev.match == "html" and utils.should_use_angular_parser(vim.api.nvim_buf_get_name(ev.buf)) then
      pcall(vim.treesitter.start, ev.buf, "angular")
    end
  end,
})

-- ── Relative numbers toggle in insert mode ────────────────────────────────────
--
-- InsertLeave may run after a prompt float has closed and focus has already
-- returned to another window. Never use an implicit `setlocal` here: number
-- options are window-local, so that would mutate whichever window is current
-- at callback time (including the explorer). Record and restore the exact
-- regular edit window that entered Insert mode instead.
local insert_number_state = {}

autocmd("InsertEnter", {
  group = G,
  callback = function(ev)
    local win = vim.api.nvim_get_current_win()
    if not (win and vim.api.nvim_win_is_valid(win)) then
      return
    end
    if vim.api.nvim_win_get_buf(win) ~= ev.buf or vim.bo[ev.buf].buftype ~= "" then
      return
    end
    if not vim.wo[win].number then
      return
    end
    insert_number_state[ev.buf] = {
      win = win,
      relativenumber = vim.wo[win].relativenumber,
    }
    vim.api.nvim_set_option_value("relativenumber", false, { win = win })
  end,
})

autocmd("InsertLeave", {
  group = G,
  callback = function(ev)
    local state = insert_number_state[ev.buf]
    insert_number_state[ev.buf] = nil
    if not state or not vim.api.nvim_win_is_valid(state.win) then
      return
    end
    if vim.api.nvim_win_get_buf(state.win) ~= ev.buf then
      return
    end
    vim.api.nvim_set_option_value("relativenumber", state.relativenumber, { win = state.win })
  end,
})

-- ── Spell for prose files ─────────────────────────────────────────────────────
-- By filetype (not file pattern); uses the global 'spelllang' (options.lua).
autocmd("FileType", {
  group = G,
  pattern = { "text", "markdown", "tex", "plaintex" },
  callback = function()
    vim.opt_local.spell = true
  end,
})

-- ── Yank highlight ────────────────────────────────────────────────────────────
autocmd("TextYankPost", {
  group = G,
  callback = function()
    vim.hl.hl_op({ higroup = "IncSearch", timeout = 150 })
  end,
})

-- ── Strip trailing whitespace (non-binary, <1 MB) ────────────────────────────
autocmd("BufWritePre", {
  group = G,
  pattern = "*",
  callback = function(ev)
    local bo = vim.bo[ev.buf]
    if bo.binary or bo.buftype ~= "" then
      return
    end
    -- Markdown: two trailing spaces are a hard line break.
    if bo.filetype == "markdown" then
      return
    end
    local stats = vim.uv.fs_stat(vim.api.nvim_buf_get_name(ev.buf))
    if stats and stats.size > 1024 * 1024 then
      return
    end
    local pos = vim.api.nvim_win_get_cursor(0)
    vim.cmd("silent! lockmarks keepjumps %s/\\s\\+$//e")
    vim.api.nvim_win_set_cursor(0, pos)
  end,
})

-- ── Restore cursor to last position ──────────────────────────────────────────
autocmd("BufReadPost", {
  group = G,
  callback = function()
    local mark = vim.api.nvim_buf_get_mark(0, '"')
    if mark[1] > 0 and mark[1] <= vim.api.nvim_buf_line_count(0) then
      vim.api.nvim_win_set_cursor(0, mark)
    end
  end,
})

-- ── Auto-resize splits ────────────────────────────────────────────────────────
-- `tabdo` leaves the last tab current, so return to the tab we started on.
autocmd("VimResized", {
  group = RS,
  callback = function()
    local tab = vim.api.nvim_get_current_tabpage()
    vim.cmd("tabdo wincmd =")
    if vim.api.nvim_tabpage_is_valid(tab) then
      vim.api.nvim_set_current_tabpage(tab)
    end
  end,
})

-- ── Disable auto-comment on new lines ────────────────────────────────────────
autocmd("FileType", {
  group = G,
  callback = function()
    vim.opt_local.formatoptions:remove({ "c", "r", "o" })
  end,
})

-- ── TabClosedPre: warn about unsaved buffers (0.12-new) ──────────────────────
autocmd("TabClosedPre", {
  group = G,
  desc = "[0.12] Warn on unsaved buffers before tab close",
  callback = function(ev)
    local tabnr = ev.data and ev.data.tabnr
    if not tabnr then
      return
    end
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tabnr)) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.bo[buf].modified then
        vim.notify(("Tab %d has unsaved changes in buffer %d"):format(tabnr, buf), vim.log.levels.WARN)
      end
    end
  end,
})

-- ── LSP progress via nvim_echo (0.12-enhanced) ───────────────────────────────
autocmd("LspProgress", {
  group = G,
  desc = "[0.12] LSP progress via nvim_echo",
  callback = function(ev)
    local ok, value = pcall(function()
      return ev.data.params.value
    end)
    if not ok or not value then
      return
    end
    vim.api.nvim_echo({ { value.message or "", "Comment" } }, false, {
      id = "lsp." .. ev.data.client_id,
      kind = "progress",
      source = "vim.lsp",
      title = value.title,
      status = value.kind ~= "end" and "running" or "success",
      percent = value.percentage,
    })
  end,
})

-- ── 0.12 highlight groups, derived from the active colorscheme ──────────────
-- (Previously hard-coded tokyonight hex values, applied on top of astrodark.)
autocmd("ColorScheme", {
  group = G,
  pattern = "*",
  callback = function()
    local function get(name)
      return vim.api.nvim_get_hl(0, { name = name, link = false })
    end
    local diff_add, diff_text, warn = get("DiffAdd"), get("DiffText"), get("DiagnosticWarn")
    vim.api.nvim_set_hl(0, "DiffTextAdd", { bg = diff_text.bg or diff_add.bg, fg = diff_add.fg, bold = true })
    vim.api.nvim_set_hl(0, "SnippetTabstopActive", { underline = true, sp = warn.fg })
    vim.api.nvim_set_hl(0, "PmenuBorder", { link = "FloatBorder" })
    vim.api.nvim_set_hl(0, "PmenuShadow", { link = "FloatShadow" })
  end,
})

vim.api.nvim_exec_autocmds("ColorScheme", { pattern = "*", group = G })

-- ── Quickfix buffer options (text to read, not a code file) ───────────────────
autocmd("FileType", {
  group = G,
  pattern = "qf",
  callback = function(ev)
    vim.bo[ev.buf].buflisted = false
    vim.opt_local.number = false
    vim.opt_local.relativenumber = false
    vim.opt_local.signcolumn = "no"
    vim.opt_local.list = false
  end,
})

-- ── Quick-close utility buffers ───────────────────────────────────────────────
autocmd("FileType", {
  group = QC,
  pattern = {
    "qf",
    "help",
    "man",
    "dap-float",
    "dapui_*",
    "PlenaryTestPopup",
    "checkhealth",
    "lspinfo",
    "neotest-output",
    "neotest-summary",
    "neotest-output-panel",
    "logsummary",
    "cacert",
    "gitlabci",
    "springstructure",
  },
  callback = function(ev)
    vim.bo[ev.buf].buflisted = false
    vim.keymap.set(
      "n",
      "q",
      "<cmd>close<CR>",
      { buffer = ev.buf, silent = true, noremap = true, desc = "Close buffer" }
    )
  end,
})

-- ── Environment Files (.env) ──────────────────────────────────────────────────
-- The dotenv filetype is registered in options.lua (vim.filetype.add); secrets
-- files get no diagnostics.
autocmd("FileType", {
  group = G,
  pattern = "dotenv",
  callback = function(ev)
    vim.diagnostic.enable(false, { bufnr = ev.buf })
  end,
})

-- ── Auto-open quickfix ────────────────────────────────────────────────────────
autocmd("QuickFixCmdPost", {
  group = AQ,
  pattern = "[^l]*",
  command = "cwindow",
})

-- ── Matching brackets, when the cursor rests ────────────────────────────────
-- Neovim looks for the other bracket on every cursor move and scroll, asking
-- Treesitter about each bracket on the way: 10-30 ms a step in TypeScript.
-- Passing over a line needs no match, so the last one is taken away at once
-- and the next is looked for after a short pause.  (0.12 has no such module.)
vim.schedule(function()
  local ok, matchparen = pcall(require, "nvim.matchparen")
  if not (ok and matchparen.highlight_matching_pair and matchparen.remove_matches) then
    return
  end
  local find = matchparen.highlight_matching_pair
  local when_still = require("ui.debounce")(60, function(win)
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_get_current_win() == win then
      find(win)
    end
  end)
  matchparen.highlight_matching_pair = function(win)
    win = win or vim.api.nvim_get_current_win()
    matchparen.remove_matches(win)
    when_still(win)
  end
end)

-- ── Panels after a restart or a restored session ─────────────────────────────
require("utils.session_panels").setup()
