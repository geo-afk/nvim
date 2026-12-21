--- complexity/extmarks.lua
--- Place / clear inline virtual-text complexity annotations via
--- nvim_buf_set_extmark. One annotation per function's declaration line.
---
--- Virtual text format:   🧠 CC 7 · CoG 4 · MI 82 · T O(n) · S O(1) · 42 ln
---
--- Design rules (functional):
---   • `build_virt_text` / `hl_for_rating` / `hl_for_entry` are pure —
---     unit-testable without the Neovim API.
---   • All API calls are isolated to `place`, `clear`.
local M = {}

local formula = require("ported.complexity.formula")

-- ---------------------------------------------------------------------------
-- Namespace (lazily created so the module is loadable in headless test mode)
-- ---------------------------------------------------------------------------

local _ns = nil

--- @return number
local function ns()
  if not _ns then
    _ns = vim.api.nvim_create_namespace("complexity")
  end
  return _ns
end

-- ---------------------------------------------------------------------------
-- Highlight groups
-- ---------------------------------------------------------------------------

--- The groups this module owns, for a given theme.
---
--- Pure, and registered with `ui.highlights` like every other provider, so
--- the ratings follow the colour scheme. They used to be four hardcoded hex
--- values behind `if vim.fn.hlID(...) == 0` guards, which meant they were
--- picked against one theme, met no contrast target on any other, and -- the
--- guard only ever defining a group that did not already exist -- never
--- changed when the theme did.
---
--- The ladder itself is `ui.severity`, shared with dep_size: a rating and a
--- byte count are the same question asked of different numbers.
--- @param theme table
--- @return table[]
function M.highlights(theme)
  local severity = require("ported.ui.severity")
  return {
    { "ComplexityLow", severity.attrs(theme, "fine") },
    { "ComplexityModerate", severity.attrs(theme, "watch") },
    { "ComplexityHigh", severity.attrs(theme, "high") },
    { "ComplexityVeryHigh", severity.attrs(theme, "severe") },
  }
end

-- ---------------------------------------------------------------------------
-- Pure helpers
-- ---------------------------------------------------------------------------

--- The badge's mark, named rather than spelled.
---
--- A view over `ui.glyphs`, so the tier is read at each access. It was the
--- literal 🧠, which is two cells wide in every terminal that draws it and a
--- replacement box in every terminal that does not — on every annotated line
--- of every file.
local ICON = require("ported.ui.glyphs").view({ badge = "icon.complexity" })

local RATING_HL = {
  ["low"]       = "ComplexityLow",
  ["moderate"]  = "ComplexityModerate",
  ["high"]      = "ComplexityHigh",
  ["very high"] = "ComplexityVeryHigh",
}

--- Choose the appropriate highlight group for a rating label.
--- @param rating string
--- @return string
function M.hl_for_rating(rating)
  return RATING_HL[rating] or "ComplexityLow"
end

--- Choose the highlight group for a full analyze() entry, colouring by
--- whichever of its CC and cognitive ratings is more severe — a function
--- that's textually short but deeply nested must not hide behind a mild CC.
--- @param entry {rating:string, cognitive_rating?:string}
--- @return string
function M.hl_for_entry(entry)
  local severity = entry.rating
  if entry.cognitive_rating then
    severity = formula.worse_rating(entry.rating, entry.cognitive_rating)
  end
  return M.hl_for_rating(severity)
end

--- Build the `virt_text` chunk list for `nvim_buf_set_extmark`.
--- Pure: no side-effects.
--- @param entry {cc:number, lines:number, rating:string, cognitive?:number, cognitive_rating?:string, maintainability?:number, time_complexity?:string, space_complexity?:string, advice?:table[]}
--- @return {[1]:string, [2]:string}[]
function M.build_virt_text(entry)
  local hl    = M.hl_for_entry(entry)
  local parts = { string.format("CC %d", entry.cc) }
  if entry.cognitive then
    parts[#parts + 1] = string.format("CoG %d", entry.cognitive)
  end
  if entry.maintainability then
    parts[#parts + 1] = string.format("MI %d", math.floor(entry.maintainability + 0.5))
  end
  if entry.time_complexity then
    parts[#parts + 1] = "T " .. entry.time_complexity
  end
  if entry.space_complexity then
    parts[#parts + 1] = "S " .. entry.space_complexity
  end
  parts[#parts + 1] = string.format("%d ln", entry.lines)
  local tips = entry.advice and #entry.advice or 0
  if tips > 0 then
    parts[#parts + 1] = tips == 1 and "1 tip" or ("%d tips"):format(tips)
  end
  return {
    { "  " .. ICON.badge .. " ", hl },
    { table.concat(parts, " · "), hl },
  }
end

-- ---------------------------------------------------------------------------
-- Buffer state
-- ---------------------------------------------------------------------------

--- Clear all complexity extmarks from `buf`.
--- @param buf number
function M.clear(buf)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  vim.api.nvim_buf_clear_namespace(buf, ns(), 0, -1)
end

--- Place complexity annotations.
--- @param buf number
--- @param results {name:string, lnum:number, cc:number, lines:number, rating:string}[]
function M.place(buf, results)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  M.clear(buf)

  for _, r in ipairs(results) do
    vim.api.nvim_buf_set_extmark(buf, ns(), r.lnum - 1, 0, {
      virt_text     = require("ported.ui.glyphs").plain_chunks(M.build_virt_text(r)),
      virt_text_pos = "eol",
      hl_mode       = "combine",
      invalidate    = true,
    })
  end
end

return M
