local S = require("custom.explorer.state")
local cfg = require("custom.explorer.config")
local nvim_utils = require("utils.nvim")

local api = vim.api
local fn = vim.fn

local M = {}

local function paste_from_clipboard()
  local text = fn.getreg("+")
  if text == nil or text == "" then
    text = fn.getreg("*")
  end
  if text == nil or text == "" then
    return
  end
  api.nvim_paste(text, true, -1)
end

local function set_buf_option(buf, name, value)
  api.nvim_set_option_value(name, value, { buf = buf })
end

local function set_win_option(win, name, value)
  api.nvim_set_option_value(name, value, { win = win })
end

local function clamp(value, min_value, max_value)
  return math.max(min_value, math.min(max_value, value))
end

local function editor_size()
  local ui = api.nvim_list_uis()[1]
  if ui then
    return ui.width, ui.height
  end
  return vim.o.columns, vim.o.lines
end

---Placement beside the explorer sidebar (falls back to the editor centre).
---@return table float config fragment
local function beside_sidebar(width, height)
  if S.win and api.nvim_win_is_valid(S.win) then
    local right_side = cfg.get().side == "right"
    return {
      relative = "win",
      win = S.win,
      row = 0,
      col = right_side and -(width + 2) or api.nvim_win_get_width(S.win),
    }
  end
  local editor_w, editor_h = editor_size()
  return {
    relative = "editor",
    row = math.max(1, math.floor((editor_h - height) / 2)),
    col = math.max(0, math.floor((editor_w - width) / 2)),
  }
end

function M.ensure_hl()
  require("custom.explorer.highlights").ensure()
end

local function close_float(win, buf)
  if win and api.nvim_win_is_valid(win) then
    pcall(api.nvim_win_close, win, true)
  elseif buf and api.nvim_buf_is_valid(buf) then
    pcall(api.nvim_buf_delete, buf, { force = true })
  end
end

