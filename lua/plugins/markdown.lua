-- Only found, not started (`packadd!`): it takes over the open file as it
-- starts, and has to know the settings below by then.
vim.pack.add({
  {
    src = "https://github.com/OXY2DEV/markview.nvim",
  },
}, {
  load = function(plugin)
    vim.cmd.packadd({ plugin.spec.name, bang = true })
  end,
})

local ok, spec = pcall(require, "markview.spec")

if not ok then
  return
end

--------------------------------------------------------------------------------
-- CONCEALING
--------------------------------------------------------------------------------

-- Markview hides text with `vim.wo[win]`, which is `:set`: the next file opened
-- in that window started with it too, and a JSON file had no quotes.  Its own
-- callbacks run as they are, then the window's default is put back.
local callbacks = spec.config.preview.callbacks
for name, callback in pairs(callbacks) do
  callbacks[name] = function(buf, wins, ...)
    local before = {}
    for _, win in ipairs(type(wins) == "table" and wins or {}) do
      before[win] = vim.api.nvim_win_call(win, function()
        return { vim.go.conceallevel, vim.go.concealcursor }
      end)
    end
    callback(buf, wins, ...)
    for win, default in pairs(before) do
      vim.api.nvim_win_call(win, function()
        vim.go.conceallevel, vim.go.concealcursor = default[1], default[2]
      end)
    end
  end
end

--------------------------------------------------------------------------------
-- SETUP
--------------------------------------------------------------------------------

-- Only what differs from Markview's own settings, which are in its
-- lua/markview/config/*.lua.  A name it does not know is ignored in silence.
--
-- Do not copy a whole section here: Markview fills in the rest of a section
-- (`markdown`, `markdown_inline`, `html` …) only when the number of entries in
-- it is not the same as in its own, and draws next to nothing otherwise.
require("markview").setup({
  experimental = {
    list_empty_line_tolerance = 1,
    prefer_nvim = true,
    read_chunk_size = 10000,
  },

  preview = {
    filetypes = { "markdown" },
    ignore_buftypes = { "nofile", "prompt", "help", "terminal" },

    -- The line the cursor is on is shown as it was written.
    hybrid_modes = { "n" },
    linewise_hybrid_mode = true,

    max_buf_lines = 50000,
    debounce = 50,
  },

  markdown = {
    headings = {
      shift_width = 0,

      heading_1 = { icon = "󰼏 " },
      heading_2 = { icon = "󰎨 " },
      heading_3 = { icon = "󰼑 " },
      heading_4 = { icon = "󰎲 " },
      heading_5 = { icon = "󰼓 " },
      heading_6 = { icon = "󰎴 " },
    },

    horizontal_rules = {
      parts = {
        {
          type = "repeating",
          repeat_amount = function()
            return vim.o.columns
          end,
          text = "─",
        },
      },
    },

    block_quotes = {
      default = { hl = "Comment" },

      NOTE = { border = "󰋽 ", hl = "DiagnosticInfo" },
      TIP = { border = "󰌶 ", hl = "DiagnosticHint" },
      IMPORTANT = { border = "󰅾 ", hl = "DiagnosticWarn" },
      WARNING = { border = "󰀪 ", hl = "DiagnosticWarn" },
      CAUTION = { border = "󰳦 ", hl = "DiagnosticError" },
    },

    tables = {
      -- Borders on lines of their own, also without a blank line around it.
      use_virt_lines = true,
    },

    list_items = {
      shift_width = 2,

      marker_minus = { text = "•" },
      marker_plus = { text = "◦" },
      marker_star = { text = "▪" },
    },
  },

  markdown_inline = {
    checkboxes = {
      checked = { text = "󰄲", hl = "DiagnosticOk" },
      unchecked = { text = "󰄱", hl = "DiagnosticHint" },

      ["-"] = { text = "󰥔", hl = "DiagnosticWarn", scope_hl = "DiagnosticWarn" }, -- to do
      ["/"] = { text = "󰜺", hl = "DiagnosticError" }, -- cancelled
    },

    inline_codes = { hl = "String" },

    hyperlinks = { default = { icon = "󰌹 ", hl = "Underlined" } },
    images = { default = { icon = "󰥶 ", hl = "Special" } },
    emails = { default = { icon = "󰀓 ", hl = "Directory" } },
  },
})

vim.cmd.packadd("markview.nvim")

--------------------------------------------------------------------------------
-- MARKDOWN BUFFERS ONLY
--------------------------------------------------------------------------------

-- Set for all of Neovim, these were there in every file opened after it.

local keys = {
  { "<leader>mv", "toggle", "Toggle Markview" },
  { "<leader>ms", "splitToggle", "Toggle split preview" },
  { "<leader>mh", "hybridToggle", "Toggle hybrid mode" },
  { "<leader>me", "enable", "Enable Markview" },
  { "<leader>md", "disable", "Disable Markview" },
}

local function attach(buf)
  if vim.b[buf].markview_keys then
    return
  end
  vim.b[buf].markview_keys = true

  for _, key in ipairs(keys) do
    vim.keymap.set("n", key[1], "<cmd>Markview " .. key[2] .. "<CR>", { buffer = buf, desc = key[3] })
  end
  local wk_ok, wk = pcall(require, "which-key")
  if wk_ok then
    wk.add({ { "<leader>m", group = "Markview", icon = { icon = "󰽉 ", hl = "MiniIconsYellow" }, buffer = buf } })
  end
end

vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("MarkviewKeys", { clear = true }),
  pattern = "markdown",
  desc = "Markview keys",
  callback = function(ev)
    attach(ev.buf)
  end,
})

-- The file that loaded this has had its FileType event already.
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "markdown" then
    attach(buf)
  end
end
