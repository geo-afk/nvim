-- =============================================================================
-- lua/overseer_templates/java/javac.lua
-- Standalone Java single-file execution & compilation tasks
-- =============================================================================

local function current_package_prefix(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, 40, false)
  for _, line in ipairs(lines) do
    local pkg = line:match("^%s*package%s+([%w_%.]+)%s*;")
    if pkg then
      return pkg .. "."
    end
  end
  return ""
end

return {
  {
    name = "java: run current file",
    builder = function()
      local file = vim.fn.expand("%:p")
      local dir = vim.fn.fnamemodify(file, ":h")
      return {
        name = "java " .. vim.fn.fnamemodify(file, ":t"),
        cmd = { "java", file },
        cwd = dir,
        components = {
          "on_exit_set_status",
          { "on_complete_notify", system = "unfocused" },
          "on_complete_dispose",
        },
        metadata = { tags = { "java", "run" } },
      }
    end,
    priority = 40,
    tags = { "java", "run" },
  },
  {
    name = "java: javac compile & run",
    builder = function()
      local bufnr = vim.api.nvim_get_current_buf()
      local file = vim.fn.expand("%:p")
      local dir = vim.fn.fnamemodify(file, ":h")
      local class_name = current_package_prefix(bufnr) .. vim.fn.fnamemodify(file, ":t:r")
      local out_dir = vim.fs.joinpath(dir, "out")
      vim.fn.mkdir(out_dir, "p")

      return {
        name = "javac & java " .. class_name,
        cmd = { "javac", "-d", out_dir, file },
        cwd = dir,
        components = {
          "on_exit_set_status",
          {
            "run_after",
            task_names = {
              {
                cmd = { "java", "-cp", out_dir, class_name },
                cwd = dir,
              },
            },
          },
          "on_complete_dispose",
        },
        metadata = { tags = { "java", "build", "run" } },
      }
    end,
    priority = 45,
    tags = { "java", "build", "run" },
  },
}
