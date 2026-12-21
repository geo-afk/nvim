--- The Spring Boot Tools package as mason installs it (`vscode-spring-boot-tools`,
--- the VS Code extension's .vsix): which jars go into jdtls, and the settings
--- the language server is given.
---
--- Both are read from the extension's own package.json rather than written
--- down here, so they follow the installed version. VS Code does the same:
--- `contributes.javaExtensions` is the list the Java extension loads into
--- jdtls — five jars, not every jar mason links into `share/.../jdtls/`
--- (`xml-ls-extension` is for the XML server, `commons-lsp-extensions` the
--- language server's own) — and `contributes.configuration` is the settings,
--- whose defaults VS Code sends whether or not anyone changed them.
---
--- Pure: a decoded manifest in, lists and tables out.
local M = {}

--- The setting namespaces the server reads. The manifest also declares
--- `boot-java-vscode-only.*` and `spring.tools.*`, which are the VS Code
--- client's own.
M.NAMESPACES = { "boot-java", "spring-boot" }

--- Decode package.json's text.
--- @param text string|nil
--- @return table|nil
function M.decode(text)
  if type(text) ~= "string" then return nil end
  local ok, value = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  return ok and type(value) == "table" and value or nil
end

--- The jars to load into jdtls, as absolute paths.
--- @param manifest table|nil
--- @param extension_dir string  the directory package.json is in
--- @return string[]
function M.bundles(manifest, extension_dir)
  local listed = manifest and manifest.contributes and manifest.contributes.javaExtensions
  local out = {}
  for _, jar in ipairs(type(listed) == "table" and listed or {}) do
    if type(jar) == "string" then
      out[#out + 1] = vim.fs.joinpath(extension_dir, (jar:gsub("^%./", "")))
    end
  end
  return out
end

local function ours(key)
  for _, namespace in ipairs(M.NAMESPACES) do
    if key == namespace or key:sub(1, #namespace + 1) == namespace .. "." then return true end
  end
  return false
end

--- Put `value` at the dotted `key` in `tree`. A key that is already a value
--- on the way down keeps that value: the manifest is the server's, and a
--- later one that declares `a` and `a.b` must not raise here.
local function put(tree, key, value)
  local parts = vim.split(key, ".", { plain = true })
  local node = tree
  for index = 1, #parts - 1 do
    local part = parts[index]
    if node[part] == nil then node[part] = {} end
    if type(node[part]) ~= "table" then return end
    node = node[part]
  end
  if node[parts[#parts]] == nil then node[parts[#parts]] = value end
end

--- The server's settings: every default the manifest declares in the
--- server's namespaces, nested by their dots (`boot-java.validation.spel.on`
--- is `settings["boot-java"].validation.spel.on`), with `overrides` on top.
--- A setting with no default is left out, so the server's own applies.
--- @param manifest table|nil
--- @param overrides table|nil  in the same nested shape
--- @return table
function M.settings(manifest, overrides)
  local configuration = manifest and manifest.contributes and manifest.contributes.configuration
  if type(configuration) == "table" and not vim.islist(configuration) then configuration = { configuration } end

  local keys, defaults = {}, {}
  for _, section in ipairs(type(configuration) == "table" and configuration or {}) do
    for key, property in pairs(type(section.properties) == "table" and section.properties or {}) do
      if ours(key) and type(property) == "table" and property.default ~= nil then
        keys[#keys + 1] = key
        defaults[key] = property.default
      end
    end
  end
  -- Shorter keys first, so a value always lands before anything under it
  -- and the outcome does not depend on the order `pairs` happened to use.
  table.sort(keys, function(a, b)
    if #a ~= #b then return #a < #b end
    return a < b
  end)

  local tree = {}
  for _, key in ipairs(keys) do put(tree, key, defaults[key]) end
  return vim.tbl_deep_extend("force", tree, overrides or {})
end

return M
