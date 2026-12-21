--- nvim-jdtls reads class files, not every buffer whose name ends in `.class`.
---
--- Its plugin/jdtls.lua reads `*.class` with a BufReadCmd, which also took
--- kotlin.nvim's `jar:///…!/…/Gson.class` — what `gd` into a Kotlin
--- dependency opens before its sources are fetched. It made that
--- `file://jar:///…`, which jdtls refuses ("URI has an authority component");
--- with no jdtls running it waited 5 s for one and failed, and either way set
--- the buffer's filetype to java. Its `*.class` reader is swapped for one
--- that hands it files only; a URI is left to the reader of its scheme.
local M = {}

local GROUP = "java_classfile"

--- Pure: whether a buffer name is a path (not a URI). A scheme is two or more
--- characters, so a Windows drive (`C:\`) is a path.
--- @param name string
--- @return boolean
function M.is_file(name)
  return name:match("^%a[%w+.-]+:") == nil
end

--- Replace nvim-jdtls's `*.class` BufReadCmd with one for files only. Leaves
--- its `jdt://*` reader alone; does nothing before nvim-jdtls has loaded.
function M.guard()
  local ok, theirs = pcall(vim.api.nvim_get_autocmds, { group = "jdtls", event = "BufReadCmd", pattern = "*.class" })
  -- No group: not loaded. None in it: guarded already.
  if not ok or #theirs == 0 then return end
  for _, autocmd in ipairs(theirs) do vim.api.nvim_del_autocmd(autocmd.id) end
  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = vim.api.nvim_create_augroup(GROUP, { clear = true }),
    pattern = "*.class",
    callback = function(args)
      if M.is_file(args.match) then require("jdtls").open_classfile(args.buf, args.match) end
    end,
    desc = "nvim-jdtls reads class files; URIs are their own readers'",
  })
end

function M.setup()
  if vim.g.nvim_jdtls then M.guard() end
  vim.api.nvim_create_autocmd("User", {
    pattern = "LazyLoad",
    callback = function(args)
      if args.data == "nvim-jdtls" then M.guard() end
    end,
    desc = "Guard nvim-jdtls's *.class reader once it loads",
  })
end

return M
