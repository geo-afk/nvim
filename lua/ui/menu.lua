-- ui/menu.lua
-- The right-click menu: what can be done here, as a picker.

local M = {}

-- Detect available context actions (LSP + URL + editing + git)
local function get_context_items()
  local items = {}
  local clients = vim.lsp.get_clients({ bufnr = 0 })

  local function any_client_supports(method)
    for _, client in ipairs(clients) do
      if client:supports_method(method) then
        return true
      end
    end
    return false
  end

  -- Basic editing actions (always available)
  vim.list_extend(items, {
    "Cut line",
    "Copy line",
    "Copy word",
    "Paste",
    "Undo",
    "Redo",
    "Select all",
    "Find word",
    "Replace in line",
  })

  -- Inspect (Treesitter or similar)
  table.insert(items, "Inspect")

  -- LSP actions if available
  if #clients > 0 then
    if any_client_supports("textDocument/hover") then
      table.insert(items, "Hover")
    end
    if any_client_supports("textDocument/signatureHelp") then
      table.insert(items, "Signature help")
    end
    if any_client_supports("textDocument/declaration") then
      table.insert(items, "Go to declaration")
    end
    if any_client_supports("textDocument/definition") then
      table.insert(items, "Go to definition")
    end
    if any_client_supports("textDocument/typeDefinition") then
      table.insert(items, "Go to type definition")
    end
    if any_client_supports("textDocument/implementation") then
      table.insert(items, "Go to implementation")
    end
    if any_client_supports("textDocument/references") then
      table.insert(items, "Find references")
    end
    if any_client_supports("textDocument/rename") then
      table.insert(items, "Rename symbol")
    end
    if any_client_supports("textDocument/codeAction") then
      table.insert(items, "Code actions")
    end
    table.insert(items, "Format document")
  end

  -- Git actions if in a repo. vim.fs.root avoids spawning a blocking process
  -- whenever the context menu is opened.
  local path = vim.api.nvim_buf_get_name(0)
  local in_git = vim.fs.root(path ~= "" and path or vim.uv.cwd(), ".git") ~= nil
  if in_git then
    table.insert(items, "Git blame")
    table.insert(items, "Git status")
    table.insert(items, "Git diff")
  end

  -- Detect URLs on current line
  local line = vim.fn.getline(".")
  for url in line:gmatch("https?://[%w-_%.%?%.:/%+=&%%]+") do
    table.insert(items, "Open URL")
    break -- only one needed
  end

  -- Navigation
  table.insert(items, "Back")

  return items
end

-- Helper function to open URLs
local function open_url(url)
  local sysname = vim.uv.os_uname().sysname:lower()
  local cmd

  if sysname:match("darwin") then
    cmd = { "open", url }
  elseif sysname:match("windows") then
    cmd = { "cmd.exe", "/c", "start", url }
  else
    cmd = { "xdg-open", url }
  end

  vim.fn.jobstart(cmd, { detach = true })
end

