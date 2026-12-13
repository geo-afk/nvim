local M = {}

-- Module configuration (user-overridable)
M.config = {
  border_style = "rounded",
  highlight_duration = 2000,
  popup_width_factor = 0.7,
  popup_height_factor = 0.3,
}

function M.setup(user_config)
  M.config = vim.tbl_deep_extend("force", M.config, user_config or {})
end

-- Helper function to format path for display
local function format_path_for_title(filepath, max_length)
  max_length = max_length or 50
  local cwd = vim.fn.getcwd()
  local full_path = vim.fn.fnamemodify(filepath, ":p")
  local display_path
  if vim.startswith(full_path, cwd) then
    display_path = vim.fn.fnamemodify(full_path, ":.")
  else
    display_path = vim.fn.fnamemodify(full_path, ":~")
  end
  if #display_path > max_length then
    display_path = vim.fn.pathshorten(display_path)
  end
  return display_path
end

-- Calculate dynamic z-index for proper stacking
local function calculate_zindex()
  local base_zindex = 1000
  local current_zindex = base_zindex
  for _, win_id in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win_id) then
      local win_config = vim.api.nvim_win_get_config(win_id)
      if win_config.relative ~= "" and win_config.zindex and win_config.zindex >= current_zindex then
        current_zindex = win_config.zindex + 10
      end
    end
  end
  return current_zindex
end

-- Create and configure popup window with dynamic sizing.
--
-- `enter` picks the popup's interaction model, and there are only two:
--   false/nil — a PASSIVE preview (single definition/implementation). Focus
--               stays in the source window and the popup closes as soon as the
--               cursor moves. It is still `focusable`, so <C-w>w can reach it.
--   true      — an ENTERED list (multiple results, diagnostics, symbols). These
--               exist to be navigated, so focus moves into them immediately and
--               they close on <Esc>/q or when focus leaves.
-- Both were previously created with focusable = false AND enter = false, which
-- made every keymap and the whole navigation layer below unreachable.
local function create_popup_window(bufnr, title, custom_opts, enter)
  custom_opts = custom_opts or {}
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local max_width = math.min(80, math.floor(vim.o.columns * 0.8))
  -- Widest line, via a plain loop. `math.max(unpack(lines))` cannot be used
  -- here: peek_definition loads the whole target file into this buffer, and
  -- unpack() blows the Lua stack ("too many results to unpack") past a few
  -- thousand entries, as well as erroring outright on an empty buffer.
  local widest = 0
  for i = 1, #lines do
    local len = #lines[i]
    if len > widest then
      widest = len
    end
  end
  local content_width = math.max(20, math.min(max_width, widest))
  local content_height = math.max(1, math.min(20, #lines + 2)) -- +2 for padding
  local default_opts = {
    style = "minimal",
    relative = "cursor",
    width = content_width,
    height = content_height,
    row = 1,
    col = 0,
    border = M.config.border_style,
    title = title,
    title_pos = "center",
    zindex = calculate_zindex(),
    focusable = true,
    -- noautocmd suppresses the Buf/WinEnter events that a window we are
    -- actually entering needs, so it only applies to passive previews.
    noautocmd = not enter,
  }
  local opts = vim.tbl_deep_extend("force", default_opts, custom_opts)
  local win = vim.api.nvim_open_win(bufnr, enter == true, opts)
  vim.api.nvim_set_option_value("winblend", 10, { win = win }) -- Light transparency
  vim.api.nvim_set_option_value("scrolloff", 0, { win = win })
  vim.api.nvim_set_option_value("wrap", false, { win = win })
  if enter then
    -- style = "minimal" turns cursorline off; an entered list needs it to show
    -- which entry is selected.
    vim.api.nvim_set_option_value("cursorline", true, { win = win })
  end
  return win
end

-- Add highlighting to line with configurable duration
local function add_line_highlight(bufnr, line, duration, namespace_suffix)
  duration = duration or M.config.highlight_duration
  namespace_suffix = namespace_suffix or "highlight"
  local ns_id = vim.api.nvim_create_namespace("peek_" .. namespace_suffix)
  local line_content = vim.api.nvim_buf_get_lines(bufnr, line - 1, line, false)[1] or ""
  local line_length = #line_content
  vim.api.nvim_buf_set_extmark(bufnr, ns_id, line - 1, 0, {
    end_row = line - 1,
    end_col = line_length > 0 and line_length or 1,
    hl_group = "Visual",
    priority = 200,
  })
  if duration > 0 then
    vim.defer_fn(function()
      if vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)
      end
    end, duration)
  end
  return ns_id
end

-- Clear highlight namespace
local function clear_line_highlight(bufnr, namespace_suffix)
  if vim.api.nvim_buf_is_valid(bufnr) then
    local ns_id = vim.api.nvim_create_namespace("peek_" .. namespace_suffix)
    vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)
  end
