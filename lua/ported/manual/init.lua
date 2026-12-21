--- Finding a man page.
---
--- This replaces the Snacks picker's `man` source. The reason is not that the
--- plugin's picker is bad — it is that the interesting half of this feature
--- was already here and local: `core.manpath` resolves the MANPATH macOS
--- leaves incomplete, indexes the pages actually on disk, and reads BSD's
--- multi-symbol `man -k` lines that a single-pattern picker drops. What that
--- work needed was a list to feed, and it was reaching into
--- `snacks.picker.source.proc`, `snacks.picker.preview` and a picker's
--- `opts.previewers` internals to find one. `ui.picker` is that list, and
--- `ui.fuzzy` — written, tested, and until now uncalled — is what narrows it.
---
--- Everything decided here is decided in `manual.entries` and `core.manpath`,
--- both pure. This file runs `man -k`, caches the answer and opens a window.
---
--- Named `manual` rather than `man`, and that is not a preference. Neovim's
--- own `:Man` command is `runtime/plugin/man.lua`, whose body is
--- `require('man').open_page(...)` — and the configuration directory sits
--- ahead of `$VIMRUNTIME` on the runtimepath, so a `lua/man/` of ours is the
--- module that `require('man')` returns. It has no `open_page`, so every
--- `:Man` in the editor died with `man.lua: attempt to call a nil value`:
--- this picker's own selections, `K` in a manpage buffer, and a `:Man`
--- typed by hand. The feature that shadowed `:Man` was the feature whose
--- whole purpose is to call it. `test/structure_spec.lua` now refuses any
--- top-level module that shadows a runtime one.
local command = require("ported.core.command")
local entries = require("ported.manual.entries")
local manpath = require("ported.core.manpath")
local picker = require("ported.ui.picker")
local safe = require("ported.core.safe")

local M = {}

--- The manual does not change while Neovim is open, and building the list
--- costs a `man -k .` plus a walk of every manpath directory. It is built
--- once and kept.
local cache = nil

local notify = require("ported.errors").notifier("Man")

-- What another editor already built, through `kv`: the finished list and
-- the filesystem index, each kept under the manual's identity (below). The
-- list rather than the `man -k .` output, because turning that output into
-- rows — resolving every name against the index — is itself 200 ms of main
-- thread on this machine, and decoding the finished rows is 15. The index
-- because opening a page probes it. `kv` is required on the first
-- `:ManPages`, not at startup.
local NAMESPACE = "man"
local SHARED_TTL_SECONDS = 7 * 24 * 60 * 60
local _store = nil
local function shared()
  _store = _store or require("ported.kv")
  return _store
end

--- Use `store` instead of the editor's `kv` (for specs).
function M.use_store(store) _store = store end

--- Forget the list and the index, as a freshly started editor has neither.
function M.forget()
  cache = nil
  manpath.forget_index()
end

