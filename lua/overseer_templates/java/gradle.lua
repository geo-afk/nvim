-- =============================================================================
-- lua/overseer_templates/java/gradle.lua
-- Gradle (gradlew / gradle) tasks for Overseer
-- =============================================================================

local detector = require("overseer_templates.detector")

local gradle_problem_matcher = {
  {
    pattern = {
      {
        regexp = "^(.+%.java):(%d+): error: (.+)$",
        file = 1,
        line = 2,
        message = 3,
      },
    },
  },
}

local function make_gradle_task(args, label, extra_tags, opts)
  opts = opts or {}
  local root = detector.get_gradle_root() or vim.fn.getcwd()
  local bin = detector.get_gradle_bin(root)
  if not bin then
    vim.notify(
      "Gradle executable not found (no gradlew.bat in project and `gradle` not on PATH)",
      vim.log.levels.WARN,
      { title = "Gradle" }
    )
    bin = "gradle"
  end
  local cmd = { bin, "--console=plain" }
  vim.list_extend(cmd, args)

  local tags = { "java", "gradle" }
  if extra_tags then
    vim.list_extend(tags, extra_tags)
  end

  local components = {
    "on_exit_set_status",
    { "on_complete_notify", system = "unfocused" },
    "on_complete_dispose",
  }
  if opts.quickfix then
    table.insert(components, 3, { "on_output_parse", problem_matcher = gradle_problem_matcher })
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
    name = "gradle: build",
    builder = function()
      return make_gradle_task({ "build" }, "gradle build", { "build" }, { quickfix = true })
    end,
    priority = 10,
    tags = { "java", "gradle", "build" },
  },
  {
    name = "gradle: test",
    builder = function()
      return make_gradle_task({ "test" }, "gradle test", { "test" }, { quickfix = true })
    end,
    priority = 15,
    tags = { "java", "gradle", "test" },
  },
  {
    name = "gradle: test (current class)",
    builder = function()
      local cls = vim.fn.expand("%:t:r")
      return make_gradle_task({ "test", "--tests", "*." .. cls }, "gradle test --tests *." .. cls, { "test" }, {
        quickfix = true,
      })
    end,
    priority = 12,
    tags = { "java", "gradle", "test" },
  },
  {
    name = "gradle: run",
    builder = function()
      return make_gradle_task({ "run" }, "gradle run", { "run" })
    end,
    priority = 20,
    tags = { "java", "gradle", "run" },
  },
  {
    name = "gradle: bootRun",
    builder = function()
      return make_gradle_task({ "bootRun" }, "gradle bootRun", { "run" })
    end,
    priority = 25,
    tags = { "java", "gradle", "run" },
  },
  {
    name = "gradle: bootRun (--debug-jvm)",
    builder = function()
      return make_gradle_task({ "bootRun", "--debug-jvm" }, "gradle bootRun --debug-jvm", { "run", "debug" })
    end,
    priority = 26,
    tags = { "java", "gradle", "run", "debug" },
  },
  {
    name = "gradle: clean build",
    builder = function()
      return make_gradle_task({ "clean", "build" }, "gradle clean build", { "build", "test" }, { quickfix = true })
    end,
    priority = 30,
    tags = { "java", "gradle", "build" },
  },
  {
    name = "gradle: dependencies",
    builder = function()
      return make_gradle_task({ "dependencies", "--configuration", "runtimeClasspath" }, "gradle dependencies", { "deps" })
    end,
    priority = 40,
    tags = { "java", "gradle" },
  },
  {
    name = "gradle: custom task...",
    params = {
      tasks = {
        type = "string",
        name = "Gradle tasks / args",
        description = "e.g. clean test --info",
        default = "clean build",
      },
    },
    builder = function(params)
      local args = vim.split(vim.trim(params.tasks or ""), "%s+", { trimempty = true })
      if #args == 0 then
        args = { "build" }
      end
      return make_gradle_task(args, "gradle " .. table.concat(args, " "), {}, { quickfix = true })
    end,
    priority = 50,
    tags = { "java", "gradle" },
  },
}