-- Define what happens when user selects an item
local function perform_action(item)
  local word = vim.fn.expand("<cword>")
  local line = vim.fn.getline(".")

  -- Optional telescope integration
  local ok, telescope = pcall(require, "telescope.builtin")
  local function safe_telescope(fn)
    if ok then
      fn()
    else
      vim.notify("Telescope not available; using fallback", vim.log.levels.WARN)
    end
  end

  if item == "Cut line" then
    vim.cmd("normal! dd")
  elseif item == "Copy line" then
    vim.fn.setreg("+", line)
    vim.notify("Copied line", vim.log.levels.INFO)
  elseif item == "Copy word" then
    if word ~= "" then
      vim.fn.setreg("+", word)
      vim.notify("Copied word: " .. word, vim.log.levels.INFO)
    end
  elseif item == "Paste" then
    vim.cmd("normal! P")
  elseif item == "Undo" then
    vim.cmd("undo")
  elseif item == "Redo" then
    vim.cmd("redo")
  elseif item == "Select all" then
    vim.cmd("normal! ggVG")
  elseif item == "Find word" then
    if word ~= "" then
      vim.fn.setreg("/", word)
      vim.cmd("normal! n")
    end
  elseif item == "Replace in line" then
    if word ~= "" then
      vim.ui.input({ prompt = "Replace " .. word .. " with: " }, function(new_word)
        if new_word and new_word ~= "" then
          local line_num = vim.fn.line(".")
          -- Replace only in current line
          vim.cmd(line_num .. "s/\\<" .. vim.fn.escape(word, "/\\") .. "\\>/" .. vim.fn.escape(new_word, "/\\") .. "/g")
        end
      end)
    else
      vim.notify("No word under cursor", vim.log.levels.WARN)
    end
  elseif item == "Inspect" then
    vim.cmd("Inspect")
  elseif item == "Hover" then
    vim.lsp.buf.hover()
  elseif item == "Signature help" then
    vim.lsp.buf.signature_help()
  elseif item == "Go to declaration" then
    vim.lsp.buf.declaration()
  elseif item == "Go to definition" then
    vim.lsp.buf.definition()
  elseif item == "Go to type definition" then
    vim.lsp.buf.type_definition()
  elseif item == "Go to implementation" then
    vim.lsp.buf.implementation()
  elseif item == "Find references" then
    if ok then
      safe_telescope(telescope.lsp_references)
    else
      vim.lsp.buf.references()
    end
  elseif item == "Rename symbol" then
    vim.lsp.buf.rename()
  elseif item == "Code actions" then
    vim.lsp.buf.code_action()
  elseif item == "Format document" then
    vim.lsp.buf.format({ async = true })
  elseif item == "Git blame" then
    local gs_ok, gs = pcall(require, "gitsigns")
    if gs_ok then
      gs.blame_line({ full = true })
    elseif pcall(vim.cmd, "Git blame") then
      -- Fugitive available
    else
      vim.cmd("!git blame " .. vim.fn.shellescape(vim.fn.expand("%")))
    end
  elseif item == "Git status" then
    local lg_ok, lg = pcall(require, "custom.lazygit")
    if lg_ok then
      local term_ok, term = pcall(require, "ui.terminal")
      if term_ok then
        term.create_terminal("lazygit")
      else
        vim.cmd("Git")
      end
    elseif pcall(vim.cmd, "Git") then
      -- Fugitive
    else
      vim.cmd("!git status")
    end
  elseif item == "Git diff" then
    local gs_ok, gs = pcall(require, "gitsigns")
    if gs_ok then
      gs.diffthis()
    elseif pcall(vim.cmd, "Gdiffsplit") then
      -- Fugitive
    else
      vim.cmd("!git diff")
    end
  elseif item == "Open URL" then
    -- Extract URL from current line at cursor position
    local col = vim.api.nvim_win_get_cursor(0)[2] + 1
    for url in line:gmatch("https?://[%w-_%.%?%.:/%+=&%%#]+") do
      local start_pos = line:find(url, 1, true)
      local end_pos = start_pos + #url - 1
      if start_pos and col >= start_pos and col <= end_pos then
        open_url(url)
        vim.notify("Opening: " .. url, vim.log.levels.INFO)
        return
      end
    end
    vim.notify("No URL found under cursor", vim.log.levels.WARN)
  elseif item == "Back" then
    -- Use Ctrl-O to go back in jump list
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-O>", true, false, true), "n", false)
  end
end

-- Show the menu where the pointer is, or at the cursor in a terminal
function M.show()
  local origin = vim.api.nvim_get_current_win()
  local rows = vim.tbl_map(function(name)
    return { label = name }
  end, get_context_items())

  local at
  if vim.fn.has("gui_running") == 1 then
    local mouse = vim.fn.getmousepos()
    at = { row = mouse.screenrow - 1, col = mouse.screencol }
  else
    local pos = vim.fn.screenpos(origin, vim.fn.line("."), vim.fn.col("."))
    at = { row = pos.row, col = pos.col }
  end

  local handle = require("ui.picker").open(rows, {
    name = "ContextMenu",
    title = " menu ",
    width = 32,
    at = at,
    on_select = function(item)
      -- Everything on the menu acts on the window it was opened from.
      if vim.api.nvim_win_is_valid(origin) then
        vim.api.nvim_set_current_win(origin)
      end
      perform_action(item.label)
    end,
  })

  -- Clicking elsewhere dismisses it, as a menu does.
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = handle.buffer,
    once = true,
    callback = function()
      require("ui.window").close(handle.window)
    end,
  })
  return handle
end

-- Bind right-click to open the menu
function M.setup()
  vim.keymap.set("n", "<RightMouse>", M.show, { desc = "Show floating right-click menu" })
end

return M
