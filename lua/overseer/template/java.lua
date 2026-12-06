-- =============================================================================
-- lua/overseer/template/java.lua
-- Java project runner provider for Overseer (Maven, Gradle, javac/java).
-- =============================================================================

local detector = require("overseer_templates.detector")

---@type overseer.TemplateFileProvider
return {
  generator = function(opts, cb)
    local is_match, _ = detector.is_java(opts)
    if not is_match then
      return "Not a Java project"
    end

    local tmpls = require("overseer_templates.java.init").get_templates(opts)
    if cb then
      cb(tmpls)
    else
      return tmpls
    end
  end,
}
