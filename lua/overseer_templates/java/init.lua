-- =============================================================================
-- lua/overseer_templates/java/init.lua
-- Java overseer templates aggregator (Maven, Gradle, standalone JDK)
-- =============================================================================

local detector = require("overseer_templates.detector")

return {
  get_templates = function(opts)
    local templates = {}

    local function add(m)
      if type(m) ~= "table" then
        return
      end
      if m.name then
        local t = vim.deepcopy(m)
        t.condition = nil
        templates[#templates + 1] = t
      else
        for _, sub in ipairs(m) do
          if type(sub) == "table" and sub.name then
            local t = vim.deepcopy(sub)
            t.condition = nil
            templates[#templates + 1] = t
          end
        end
      end
    end

    local maven_root = detector.get_maven_root(opts)
    if maven_root and detector.get_maven_bin(maven_root) then
      local ok, m = pcall(require, "overseer_templates.java.maven")
      if ok then
        add(m)
      end
    end

    local gradle_root = detector.get_gradle_root(opts)
    if gradle_root and detector.get_gradle_bin(gradle_root) then
      local ok, m = pcall(require, "overseer_templates.java.gradle")
      if ok then
        add(m)
      end
    end

    if vim.fn.executable("java") == 1 then
      local ok, m = pcall(require, "overseer_templates.java.javac")
      if ok then
        add(m)
      end
    end

    return templates
  end,
}
