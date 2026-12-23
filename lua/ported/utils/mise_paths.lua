--- Where mise keeps its files and reads its global configuration, for an
--- environment and a home directory given as arguments. Pure.
---
--- Here rather than in lua/mise/ because modules below every feature ask it
--- too — utils/kmp_sdks puts mise's shims on PATH — and java.runtime and
--- java.toolchain each had their own copy, one of which ignored
--- `$MISE_DATA_DIR`. lua/mise/core.lua re-exports it, and
--- test/mise_core_spec.lua holds it.
local M = {}

local function set(value) return type(value) == "string" and value ~= "" end

--- Where mise keeps what it installs: `$MISE_DATA_DIR`, else XDG's data
--- directory, else `%LOCALAPPDATA%` on Windows or `~/.local/share`, then `mise`.
--- @param env table<string, string?>  the environment (vim.env, or a spec's)
--- @param home string
--- @return string
function M.data_dir(env, home)
  if set(env.MISE_DATA_DIR) then return env.MISE_DATA_DIR end
  local xdg = set(env.XDG_DATA_HOME) and env.XDG_DATA_HOME
    or set(env.LOCALAPPDATA) and env.LOCALAPPDATA
    or (home .. "/.local/share")
  return xdg .. "/mise"
end

--- Where mise reads its global configuration: `$MISE_CONFIG_DIR`, else XDG's.
--- @param env table<string, string?>
--- @param home string
--- @return string
function M.config_dir(env, home)
  if set(env.MISE_CONFIG_DIR) then return env.MISE_CONFIG_DIR end
  local xdg = set(env.XDG_CONFIG_HOME) and env.XDG_CONFIG_HOME or (home .. "/.config")
  return xdg .. "/mise"
end

--- Mise's global configuration files: a pin from one of these is the
--- machine's default, not a project's choice. `realpath` adds the file a
--- link names, so a dotfiles-managed config is known by both paths.
--- @param env table<string, string?>
--- @param home string
--- @param realpath (fun(path: string): string|nil)|nil
--- @return string[]
function M.global_configs(env, home, realpath)
  local dir = M.config_dir(env, home)
  local paths = { dir .. "/config.toml", dir .. "/config.local.toml", home .. "/.tool-versions", "/etc/mise/config.toml" }
  if set(env.MISE_GLOBAL_CONFIG_FILE) then table.insert(paths, 1, env.MISE_GLOBAL_CONFIG_FILE) end
  local out = {}
  for _, path in ipairs(paths) do
    out[#out + 1] = path
    local real = realpath and realpath(path)
    if real and real ~= path then out[#out + 1] = real end
  end
  return out
end

return M
