--- One style for every key's description: a sentence.
---
--- This configuration describes its keys the way a person would say what
--- they do — "Who last touched this line". LazyVim and its plugins write
--- Title Case — "Git Blame Line" — so one which-key menu read in two voices.
--- `convert` lowers the capital of each later word that is plainly Title
--- Case (`%u%l+`), and leaves what is not: the first word, an acronym
--- (DBUI, CTRL-A), a name with capitals inside it (GitHub, LazyVim), and the
--- names in `NAMES`, which are proper nouns that happen to look like words.
---
--- Pure, and idempotent: a converted description converts to itself, so
--- `core.keys.restyle` can run after every plugin load without drift.
local M = {}

--- Whole phrases, so "Plugin" is a name in "Gradle Plugin Portal" and a word
--- in "Search for Plugin Spec".
local NAMES = {
  "Gradle Plugin Portal", "Maven Central", "Spring Boot", "Mini Pairs",
  "Neotest", "Spring", "Gradle", "Maven", "Postman", "Initializr", "Treesitter", "Flash", "Hydra",
}

--- The byte positions of `desc` inside a name, as a set.
local function named_words(desc)
  local covered = {}
  for _, name in ipairs(NAMES) do
    local from = 1
    while true do
      local s, e = desc:find(name, from, true)
      if not s then break end
      local before, after = desc:sub(s - 1, s - 1), desc:sub(e + 1, e + 1)
      if not before:match("%w") and not after:match("%w") then
        for i = s, e do covered[i] = true end
      end
      from = e + 1
    end
  end
  return covered
end

---@param desc string
---@return string
function M.convert(desc)
  local covered = named_words(desc)
  local first = true
  return (desc:gsub("()(%S+)", function(at, word)
    if first then
      first = false
      return word
    end
    local pre, head, tail, post = word:match("^(%p*)(%u)(%l+)(%p*)$")
    -- `<Tab>` is a key's name, not a word.
    if not head or covered[at + #pre] or pre:find("<", 1, true) then return word end
    return pre .. head:lower() .. tail .. post
  end))
end

return M