--- Which pages are installed, as a key: the config file, every manpath
--- directory, and in each the section directories (`man1`, `cat3`, …) and
--- whatis databases, with their mtimes. Installing or removing a page
--- changes its section directory's mtime, so the key moves with the
--- manual; a page rewritten in place does not, which is what the TTL and
--- `:ManRefresh` are for. About 0.1 ms of `stat`s.
--- @return string
function M.identity()
  local lines = {}
  local function note(path)
    local stat = vim.uv.fs_stat(path)
    lines[#lines + 1] = path .. "\t" .. (stat and (stat.mtime.sec .. "." .. stat.mtime.nsec) or "-")
  end
  note("/etc/man.conf")
  for _, dir in ipairs(manpath.resolve_cached()) do
    note(dir)
    local handle = vim.uv.fs_scandir(dir)
    local names = {}
    while handle do
      local name = vim.uv.fs_scandir_next(handle)
      if not name then break end
      if name:find("^man") or name:find("^cat") or name == "whatis" or name == "mandoc.db" then
        names[#names + 1] = name
      end
    end
    table.sort(names)
    for _, name in ipairs(names) do note(dir .. "/" .. name) end
  end
  return table.concat(lines, "\n")
end

local function list_key(id) return "list\n" .. id end
local function index_key(id) return "index\n" .. id end

--- Is `list` a list of picker rows, as `entries.merge` makes?
local function is_list(list)
  if type(list) ~= "table" or #list == 0 then return false end
  for _, row in ipairs(list) do
    if type(row) ~= "table" or type(row.ref) ~= "string" or type(row.page) ~= "string"
      or type(row.section) ~= "string" then
      return false
    end
  end
  return true
end

--- Is `index` the shape `core.manpath.build_index` makes?
local function is_index(index)
  return type(index) == "table" and type(index.exact) == "table"
    and type(index.canonical) == "table" and type(index.manpaths) == "table"
end

--- Every page this system can show, best-described first.
---
--- Two sources, deliberately. `man -k .` knows what each page *does*, which
--- is how a page is found when its name is not already known. But macOS
--- ships without a whatis database more often than not, and there `man -k`
--- returns nothing at all — so the filesystem index fills in behind it with
--- the pages it can see, names only. Either alone leaves a gap; merged, the
--- list is complete and as described as the system allows.
---
--- `done` is called **once or twice**, and the second argument says which.
--- The two sources do not cost remotely the same: the filesystem index is a
--- worker-pool scan that finishes in about 30 ms, and `man -k .` is a
--- subprocess that took 420 ms warm and 1.67 s cold on this machine, because
--- without a whatis database macOS has to open and read every page to answer.
--- Waiting for the second before showing the first is what made pressing the
--- key feel like nothing happening — a second of dead editor for a list that
--- was already in hand after thirty milliseconds.
---
--- So the names go out as soon as they exist, and the described list replaces
--- them when it arrives. Only the complete list is cached; a caller that
--- asks again after that gets it in one call, marked final.
---
--- The list is first asked of `kv`: an editor that already built it, for
--- the same installed pages, left it there, and then it is one file read.
---
--- @param done fun(items: table[], final: boolean)
function M.load(done)
  if cache then return done(cache, true) end
  local id = M.identity()
  shared().get(NAMESPACE, list_key(id), function(list)
    if not is_list(list) then return M.build(id, done) end
    cache = list
    -- Opening a page probes the index; have it in hand before the reader
    -- picks one, from the same place if it is there.
    if not manpath.has_index() then
      shared().get(NAMESPACE, index_key(id), function(index)
        if is_index(index) then return manpath.adopt_index(index) end
        manpath.get_index_async(false, function() end)
      end)
    end
    done(cache, true)
  end)
end

--- Build the list from `man -k .` and the filesystem index, and share it.
--- @param id string  the manual's identity
--- @param done fun(items: table[], final: boolean)
function M.build(id, done)
  -- Both jobs start together rather than one after the other, so the total
  -- is the longer of the two and not the sum.
  local whatis, index = nil, nil
  -- Whether `whatis` is an answer worth sharing: `man -k` succeeded, or
  -- there is no `man` at all. A failure is answered as before and the next
  -- editor asks for itself.
  local settled = false
  local answered = false

  --- The whole list, described, once both halves are in.
  local function assemble()
    if answered or not index or not whatis then return end
    answered = true

    local probe = manpath.index_probe(index)
    local described = entries.from_whatis(whatis, probe)
    local named = entries.from_index(index)
    cache = entries.merge(described, named)
    done(cache, true)
    -- Encoding 40,000 rows for the next editor is ~15 ms; it waits for the
    -- turn after the picker has its list.
    if settled then
      local list = cache
      vim.schedule(function() shared().set(NAMESPACE, list_key(id), list, SHARED_TTL_SECONDS) end)
    end
  end

  -- The long pole first, so it is already running while the manual is
  -- walked. It is also why this branch is here rather than after: on a
  -- system with no `man` at all, `whatis` is settled before the index can
  -- call back, so the index's answer is the final one and there is no
  -- interim list to flicker through.
  local searching = vim.fn.executable("man") == 1
    and pcall(vim.system, { "man", "-k", "." }, { text = true }, function(result)
      vim.schedule(function()
        whatis = result.code == 0 and result.stdout or ""
        settled = result.code == 0
        safe.call("Man page search failed", assemble)
      end)
    end)
  if not searching then
    -- No `man` on this system: the filesystem index is all there is, and an
    -- empty whatis string is how the merge is told so.
    whatis, settled = "", true
  end

  manpath.get_index_async(false, function(built)
    index = built
    vim.schedule(function() shared().set(NAMESPACE, index_key(id), built, SHARED_TTL_SECONDS) end)
    safe.call("Man page index failed", function()
      -- The names, now — unless `man -k` has already answered, in which case
      -- the described list is one statement away and an interim one would
      -- only be a flicker.
      if not whatis then done(entries.from_index(index), false) end
      assemble()
    end)
  end)
end

--- Open `entry`, resolving the casing actually on disk first.
---
--- The resolution is the whole reason this is not a bare `:Man` call:
--- `man -k` reports `NFS(5)` where the file is `nfs.5`, and asking `man` for
--- the reported spelling fails with a job error rather than a page.
local function open(entry, mode)
  local probe = manpath.index_probe()
  local resolved = {
    page = manpath.resolve_page(entry.page, entry.section, probe),
    section = entry.section,
  }
  local line = entries.command(resolved, mode)
  if not line then
    return notify(("%s(%s) is not a page name"):format(tostring(entry.page), tostring(entry.section)),
      vim.log.levels.WARN)
  end
  -- Scheduled so the picker's window is fully gone before :Man places its
  -- own, rather than opening one inside the other.
  vim.schedule(function()
    local ok, err = safe.cmd(line)
    if not ok then notify(tostring(err), vim.log.levels.ERROR) end
  end)
end

--- Browse the manual.
---
--- The picker opens on whichever instalment of the list arrives first and
--- takes the next one in place. Everything the reader can do to it — typing,
--- moving, choosing — works on the list that is there, so an upgrade that
--- lands mid-search costs them nothing but better rows.
---
--- @param query string|nil  the query the picker opens with
function M.browse(query)
  local handle = nil

  M.load(function(items, final)
    if #items == 0 then
      -- Only the final answer may say there is nothing: an empty interim
      -- list is a filesystem index that found no pages, and `man -k` may
      -- still know thousands.
      if final and not handle then
        notify("No man pages found on this system's MANPATH", vim.log.levels.WARN)
      end
      return
    end

    if handle then return handle.replace(items) end

    handle = picker.open(items, {
      name = "ManPages",
      title = require("ported.ui.title")("man"),
      prompt = "man",
      query = query or "",
      filter = true,
      empty = "no page matches",
      select_hint = "open",
      on_select = function(item) open(item, "split") end,
      actions = {
        ["<C-v>"] = { function(item) open(item, "vsplit") end, "vsplit" },
        ["<C-t>"] = { function(item) open(item, "tab") end, "tab" },
      },
    })
  end)
end

--- Drop the cached list, for when a package manager has installed pages
--- since Neovim started.
function M.refresh()
  local id = M.identity()
  shared().del(NAMESPACE, list_key(id))
  shared().del(NAMESPACE, index_key(id))
  cache = nil
  manpath.forget_index()
  manpath.get_index_async(true, function(index)
    notify(("Man page index rebuilt (%d directories)"):format(vim.tbl_count(index.manpaths)))
  end)
end

function M.setup()
  command.register({
    {
      name = "ManPages",
      callback = function(args) M.browse(args.args) end,
      opts = { nargs = "?", force = true, desc = "Search the manual by name or description" },
    },
    {
      name = "ManRefresh",
      callback = M.refresh,
      opts = { force = true, desc = "Rebuild the man page index" },
    },
  })
  vim.keymap.set("n", "<leader>sM", function() M.browse() end, { desc = "Search man pages" })
end

return M
