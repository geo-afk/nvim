-- Lightweight finder adapter over ui.picker (used by history/init.lua).
local M = {}

---@param start? string
---@return string
function M.root(start)
  local path = start
  if not path or path == "" then
    path = vim.api.nvim_buf_get_name(0)
  end
  if path and path ~= "" then
    local root = vim.fs.root(path, { ".git", "pom.xml", "build.gradle", "build.gradle.kts", "package.json", "go.mod" })
    if root and root ~= "" then
      return root
    end
  end
  return vim.fn.getcwd()
end

---@param target { path?: string, buffer?: integer, line?: integer, col?: integer }
---@param mode? string
function M.jump(target, mode)
  if not target then
    return
  end
  require("ported.ui.window").focus_editor()
  if mode == "vsplit" then
    vim.cmd("vsplit")
  elseif mode == "split" then
    vim.cmd("split")
  elseif mode == "tab" then
    vim.cmd("tabnew")
  end
  if target.buffer and vim.api.nvim_buf_is_valid(target.buffer) then
    vim.api.nvim_set_current_buf(target.buffer)
  elseif target.path and target.path ~= "" then
    vim.cmd({ cmd = "edit", args = { target.path }, magic = { file = false } })
  end
  if target.line then
    pcall(vim.api.nvim_win_set_cursor, 0, { target.line, target.col or 0 })
  end
end

---@param items table[]
---@param opts? table
function M.open(items, opts)
  opts = opts or {}
  return require("ported.ui.picker").open(items, {
    name = opts.name or "Finder",
    title = opts.title or "find",
    prompt = opts.prompt or "find",
    filter = opts.filter ~= false,
    empty = opts.empty or "nothing found",
    select_hint = opts.select_hint or "open",
    on_select = opts.on_select or function(item)
      M.jump(item, "edit")
    end,
    preview = opts.preview,
    keys = opts.keys,
  })
end

return M
