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

gotools.setup({
  testing = {
    go_test_args = { "-v", "-count=1", "-timeout=60s" },
    -- gotools runs tests through neotest, and debugs them with nvim-dap.  The
    -- first test command is the moment to load those: doing so with every Go
    -- file costs 170 ms.
    on_load = function(name)
      require("custom.loader").load("plugins." .. name, { trigger = "gotools" })
    end,
  },
})

-- A gotools from before `testing.on_load` needs this instead.
do
  local ok_testing, testing = pcall(require, "gotools.testing")
  if ok_testing and testing.missing_plugins and not testing.adapter then
    local missing_plugins = testing.missing_plugins
    testing.missing_plugins = function()
      require("custom.loader").load("plugins.neotest", { trigger = "gotools" })
      return missing_plugins()
    end
  end
end

local function setup_go_keymaps(buf)
  local ok_mods, modules = pcall(require, "custom.loader.modules")
  if not ok_mods then
    return
  end

  local spec = modules.get("plugins.gotools")
  if not spec or not spec.keys then
    return
  end

  local wk_specs = {}
  for _, key in ipairs(spec.keys) do
    if type(key) == "table" then
      if key[1] and key[2] then
        vim.keymap.set(key.mode or "n", key[1], key[2], {
          silent = true,
          noremap = true,
          buffer = buf,
          desc = key.desc,
        })
      end
      if key.group or key.icon or key.desc then
        local wk_entry = vim.deepcopy(key)
        wk_entry[2] = nil
        wk_entry.buffer = buf
        wk_specs[#wk_specs + 1] = wk_entry
      end
    end
  end

  if #wk_specs > 0 then
    local ok_wk, wk = pcall(require, "which-key")
    if ok_wk then
      wk.add(wk_specs)
    end
  end
end

local go_fts = { "go", "gomod", "gowork", "gotmpl" }
local go_ft_set = { go = true, gomod = true, gowork = true, gotmpl = true }
local group = vim.api.nvim_create_augroup("GoToolsKeymaps", { clear = true })

vim.api.nvim_create_autocmd("FileType", {
  group = group,
  pattern = go_fts,
  callback = function(ev)
    setup_go_keymaps(ev.buf)
  end,
})

-- Handle already-open Go buffers
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.api.nvim_buf_is_loaded(buf) and go_ft_set[vim.bo[buf].filetype] then
    setup_go_keymaps(buf)
  end
end
