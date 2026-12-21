--- A build file saved is a build jdtls reads again.
---
--- jdtls neither noticed nor asked: a dependency added to pom.xml and saved
--- stayed "cannot be resolved to a type" until the editor was restarted, and
--- so did a module added to settings.gradle. Told with
--- `java/projectConfigurationUpdate` — what VS Code's Java extension sends —
--- it re-imports the project, fetches what is new, and resolves it.
---
--- Only the jdtls whose project holds the file is told: the nearest root
--- at or above it, as `java.spring_project.jdtls_root` reads it.
local M = {}

--- The files a build is described in.
M.PATTERNS = { "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "*.versions.toml" }

--- Tell the jdtls that holds `path` that it changed.
--- @param path string
--- @return integer  how many clients were told
function M.changed(path)
  path = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
  local clients = vim.lsp.get_clients({ name = "jdtls" })
  local roots = {}
  for _, client in ipairs(clients) do
    if client.config.root_dir then roots[#roots + 1] = vim.fs.normalize(client.config.root_dir) end
  end
  local root = require("ported.java.spring_project").jdtls_root(vim.fs.dirname(path), roots)
  if not root then return 0 end
  local told = 0
  for _, client in ipairs(clients) do
    if client.config.root_dir and vim.fs.normalize(client.config.root_dir) == root then
      -- jdtls's own method, which the LSP specification's list does not name.
      ---@diagnostic disable-next-line: param-type-mismatch
      client:notify("java/projectConfigurationUpdate", { uri = vim.uri.from_fname(path) })
      told = told + 1
    end
  end
  return told
end

function M.setup()
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = vim.api.nvim_create_augroup("java_sync", { clear = true }),
    pattern = M.PATTERNS,
    callback = function(args) M.changed(args.match) end,
    desc = "Tell jdtls a build file changed",
  })
end

return M