end

-- Augroup names are derived from the window/buffer so that close_popup can
-- tear them down without having to be handed the ids.
local function popup_augroup_name(win)
  return "PeekPopup_" .. win
end

local function navigation_augroup_name(bufnr)
  return "PeekNavigation_" .. bufnr
end

-- Create popup close function with optional cleanup.
-- `return_to` is the window focus should land in afterwards: closing an entered
-- popup otherwise leaves the cursor wherever Neovim happens to drop it.
local function create_close_function(win, bufnr, ns_id, cleanup_fn, return_to)
  local closing = false
  return function()
    -- Re-entrancy guard: WinLeave fires while we are closing, which would call
    -- straight back into here.
    if closing then
      return
    end
    closing = true
    if cleanup_fn then
      cleanup_fn()
    end
    if vim.api.nvim_win_is_valid(win) then
      if ns_id and vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)
      end
      vim.api.nvim_win_close(win, true)
    end
    -- Tear the autocmds down HERE rather than relying on WinClosed: autocmds do
    -- not fire nested events by default, so a popup closed from inside its own
    -- CursorMoved/WinLeave callback — the usual case — never emits WinClosed,
    -- and one augroup per popup would otherwise accumulate for the session.
    pcall(vim.api.nvim_del_augroup_by_name, popup_augroup_name(win))
    if bufnr then
      pcall(vim.api.nvim_del_augroup_by_name, navigation_augroup_name(bufnr))
    end
    if return_to and vim.api.nvim_win_is_valid(return_to) then
      pcall(vim.api.nvim_set_current_win, return_to)
    end
    closing = false
  end
end

-- Set up a popup's close lifecycle.
--
-- `popup_buf` is the popup's own buffer and `entered` says which of the two
-- interaction models (see create_popup_window) applies.
--
-- The augroup is named per popup. A single shared "PeekPopup" group created
-- with { clear = true } meant that opening a second peek deleted the first
-- one's close autocmds, stranding it on screen with nothing able to dismiss it
-- — now plainly reachable, since popups can be focused and left.
local function setup_popup_autocmds(win, original_buf, original_win, close_popup, popup_buf, entered)
  local augroup = vim.api.nvim_create_augroup(popup_augroup_name(win), { clear = true })
  local close_autocmd

  if entered then
    -- Focus lives in the popup, so the source cursor is not the signal: the
    -- navigation layer moves it deliberately. The popup dies when focus
    -- genuinely leaves it. Scheduled so we never close mid-event, and
    -- re-checked because <CR> jumps by focusing the source window itself.
    close_autocmd = vim.api.nvim_create_autocmd("WinLeave", {
      group = augroup,
      buffer = popup_buf,
      callback = function()
        if vim.api.nvim_get_current_win() ~= win then
          return
        end
        vim.schedule(function()
          if vim.api.nvim_win_is_valid(win) and vim.api.nvim_get_current_win() ~= win then
            close_popup()
          end
        end)
      end,
    })
  else
    -- Passive preview: focus never moved, so any cursor movement in the source
    -- window means the user is done looking.
    close_autocmd = vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
      group = augroup,
      buffer = original_buf,
      callback = function()
        local current_buf = vim.api.nvim_get_current_buf()
        local current_win = vim.api.nvim_get_current_win()
        if current_buf == original_buf and current_win == original_win then
          close_popup()
          return true
        end
      end,
    })
    vim.api.nvim_create_autocmd("BufLeave", {
      group = augroup,
      buffer = original_buf,
      once = true,
      callback = function()
        vim.defer_fn(function()
          local current_win = vim.api.nvim_get_current_win()
          if current_win ~= win then
            close_popup()
          end
        end, 50)
      end,
    })
  end

  vim.api.nvim_create_autocmd("WinClosed", {
    group = augroup,
    pattern = tostring(win),
    once = true,
    callback = function()
      if close_autocmd then
        -- pcall: the passive CursorMoved callback returns true on the path that
        -- closes the popup, which self-deletes that autocmd, so by the time
        -- WinClosed runs the id may already be dead and nvim_del_autocmd
        -- fails with "Failed to delete autocmd".
        pcall(vim.api.nvim_del_autocmd, close_autocmd)
      end
      pcall(vim.api.nvim_clear_autocmds, { group = augroup })
      pcall(vim.api.nvim_del_augroup_by_id, augroup)
    end,
  })
