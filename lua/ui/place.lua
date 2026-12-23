-- Lightweight window placement adapter (replaces the 16-file source window_manager/).
local M = {}

--- Open `buffer` in a new tab.
---@param buffer integer
---@return integer win
function M.open_tab(buffer)
  vim.cmd("tabnew")
  local win = vim.api.nvim_get_current_win()
  if buffer and vim.api.nvim_buf_is_valid(buffer) then
    vim.api.nvim_win_set_buf(win, buffer)
  end
  return win
end

--- Open `buffer` in a split window matching `kind` ("log", "file", etc.).
---@param kind string
---@param buffer integer
---@param opts? { direction?: "up"|"down"|"left"|"right", height?: integer }
---@return integer win
function M.open(kind, buffer, opts)
  opts = opts or {}
  if kind == "log" then
    local existing = vim.fn.bufwinid(buffer)
    if existing ~= -1 and vim.api.nvim_win_is_valid(existing) then
      vim.api.nvim_set_current_win(existing)
      return existing
    end
    local height = opts.height or math.max(10, math.floor(vim.o.lines * 0.28))
    vim.cmd("botright " .. height .. "split")
    local win = vim.api.nvim_get_current_win()
    if buffer and vim.api.nvim_buf_is_valid(buffer) then
      vim.api.nvim_win_set_buf(win, buffer)
    end
    pcall(vim.api.nvim_set_option_value, "number", false, { win = win })
    pcall(vim.api.nvim_set_option_value, "relativenumber", false, { win = win })
    pcall(vim.api.nvim_set_option_value, "signcolumn", "no", { win = win })
    pcall(vim.api.nvim_set_option_value, "winfixheight", true, { win = win })
    return win
  end

  if opts.direction == "up" then
    vim.cmd("aboveleft split")
  elseif opts.direction == "left" then
    vim.cmd("leftabove vsplit")
  elseif opts.direction == "right" then
    vim.cmd("rightbelow vsplit")
  else
    -- Find a normal editor window if one is visible.
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local b = vim.api.nvim_win_get_buf(w)
      if vim.bo[b].buftype == "" then
        vim.api.nvim_set_current_win(w)
        if buffer and vim.api.nvim_buf_is_valid(buffer) then
          vim.api.nvim_win_set_buf(w, buffer)
        end
        return w
      end
    end
    vim.cmd("split")
  end
  local win = vim.api.nvim_get_current_win()
  if buffer and vim.api.nvim_buf_is_valid(buffer) then
    vim.api.nvim_win_set_buf(win, buffer)
  end
  return win
end

return M
