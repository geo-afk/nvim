-- =============================================================================
-- lua/overseer_templates/java/maven.lua
-- Maven (mvnw / mvn) tasks for Overseer
-- =============================================================================

local detector = require("overseer_templates.detector")

local maven_problem_matcher = {
  {
    pattern = {
      {
        regexp = "^%[ERROR%] ([^:]+):%[(%d+),(%d+)%] (.+)$",
        file = 1,
        line = 2,
        column = 3,
        message = 4,
      },
    },
  },
}

local function make_mvn_task(args, label, extra_tags, opts)
  opts = opts or {}
  local root = detector.get_maven_root() or vim.fn.getcwd()
  local bin = detector.get_maven_bin(root)
  if not bin then
    vim.notify(
      "Maven executable not found (no mvnw.cmd in project and `mvn` not on PATH)",
      vim.log.levels.WARN,
      { title = "Maven" }
    )
    bin = "mvn"
  end
  local cmd = { bin }
  vim.list_extend(cmd, args)

  local tags = { "java", "maven" }
  if extra_tags then
    vim.list_extend(tags, extra_tags)
  end

  local components = {
    "on_exit_set_status",
    { "on_complete_notify", system = "unfocused" },
    "on_complete_dispose",
  }
  if opts.quickfix then
    table.insert(components, 3, { "on_output_parse", problem_matcher = maven_problem_matcher })
    table.insert(components, 4, { "on_output_quickfix", open_on_exit = "failure", set_diagnostics = true })
  end

  return {
    name = label,
    cmd = cmd,
    cwd = root,
    components = components,
    metadata = { tags = tags },
  }
end

return {
  {
    name = "mvn: compile",
    builder = function()
      return make_mvn_task({ "compile" }, "mvn compile", { "build" }, { quickfix = true })
    end,
    priority = 10,
    tags = { "java", "maven", "build" },
  },
  {
    name = "mvn: test",
    builder = function()
      return make_mvn_task({ "test" }, "mvn test", { "test" }, { quickfix = true })
    end,
    priority = 15,
    tags = { "java", "maven", "test" },
  },
  {
    name = "mvn: test (current class)",
    builder = function()
      local cls = vim.fn.expand("%:t:r")
      return make_mvn_task({ "test", "-Dtest=" .. cls }, "mvn test -Dtest=" .. cls, { "test" }, { quickfix = true })
    end,
    priority = 12,
    tags = { "java", "maven", "test" },
  },
  {
    name = "mvn: package (-DskipTests)",
    builder = function()
      return make_mvn_task({ "package", "-DskipTests" }, "mvn package -DskipTests", { "build" }, { quickfix = true })
    end,
    priority = 20,
    tags = { "java", "maven", "build" },
  },
  {
    name = "mvn: clean verify",
    builder = function()
      return make_mvn_task({ "clean", "verify" }, "mvn clean verify", { "build", "test" }, { quickfix = true })
    end,
    priority = 25,
    tags = { "java", "maven", "build", "test" },
  },
  {
    name = "mvn: clean compile",
    builder = function()
      return make_mvn_task({ "clean", "compile" }, "mvn clean compile", { "build" }, { quickfix = true })
    end,
    priority = 22,
    tags = { "java", "maven", "build" },
  },
  {
    name = "mvn: dependency:tree",
    builder = function()
      return make_mvn_task({ "dependency:tree" }, "mvn dependency:tree", { "deps" })
    end,
    priority = 40,
    tags = { "java", "maven" },
  },
  {
    name = "mvn: custom goal...",
    params = {
      goals = {
        type = "string",
        name = "Maven goals / args",
        description = "e.g. clean package -DskipTests",
        default = "clean test",
      },
    },
    builder = function(params)
      local args = vim.split(vim.trim(params.goals or ""), "%s+", { trimempty = true })
      if #args == 0 then
        args = { "compile" }
      end
      return make_mvn_task(args, "mvn " .. table.concat(args, " "), {}, { quickfix = true })
    end,
    priority = 50,
    tags = { "java", "maven" },
  },
  {
    name = "mvn: spring-boot:run",
    builder = function()
      return make_mvn_task({ "spring-boot:run" }, "mvn spring-boot:run", { "run" })
    end,
    priority = 30,
    tags = { "java", "maven", "run" },
  },
  {
    name = "mvn: spring-boot:run (debug :5005)",
    builder = function()
      return make_mvn_task({
        "spring-boot:run",
        "-Dspring-boot.run.jvmArguments=-agentlib:jdwp=transport=dt_socket,server=y,suspend=n,address=*:5005",
      }, "mvn spring-boot:run (debug :5005)", { "run", "debug" })
    end,
    priority = 31,
    tags = { "java", "maven", "run", "debug" },
  },
}