end

-- LSP ranges carry CHARACTER offsets in the server's own encoding, while
-- nvim_win_set_cursor wants a BYTE column. Mirrors the runtime's private
-- get_line_byte_from_position.
local function byte_col(bufnr, position, offset_encoding)
  local col = position.character
  if col <= 0 then
    return 0
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, position.line, position.line + 1, false)[1]
  if not line then
    return 0
  end
  local ok, byte = pcall(vim.str_byteindex, line, offset_encoding or "utf-16", col, false)
  return ok and byte or math.min(col, #line)
end

local function location_key(location)
  local uri = location.uri or location.targetUri
  local range = location.range or location.targetSelectionRange or location.targetRange
  local start = range and range.start or { line = 0, character = 0 }
  return table.concat({ uri or "", start.line, start.character }, ":")
end

-- Generic peek function that works with any LSP method, handling multiple results
local function peek_lsp_result(lsp_method, title_prefix, no_result_msg)
  if #vim.lsp.get_clients({ bufnr = 0, method = lsp_method }) == 0 then
    vim.notify("No LSP client supports " .. lsp_method, vim.log.levels.WARN)
    return
  end
  -- buf_request_all collects every client's reply and calls us ONCE. With plain
  -- buf_request the handler ran per client, so two attached servers opened two
  -- stacked popups. params is built per client because each one declares its
  -- own offset_encoding, and the old code sent clients[1]'s positions to all of
  -- them — wrong columns for any server using a different encoding.
  vim.lsp.buf_request_all(0, lsp_method, function(client)
    return vim.lsp.util.make_position_params(0, client.offset_encoding)
  end, function(responses)
    -- Merge into one list, remembering which client each location came from so
    -- its own encoding is used when jumping. Duplicates (servers that both
    -- resolve the same symbol) collapse to one entry.
    local entries, seen = {}, {}
    for client_id, response in pairs(responses or {}) do
      local result = response and response.result
      if result and not vim.tbl_isempty(result) then
        if not vim.islist(result) then
          result = { result }
        end
        local client = vim.lsp.get_client_by_id(client_id)
        local encoding = client and client.offset_encoding or "utf-16"
        for _, location in ipairs(result) do
          local key = location_key(location)
          if not seen[key] then
            seen[key] = true
            entries[#entries + 1] = { location = location, encoding = encoding }
          end
        end
      end
    end

    if #entries == 0 then
      vim.notify(no_result_msg, vim.log.levels.INFO)
      return
    end

    local original_buf = vim.api.nvim_get_current_buf()
    local original_win = vim.api.nvim_get_current_win()
    local result = entries
    if #result > 1 then
      -- Handle multiple results with a selectable list
      local bufnr = vim.api.nvim_create_buf(false, true)
      local lines = {}
      local locations = {}
      for i, entry in ipairs(result) do
        local location = entry.location
        local uri = location.uri or location.targetUri
        local filepath = vim.uri_to_fname(uri)
        local formatted_path = format_path_for_title(filepath)
        local range = location.range or location.targetSelectionRange or location.targetRange
        local lnum = range and range.start and range.start.line + 1 or 0
        table.insert(lines, string.format("%d: %s:%d", i, formatted_path, lnum))
        table.insert(locations, entry)
      end
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      vim.api.nvim_set_option_value("buftype", "nofile", { buf = bufnr })
      vim.api.nvim_set_option_value("bufhidden", "wipe", { buf = bufnr })
      vim.api.nvim_set_option_value("modifiable", false, { buf = bufnr })
      local title = " Multiple " .. title_prefix .. "s "
      -- A list of candidates exists to be picked from, so focus moves into it.
      local win = create_popup_window(bufnr, title, nil, true)
      local close_popup = create_close_function(win, bufnr, nil, nil, original_win)
      setup_popup_autocmds(win, original_buf, original_win, close_popup, bufnr, true)
      vim.keymap.set("n", "<CR>", function()
        local cursor = vim.api.nvim_win_get_cursor(win)
        local selected = locations[cursor[1]]
        close_popup()
        if selected then
          -- vim.lsp.buf.jump_to_location was removed in Neovim 0.11.
          -- show_document handles both Location and LocationLink and does the
          -- jump itself, so no manual nvim_win_set_cursor is needed. The
          -- encoding is the one belonging to the client that returned THIS
          -- location, not whichever client happened to be first.
          if vim.api.nvim_win_is_valid(original_win) then
            vim.api.nvim_set_current_win(original_win)
          end
          vim.lsp.util.show_document(selected.location, selected.encoding, { focus = true })
        end
      end, { buffer = bufnr, silent = true })
      vim.keymap.set("n", "<Esc>", close_popup, { buffer = bufnr, silent = true })
      vim.keymap.set("n", "q", close_popup, { buffer = bufnr, silent = true })
    else
      -- Single result
      local location = result[1].location
      local encoding = result[1].encoding
      local uri = location.uri or location.targetUri
      local range = location.range or location.targetSelectionRange or location.targetRange
      local bufnr = vim.uri_to_bufnr(uri)
      vim.fn.bufload(bufnr)
      local filepath = vim.uri_to_fname(uri)
      local formatted_path = format_path_for_title(filepath)
      local title = " " .. title_prefix .. " @" .. formatted_path .. " "
      local win = create_popup_window(bufnr, title)
      local line = range.start.line + 1
      -- Byte column, converted with the returning client's encoding: feeding
      -- nvim_win_set_cursor a raw LSP character offset lands on the wrong
      -- column in any line containing multibyte text.
      local col = byte_col(bufnr, range.start, encoding)
      vim.api.nvim_win_set_cursor(win, { line, col })
      vim.api.nvim_win_call(win, function()
        vim.fn.winrestview({ topline = line, lnum = line, col = col })
      end)
      local ns_id = add_line_highlight(bufnr, line, M.config.highlight_duration, "definition_highlight")
      -- This popup shows the TARGET FILE's real buffer, so its buffer-local
      -- keymaps must be removed on close or they persist on that file for the
      -- rest of the session. (No `q` here for the same reason: it is the
      -- macro-record prefix in an ordinary file buffer.)
      local close_popup = create_close_function(win, bufnr, ns_id, function()
        if vim.api.nvim_buf_is_valid(bufnr) then
          pcall(vim.keymap.del, "n", "<CR>", { buffer = bufnr })
          pcall(vim.keymap.del, "n", "<Esc>", { buffer = bufnr })
        end
      end, original_win)
      -- Passive: a single definition is a glance, so focus stays put and the
      -- popup closes on the next cursor move. It is focusable now, so <C-w>w
      -- steps into it when you do want to scroll or jump.
      setup_popup_autocmds(win, original_buf, original_win, close_popup, bufnr, false)
      vim.keymap.set("n", "<CR>", function()
        if vim.api.nvim_win_is_valid(original_win) then
          vim.api.nvim_set_current_win(original_win)
          vim.api.nvim_win_set_cursor(original_win, { line, col })
        end
        close_popup()
      end, { buffer = bufnr, silent = true })
      vim.keymap.set("n", "<Esc>", close_popup, { buffer = bufnr, silent = true })
    end
  end)
end

-- Create a basic popup buffer with common settings
local function create_popup_buffer(initial_lines)
  local bufnr = vim.api.nvim_create_buf(false, true)
  if initial_lines then
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, initial_lines)
  end
  vim.api.nvim_set_option_value("buftype", "nofile", { buf = bufnr })
  vim.api.nvim_set_option_value("bufhidden", "wipe", { buf = bufnr })
  vim.api.nvim_set_option_value("swapfile", false, { buf = bufnr })
  vim.api.nvim_set_option_value("modified", false, { buf = bufnr })
  return bufnr
end

-- Create diagnostics popup buffer with formatted content
local function create_diagnostics_buffer()
  local diagnostics = vim.diagnostic.get(0)
  if #diagnostics == 0 then
    return nil, "No diagnostics found"
  end
  local bufnr = create_popup_buffer()
  local lines = {}
  local diagnostic_data = {}
  for _, diagnostic in ipairs(diagnostics) do
    local severity = vim.diagnostic.severity[diagnostic.severity]
    local line_num = diagnostic.lnum + 1
    local col_num = diagnostic.col + 1
    local message = diagnostic.message:gsub("\n", " ")
    local formatted_line = string.format("[%s] Line %d:%d - %s", severity, line_num, col_num, message)
    table.insert(lines, formatted_line)
    table.insert(diagnostic_data, diagnostic)
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.api.nvim_set_option_value("modifiable", false, { buf = bufnr })
  vim.api.nvim_set_option_value("filetype", "diagnostics", { buf = bufnr })
  return bufnr, nil, diagnostic_data
end

-- Generic navigation setup for popup items (diagnostics, symbols, etc.)
local function setup_popup_navigation(
  popup_win,
  bufnr,
  item_data,
  original_win,
  get_position_fn,
  namespace_suffix,
  close_fn
)
  namespace_suffix = namespace_suffix or "popup_highlight"
  local current_highlighted_line = nil
  if not vim.api.nvim_win_is_valid(original_win) then
    return
  end
  local original_bufnr = vim.api.nvim_win_get_buf(original_win)

  -- Scroll the source window to the item under the popup's cursor and
  -- highlight it. Safe to call repeatedly: it no-ops on the same line.
  local function preview(line_idx)
    local item = item_data[line_idx]
    if not item or not vim.api.nvim_win_is_valid(original_win) then
      return
    end
    local line, col = get_position_fn(item)
    if current_highlighted_line == line then
      return
    end
    if current_highlighted_line then
      clear_line_highlight(original_bufnr, namespace_suffix)
    end
    local scrolloff = vim.api.nvim_get_option_value("scrolloff", { win = original_win })
    local offset = math.max(5, scrolloff)
    local topline = math.max(1, line - offset)
    pcall(vim.api.nvim_win_set_cursor, original_win, { line, col })
    pcall(vim.api.nvim_win_call, original_win, function()
      vim.fn.winrestview({ topline = topline, lnum = line, col = col })
    end)
    add_line_highlight(original_bufnr, line, 0, namespace_suffix)
    current_highlighted_line = line
  end

  local navigation_group = vim.api.nvim_create_augroup(navigation_augroup_name(bufnr), { clear = true })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = navigation_group,
    buffer = bufnr,
    callback = function()
      preview(vim.api.nvim_win_get_cursor(0)[1])
    end,
  })
  -- CursorMoved only fires once the cursor MOVES, so the entry the popup opens
  -- on would otherwise never be previewed.
  preview(vim.api.nvim_win_is_valid(popup_win) and vim.api.nvim_win_get_cursor(popup_win)[1] or 1)
  vim.keymap.set("n", "<CR>", function()
    local cursor = vim.api.nvim_win_get_cursor(popup_win)
    local item = item_data[cursor[1]]
    if not item then
      return
    end
    local line, col = get_position_fn(item)
    -- Go through close_fn so the highlight, the augroups and the focus hand-off
    -- are all torn down the same way they are on <Esc>/q.
    close_fn()
    if vim.api.nvim_win_is_valid(original_win) then
      pcall(vim.api.nvim_set_current_win, original_win)
      pcall(vim.api.nvim_win_set_cursor, original_win, { line, col })
    end
  end, { buffer = bufnr, desc = "Jump to item" })
