--- Which Gradle the language server imports a project with.
---
--- jdtls does not ship a Gradle. It ships Buildship, and Buildship has a
--- `DEFAULT_DISTRIBUTION` it falls back to when a project does not pin one —
--- in jdtls 1.61 that is Gradle 8.9. The fallback is reached for any Gradle
--- project without a `gradle/wrapper/gradle-wrapper.properties`, which is
--- most of them before the first `gradle wrapper`.
---
--- Gradle 8.9 predates Java 25. The Gradle that runs the import is the
--- *editor's* Gradle, not the project's, and it runs on the JVM jdtls itself
--- is running on — here mise's temurin-25. Groovy inside 8.9 cannot read a
--- class file that new, so the import ends in
---
---     BUG! exception in phase 'semantic analysis' in source unit
---     '_BuildScript_' Unsupported class file major version 69
---
--- and then
---
---     Synchronize project <name> failed due to an error connecting to the
---     Gradle build.
---     <name> does not exist
---
--- A project that does not exist has no classpath, so nothing in it resolves:
--- no completions, no hover, and every symbol from every dependency
--- unresolved. Lombok is the one noticed first, because `@Data` sitting right
--- there in the file makes it look as though the annotation processor is what
--- broke — the lombok javaagent is on jdtls's command line and working, and
--- it has nothing to do with it.
---
--- The fix is to hand jdtls the Gradle that is already on this machine, the
--- one `gradle build` uses, instead of letting it fall back to 8.9. jdtls
--- reads it from `java.import.gradle.home`, and reads it *fourth*:
---
---   1. the project's wrapper, when `gradle-wrapper.properties` is there
---   2. `java.import.gradle.version`
---   3. `java.import.gradle.home`          ← this
---   4. Buildship's `DEFAULT_DISTRIBUTION` ← the broken fallback
---
--- So a project that pins its own Gradle keeps it. This replaces the
--- fallback, nothing else. (A project whose *wrapper* pins a Gradle older
--- than the JVM jdtls runs on fails the same way, and cannot be fixed from
--- here: it needs either a newer wrapper or a JDK that Gradle supports in
--- `java.import.gradle.java.home`.)
local M = {}

--- The Gradle installation directory that holds `executable`, or nil.
---
--- Pure: `is_distribution` answers whether a directory is a Gradle
--- installation, and nothing here touches the filesystem.
---
--- A distribution keeps its launcher at `<install>/bin/gradle`, so the
--- install is two directories up. Homebrew puts a two-line shim there
--- instead and the distribution one directory further in, at
--- `<install>/libexec` — which is why there are two candidates rather than
--- one, and why the plain layout is tried first.
---
---@param executable string|nil Path to `gradle`, with symlinks resolved.
---@param is_distribution fun(dir: string): boolean
---@return string|nil
function M.installation(executable, is_distribution)
  if type(executable) ~= "string" or executable == "" then return nil end

  local bin = vim.fs.dirname(executable)
  if not bin or bin == "" or bin == executable then return nil end

  local root = vim.fs.dirname(bin)
  if not root or root == "" or root == bin then return nil end

  for _, candidate in ipairs({ root, vim.fs.joinpath(root, "libexec") }) do
    if is_distribution(candidate) then return candidate end
  end
  return nil
end

--- The `settings` tree that names `home` as the Gradle to import with.
---
--- Separate from `installation` because it is sent twice and the two copies
--- have to agree: once as the client's `settings`, and once inside
--- `initializationOptions`. Only the second one arrives in time — jdtls
--- imports the project while it is handling `initialize`, which is before
--- any `workspace/didChangeConfiguration` can reach it. Sending it only as
--- `settings` sets the preference a second too late and the import has
--- already fallen back to 8.9.
---
---@param home string
---@return table
function M.settings(home)
  return { java = { import = { gradle = { home = home } } } }
end

-- ---------------------------------------------------------------------------
-- The wrapper a generated project does not have yet
-- ---------------------------------------------------------------------------

--- The Gradle a `gradle wrapper` run pins into a new project.
---
--- A version rather than "latest", because the wrapper is a file in the
--- project that outlives this configuration and a project generated today
--- should build tomorrow.
M.WRAPPER_VERSION = "8.10.2"

--- How long a `gradle wrapper` run may take. It downloads a distribution
--- the first time, over whatever connection the machine has.
M.WRAPPER_TIMEOUT = 120000

--- Make a generated project on disk and open it: write `template.files`
--- under `<parent>/<template.name>` (refusing a path that exists), change
--- to it, open its entry file, say so, and add the Gradle wrapper. Spring's
--- `:SpringNew` and KMP's `:KmpNew` were this function twice.
---
--- @param template { name: string, files: {path: string, content: string}[] }|nil  nil with `err` when it could not be made
--- @param err string|nil
--- @param opts { parent: string|nil, entry: string[]|nil, label: string, run_hint: string,
---   notify: fun(message: string, level: number|nil) }  `entry` the path under the root to open
--- @return string|nil root
function M.new_project(template, err, opts)
  if not template then
    opts.notify(err or "The project could not be made", vim.log.levels.ERROR)
    return nil
  end
  local parent = vim.fs.normalize(vim.fn.fnamemodify(opts.parent or vim.fn.getcwd(), ":p"))
  local root = vim.fs.joinpath(parent, template.name)
  local written, write_err = require("ported.utils.file").write_tree(root, template.files)
  if not written then
    opts.notify(write_err or ("Could not write " .. root), vim.log.levels.ERROR)
    return nil
  end
  vim.cmd.cd(root)
  vim.cmd.edit(vim.fs.joinpath(root, unpack(opts.entry or {})))
  opts.notify(("Created %s project at %s"):format(opts.label, root))
  M.ensure_wrapper(root, { notify = opts.notify, run_hint = opts.run_hint })
  return root
end

--- Add `./gradlew` to a project that has just been generated.
---
--- Asynchronous and best-effort: a project without a wrapper is a project
--- that builds with the `gradle` on the PATH, which is a worse day and not a
--- broken one, so every outcome here is a notification rather than an error.
--- Both `java/spring_workflow.lua` and `kmp/workflow.lua` had a copy of
--- this, identical but for the command names in the message — which is the
--- one part that is theirs, so it is the one part they pass in.
---
--- @param root string
--- @param opts { notify: fun(message: string, level: number|nil), run_hint: string }
function M.ensure_wrapper(root, opts)
  local gradle = vim.fn.exepath("gradle")
  if gradle == "" then
    opts.notify(
      "Project created. Install Gradle once, then run gradle wrapper in the project to add ./gradlew.",
      vim.log.levels.WARN
    )
    return
  end

  vim.system(
    { gradle, "wrapper", "--gradle-version", M.WRAPPER_VERSION },
    { cwd = root, timeout = M.WRAPPER_TIMEOUT },
    function(result)
      vim.schedule(function()
        if result.code == 0 then
          opts.notify("Created Gradle wrapper. Run with " .. opts.run_hint .. ".")
        else
          opts.notify(
            "Project created, but Gradle wrapper setup failed: " .. (result.stderr or "unknown error"),
            vim.log.levels.WARN
          )
        end
      end)
    end
  )
end

return M
