local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed", 2)
  end
end

local function assert_eq(actual, expected, message)
  if actual ~= expected then
    error(
      (message or "values differ") .. string.format(": expected %s, got %s", vim.inspect(expected), vim.inspect(actual)),
      2
    )
  end
end

local config_root = vim.fn.stdpath("config")
vim.opt.runtimepath:prepend(config_root)

local java_utils = require("utils.java")
local jdtls_cfg = require("config.lsp.servers.jdtls")
local lemminx_cfg = require("config.lsp.servers.lemminx")
local detector = require("overseer_templates.detector")
local lsp_cfg = require("config.lsp")

-- 1. Verify JDK detection on this host
local jdks = java_utils.detect_jdks(true)
assert_ok(#jdks >= 1, "expected at least one JDK installed on host")
local selected_java = java_utils.select_jdtls_java()
assert_ok(type(selected_java) == "string" and selected_java ~= "", "expected jdtls java command")

local runtimes = java_utils.get_runtimes()
assert_ok(#runtimes >= 1, "expected at least one JavaSE runtime entry")
assert_eq(runtimes[1].default, true, "first detected runtime should be marked default")

-- 2. Verify jdtls config settings and workspace directory hashing
assert_ok(jdtls_cfg.settings.java.eclipse.downloadSources == true, "downloadSources should be enabled")
assert_ok(jdtls_cfg.settings.java.maven.downloadSources == true, "maven downloadSources should be enabled")
assert_eq(jdtls_cfg.settings.java.contentProvider.preferred, "fernflower", "preferred decompiler should be fernflower")

local ws_a = java_utils.workspace_dir("C:/work/alpha/app")
local ws_b = java_utils.workspace_dir("C:/work/beta/app")
assert_ok(ws_a ~= ws_b, "workspace directories with same folder name must not collide")

-- 3. Verify lemminx config
assert_eq(lemminx_cfg.cmd[1], "lemminx", "lemminx cmd should invoke lemminx")
assert_ok(vim.tbl_contains(lemminx_cfg.filetypes, "xml"), "lemminx should handle xml files")

-- 4. Verify Java-focused LSP server list contains no removed multi-lang servers
assert_ok(lsp_cfg.servers.lemminx == "lemminx", "lemminx should be registered in config.lsp")
for _, removed in ipairs({ "gopls", "vtsls", "angularls", "pyright", "clangd", "html", "cssls", "biome", "tailwindcss" }) do
  assert_eq(lsp_cfg.servers[removed], nil, ("removed server %s should not be in config.lsp.servers"):format(removed))
end

-- 5. Verify Overseer Java detector on Maven, Gradle, and Java filetype buffers
local tmp = vim.fn.tempname()
local mvn_dir = tmp .. "/mvn_app"
local gradle_dir = tmp .. "/gradle_app"
vim.fn.mkdir(mvn_dir, "p")
vim.fn.mkdir(gradle_dir, "p")
vim.fn.writefile({ "<project/>" }, mvn_dir .. "/pom.xml")
vim.fn.writefile({ "plugins { id 'java' }" }, gradle_dir .. "/build.gradle.kts")

local is_mvn, found_mvn = detector.is_java({ dir = mvn_dir, filetype = "xml" })
assert_ok(is_mvn, "Maven project should be detected as Java")
assert_eq(found_mvn, vim.fs.normalize(mvn_dir), "Maven root should match pom.xml directory")
assert_eq(detector.get_maven_root({ dir = mvn_dir }), vim.fs.normalize(mvn_dir), "get_maven_root should detect pom.xml")

local is_gradle, found_gradle = detector.is_java({ dir = gradle_dir, filetype = "groovy" })
assert_ok(is_gradle, "Gradle project should be detected as Java")
assert_eq(
  found_gradle,
  vim.fs.normalize(gradle_dir),
  "Gradle root should match build.gradle.kts directory"
)
assert_eq(
  detector.get_gradle_root({ dir = gradle_dir }),
  vim.fs.normalize(gradle_dir),
  "get_gradle_root should detect build.gradle.kts"
)

local is_standalone, _ = detector.is_java({ dir = tmp, filetype = "java" })
assert_ok(is_standalone, "Standalone .java filetype should match is_java")

vim.fn.delete(tmp, "rf")

print("Java config tests passed")