end

-- Create symbols buffer with aligned formatting and sorting
local function create_symbols_buffer(symbols)
  -- Sort by line number
  table.sort(symbols, function(a, b)
    return a.location.range.start.line < b.location.range.start.line
  end)
  local bufnr = create_popup_buffer()
  local lines = {}
  local symbol_data = {}
  local max_line_num = 0
  for _, symbol in ipairs(symbols) do
    local line_num = symbol.location.range.start.line + 1
    if line_num > max_line_num then
      max_line_num = line_num
    end
  end
  local line_width = string.len(tostring(max_line_num))
  for i, symbol in ipairs(symbols) do
    local kind_name = vim.lsp.protocol.SymbolKind[symbol.kind] or "Unknown"
    local line_num = symbol.location.range.start.line + 1
    local line_text = string.format("%" .. line_width .. "d: %s %s", line_num, kind_name, symbol.name)
    if symbol.containerName then
      line_text = line_text .. " (" .. symbol.containerName .. ")"
    end
    table.insert(lines, line_text)
    symbol_data[i] = {
      lnum = symbol.location.range.start.line,
      col = symbol.location.range.start.character,
      message = line_text,
      original_symbol = symbol,
    }
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.api.nvim_set_option_value("modifiable", false, { buf = bufnr })
  return bufnr, nil, symbol_data
