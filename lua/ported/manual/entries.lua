--- What the system knows about its own manual, as rows a picker can show.
---
--- Pure. `core.manpath` already owns the hard parts — resolving MANPATH,
--- indexing the pages actually on disk, and reading BSD's multi-symbol
--- `man -k` lines — so this module is the shape change between those answers
--- and `ui.picker`'s item list, plus the one decision neither of them makes:
--- which Ex command a chosen row turns into.
local fn = require("ported.core.fn")
local manpath = require("ported.core.manpath")

local M = {}

--- What may appear in a page name or a section.
---
--- This is a whitelist rather than an escape, because the result is
--- interpolated into an Ex command line. Real page names are full of
--- punctuation — `git-rev-parse(1)`, `iso_8859-1(7)`, `CPAN::Meta(3pm)`,
--- `libc++(1)` — so the set has to be generous; what it must not contain is
--- anything that ends a command or starts another one. A space, a bar, a
--- semicolon or a quote is therefore not part of a page name, and a row
--- carrying one is refused rather than repaired: `man -k` output is
--- ordinary program output, and a page name that does not look like one is
--- a reason to do nothing.
local NAME_PATTERN = "^[%w%.%-_%+:@]+$"

--- How `:Man` is reached for each way of opening it.
local PREFIX = { vsplit = "vert ", split = "", tab = "tab " }

--- One picker row for a parsed man entry.
--- @param entry table  { page, section, desc }
--- @return table
function M.item(entry)
  local ref = ("%s(%s)"):format(entry.page, entry.section)
  return {
    label = ref,
    detail = entry.desc,
    ref = ref,
    page = entry.page,
    section = entry.section,
  }
end

--- Rows from `man -k .` / `whatis` output.
---
--- `probe_fn` is `core.manpath`'s candidate probe; passing it resolves a
--- symbol to the casing actually on disk, so `NFS(5)` opens `nfs(5)` rather
--- than failing.
--- @param raw string|nil
--- @param probe_fn? ManProbe|ManProbeFn
--- @return table[]
function M.from_whatis(raw, probe_fn)
  return fn.map(manpath.parse_whatis(raw or "", probe_fn), M.item)
end

--- Rows from the filesystem index, for the common macOS case where there is
--- no whatis database and `man -k .` therefore finds nothing at all. The
--- index knows every page's name but not what it does, so these rows have no
--- detail column — an honest omission rather than a filled-in guess.
--- @param index table|nil  as built by core.manpath.build_index
--- @return table[]
function M.from_index(index)
  local items = {}
  for key, page in pairs((index or {}).canonical or {}) do
    local section = key:match("^([^:]+):")
    if section then
      items[#items + 1] = M.item({ page = page, section = section })
    end
  end
  -- pairs() over a hash has no order, so the list would come out differently
  -- every time the picker opened. Sorting by the reference fixes it to one.
  table.sort(items, function(left, right) return left.ref < right.ref end)
  return items
end

--- Combine two row lists, keeping the first list's version of any page both
--- describe. Rows that know what a page does are worth more than rows that
--- only know it exists, and the caller passes them in that order.
--- @param primary table[]
--- @param fallback table[]
--- @return table[]
function M.merge(primary, fallback)
  local merged, seen = {}, {}
  for _, list in ipairs({ primary or {}, fallback or {} }) do
    for _, item in ipairs(list) do
      if not seen[item.ref] then
        seen[item.ref] = true
        merged[#merged + 1] = item
      end
    end
  end
  return merged
end

--- The Ex command that opens `entry`, or nil when it does not name a page.
--- @param entry table|nil  { page, section }
--- @param mode string|nil  "split" (default), "vsplit" or "tab"
--- @return string|nil
function M.command(entry, mode)
  if type(entry) ~= "table" then return nil end
  local page, section = tostring(entry.page or ""), tostring(entry.section or "")
  if not page:match(NAME_PATTERN) or not section:match(NAME_PATTERN) then return nil end
  return ("%sMan %s(%s)"):format(PREFIX[mode] or "", page, section)
end

return M
