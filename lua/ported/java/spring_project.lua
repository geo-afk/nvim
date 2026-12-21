--- Pure Spring Boot project data: validation, starter files, and Gradle tasks.
--- Neovim and process effects belong in java.spring_workflow.
local M = {}

local jvm_project = require("ported.utils.jvm_project")
local default_package, package_path, valid_package =
  jvm_project.default_package, jvm_project.package_path, jvm_project.valid_package

local function application_class(name)
  local parts = {}
  for part in name:gmatch("[%a%d]+") do
    parts[#parts + 1] = part:sub(1, 1):upper() .. part:sub(2)
  end
  return table.concat(parts) .. "Application"
end

--- Validate a Gradle-safe project directory/name.
M.validate_name = jvm_project.validate_name

--- The port a Spring application waits for a debugger on when none is
--- asked for: Gradle's `--debug-jvm`'s, which cannot be told another from the
--- command line. `:SpringDebug` asks the system for a free port instead, so
--- two applications can be debugged at once.
M.DEBUG_PORT = 5005

local function jdwp(port)
  return ("-agentlib:jdwp=transport=dt_socket,server=y,suspend=y,address=%d"):format(port)
end

local TASKS = {
  gradle = {
    run = "bootRun",
    test = "test",
    debug = "bootRun --debug-jvm",
    build = "build",
    clean = "clean",
  },
  maven = {
    run = "spring-boot:run",
    test = "test",
    debug = "spring-boot:run -Dspring-boot.run.jvmArguments=" .. jdwp(M.DEBUG_PORT),
    build = "package",
    clean = "clean",
  },
}

--- A Groovy string literal.
local function groovy(value)
  return "'" .. tostring(value):gsub("\\", "\\\\"):gsub("'", "\\'") .. "'"
end

--- A Gradle init script for `bootRun`: the JVM arguments the application
--- starts with (`opts.jvm_args`), and a debugger waited for on
--- `opts.debug_port` — its `debugOptions`, which is what `--debug-jvm` sets,
--- at a port of our choosing. Passed with `-I`, so the project's build is
--- not touched.
--- @param opts {jvm_args: string[]|nil, debug_port: integer|nil}
--- @return string
function M.gradle_init_script(opts)
  local lines = {
    "// Written by Neovim's Spring workflow for bootRun"
      .. (opts.debug_port and (": it waits for a debugger on port " .. opts.debug_port) or "") .. ".",
    "allprojects {",
    "  tasks.withType(JavaExec).configureEach { task ->",
    "    if (task.name == 'bootRun') {",
  }
  if opts.jvm_args and #opts.jvm_args > 0 then
    local quoted = {}
    for index, arg in ipairs(opts.jvm_args) do quoted[index] = groovy(arg) end
    lines[#lines + 1] = "      task.jvmArgs(" .. table.concat(quoted, ", ") .. ")"
  end
  if opts.debug_port then
    vim.list_extend(lines, {
      "      task.debugOptions {",
      "        enabled.set(true)",
      "        port.set(" .. opts.debug_port .. ")",
      "        server.set(true)",
      "        suspend.set(true)",
      "      }",
    })
  end
  vim.list_extend(lines, { "    }", "  }", "}", "" })
  return table.concat(lines, "\n")
end

--- The init script for a debugger on `port` alone.
--- @param port integer
--- @return string
function M.gradle_debug_script(port)
  return M.gradle_init_script({ debug_port = port })
end

--- The JVM arguments that let the Spring Boot language server read a
--- running application over JMX — VS Code's, as its client adds them to
--- every Spring Boot launch — with one of ours: the JMX connector is bound
--- to localhost, since it has no authentication.
--- @param jmx_port integer
--- @param project_name string
--- @return string[]
function M.live_jvm_args(jmx_port, project_name)
  return {
    "-Dspring.jmx.enabled=true",
    "-Dmanagement.endpoints.jmx.exposure.include=*",
    "-Dspring.application.admin.enabled=true",
    "-Dspring.boot.project.name=" .. tostring(project_name):gsub("[^%w_%-%.]", "_"),
    "-Djava.rmi.server.hostname=localhost",
    "-Dcom.sun.management.jmxremote.port=" .. jmx_port,
    "-Dcom.sun.management.jmxremote.host=localhost",
    "-Dcom.sun.management.jmxremote.authenticate=false",
    "-Dcom.sun.management.jmxremote.ssl=false",
  }
end

--- The address the language server reaches an application's JMX on.
--- @param jmx_port integer
--- @return string
function M.jmx_url(jmx_port)
  return ("service:jmx:rmi:///jndi/rmi://127.0.0.1:%d/jmxrmi"):format(jmx_port)
end

local quote = require("ported.utils.shell").single

--- A profile list as Spring takes it: names, comma-separated. It goes into a
--- shell command line, so nothing else.
local function valid_profile(profile)
  for name in (profile .. ","):gmatch("([^,]*),") do
    if not name:match("^[%w_%-%.]+$") then return false end
  end
  return true
end

--- The build tool's arguments for a Spring action.
---
--- `opts.profile` (`dev`, or `dev,local`) is the application's active
--- profiles, for `run` and `debug`: Maven's `spring-boot.run.profiles`,
--- Gradle's `--args`. A test run uses the profiles its tests declare.
--- `opts.port` is the debugger's port and `opts.jvm_args` the application's
--- JVM arguments, both given to Maven's `spring-boot.run.jvmArguments`;
--- Gradle takes them from `opts.init_script`, a file holding
--- `M.gradle_init_script`, and falls back to `--debug-jvm` (5005) without one.
--- @param action "run"|"test"|"debug"|"build"|"clean"
--- @param tool "gradle"|"maven"|nil  Gradle when not said
--- @param opts {profile: string|nil, port: integer|nil, jvm_args: string[]|nil, init_script: string|nil}|nil
--- @return string|nil task
--- @return string|nil why not
function M.task_for(action, tool, opts)
  local task = (TASKS[tool or "gradle"] or {})[action]
  if not task then return nil end
  if (action == "run" or action == "debug") and opts then
    local jvm_args = {}
    if action == "debug" and opts.port ~= nil then
      local port = tonumber(opts.port)
      if not port or port < 1 or port > 65535 or port % 1 ~= 0 then
        return nil, ("%s is not a port"):format(tostring(opts.port))
      end
      jvm_args[#jvm_args + 1] = jdwp(port)
    end
    vim.list_extend(jvm_args, opts.jvm_args or {})
    if tool == "maven" and #jvm_args > 0 then
      local joined = table.concat(jvm_args, " ")
      task = "spring-boot:run -Dspring-boot.run.jvmArguments=" .. (joined:find("%s") and quote(joined) or joined)
    end
    if (tool or "gradle") == "gradle" and opts.init_script then task = "bootRun -I " .. quote(opts.init_script) end
  end
  local profile = opts and opts.profile
  if not profile or profile == "" or (action ~= "run" and action ~= "debug") then return task end
  if not valid_profile(profile) then
    return nil, ("%q is not a profile name (letters, digits, -, _ and ., comma-separated)"):format(profile)
  end
  if tool == "maven" then return task .. " -Dspring-boot.run.profiles=" .. profile end
  return task .. " --args='--spring.profiles.active=" .. profile .. "'"
end

--- The class a module's application starts in: the one annotated
--- `@SpringBootApplication`, by its package. A Kotlin file whose `main` is a
--- top-level function is the class Kotlin makes of the file (`AppKt`).
--- @param files {path: string, text: string|nil}[]
--- @return string|nil
function M.main_class(files)
  for _, file in ipairs(files or {}) do
    local text = type(file.text) == "string" and file.text:gsub("/%*.-%*/", ""):gsub("//[^\n]*", "") or ""
    local after = text:match("@SpringBootApplication(.*)")
    local name = after and after:match("%f[%a]class%s+([%a_][%w_]*)")
    if name then
      if file.path:match("%.kt$") and ("\n" .. text):find("\nfun%s+main%s*%(") then
        name = file.path:match("([^/\\]+)%.kt$") .. "Kt"
      end
      local package = ("\n" .. text):match("\n%s*package%s+([%w_.]+)")
      return package and (package .. "." .. name) or name
    end
  end
  return nil
end

--- The command that starts an application from its compiled classes and
--- the classpath Maven wrote beside them (`M.REACTOR_CLASSPATH`): what a
--- module that depends on a sibling module is started with, since
--- `spring-boot:run` given to its reactor runs in every module, and given to
--- the module alone does not find the sibling.
--- @param main string  the application's class
--- @param opts {profile: string|nil, port: integer|nil, jvm_args: string[]|nil}|nil
--- @return string|nil command
--- @return string|nil why not
function M.java_command(main, opts)
  opts = opts or {}
  local words = { "java" }
  if opts.port ~= nil then
    local port = tonumber(opts.port)
    if not port or port < 1 or port > 65535 or port % 1 ~= 0 then
      return nil, ("%s is not a port"):format(tostring(opts.port))
    end
    words[#words + 1] = jdwp(port)
  end
  for _, arg in ipairs(opts.jvm_args or {}) do words[#words + 1] = arg:find("[^%w_%-%.=:,/@+]") and quote(arg) or arg end
  words[#words + 1] = ('-cp "target/classes:$(cat %s)"'):format(M.REACTOR_CLASSPATH)
  words[#words + 1] = main
  if opts.profile and opts.profile ~= "" then
    if not valid_profile(opts.profile) then
      return nil, ("%q is not a profile name (letters, digits, -, _ and ., comma-separated)"):format(opts.profile)
    end
    words[#words + 1] = "--spring.profiles.active=" .. opts.profile
  end
  return table.concat(words, " ")
end

--- Where Maven is asked to write a module's classpath, from the module, and
--- the goals that compile a module and write it.
M.REACTOR_CLASSPATH = "target/nvim-classpath.txt"
M.REACTOR_PREPARE = "-q compile dependency:build-classpath -Dmdep.outputFile=" .. M.REACTOR_CLASSPATH

--- The profiles a project's configuration files name: `application-dev.yml`
--- is `dev`. Each once, sorted.
--- @param paths string[]
--- @return string[]
function M.profiles(paths)
  local seen, out = {}, {}
  for _, path in ipairs(paths or {}) do
    local name = path:match("([^/\\]+)$") or ""
    local profile = name:match("^application%-(.+)%.properties$") or name:match("^application%-(.+)%.ya?ml$")
      or name:match("^bootstrap%-(.+)%.properties$") or name:match("^bootstrap%-(.+)%.ya?ml$")
    if profile and not seen[profile] then
      seen[profile] = true
      out[#out + 1] = profile
    end
  end
  table.sort(out)
  return out
end

--- A build file's text without its comments (`//`, `/* */`, `<!-- -->`).
local function code_of(text)
  return (text:gsub("<!%-%-.-%-%->", ""):gsub("/%*.-%*/", ""):gsub("//[^\n]*", ""))
end

--- The ids of the Gradle convention plugins that apply Spring Boot: script
--- plugins in `buildSrc` or an included build (`build-logic`), whose id is
--- their file name — `acme.spring-app.gradle.kts` is `acme.spring-app`.
--- Only the scripts are read: `buildSrc/build.gradle.kts` depends on Spring
--- Boot's Gradle plugin without being one.
--- @param files {path: string, text: string|nil}[]
--- @return string[]
function M.convention_ids(files)
  local ids = {}
  for _, file in ipairs(files or {}) do
    local id = file.path:match("/src/main/%a+/([^/]+)%.gradle%.kts$") or file.path:match("/src/main/%a+/([^/]+)%.gradle$")
    if id and type(file.text) == "string" and code_of(file.text):find("org.springframework.boot", 1, true) then
      ids[#ids + 1] = id
    end
  end
  return ids
end

--- Whether a build is a Spring Boot one, from its build files' text (the
--- build file, the one of the build above it, a version catalog): it names
--- Spring Boot — the Gradle plugin id and the Maven group are the same
--- string — or applies one of `convention_ids`.
--- @param texts (string|nil)[]
--- @param convention_ids string[]|nil
--- @return boolean
function M.is_spring(texts, convention_ids)
  for _, text in ipairs(texts or {}) do
    if type(text) == "string" then
      if text:find("org.springframework.boot", 1, true) then return true end
      local code = code_of(text)
      for _, id in ipairs(convention_ids or {}) do
        if code:find("[\"'`]" .. vim.pesc(id) .. "[\"'`]") then return true end
      end
    end
  end
  return false
end

--- Whether a build has the actuator, which the language server reads a
--- running application's live data through.
--- @param texts (string|nil)[]
--- @return boolean
function M.has_actuator(texts)
  for _, text in ipairs(texts or {}) do
    if type(text) == "string" and code_of(text):find("spring-boot-starter-actuator", 1, true) then return true end
  end
  return false
end

--- The jdtls root that holds a project: the nearest of `roots` at or above
--- `root`.
--- @param root string
--- @param roots string[]
--- @return string|nil
function M.jdtls_root(root, roots)
  local best
  for _, candidate in ipairs(roots or {}) do
    local dir = candidate:gsub("/+$", "")
    if (root == dir or root:sub(1, #dir + 1) == dir .. "/") and (not best or #dir > #best) then best = dir end
  end
  return best
end

--- The nvim-dap configuration that attaches to a Spring application waiting
--- on `port`. jdtls's Java adapter when a jdtls holds the project
--- (`facts.jdtls_root`) — it resolves sources through it, and finds it by
--- `cwd`; being defined is not enough, since it asks a running jdtls and a
--- Kotlin project never starts one. Otherwise kotlin-debug-adapter. Nil when
--- neither can attach.
--- @param adapters table<string, any>  dap.adapters, or a set of their names
--- @param port integer
--- @param root string
--- @param facts {jdtls_root: string|nil, name: string|nil}|nil  `name` is the session's, "Spring Boot (attach)" unless said
--- @return table|nil
function M.attach_config(adapters, port, root, facts)
  facts = facts or {}
  local name = facts.name or "Spring Boot (attach)"
  if adapters.java and facts.jdtls_root then
    return {
      type = "java", request = "attach", name = name,
      hostName = "127.0.0.1", port = port, cwd = facts.jdtls_root,
    }
  end
  if adapters.kotlin then
    return {
      type = "kotlin", request = "attach", name = name,
      hostName = "localhost", port = port, timeout = 5000, projectRoot = root,
    }
  end
  return nil
end

--- The port a JVM says it is waiting for a debugger on, from its line
--- `Listening for transport dt_socket at address: 5005`.
--- @param line string|nil
--- @return integer|nil
function M.listening(line)
  if type(line) ~= "string" then return nil end
  return tonumber(line:match("Listening for transport dt_socket at address: [%w%.%*]-:?(%d+)%s*$"))
end

--- Build a runnable Spring Boot web starter as file data.
--- @param options {name: string, package_name: string|nil}
--- @return {name: string, package_name: string, application_class: string, files: {path: string, content: string}[]}|nil, string|nil
function M.template(options)
  options = options or {}
  local ok, err = M.validate_name(options.name)
  if not ok then return nil, err end

  local package_name = options.package_name or default_package(options.name)
  if not valid_package(package_name) then
    return nil, "Package names need at least two dot-separated valid Java identifiers."
  end

  local package_dir = package_path(package_name)
  local class_name = application_class(options.name)
  return {
    name = options.name,
    package_name = package_name,
    application_class = class_name,
    files = {
      {
        path = "settings.gradle",
        content = ("rootProject.name = '%s'\n"):format(options.name),
      },
      {
        path = "gradle.properties",
        content = "org.gradle.configuration-cache=true\norg.gradle.parallel=true\n",
      },
      {
        path = "build.gradle",
        content = [[plugins {
    id 'java'
    id 'org.springframework.boot' version '3.4.5'
    id 'io.spring.dependency-management' version '1.1.7'
}

group = 'com.example'
version = '0.1.0-SNAPSHOT'

repositories {
    mavenCentral()
}

dependencies {
    implementation 'org.springframework.boot:spring-boot-starter-web'
    testImplementation 'org.springframework.boot:spring-boot-starter-test'
}

tasks.named('test') {
    useJUnitPlatform()
}
]],
      },
      {
        path = "src/main/java/" .. package_dir .. "/" .. class_name .. ".java",
        content = ([[package %s;

import java.util.Map;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

@SpringBootApplication
@RestController
public class %s {
    public static void main(String[] args) {
        SpringApplication.run(%s.class, args);
    }

    @GetMapping("/api/health")
    Map<String, String> health() {
        return Map.of("status", "ok");
    }
}
]]):format(package_name, class_name, class_name),
      },
      {
        path = "src/test/java/" .. package_dir .. "/" .. class_name .. "Tests.java",
        content = ([[package %s;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.web.servlet.MockMvc;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@AutoConfigureMockMvc
class %sTests {
    @Autowired
    private MockMvc mockMvc;

    @Test
    void health_endpoint_is_available() throws Exception {
        mockMvc.perform(get("/api/health"))
            .andExpect(status().isOk())
            .andExpect(jsonPath("$.status").value("ok"));
    }
}
]]):format(package_name, class_name),
      },
      {
        path = ".gitignore",
        content = ".gradle/\nbuild/\n.idea/\n*.iml\n",
      },
      {
        path = "README.md",
        content = ([[# %s

Spring Boot web starter.

```sh
./gradlew test
./gradlew bootRun
```

The health endpoint is available at `GET /api/health`.
From Neovim, use `:SpringRun`, `:CodeTest`, and `:CodeBuild`.
]]):format(options.name),
      },
    },
  }
end

return M
