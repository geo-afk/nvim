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

-- 4. Java is added alongside the other languages: lemminx is registered and
--    the other language servers are still configured.
assert_ok(lsp_cfg.servers.lemminx == "lemminx", "lemminx should be registered in config.lsp")
for _, kept in ipairs({ "gopls", "vtsls", "angularls", "pyright", "clangd", "html", "cssls", "biome", "tailwindcss" }) do
  assert_ok(lsp_cfg.servers[kept] ~= nil, ("server %s should still be in config.lsp.servers"):format(kept))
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

-- 6. Verify custom.java_hover URI decoding, Treesitter summary, and formatting
local java_hover = require("custom.java_hover")
local sample_md = [[
```java
org.springframework.data.repository.CrudRepository<Book, Long>
```
Interface for generic CRUD operations on a repository for a specific type.

* **Author:**
  * Oliver Gierke
  * Eberhard Wolff
  * Jens Schauder
Source: *[spring-data-commons-3.3.0.jar](jdt://contents/spring-data-commons-3.3.0.jar/org.springframework.data.repository/CrudRepository.java?=spring6/C:%5C/Users%5C/KoolAid%5C/.m2%5C/repository%5C/org%5C/springframework%5C/data%5C/spring-data-commons%5C/3.3.0%5C/spring-data-commons-3.3.0.jar=/maven.pomderived=/true=/=/javadoc_location=/jar:file:%5C/C:%5C/Users%5C/KoolAid%5C/.m2%5C/repository%5C/org%5C/springframework%5C/data%5C/spring-data-commons%5C/3.3.0%5C/spring-data-commons-3.3.0-javadoc.jar%5C!%5C/=/=/maven.groupId=/org.springframework.data=/=/maven.artifactId=/spring-data-commons=/=/maven.version=/3.3.0=/=/maven.scope=/compile=/=/maven.pomderived=/true=/%3Corg.springframework.data.repository%28CrudRepository.class#30)*
]]

local parsed = java_hover.parse_hover_markdown(sample_md)
assert_ok(parsed.jdt_info ~= nil, "expected jdt_info parsed from Source line")
assert_eq(parsed.jdt_info.artifact, "org.springframework.data:spring-data-commons:3.3.0", "expected Maven coordinates")
assert_eq(parsed.jdt_info.scope, "compile", "expected Maven scope")
assert_eq(parsed.jdt_info.line, 30, "expected line number 30")
assert_eq(parsed.jdt_info.fqn, "org.springframework.data.repository.CrudRepository", "expected FQN")

local sample_src = [[
package org.springframework.data.repository;

@NoRepositoryBean
public interface CrudRepository<T, ID> extends Repository<T, ID> {
  <S extends T> S save(S entity);
  Optional<T> findById(ID id);
  long count();
  void deleteById(ID id);
}
]]
local summary = java_hover.summarize_java_source(sample_src, "CrudRepository")
assert_ok(summary ~= nil, "expected Treesitter Java summary")
assert_eq(summary.kind, "interface", "expected interface kind")
assert_eq(summary.total_members, 4, "expected 4 interface methods")
assert_ok(summary.declaration:find("extends Repository<T, ID>", 1, true) ~= nil, "expected supertype in declaration")

local hover_view = require("custom.java_hover_view")
local doc = java_hover.document(parsed, summary)
assert_eq(doc.name, "CrudRepository", "the title is the type")
assert_eq(doc.kind, "interface", "and its kind")
assert_eq(doc.used_as, "CrudRepository<Book, Long>", "the type arguments where the cursor is")
local shown = table.concat(hover_view.render(doc, 80), "\n")
assert_ok(not shown:find("jdt://", 1, true), "raw jdt:// URI must not leak into the hover")
assert_ok(shown:find("spring-data-commons:3.3.0 (compile)", 1, true) ~= nil, "Maven coords missing")
assert_ok(shown:find("Methods  4", 1, true) ~= nil, "member summary missing")
assert_ok(shown:find("Optional<T> findById(ID id)", 1, true) ~= nil, "method signature missing")
assert_ok(shown:find("Author   Oliver Gierke, Eberhard Wolff, Jens Schauder", 1, true) ~= nil, "authors on one line")
assert_ok(not shown:find("definition", 1, true), "keys are on the border, not in the text")

-- What jdtls says of a method, a field and a variable
local method = hover_view.signature("<R> Stream<R> java.util.stream.Stream.map(Function<? super T,? extends R> mapper)")
assert_eq(method.owner, "java.util.stream.Stream", "the class of a method")
assert_eq(method.text, "<R> Stream<R> map(Function<? super T,? extends R> mapper)", "a method without its class")
assert_eq(hover_view.signature("int a.b.C.MAX = 3").text, "int MAX = 3", "a constant")
assert_eq(hover_view.signature("List<Long> ids - a.b.C.find(int)").owner, "a.b.C.find", "where a variable is")
assert_eq(hover_view.signature("java.util.List<E>").owner, "java.util", "the package of a type")

-- Long declarations are broken where a reader would
assert_ok(vim.deep_equal(hover_view.declaration("public final class String implements java.io.Serializable, Comparable<String>", 60), {
  "public final class String",
  "    implements Serializable, Comparable<String>",
}), "implements has its own line")
assert_ok(vim.deep_equal(hover_view.declaration("record P( @Id Long id, Map<String, Long> names)", 30), {
  "record P(",
  "    @Id Long id,",
  "    Map<String, Long> names",
  ")",
}), "parameters one by one")

-- Paragraphs are filled, code stays, sections become a table
local text = hover_view.render({
  context = "member",
  body = vim.split([[
A line that was
broken in the source, with `code` and [a link](Foo.html#x).

>
> ```
>      int a = 1;
> ```

* **Throws:**
  * `X` - when \<E\> fails
  * `Y` - never
* **Parameters:**
  * **o** what
    it is
* **See Also:**
  * [A.b(Object \[\])](jdt://contents/a/B.java?=x/y)
  * `C`]], "\n"),
}, 80)
assert_ok(vim.deep_equal(text, {
  " A line that was broken in the source, with code and a link.",
  "",
  "   int a = 1;",
  "",
  " Params    o what it is",
  " Throws    X - when <E> fails",
  "           Y - never",
  " See also  A.b(Object []) · C",
}), "layout: " .. vim.inspect(text))

-- The border says what the keys do, and less of it where there is no room
local function words(chunks)
  return table.concat(vim.tbl_map(function(chunk)
    return chunk[1]
  end, chunks))
end
assert_eq(words(hover_view.footer(80, false)), " K enter · gd definition · gri implementations ", "keys")
assert_eq(words(hover_view.footer(80, true, "35%")), " q close · gd definition · gri implementations · 35% ", "inside")
assert_eq(words(hover_view.footer(30, false)), " K enter · gd definition ", "a narrow window")

-- 7. Verify custom.java_build auto-detects Maven vs Gradle and hides inactive build tool keys
local java_build = require("custom.java_build")
local tmp_build = vim.fn.tempname()
local mvn_proj = tmp_build .. "/mvn_only"
local gradle_proj = tmp_build .. "/gradle_only"
local plain_dir = tmp_build .. "/plain"
vim.fn.mkdir(mvn_proj, "p")
vim.fn.mkdir(gradle_proj, "p")
vim.fn.mkdir(plain_dir, "p")
vim.fn.writefile({ "<project/>" }, mvn_proj .. "/pom.xml")
vim.fn.writefile({ "plugins { id 'java' }" }, gradle_proj .. "/build.gradle")

local function has_nmap(lhs)
  local norm = vim.api.nvim_replace_termcodes(lhs, true, false, true)
  for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
    if m.lhs == norm or m.lhs == lhs then
      return true
    end
  end
  return false
end

local old_leader = vim.g.mapleader
vim.g.mapleader = " "

java_build.sync({ force = true, search_params = { dir = mvn_proj, filetype = "java" } })
assert_ok(has_nmap("<leader>rm"), "Maven keymap <leader>rm should exist in Maven project")
assert_ok(has_nmap("<leader>om"), "Maven keymap <leader>om should exist in Maven project")
assert_ok(not has_nmap("<leader>rg"), "Gradle keymap <leader>rg must be hidden in Maven project")
assert_ok(not has_nmap("<leader>og"), "Gradle keymap <leader>og must be hidden in Maven project")
assert_ok(has_nmap("<leader>rd"), "Debug server keymap <leader>rd should exist in Maven project")

java_build.sync({ force = true, search_params = { dir = gradle_proj, filetype = "java" } })
assert_ok(has_nmap("<leader>rg"), "Gradle keymap <leader>rg should exist in Gradle project")
assert_ok(has_nmap("<leader>og"), "Gradle keymap <leader>og should exist in Gradle project")
assert_ok(not has_nmap("<leader>rm"), "Maven keymap <leader>rm must be hidden in Gradle project")
assert_ok(not has_nmap("<leader>om"), "Maven keymap <leader>om must be hidden in Gradle project")
assert_ok(has_nmap("<leader>rd"), "Debug server keymap <leader>rd should exist in Gradle project")

java_build.sync({ force = true, search_params = { dir = plain_dir, filetype = "lua" } })
assert_ok(not has_nmap("<leader>rm"), "Maven keymap <leader>rm must be hidden in non-Java dir")
assert_ok(not has_nmap("<leader>rg"), "Gradle keymap <leader>rg must be hidden in non-Java dir")
assert_ok(not has_nmap("<leader>rr"), "Run keymap <leader>rr must be hidden in non-Java dir")
assert_ok(not has_nmap("<leader>rd"), "Debug keymap <leader>rd must be hidden in non-Java dir")

vim.g.mapleader = old_leader
vim.fn.delete(tmp_build, "rf")

-- 8. Verify Spring Boot helper detection and bundle wiring
assert_ok(java_utils.is_spring_boot_config_file("src/main/resources/application.yml"), "application.yml should match")
assert_ok(java_utils.is_spring_boot_config_file("src/main/resources/application-dev.yaml"), "application-dev.yaml should match")
assert_ok(java_utils.is_spring_boot_config_file("src/main/resources/application.properties"), "application.properties should match")
assert_ok(java_utils.is_spring_boot_config_file("config/bootstrap-prod.yml"), "bootstrap-prod.yml should match")
assert_ok(java_utils.is_spring_boot_config_file("config/bootstrap.properties"), "bootstrap.properties should match")
assert_ok(not java_utils.is_spring_boot_config_file("docker-compose.yml"), "docker-compose.yml must not match")
assert_ok(not java_utils.is_spring_boot_config_file("gradle.properties"), "gradle.properties must not match")
assert_ok(not java_utils.is_spring_boot_config_file("application-notes/readme.yml"), "parent dir must not trigger match")

local sb_paths = java_utils.get_spring_boot_paths()
assert_ok(type(sb_paths) == "table" and type(sb_paths.bundles) == "table", "get_spring_boot_paths should return a table with bundles")

local jdtls_paths = java_utils.get_jdtls_paths()
if sb_paths.ls_path and #sb_paths.bundles > 0 then
  assert_ok(jdtls_paths.has_spring_boot, "get_jdtls_paths should report has_spring_boot when Mason package is installed")
  local bundle_set = {}
  for _, b in ipairs(jdtls_paths.bundles) do
    bundle_set[vim.fs.basename(b)] = true
  end
  assert_ok(bundle_set["jdt-ls-extension.jar"], "jdtls bundles should include Spring Boot jdt-ls-extension.jar")
end

-- 9. A jar jdtls has itself is not given to it a second time
if jdtls_paths.jdtls_dir then
  for _, jar in ipairs(jdtls_paths.bundles) do
    local own = vim.fs.joinpath(jdtls_paths.jdtls_dir, "plugins", vim.fs.basename(jar))
    assert_ok(vim.uv.fs_stat(own) == nil, "jdtls has this bundle already: " .. jar)
  end
end

-- 10. Quitting gives jdtls time to save its workspace
local workspace_dir, scratch = java_utils.workspace_dir, vim.fn.tempname()
java_utils.workspace_dir = function()
  return scratch
end
local built = jdtls_cfg.build_config({ bufnr = 0, jdtls = {} })
java_utils.workspace_dir = workspace_dir
vim.fn.delete(scratch, "rf")
if built then
  assert_ok(type(built.exit_timeout) == "number" and built.exit_timeout > 0, "jdtls should be waited for on exit")
  assert_ok(
    vim.tbl_contains(built.cmd, "-Dmaven.build.cache.enabled=false"),
    "the Maven build cache should be off in jdtls: without a .mvn folder it stops the import"
  )
end

print("Java config tests passed")