local function prompt_float(opts)
  M.ensure_hl()

  opts = opts or {}
  local default = opts.default or ""
  local prompt = opts.prompt or ""
  local title = opts.title or " Input "
  local footer = opts.footer or " <Enter> confirm   <Esc> cancel "
  local border_hl = opts.danger and "ExplorerPopupDangerBorder" or "ExplorerPopupBorder"
  local title_hl = opts.danger and "ExplorerPopupDangerTitle" or "ExplorerPopupTitle"

  local editor_w, editor_h = editor_size()
  local prompt_width = vim.fn.strdisplaywidth(prompt)
  local default_width = vim.fn.strdisplaywidth(default)
  local footer_width = vim.fn.strdisplaywidth(footer)
  local title_width = vim.fn.strdisplaywidth(title)
  -- Anchored inputs (opts.anchor = { row = <0-based tree row>, col = <byte
  -- col> }) open on top of the row being edited, so the eye stays in the
  -- tree; others are centred in the editor.
  local anchored = opts.anchor and S.win and api.nvim_win_is_valid(S.win)
  local min_width = anchored and 36 or 60
  local width = clamp(
    math.max(min_width, prompt_width + default_width + 4, footer_width + 4, title_width + 6),
    min_width,
    editor_w - 8
  )

  local buf = require("ui.buffer").create_raw(false, true)
  set_buf_option(buf, "buftype", "prompt")
  set_buf_option(buf, "bufhidden", "wipe")
  set_buf_option(buf, "swapfile", false)
  set_buf_option(buf, "modifiable", true)
  set_buf_option(buf, "filetype", "explorer_prompt")

  fn.prompt_setprompt(buf, prompt)

  local placement
  if anchored then
    placement = {
      relative = "win",
      win = S.win,
      bufpos = { opts.anchor.row, opts.anchor.col or 0 },
      row = -1, -- top border above the row, input line on the row itself
      col = -1,
    }
  else
    placement = {
      relative = "editor",
      row = math.max(1, math.floor((editor_h - 3) / 2)),
      col = math.max(0, math.floor((editor_w - width) / 2)),
    }
  end
  local win = require("ui.window").open_raw(
    buf,
    true,
    vim.tbl_extend("force", placement, {
      style = "minimal",
      border = "rounded",
      title = title,
      title_pos = anchored and "left" or "center",
      footer = footer,
      footer_pos = anchored and "right" or "center",
      width = width,
      height = 1,
      zindex = 250,
    })
  )

  vim.wo[win].winhl = table.concat({
    "Normal:ExplorerPopupNormal",
    "FloatBorder:" .. border_hl,
    "FloatTitle:" .. title_hl,
    "FloatFooter:ExplorerPopupFooter",
  }, ",")
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].wrap = false
  -- Prevent premature scrolling by setting sidescrolloff to 0
  vim.wo[win].sidescrolloff = 0
  pcall(api.nvim_set_option_value, "statuscolumn", "", { win = win })
  pcall(api.nvim_set_option_value, "foldcolumn", "0", { win = win })
  set_win_option(win, "winblend", 8)

  local closed = false
  local function close()
    if closed then
      return
    end
    closed = true
    close_float(win, buf)
  end

  -- Dynamic Resize Strategy: Expand window width as user types to prevent prompt scrolling
  api.nvim_create_autocmd("TextChangedI", {
    group = api.nvim_create_augroup("ExplorerInput_" .. buf, { clear = false }),
    buffer = buf,
    callback = function()
      if not api.nvim_win_is_valid(win) then
        return
      end
      local line = api.nvim_get_current_line()
      local cur_w = api.nvim_win_get_width(win)
      local ew, _ = editor_size()

      local text_w = vim.fn.strdisplaywidth(line)
      local req_w = math.max(min_width, text_w + 4, footer_width + 4, title_width + 6)
      req_w = math.min(req_w, ew - 8)

      if req_w > cur_w then
        if anchored then
          -- Grow to the right; the anchor keeps it on the row.
          api.nvim_win_set_config(win, { width = req_w })
        else
          local cur_cfg = api.nvim_win_get_config(win)
          api.nvim_win_set_config(win, {
            relative = "editor",
            width = req_w,
            col = math.max(0, math.floor((ew - req_w) / 2)),
            row = cur_cfg.row,
          })
        end
      end
    end,
  })

  fn.prompt_setcallback(buf, function(text)
    close()
    vim.schedule(function()
      opts.on_submit(text)
    end)
  end)

  vim.keymap.set({ "i", "n" }, "<Esc>", close, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set({ "i", "n" }, "<C-c>", close, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set("i", "<C-v>", paste_from_clipboard, { buffer = buf, silent = true })
  vim.keymap.set("i", "<S-Insert>", paste_from_clipboard, { buffer = buf, silent = true })

  vim.schedule(function()
    if not api.nvim_win_is_valid(win) then
      return
    end
    -- Write the default as text (the prompt line is the last line). Feeding
    -- it as keys would interpret names containing "<...>" as key codes.
    if default ~= "" then
      api.nvim_buf_set_lines(buf, -2, -1, false, { prompt .. default })
    end
    -- opts.select_stem: put the cursor before the extension so typing
    -- replaces the name, not ".lua".
    local ext = opts.select_stem and not default:find("/$") and default:match("%.[^./]+$")
    if ext and #default > #ext then
      local lnum = api.nvim_buf_line_count(buf)
      pcall(api.nvim_win_set_cursor, win, { lnum, #prompt + #default - #ext })
      vim.cmd("startinsert")
    else
      vim.cmd("startinsert!")
    end
  end)
end

function M.input(opts, on_submit)
  opts = vim.tbl_extend("keep", opts or {}, {
    on_submit = on_submit,
  })
  prompt_float(opts)
end

function M.confirm(opts, on_confirm)
  opts = opts or {}
  local prompt = opts.prompt or "Confirm?"
  local footer = opts.footer or " y confirm   <Esc> cancel "

  prompt_float({
    title = opts.title or " Confirm ",
    prompt = prompt .. " (y/N): ",
    footer = footer,
    danger = opts.danger,
    on_submit = function(text)
      on_confirm(text and text:lower() == "y")
    end,
  })
end

local function rel_to_root(root, path)
  if not root or root == "" or not path or path == "" then
    return path
  end
  if path == root then
    return ""
  end
  local prefix = require("custom.explorer.tree").prefix(root)
  if vim.startswith(path, prefix) then
    return path:sub(#prefix + 1)
  end
  return path
end

function M.rooted_path_input(opts, on_submit)
  opts = opts or {}
  local root = opts.root or ""
  local default = rel_to_root(root, opts.default or "")
  local root_label = " root: " .. fn.fnamemodify(root, ":~") .. " "
  -- Anchored inputs sit in the tree, where the root is obvious; keep them
  -- compact.
  local footer
  if opts.anchor then
    footer = opts.footer
  else
    footer = opts.footer and (opts.footer .. "   " .. root_label) or root_label
  end

  M.input({
    title = opts.title,
    prompt = opts.prompt or "Path: ",
    default = default,
    footer = footer,
    anchor = opts.anchor,
    select_stem = opts.select_stem,
  }, function(text)
    if not text or text == "" then
      on_submit(text)
      return
    end
    local normalized = text:gsub("\\", "/")
    if normalized:match("^%a:[/]") or vim.startswith(normalized, "/") then
      on_submit(normalized)
      return
    end
    on_submit(require("custom.explorer.tree").prefix(root) .. normalized)
  end)
end

local function open_text_popup(opts)
  M.ensure_hl()

  local lines = vim.deepcopy(opts.lines or {})
  local width = opts.width
  local editor_w, editor_h = editor_size()
  if not width then
    local max_line = 0
    for _, line in ipairs(lines) do
      max_line = math.max(max_line, vim.fn.strdisplaywidth(line))
    end
    width = clamp(max_line + 4, 44, editor_w - 8)
  end
  local height = clamp(#lines, 1, editor_h - 6)

  local buf = require("ui.buffer").create_raw(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  set_buf_option(buf, "bufhidden", "wipe")
  set_buf_option(buf, "modifiable", false)
  set_buf_option(buf, "filetype", opts.filetype or "explorer_popup")

  local win = require("ui.window").open_raw(
    buf,
    true,
    vim.tbl_extend("force", beside_sidebar(width, height), {
      style = "minimal",
      border = "rounded",
      title = opts.title,
      title_pos = "center",
      footer = opts.footer,
      footer_pos = "center",
      width = width,
      height = height,
      zindex = 240,
    })
  )

  vim.wo[win].winhl = table.concat({
    "Normal:ExplorerPopupNormal",
    "FloatBorder:" .. (opts.border_hl or "ExplorerPopupBorder"),
    "FloatTitle:" .. (opts.title_hl or "ExplorerPopupTitle"),
    "FloatFooter:ExplorerPopupFooter",
  }, ",")
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  set_win_option(win, "winblend", 4)
  set_win_option(win, "cursorline", false)
  set_win_option(win, "wrap", false)
  pcall(api.nvim_set_option_value, "statuscolumn", "", { win = win })
  pcall(api.nvim_set_option_value, "foldcolumn", "0", { win = win })

  local ns = api.nvim_create_namespace(opts.ns or ("explorer_popup_" .. (opts.filetype or "popup")))
  if opts.highlights then
    for _, hl in ipairs(opts.highlights) do
      local extmark = {
        hl_group = hl.group,
        hl_eol = hl.hl_eol,
        priority = 20,
      }
      if hl.col_end and hl.col_end >= 0 then
        extmark.end_col = hl.col_end
      end
      pcall(require("ui.render").set_extmark, buf, ns, hl.row, hl.col_start, extmark)
    end
  end

  nvim_utils.bind_close_keys(buf, win, opts.close_keys or { "q", "<Esc>", "<CR>" }, { silent = true })
  return buf, win
end

function M.file_info(item)
  local uv = vim.uv
  local stat = uv.fs_stat(item.path)
  local ls = uv.fs_lstat(item.path)
  if not stat then
    vim.notify("[explorer] stat failed: " .. item.path, vim.log.levels.WARN)
    return
  end

  local function fmt_size(n)
    if n < 1024 then
      return n .. " B"
    elseif n < 1024 ^ 2 then
      return string.format("%.1f KiB", n / 1024)
    elseif n < 1024 ^ 3 then
      return string.format("%.1f MiB", n / 1024 ^ 2)
    end
    return string.format("%.1f GiB", n / 1024 ^ 3)
  end

  local function fmt_time(seconds)
    return seconds and os.date("%Y-%m-%d %H:%M:%S", seconds) or "—"
  end

  local function fmt_perm(mode)
    if not mode then
      return "—"
    end
    local bits = { "r", "w", "x", "r", "w", "x", "r", "w", "x" }
    local out = {}
    for i = 8, 0, -1 do
      out[#out + 1] = bit.band(mode, 2 ^ i) ~= 0 and bits[9 - i] or "-"
    end
    return string.format("%o (%s)", bit.band(mode, 0x1ff), table.concat(out))
  end

  local function contents()
    local files, folders = 0, 0
    local handle = uv.fs_scandir(item.path)
    while handle do
      local name, kind = uv.fs_scandir_next(handle)
      if not name then
        break
      end
      if kind == "directory" then
        folders = folders + 1
      else
        files = files + 1
      end
    end
    local plural = require("ui.format").plural
    return plural(folders, "folder") .. ", " .. plural(files, "file")
  end

  local lines = {
    " Path         " .. fn.fnamemodify(item.path, ":~"),
    " Type         " .. stat.type .. (ls and ls.type == "link" and " (symlink)" or ""),
    item.is_dir and " Contains     " .. contents() or " Size         " .. fmt_size(stat.size),
    " Modified     " .. fmt_time(stat.mtime and stat.mtime.sec),
    " Created      " .. fmt_time(stat.birthtime and stat.birthtime.sec),
    " Accessed     " .. fmt_time(stat.atime and stat.atime.sec),
  }

  if fn.has("win32") == 0 then
    lines[#lines + 1] = " Permissions  " .. fmt_perm(stat.mode)
    lines[#lines + 1] = " Owner UID    " .. tostring(stat.uid)
    lines[#lines + 1] = " Group GID    " .. tostring(stat.gid)
    lines[#lines + 1] = " Hard links   " .. tostring(stat.nlink)
  end

  if ls and ls.type == "link" then
    lines[#lines + 1] = " Target       " .. (uv.fs_readlink(item.path) or "?")
  end

  local ch = S.git[item.path]
  if ch then
    local labels = {
      M = "Modified",
      A = "Added (staged)",
      D = "Deleted",
      R = "Renamed",
      ["?"] = "Untracked",
      U = "Conflict",
      I = "Ignored",
    }
    lines[#lines + 1] = " Git status   " .. (labels[ch] or ch)
  end

  local highlights = {
    { row = 0, col_start = 0, col_end = 13, group = "ExplorerPopupPrompt" },
  }
  for row = 1, #lines - 1 do
    highlights[#highlights + 1] = { row = row, col_start = 0, col_end = 13, group = "ExplorerPopupPrompt" }
  end

  open_text_popup({
    title = " 󰈔 " .. fn.fnamemodify(item.path, ":t") .. " ",
    footer = " q close ",
    filetype = "explorer_info",
    lines = lines,
    highlights = highlights,
    close_keys = { "q", "<Esc>", "<CR>" },
  })
end

---Review a list of pending changes.  Keys: y apply, n discard, q/<Esc>
---back.  `on_choice("apply" | "discard" | "back")`.
---@param opts {title?: string, rows: {kind: string, text: string, hl: string}[]}
function M.review(opts, on_choice)
  local lines, highlights = {}, {}
  local kind_w = 0
  for _, r in ipairs(opts.rows) do
    kind_w = math.max(kind_w, #r.kind)
  end
  for i, r in ipairs(opts.rows) do
    lines[i] = " " .. r.kind .. (" "):rep(kind_w - #r.kind) .. "  " .. r.text
    highlights[#highlights + 1] = { row = i - 1, col_start = 1, col_end = 1 + #r.kind, group = r.hl }
  end
  local chosen = false
  local function choose(choice)
    return function()
      if chosen then
        return
      end
      chosen = true
      vim.api.nvim_win_close(0, true)
      vim.schedule(function()
        on_choice(choice)
      end)
    end
  end
  local buf = open_text_popup({
    title = opts.title or " Apply changes ",
    footer = " y apply · n discard edits · q back ",
    filetype = "explorer_review",
    lines = lines,
    highlights = highlights,
    border_hl = "ExplorerPopupDangerBorder",
    title_hl = "ExplorerPopupDangerTitle",
    close_keys = {},
  })
  local o = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "y", choose("apply"), o)
  vim.keymap.set("n", "n", choose("discard"), o)
  vim.keymap.set("n", "q", choose("back"), o)
  vim.keymap.set("n", "<Esc>", choose("back"), o)
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      if not chosen then
        chosen = true
        vim.schedule(function()
          on_choice("back")
        end)
      end
    end,
  })
end

---Help built from the same table as the mappings (win.keymap_spec), so it
---always shows the configured keys.
function M.help()
  local win_mod = require("custom.explorer.win")
  local order, by_section = {}, {}
  local key_w = 0
  for _, spec in ipairs(win_mod.keymap_spec()) do
    local keys = win_mod.keys_for(spec.key)
    if #keys > 0 then
      if not by_section[spec.section] then
        by_section[spec.section] = {}
        order[#order + 1] = spec.section
      end
      local label = table.concat(keys, " ")
      key_w = math.max(key_w, vim.fn.strdisplaywidth(label))
      table.insert(by_section[spec.section], { label, spec.desc })
    end
  end

  -- Keys of the search box, which has no room to show them.
  local searching = "While searching"
  order[#order + 1] = searching
  by_section[searching] = {
    { "<CR>", "Keep the filter, go to the result" },
    { "<C-n> <C-p>", "Next / previous result (or the arrows)" },
    { "<C-u>", "Clear what was typed" },
    { "<Esc>", "Leave and clear" },
  }
  for _, row in ipairs(by_section[searching]) do
    key_w = math.max(key_w, vim.fn.strdisplaywidth(row[1]))
  end

  local lines, highlights = {}, {}
  for i, section in ipairs(order) do
    if i > 1 then
      lines[#lines + 1] = ""
    end
    highlights[#highlights + 1] = { row = #lines, col_start = 0, col_end = -1, group = "ExplorerPopupTitle" }
    lines[#lines + 1] = " " .. section
    for _, row in ipairs(by_section[section]) do
      local pad = (" "):rep(key_w - vim.fn.strdisplaywidth(row[1]))
      local text = "   " .. row[1] .. pad .. "  " .. row[2]
      highlights[#highlights + 1] = { row = #lines, col_start = 3, col_end = 3 + #row[1], group = "ExplorerPopupValue" }
      lines[#lines + 1] = text
    end
  end

  open_text_popup({
    title = " Explorer keys ",
    footer = " q close ",
    filetype = "explorer_help",
    lines = lines,
    highlights = highlights,
    close_keys = { "q", "?", "<Esc>", "<CR>" },
  })
end

return M
