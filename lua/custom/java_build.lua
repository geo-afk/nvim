-- =============================================================================
--  lua/custom/java_build.lua  ·  Context-aware Maven / Gradle / Java keymaps
--
--  Detects whether the active buffer/project uses Maven, Gradle, or standalone
--  Java and dynamically registers ONLY the relevant <leader>r* and <leader>o*
--  keymaps and which-key group labels. Inactive build tools stay hidden.
-- =============================================================================

local M = {}

local detector = require("overseer_templates.detector")

local last_sig = nil

local ALL_DYNAMIC_KEYS = {
  "<leader>oj",
  "<leader>om",
  "<leader>og",
  "<leader>rj",
  "<leader>rm",
  "<leader>rg",
  "<leader>rr",
  "<leader>rb",
  "<leader>rt",
  "<leader>rT",
  "<leader>rd",
}

local function set_key(lhs, fn, desc)
  vim.keymap.set("n", lhs, fn, { noremap = true, silent = true, desc = desc })
end

local function del_key(lhs)
  pcall(vim.keymap.del, "n", lhs)
end

local function call_overseer(method)
  local ok_loader, loader = pcall(require, "custom.loader")
  if ok_loader then
    loader.load("plugins.overseer", { trigger = "java_build" })
  end
  local ok_ov, ov_mod = pcall(require, "plugins.overseer")
  if ok_ov and type(ov_mod) == "table" and type(ov_mod[method]) == "function" then
    ov_mod[method]()
  else
    vim.notify("Overseer Java runner is not available", vim.log.levels.WARN, { title = "Overseer" })
  end
end

local function update_which_key_group(state)
  local ok_wk, wk = pcall(require, "which-key")
  if not ok_wk then
    return
  end

  if not state.is_java then
    return
  end

  local group_name
  if state.has_maven and state.has_gradle then
    group_name = "Run / Maven & Gradle"
  elseif state.has_maven then
    group_name = "Run / Maven"
  elseif state.has_gradle then
    group_name = "Run / Gradle"
  else
    group_name = "Run / Java"
  end

  wk.add({
    { "<leader>r", group = group_name, icon = { icon = "󱂬 ", hl = "MiniIconsOrange" } },
  })
end

---Synchronize active Maven/Gradle/Java build keymaps for the current context.
---@param opts? { force?: boolean, search_params?: overseer.SearchParams }
---@return table state
function M.sync(opts)
  opts = opts or {}
  if opts.force then
    detector.clear_cache()
    last_sig = nil
  end

  local state = detector.detect_state(opts.search_params)
  local sig = table.concat({
    state.is_java and "1" or "0",
    state.has_maven and "1" or "0",
    state.has_gradle and "1" or "0",
  }, ":")

  if sig == last_sig then
    return state
  end
  last_sig = sig

  for _, lhs in ipairs(ALL_DYNAMIC_KEYS) do
    del_key(lhs)
  end

  if state.has_maven then
    set_key("<leader>rm", function()
      call_overseer("run_maven")
    end, "Maven: Tasks")
    set_key("<leader>om", function()
      call_overseer("run_maven")
    end, "Overseer: Maven tasks")
  end

  if state.has_gradle then
    set_key("<leader>rg", function()
      call_overseer("run_gradle")
    end, "Gradle: Tasks")
    set_key("<leader>og", function()
      call_overseer("run_gradle")
    end, "Overseer: Gradle tasks")
  end

  if state.has_maven or state.has_gradle then
    set_key("<leader>rd", function()
      call_overseer("debug_server")
    end, "Run: Debug server (:5005)")
  end

  if state.is_java then
    local tool_label = (state.has_maven and state.has_gradle and "Maven/Gradle")
      or (state.has_maven and "Maven")
      or (state.has_gradle and "Gradle")
      or "Java"

    set_key("<leader>rj", function()
      call_overseer("run_java")
    end, "Java: All tasks")
    set_key("<leader>oj", function()
      call_overseer("run_java")
    end, "Overseer: Java tasks")
    set_key("<leader>rr", function()
      call_overseer("run_app")
    end, "Run: Application (" .. tool_label .. ")")
    set_key("<leader>rb", function()
      call_overseer("build")
    end, "Run: Build (" .. tool_label .. ")")
    set_key("<leader>rt", function()
      call_overseer("test")
    end, "Run: Test suite (" .. tool_label .. ")")
    set_key("<leader>rT", function()
      call_overseer("test_class")
    end, "Run: Test current class (" .. tool_label .. ")")
  end

  update_which_key_group(state)
  return state
end

function M.setup()
  local aug = vim.api.nvim_create_augroup("JavaBuildKeymaps", { clear = true })

  vim.api.nvim_create_autocmd("BufEnter", {
    group = aug,
    callback = function(ev)
      if vim.bo[ev.buf].buftype ~= "" then
        return
      end
      M.sync()
    end,
  })

  vim.api.nvim_create_autocmd("DirChanged", {
    group = aug,
    callback = function()
      M.sync({ force = true })
    end,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = aug,
    pattern = { "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts" },
    callback = function()
      local ok_ov, ov = pcall(require, "overseer")
      if ok_ov and type(ov.clear_task_cache) == "function" then
        pcall(ov.clear_task_cache)
      end
      M.sync({ force = true })
    end,
  })

  M.sync()
end

return M
