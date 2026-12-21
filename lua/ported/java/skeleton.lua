--- What a new Java file starts as: its package, and a type named after it.
---
--- A Java file holds one top-level type named as the file is, in the package
--- its directory is under the source root. Both are facts of the path, so a
--- new `Cart.java` under `src/main/java/com/acme/` is `package com.acme;`
--- and `public class Cart` before a key is pressed; what kind of type it is
--- is the one thing asked (`java.new_file`), with the likeliest kind first.
---
--- Pure: paths and names in, lines out.
local M = {}

local KEYWORDS = {}
for word in ([[abstract assert boolean break byte case catch char class const continue default do double else enum
  extends final finally float for goto if implements import instanceof int interface long native new package private
  protected public return short static strictfp super switch synchronized this throw throws transient try void
  volatile while true false null _]]):gmatch("%S+") do
  KEYWORDS[word] = true
end

--- Why a word cannot name a Java type or package, or nil when it can: a
--- name is letters (any script), digits, `_` and `$`, not starting with a
--- digit, and not a keyword.
--- @param word string|nil
--- @return string|nil
function M.not_a_name(word)
  if not word or word == "" then return "is empty" end
  if KEYWORDS[word] then return "is a Java keyword" end
  if word:match("^%d") then return "starts with a digit" end
  -- Bytes from 0x80 are a letter of another script, as far as this goes.
  if word:find("[^%w_$\128-\255]") then return "has a character a Java name cannot" end
  return nil
end

local function identifier(word)
  return M.not_a_name(word) == nil
end

-- ---------------------------------------------------------------------------
-- The package and the name
-- ---------------------------------------------------------------------------

--- The package a file's directory is: the path under the nearest
--- `src/<set>/java/` (Maven and Gradle), else under the last `src/` (a
--- plain project). "" for a file at the top of the root; nil outside any
--- root.
---
--- Under a source set the path is the package whatever its directories are
--- called, so a directory that cannot be in a package name (`interface/`)
--- is still written, and returned second for the caller to say so. Under a
--- plain `src/` such a directory means the guess is wrong: nil.
--- @param path string
--- @return string|nil package
--- @return string|nil bad  the first directory that cannot be in a package name
function M.package_of(path)
  local parts = vim.split(path, "/", { plain = true, trimempty = true })
  local root, source_set
  for index = #parts - 1, 3, -1 do
    if parts[index] == "java" and parts[index - 2] == "src" then
      root, source_set = index, true
      break
    end
  end
  if not root then
    for index = #parts - 1, 1, -1 do
      if parts[index] == "src" then
        root = index
        break
      end
    end
  end
  if not root then return nil end
  local package, bad = {}, nil
  for index = root + 1, #parts - 1 do
    if not bad and not identifier(parts[index]) then
      if not source_set then return nil end
      bad = parts[index]
    end
    package[#package + 1] = parts[index]
  end
  return table.concat(package, "."), bad
end

--- The package a file declares, for a file whose path says nothing: its
--- neighbour is in the package it is going to be in.
--- @param lines string[]
--- @return string|nil
function M.package_in(lines)
  for _, line in ipairs(lines) do
    local name = line:match("^%s*package%s+([%w_$.]+)%s*;")
    if name then return name end
  end
  return nil
end

--- The type a file is named for, or nil when its name could not be one.
--- @param path string
--- @return string|nil
function M.type_name(path)
  local name = (path:match("([^/]+)%.java$"))
  return identifier(name) and name or nil
end

-- ---------------------------------------------------------------------------
-- Kinds
-- ---------------------------------------------------------------------------

local ORDER = { "class", "interface", "enum", "record", "abstract", "annotation", "exception", "main", "test" }

M.LABELS = {
  class = "Class",
  interface = "Interface",
  enum = "Enum",
  record = "Record",
  abstract = "Abstract class",
  annotation = "Annotation",
  exception = "Exception (extends RuntimeException)",
  main = "Class with a main method",
  test = "JUnit 5 test",
}

--- The kinds to choose from, the likeliest first: a test where the name or
--- the source set says so, an exception for `…Exception` and `…Error`, a
--- main method for `Main` and `…Application`, else a class.
--- @param name string
--- @param path string
--- @return string[]
function M.kinds(name, path)
  local likely = "class"
  if name:match("Tests?$") or name:match("IT$") or name:match("TestCase$") or path:find("/src/test/", 1, true) then
    likely = "test"
  elseif name:match("Exception$") or name:match("Error$") then
    likely = "exception"
  elseif name == "Main" or name:match("Application$") then
    likely = "main"
  end
  local kinds = { likely }
  for _, kind in ipairs(ORDER) do
    if kind ~= likely then kinds[#kinds + 1] = kind end
  end
  return kinds
end

-- ---------------------------------------------------------------------------
-- The text
-- ---------------------------------------------------------------------------

--- The body of each kind, after the package: lines with `<` for one indent
--- and `|` where the cursor goes, and the imports it needs.
local BODIES = {
  class = { "public class %s {", "<|", "}" },
  interface = { "public interface %s {", "<|", "}" },
  enum = { "public enum %s {", "<|", "}" },
  record = { "public record %s(|) {", "}" },
  abstract = { "public abstract class %s {", "<|", "}" },
  annotation = { "public @interface %s {", "<|", "}" },
  exception = {
    "public class %s extends RuntimeException {",
    "<public %s(String message) {",
    "<<super(message);|",
    "<}",
    "}",
  },
  main = { "public class %s {", "<public static void main(String[] args) {", "<<|", "<}", "}" },
  test = { "class %s {", "<@Test", "<void test() {", "<<|", "<}", "}" },
}

local IMPORTS = { test = { "org.junit.jupiter.api.Test" } }

--- A new file of a kind.
--- @param kind string  one of `M.kinds`
--- @param opts {name: string, package: string|nil, indent: string}
--- @return string[] lines
--- @return integer[] cursor  { row (1-based), col (bytes, 0-based) }
function M.render(kind, opts)
  local lines = {}
  if opts.package and opts.package ~= "" then
    lines[#lines + 1] = ("package %s;"):format(opts.package)
    lines[#lines + 1] = ""
  end
  for _, import in ipairs(IMPORTS[kind] or {}) do lines[#lines + 1] = ("import %s;"):format(import) end
  if IMPORTS[kind] then lines[#lines + 1] = "" end
  local cursor
  for _, template in ipairs(BODIES[kind]) do
    local depth = #template:match("^<*")
    local line = opts.indent:rep(depth) .. template:sub(depth + 1):gsub("%%s", function() return opts.name end)
    local at = line:find("|", 1, true)
    if at then
      line = line:sub(1, at - 1) .. line:sub(at + 1)
      cursor = { #lines + 1, at - 1 }
    end
    lines[#lines + 1] = line
  end
  return lines, cursor
end

--- The two files that are not a type: `package-info.java` declares its
--- package, `module-info.java` a module, with the cursor at its name.
--- @param path string
--- @param package string|nil
--- @return string[]|nil lines
--- @return integer[]|nil cursor
function M.special(path, package)
  local name = path:match("([^/]+)$")
  if name == "package-info.java" then
    local line = ("package %s;"):format(package or "")
    return { line }, { 1, #line }
  end
  if name == "module-info.java" then return { "module  {", "}" }, { 1, 7 } end
  return nil
end

return M
