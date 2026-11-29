vim.pack.add({
  {
    src = "https://github.com/geo-afk/gotools",
  },
})

local ok_gotools, gotools = pcall(require, "gotools")
if not ok_gotools then
  vim.notify("failed to load gotools", vim.log.levels.ERROR)
  return
end

gotools.setup()

local function setup_go_keymaps(buf)
  local ok_mods, modules = pcall(require, "custom.loader.modules")
  if not ok_mods then
    return
  end

  local spec = modules.get("plugins.gotools")
  if not spec or not spec.keys then
    return
  end

  for _, key in ipairs(spec.keys) do
    if type(key) == "table" and key[1] and key[2] then
      vim.keymap.set(key.mode or "n", key[1], key[2], {
        silent = true,
        noremap = true,
        buffer = buf,
        desc = key.desc,
      })
    end
  end
end

local group = vim.api.nvim_create_augroup("GoToolsKeymaps", { clear = true })

vim.api.nvim_create_autocmd("FileType", {
  group = group,
  pattern = "go",
  callback = function(ev)
    setup_go_keymaps(ev.buf)
  end,
})

-- Handle already-open Go buffers
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "go" then
    setup_go_keymaps(buf)
  end
end