end

-- Create bottom-right popup window. These are navigable lists, so they are
-- entered (see create_popup_window).
local function create_bottom_right_popup(bufnr, title, original_win, width_factor, height_factor)
  width_factor = width_factor or M.config.popup_width_factor
  height_factor = height_factor or M.config.popup_height_factor
  local win_height = vim.api.nvim_win_get_height(original_win)
  local win_width = vim.api.nvim_win_get_width(original_win)
  local popup_width = math.min(80, math.floor(win_width * width_factor))
  local popup_height = math.min(20, math.floor(win_height * height_factor))
  return create_popup_window(bufnr, title, {
    relative = "win",
    win = original_win,
    width = popup_width,
    height = popup_height,
    row = win_height - popup_height - 2,
    col = win_width - popup_width - 1,
  }, true)
end

-- Common popup setup with navigation
local function setup_peek_popup(popup_bufnr, popup_win, original_win, item_data, namespace_suffix)
  local ns_id = vim.api.nvim_create_namespace("peek_" .. namespace_suffix)
  local original_buf = vim.api.nvim_win_is_valid(original_win) and vim.api.nvim_win_get_buf(original_win)
    or vim.api.nvim_get_current_buf()
  local cleanup_fn = function()
    -- Guarded: the popup can outlive the window it was previewing into.
    if vim.api.nvim_buf_is_valid(original_buf) then
      clear_line_highlight(original_buf, namespace_suffix)
    end
  end
  local close_with_cleanup = create_close_function(popup_win, popup_bufnr, ns_id, cleanup_fn, original_win)
  setup_popup_autocmds(popup_win, original_buf, original_win, close_with_cleanup, popup_bufnr, true)
  local get_position = function(item)
    return item.lnum + 1, item.col
  end
  setup_popup_navigation(
    popup_win,
    popup_bufnr,
    item_data,
    original_win,
    get_position,
    namespace_suffix,
    close_with_cleanup
  )
  vim.keymap.set("n", "<Esc>", close_with_cleanup, { buffer = popup_bufnr, silent = true })
  vim.keymap.set("n", "q", close_with_cleanup, { buffer = popup_bufnr, silent = true })
