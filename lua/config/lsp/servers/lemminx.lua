-- =============================================================================
--  lua/config/lsp/servers/lemminx.lua  ·  Eclipse XML Language Server (pom.xml)
-- =============================================================================

---@type vim.lsp.Config
return {
  cmd = { "lemminx" },
  filetypes = { "xml", "xsd", "xsl", "xslt", "svg" },
  root_markers = { "pom.xml", "mvnw", "gradlew", ".git" },
  single_file_support = true,
  settings = {
    xml = {
      server = {
        workDir = vim.fs.normalize(vim.fs.joinpath(vim.fn.stdpath("cache"), "lemminx")),
      },
      validation = {
        enabled = true,
        schema = { enabled = "always" },
      },
      format = {
        enabled = true,
        splitAttributes = false,
        joinCDATA = false,
        joinCommentLines = false,
        spaceBeforeEmptyCloseTag = true,
      },
      completion = {
        autoCloseTags = true,
      },
    },
  },
}
