-- custom/explorer/icons.lua
--
-- File icons come from mini.icons (already installed and set up at startup),
-- so glyphs and colours match the rest of the editor and follow the theme.
-- Directory glyphs stay explorer-owned because they reflect open/closed
-- state.  A tiny fallback keeps the tree usable if mini.icons is missing.
--
-- config: icons = { style = "auto" | "none", overrides = { [name|ext] = { icon, hl } } }

local cfg = require("custom.explorer.config")

local M = {}

M.DIR_OPEN = "󰝰"
M.DIR_CLOSED = "󰉋"
M.SYMLINK = "󰉒"
M.FILE_DEF = "󰈔"

local function overrides_for(path)
  local ov = (cfg.get().icons or {}).overrides
  if not ov then
    return nil
  end
  local name = vim.fs.basename(path):lower()
  return ov[name] or ov[name:match("%.([^.]+)$") or ""]
end

local function with_mini(mini_icons)
  return function(path, is_dir, is_link)
    if is_dir then
      return M.DIR_CLOSED, "ExplorerIconDir"
    end
    if is_link then
      return M.SYMLINK, "ExplorerIconLink"
    end
    local ov = overrides_for(path)
    if ov then
      return ov[1], ov[2] or "ExplorerIconDefault"
    end
    local ok, icon, hl = pcall(mini_icons.get, "file", path)
    if ok and icon then
      return icon, hl
    end
    return M.FILE_DEF, "ExplorerIconDefault"
  end
end

local function fallback(path, is_dir, is_link)
  if is_dir then
    return M.DIR_CLOSED, "ExplorerIconDir"
  end
  if is_link then
    return M.SYMLINK, "ExplorerIconLink"
  end
  local ov = overrides_for(path)
  if ov then
    return ov[1], ov[2] or "ExplorerIconDefault"
  end
  return M.FILE_DEF, "ExplorerIconDefault"
end

local function none(_, is_dir)
  return is_dir and "▶" or " ", is_dir and "ExplorerIconDir" or "ExplorerIconDefault"
end

---@return fun(path: string, is_dir: boolean, is_link: boolean): string, string
function M.resolve()
  if (cfg.get().icons or {}).style == "none" then
    return none
  end
  local ok, mini_icons = pcall(require, "mini.icons")
  if ok and type(mini_icons.get) == "function" then
    return with_mini(mini_icons)
  end
  return fallback
end

return M