end

-- Create symbol kind lookup for filtering
local function create_symbol_kind_map(symbol_kinds)
  local symbol_kind_map = {}
  if type(symbol_kinds) == "string" then
    symbol_kinds = { symbol_kinds }
  end
  if #symbol_kinds > 0 then
    for _, kind_name in ipairs(symbol_kinds) do
      for kind_num, lsp_kind_name in pairs(vim.lsp.protocol.SymbolKind) do
        if lsp_kind_name == kind_name then
          symbol_kind_map[kind_num] = true
          break
        end
      end
    end
  end
  return symbol_kind_map, symbol_kinds
end

-- Flatten and filter symbols recursively with depth limit
local function flatten_symbols(symbols, container_name, symbol_kind_map, symbol_kinds, depth)
  depth = depth or 0
  if depth > 10 then
    return {}
  end -- Prevent infinite recursion
  local flattened = {}
  for _, symbol in ipairs(symbols) do
    if #symbol_kinds == 0 or symbol_kind_map[symbol.kind] then
      local flat_symbol = {
        name = symbol.name,
        kind = symbol.kind,
        containerName = container_name,
        location = symbol.location or { range = symbol.range or symbol.selectionRange },
      }
      table.insert(flattened, flat_symbol)
    end
    if symbol.children then
      local children = flatten_symbols(symbol.children, symbol.name, symbol_kind_map, symbol_kinds, depth + 1)
      for _, child in ipairs(children) do
        table.insert(flattened, child)
      end
    end
  end
  return flattened
