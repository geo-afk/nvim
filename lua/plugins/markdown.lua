-- Only found, not started (`packadd!`): it takes over the open file as it
-- starts, and what hides text is changed before that.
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

vim.cmd.packadd("markview.nvim")

local markview = require("markview")

--------------------------------------------------------------------------------
-- SETUP
--------------------------------------------------------------------------------

markview.setup({
  ------------------------------------------------------------------------------
  -- EXPERIMENTAL
  ------------------------------------------------------------------------------
  experimental = {
    check_rtp_message = true,

    file_open_command = nil,

    linewise_ignore_org_indent = false,

    list_empty_line_tolerance = 1,

    max_file_length = 50000,

    read_chunk_size = 10000,

    hybrid_mode = false,

    debounce = 50,

    prefer_nvim = true,

    date_formats = {
      "%Y-%m-%d",
      "%d-%m-%Y",
      "%m/%d/%Y",
    },

    date_time_formats = {
      "%Y-%m-%d %H:%M",
      "%d-%m-%Y %H:%M",
    },
  },

  ------------------------------------------------------------------------------
  -- PREVIEW
  ------------------------------------------------------------------------------
  preview = {
    enable = true,

    icon_provider = "internal",

    filetypes = {
      "markdown",
      "quarto",
      "rmd",
      "typst",
    },

    ignore_buftypes = {
      "nofile",
      "prompt",
      "help",
      "terminal",
    },

    modes = { "n", "no", "c" },

    hybrid_modes = { "n" },

    linewise_hybrid_mode = true,

    max_buf_lines = 50000,

    min_buf_lines = 1,

    debounce = 50,
  },

  ------------------------------------------------------------------------------
  -- MARKDOWN
  ------------------------------------------------------------------------------
  markdown = {
    enable = true,

    ----------------------------------------------------------------------------
    -- HEADINGS
    ----------------------------------------------------------------------------
    headings = {
      enable = true,

      shift_width = 0,

      heading_1 = {
        style = "icon",
        icon = "󰼏 ",
        hl = "MarkviewHeading1",
      },

      heading_2 = {
        style = "icon",
        icon = "󰎨 ",
        hl = "MarkviewHeading2",
      },

      heading_3 = {
        style = "icon",
        icon = "󰼑 ",
        hl = "MarkviewHeading3",
      },

      heading_4 = {
        style = "icon",
        icon = "󰎲 ",
        hl = "MarkviewHeading4",
      },

      heading_5 = {
        style = "icon",
        icon = "󰼓 ",
        hl = "MarkviewHeading5",
      },

      heading_6 = {
        style = "icon",
        icon = "󰎴 ",
        hl = "MarkviewHeading6",
      },
    },

    ----------------------------------------------------------------------------
    -- HORIZONTAL RULES
    ----------------------------------------------------------------------------
    horizontal_rules = {
      enable = true,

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

    ----------------------------------------------------------------------------
    -- CODE BLOCKS
    ----------------------------------------------------------------------------
    code_blocks = {
      enable = true,

      style = "language",

      min_width = 60,

      pad_amount = 2,

      language_direction = "right",

      sign = true,

      icons = true,

      default = "󰆍",

      border_hl = "FloatBorder",

      info_hl = "Title",
    },

    ----------------------------------------------------------------------------
    -- BLOCK QUOTES
    ----------------------------------------------------------------------------
    block_quotes = {
      enable = true,

      default = {
        border = "▋",
        hl = "Comment",
      },

      note = {
        border = "󰋽 ",
        hl = "DiagnosticInfo",
      },

      tip = {
        border = "󰌶 ",
        hl = "DiagnosticHint",
      },

      important = {
        border = "󰅾 ",
        hl = "DiagnosticWarn",
      },

      warning = {
        border = "󰀪 ",
        hl = "DiagnosticWarn",
      },

      caution = {
        border = "󰳦 ",
        hl = "DiagnosticError",
      },
    },

    ----------------------------------------------------------------------------
    -- CHECKBOXES
    ----------------------------------------------------------------------------
    checkboxes = {
      enable = true,

      checked = {
        text = "󰄲",
        hl = "DiagnosticOk",
      },

      unchecked = {
        text = "󰄱",
        hl = "DiagnosticHint",
      },

      custom = {
        todo = {
          raw = "[-]",
          rendered = "󰥔",
          hl = "DiagnosticWarn",
        },

        cancelled = {
          raw = "[/]",
          rendered = "󰜺",
          hl = "DiagnosticError",
        },
      },
    },

    ----------------------------------------------------------------------------
    -- TABLES
    ----------------------------------------------------------------------------
    tables = {
      enable = true,

      style = "full",

      use_virt_lines = true,
    },

    ----------------------------------------------------------------------------
    -- LISTS
    ----------------------------------------------------------------------------
    lists = {
      enable = true,

      shift_width = 2,

      marker_minus = {
        text = "•",
        hl = "MarkviewListItemMinus",
      },

      marker_plus = {
        text = "◦",
        hl = "MarkviewListItemPlus",
      },

      marker_star = {
        text = "▪",
        hl = "MarkviewListItemStar",
      },
    },

    ----------------------------------------------------------------------------
    -- INLINE CODE
    ----------------------------------------------------------------------------
    inline_codes = {
      enable = true,

      hl = "String",

      corner_left = " ",
      corner_right = " ",
    },

    ----------------------------------------------------------------------------
    -- LINKS
    ----------------------------------------------------------------------------
    links = {
      enable = true,

      hyperlinks = {
        icon = "󰌹 ",
        hl = "Underlined",
      },

      images = {
        icon = "󰥶 ",
        hl = "Special",
      },

      emails = {
        icon = "󰀓 ",
        hl = "Directory",
      },
    },
  },

  ------------------------------------------------------------------------------
  -- MARKDOWN INLINE
  ------------------------------------------------------------------------------
  markdown_inline = {
    enable = true,

    inline_codes = {
      enable = true,
    },

    hyperlinks = {
      enable = true,
    },

    images = {
      enable = true,
    },

    internal_links = {
      enable = true,
    },

    emails = {
      enable = true,
    },

    uri_autolinks = {
      enable = true,
    },

    html_entities = {
      enable = true,
    },
  },

  ------------------------------------------------------------------------------
  -- HTML
  ------------------------------------------------------------------------------
  html = {
    enable = true,

    container_elements = {
      "div",
      "section",
      "article",
      "details",
    },

    headings = {
      "h1",
      "h2",
      "h3",
      "h4",
      "h5",
      "h6",
    },

    void_elements = {
      "br",
      "hr",
      "img",
      "input",
    },
  },

  ------------------------------------------------------------------------------
  -- LATEX
  ------------------------------------------------------------------------------
  latex = {
    enable = true,

    blocks = {
      enable = true,
    },

    inlines = {
      enable = true,
    },

    commands = {
      enable = true,
    },

    escapes = {
      enable = true,
    },

    fonts = {
      enable = true,
    },

    parenthesis = {
      enable = true,
    },

    subscripts = {
      enable = true,
    },

    superscripts = {
      enable = true,
    },

    symbols = {
      enable = true,
    },

    texts = {
      enable = true,
    },
  },

  ------------------------------------------------------------------------------
  -- TYPST
  ------------------------------------------------------------------------------
  typst = {
    enable = true,
  },

  ------------------------------------------------------------------------------
  -- YAML
  ------------------------------------------------------------------------------
  yaml = {
    enable = true,
  },

  ------------------------------------------------------------------------------
  -- CUSTOM RENDERERS
  ------------------------------------------------------------------------------
  renderers = {
    markdown = function() end,
    html = function() end,
    latex = function() end,
  },
})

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