end

function M.peek_diagnostics()
  local diagnostics_bufnr, err, diagnostic_data = create_diagnostics_buffer()
  if not diagnostics_bufnr then
    vim.notify(err or "No diagnostics found", vim.log.levels.INFO)
    return
  end
  local original_win = vim.api.nvim_get_current_win()
  local current_file = vim.fn.expand("%:t")
  local title = " Diagnostics @" .. current_file .. " "
  local win = create_bottom_right_popup(diagnostics_bufnr, title, original_win)
  setup_peek_popup(diagnostics_bufnr, win, original_win, diagnostic_data, "diagnostic_highlight")
end

--- @param symbol_kinds? string|string[] LSP SymbolKind names to show, e.g.
---        "Function" or { "Class", "Method" }. Omit for every kind.
function M.peek_symbols(symbol_kinds)
  symbol_kinds = symbol_kinds or {}
  if #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/documentSymbol" }) == 0 then
    vim.notify("No LSP client supports textDocument/documentSymbol", vim.log.levels.WARN)
    return
  end
  local params = { textDocument = vim.lsp.util.make_text_document_params(0) }
  -- buf_request_all for the same reason as peek_lsp_result: with plain
  -- buf_request, every attached server that answers documentSymbol opened its
  -- own popup on top of the last.
  vim.lsp.buf_request_all(0, "textDocument/documentSymbol", params, function(responses)
    local symbol_kind_map, processed_symbol_kinds = create_symbol_kind_map(symbol_kinds)
    local all_symbols = {}
    local seen = {}
    for _, response in pairs(responses or {}) do
      local result = response and response.result
      if result and not vim.tbl_isempty(result) then
        for _, symbol in ipairs(flatten_symbols(result, nil, symbol_kind_map, processed_symbol_kinds)) do
          -- Two servers on one buffer routinely report the same symbol.
          local range = symbol.location and symbol.location.range
          local key = table.concat({
            symbol.name or "",
            symbol.kind or 0,
            range and range.start and range.start.line or -1,
          }, ":")
          if not seen[key] then
            seen[key] = true
            all_symbols[#all_symbols + 1] = symbol
          end
        end
      end
    end
    if #all_symbols == 0 then
      local filter_text = #processed_symbol_kinds > 0 and table.concat(processed_symbol_kinds, "/") or "symbols"
      vim.notify("No " .. filter_text .. " found", vim.log.levels.INFO)
      return
    end
    local original_win = vim.api.nvim_get_current_win()
    local current_file = vim.fn.expand("%:t")
    local filter_text = #processed_symbol_kinds > 0 and table.concat(processed_symbol_kinds, "/") or "Symbols"
    local symbols_bufnr, _, symbol_data = create_symbols_buffer(all_symbols)
    local symbols_title = " " .. filter_text .. " @" .. current_file .. " "
    local win = create_bottom_right_popup(symbols_bufnr, symbols_title, original_win)
    setup_peek_popup(symbols_bufnr, win, original_win, symbol_data, "symbol_highlight")
  end)
end

function M.peek_definition()
  peek_lsp_result("textDocument/definition", "Definition", "No definition found")
end

function M.peek_implementation()
  peek_lsp_result("textDocument/implementation", "Implementation", "No implementation found")
end

return M
