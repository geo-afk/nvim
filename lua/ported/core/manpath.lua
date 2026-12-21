--- MANPATH resolver & manpage finder — pure functional core with bitwise
--- path classification and matrix mathematics.
---
--- Problem
--- ───────
--- On macOS, $MANPATH is set statically at login and typically ends with a
--- trailing colon (the BSD "append dynamic default" sentinel). That sentinel
--- is absent from the fully-resolved list that `manpath(1)` or `man -w`
--- produce, so libc pages (printf(3), malloc(3), open(2), …) in the Xcode SDK
--- tree are invisible to Neovim's :Man plugin unless we fix up the environment.
--- Furthermore, package managers like Homebrew create man3/ directories for
--- third-party tools (OpenSSL, etc.) without providing system libc, confusing
--- naive directory-existence checks.
--- Additionally, BSD/macOS `man -k` lists multiple aliased symbols on a single
--- line separated by commas (e.g. `alloca(3), malloc(3), free(3) - memory`),
--- which standard single-pattern pickers drop entirely.
---
--- Design — bitwise path flags & matrix mathematics
--- ────────────────────────────────────────────────
--- Every candidate path is characterised by an orthogonal 5-bit feature vector:
---
---   bit 0  PATH_EXISTS  0x01 (2^0)  uv.fs_stat returned a valid directory
---   bit 1  HAS_MAN      0x02 (2^1)  contains standard manN/ subdirectories
---   bit 2  HAS_MAN2     0x04 (2^2)  contains man2/ (system calls: open, read, write)
---   bit 3  HAS_MAN3     0x08 (2^3)  contains man3/ (library routines: printf, malloc)
---   bit 4  HAS_LIBC     0x10 (2^4)  contains verified standard libc manpages
---
--- Treating the N-path × 5-flag grid as a boolean matrix M ∈ {0, 1}^(N×5):
---   1. Scoring via matrix-vector product: S = M · W, where W = [1, 2, 4, 8, 32]^T.
---      Paths carrying true libc receive the highest weight, cleanly segregating
---      system SDKs from third-party man trees without conditional branching.
---   2. Capability detection via boolean column reduction:
---      C = ⋁_{i=1}^N M[i] (computed via a single bitwise OR fold across all row masks).
---      If (C & HAS_LIBC) == 0, the input environment completely lacks libc,
---      triggering automatic injection of verified SDK candidate paths.
---
--- API
--- ───
---   Pure:
---     M.split(raw)               → list<string>
---     M.join(paths)              → string
---     M.matrix_row(flags)        → list<integer>  (5-element row vector)
---     M.matrix_score(flags)      → integer        (M[i] · W dot product)
---     M.matrix_col_reduce(list)  → integer        (bitwise OR fold across rows)
---     M.resolve(raw, probe_fn)   → list<string>   (pure with injectable probe)
---     M.parse_line(line)         → list<table>    (parses BSD multi-entry lines)
---     M.parse_whatis(raw)        → list<table>    (deduplicated entries)
---
---     M.resolve_page(name, sect, probe) → string  (canonical disk casing)
---
---   Effectful:
---     M.flags(path)              → integer        (probes real filesystem)
---     M.apply()                  → nil            (rewrites vim.env.MANPATH)
---     M.build_index(paths)       → table          (scans the manpath tree)
---     M.get_index(refresh)       → table          (cached build_index)
---
--- The picker that consumes all of this lives in lua/manual/. It used to be the
--- Snacks `man` source, and the three functions that bridged to it —
--- finder(), preview() and confirm() — reached into snacks.picker.source.proc,
--- snacks.picker.preview and a picker's opts.previewers to do it. They are
--- gone; lua/manual/entries.lua is the pure shape change that replaced them.

local M = {}

-- Not the `|` `&` `>>` operators: only a newer LuaJIT reads them, and the one
-- in Neovim's own Linux release does not.
local band, bor, rshift = bit.band, bit.bor, bit.rshift

-- ── Bitwise path-classification flags ────────────────────────────────────────
-- Distinct powers of two so they compose with | and decompose with &.

M.PATH_EXISTS = 0x01  -- bit 0 (2^0)
M.HAS_MAN     = 0x02  -- bit 1 (2^1)
M.HAS_MAN2    = 0x04  -- bit 2 (2^2)
M.HAS_MAN3    = 0x08  -- bit 3 (2^3)
M.HAS_LIBC    = 0x10  -- bit 4 (2^4)

-- Weight vector W for matrix-vector product S = M · W.
-- Weights prioritize libc presence and directory richness.
local CAPABILITY_WEIGHTS = { 1, 2, 4, 8, 32 }

-- ── Candidate symbol & page classification flags ─────────────────────────────
-- Characterises candidate page names for a query symbol (e.g. NFS vs nfs).
-- Distinct powers of two so they compose with | and decompose with &.
M.CAND_EXISTS     = 0x01  -- bit 0 (2^0) file exists on filesystem / in manpath
M.CAND_SECT_MATCH = 0x02  -- bit 1 (2^1) matches requested manual section
M.CAND_CANONICAL  = 0x04  -- bit 2 (2^2) matches canonical filename casing on disk
M.CAND_EXACT_NAME = 0x08  -- bit 3 (2^3) matches original query symbol casing
M.CAND_IN_PATH    = 0x10  -- bit 4 (2^4) located in active MANPATH directory

-- Weight vector W_cand for candidate scoring S = M · W_cand.
-- CAND_EXISTS (32) guarantees an existing file always beats a non-existent candidate.
local CAND_WEIGHTS = { 32, 16, 8, 4, 2 }

-- ── Bitwise string case profile flags ─────────────────────────────────────────
M.CASE_LOWER = 0x01  -- contains lowercase letters (97..122)
M.CASE_UPPER = 0x02  -- contains uppercase letters (65..90)
M.CASE_DIGIT = 0x04  -- contains digits (48..57)
M.CASE_OTHER = 0x08  -- contains other symbols / punctuation

-- Standard canary files tested to confirm libc presence.
local LIBC_CANARIES = {
  "/man3/malloc.3",
  "/man3/malloc.3.gz",
  "/man3/printf.3",
  "/man3/printf.3.gz",
  "/man2/open.2",
  "/man2/open.2.gz",
}

-- ── Known SDK candidate paths ────────────────────────────────────────────────
-- Probed in priority order when the resolved environment lacks libc.

local SDK_CANDIDATES = {
  -- Active Xcode SDK (preferred — most complete libc and system call headers)
  "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/usr/share/man",
  -- Xcode developer man pages (compiler, linker, developer tools)
  "/Applications/Xcode.app/Contents/Developer/usr/share/man",
  -- CommandLineTools SDK (fallback when full Xcode is absent)
  "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/share/man",
  "/Library/Developer/CommandLineTools/usr/share/man",
}

-- ── Bitwise Character Hacking & Case Profiling ───────────────────────────────

-- The fold tables: byte | 0x20 and byte & 0xdf, for the 26 letters only.
--
-- Built once and applied with `gsub` over a byte-range class. The fold
-- used to be done by unpacking the string into a table of bytes and packing
-- it back — `{ string.byte(s, 1, #s) }` and `string.char(unpack(t))` —
-- which LuaJIT cannot compile, so every name with a capital in it dropped to
-- the interpreter: 40% of parsing `man -k` output once the variations were
-- no longer built for nothing. `[A-Z]` in a Lua pattern compares bytes
-- whatever the locale. `string.lower` is the C library's tolower(), which
-- folds the same 26 letters on this Mac in every locale tried (C, UTF-8,
-- Latin-1) but on glibc folds Latin-1 bytes under a single-byte locale; the
-- ASCII-only rule above is the one this module documents, so it is kept by
-- construction rather than by the platform.
-- test_case_conversion_agrees_with_the_naive_fold_on_every_byte holds it.
local LOWER, UPPER = {}, {}
for byte = 65, 90 do
  LOWER[string.char(byte)] = string.char(bor(byte, 0x20))
  UPPER[string.char(bor(byte, 0x20))] = string.char(byte)
end

--- Bitwise ASCII lowercase conversion.
--- In ASCII, 'A'-'Z' (65..90) differ from 'a'-'z' (97..122) solely by bit 5 (0x20).
--- (byte | 0x20) maps uppercase ASCII characters to lowercase.
---
--- @param str string|nil
--- @return string
function M.to_lower(str)
  if not str or str == "" then return "" end

  -- Scan before converting. These run once per candidate and once per
  -- prefilter check — tens of thousands of times while the manual is being
  -- read — and most page names are already lowercase. The scan is compiled;
  -- `gsub` copies the string through a buffer even when nothing matches.
  -- Over this machine's 25,754 names: 3.5 ms with the scan, 4.6 without.
  local needs_work = false
  for i = 1, #str do
    local b = string.byte(str, i)
    if b >= 65 and b <= 90 then needs_work = true; break end
  end
  if not needs_work then return str end
  return (str:gsub("[A-Z]", LOWER))
end

--- Bitwise ASCII uppercase conversion.
--- (byte & 0xdf) clears bit 5, mapping lowercase ASCII characters to uppercase.
---
--- @param str string|nil
--- @return string
function M.to_upper(str)
  if not str or str == "" then return "" end

  -- As in to_lower: only allocate when there is something to change.
  local needs_work = false
  for i = 1, #str do
    local b = string.byte(str, i)
    if b >= 97 and b <= 122 then needs_work = true; break end
  end
  if not needs_work then return str end
  return (str:gsub("[a-z]", UPPER))
end

--- Bitwise case profile of a string.
--- Folds across all characters with bitwise OR to yield an aggregate bitmask.
---
--- @param str string|nil
--- @return integer Bitwise union of CASE_* flags
function M.case_profile(str)
  if not str or str == "" then return 0 end
  local mask = 0
  for i = 1, #str do
    local b = string.byte(str, i)
    if b >= 97 and b <= 122 then
      mask = bor(mask, M.CASE_LOWER)
    elseif b >= 65 and b <= 90 then
      mask = bor(mask, M.CASE_UPPER)
    elseif b >= 48 and b <= 57 then
      mask = bor(mask, M.CASE_DIGIT)
    else
      mask = bor(mask, M.CASE_OTHER)
    end
  end
  return mask
end

--- Generate ordered, deduplicated candidate name variations.
--- Pure functional transformation:
---   1. Original name as queried (exact case)
---   2. Bitwise lowercase (if uppercase characters are present)
---   3. Bitwise uppercase (if lowercase characters are present)
---   4. Title case (first char uppercase, remainder lowercase)
---
--- @param name string|nil
--- @return string[]
function M.candidate_names(name)
  if not name or name == "" then return {} end
  local profile = M.case_profile(name)
  local list = { name }
  local seen = { [name] = true }

  local function add(cand)
    if cand and cand ~= "" and not seen[cand] then
      seen[cand] = true
      list[#list + 1] = cand
    end
  end

  if band(profile, M.CASE_UPPER) ~= 0 then
    add(M.to_lower(name))
  end
  if band(profile, M.CASE_LOWER) ~= 0 then
    add(M.to_upper(name))
  end

  if #name > 0 then
    local first = M.to_upper(name:sub(1, 1))
    local rest = #name > 1 and M.to_lower(name:sub(2)) or ""
    add(first .. rest)
  end

  return list
end

-- ── Matrix Mathematics & Bitwise Operations ──────────────────────────────────
-- A bitmask is a row vector in {0, 1}^n, bit j - 1 its j-th entry; a weight
-- list is the column it is multiplied by. Paths and candidates are the same
-- three operations over different weights.

local function row_of(flags, weights)
  local row = {}
  for j = 1, #weights do
    row[j] = band(rshift(flags, j - 1), 1)
  end
  return row
end

local function score_of(flags, weights)
  local score = 0
  for j, w in ipairs(weights) do
    if band(rshift(flags, j - 1), 1) == 1 then
      score = score + w
    end
  end
  return score
end

--- @param flags_list integer[]|nil
--- @return integer
local function or_fold(flags_list)
  local aggregate = 0
  for _, f in ipairs(flags_list or {}) do
    aggregate = bor(aggregate, f)
  end
  return aggregate
end

--- Decompose an integer bitmask into a 5-element boolean row vector [f0, f1, f2, f3, f4].
---
--- @param flags integer
--- @return integer[] 5-element binary vector in {0, 1}^5
function M.matrix_row(flags)
  return row_of(flags, CAPABILITY_WEIGHTS)
end

--- Compute scalar score via matrix-vector product S = M[i] · W.
---
--- @param flags integer
--- @return integer
function M.matrix_score(flags)
  return score_of(flags, CAPABILITY_WEIGHTS)
end

--- Matrix column reduction: bitwise OR-fold across all path flag rows.
--- Returns an aggregate bitmask representing the union of all capabilities.
M.matrix_col_reduce = or_fold

--- Decompose candidate bitmask into a 5-element boolean row vector.
---
--- @param flags integer
--- @return integer[] 5-element binary vector in {0, 1}^5
function M.cand_matrix_row(flags)
  return row_of(flags, CAND_WEIGHTS)
end

--- Compute candidate scalar score via matrix-vector product S = M[k] · W_cand.
---
--- @param flags integer
--- @return integer
function M.cand_matrix_score(flags)
  return score_of(flags, CAND_WEIGHTS)
end

--- Candidate matrix column reduction: bitwise OR-fold across all candidate flag rows.
M.cand_matrix_col_reduce = or_fold

--- Every CAND_* bit at once: the mask a name carries when the file on disk
--- is spelled exactly the way it was queried, in the section it was queried
--- for. Its matrix score is CAND_WEIGHTS summed, which is the maximum any
--- candidate can reach.
local CAND_ALL = bor(M.CAND_EXISTS, M.CAND_SECT_MATCH, M.CAND_CANONICAL, M.CAND_EXACT_NAME, M.CAND_IN_PATH)

--- Resolve a candidate page name for a symbol and section via matrix mathematics.
--- Pure functional core with injectable probe function.
---
--- Pipeline:
---   1. Generate candidate variations via bitwise case transforms.
---   2. Populate candidate capability matrix rows via probe_fn.
---   3. Boolean column reduction: if CAND_EXISTS is 0 everywhere, return name.
---   4. Score surviving candidates via dot product S = M[k] · W_cand and pick highest.
---
--- @param name string
--- @param section string
--- @param probe_fn? ManProbe|ManProbeFn
--- @return string resolved_name
function M.resolve_page(name, section, probe_fn)
  if not name or name == "" then return "" end
  if not probe_fn then return name end

  -- A probe that owns an index can answer "no variation of this name is
  -- anywhere" in one lookup, because every candidate differs only in case
  -- and so shares one lowercase key. Four probes proving that separately are
  -- four ways of asking one question — and it is the common question: of the
  -- 61,818 probe calls parsing this machine's manual made, 51,100 returned
  -- zero. Consulting the prefilter first skips candidate generation as well
  -- as the probes, which is where the time actually went.
  if type(probe_fn) == "table" and probe_fn.any and not probe_fn.any(name, section) then
    return name
  end

  -- The queried name is always candidate one, and it is the only candidate
  -- that can carry CAND_EXACT_NAME. When its probe comes back complete, it
  -- holds every bit there is: no other candidate can out-score it, and a tie
  -- would break toward it anyway because ties break on candidate order. The
  -- remaining variations are therefore work whose outcome is already known.
  --
  -- This is the common case by a wide margin — `man -k` reports `malloc(3)`
  -- and the file is `malloc.3` — and skipping it is worth about 100 ms of
  -- the 139 ms it took to parse this machine's 20,825 entries.
  -- test_the_shortcut_agrees_with_the_full_pipeline_everywhere sweeps the
  -- shortcut against the unshortcut pipeline to keep the two identical.
  --
  -- So the variations are generated only after it, not before: a case
  -- profile and three case conversions per name, which parsing this
  -- machine's manual did for 12,029 names and then discarded for all but
  -- ~70 — about 100 ms of the 200 ms `:ManPages` spent on the main thread.
  local first = bor(probe_fn(name, section) or 0, M.CAND_EXACT_NAME)
  if first == CAND_ALL then return name end

  local candidates = M.candidate_names(name)
  local scored = { { name, first, 1 } }
  local aggregate = first

  for idx = 2, #candidates do
    local cand = candidates[idx]
    local f = probe_fn(cand, section) or 0
    aggregate = bor(aggregate, f)
    scored[#scored + 1] = { cand, f, idx }
  end

  -- Matrix column reduction: test if ANY candidate exists on filesystem
  if band(aggregate, M.CAND_EXISTS) == 0 then
    return name
  end

  -- Score once per candidate rather than once per comparison: table.sort
  -- calls its comparator O(n log n) times, and the score is a fold over a
  -- fixed weight vector that cannot change between calls.
  for _, entry in ipairs(scored) do entry[4] = M.cand_matrix_score(entry[2]) end

  -- Stable sort by candidate matrix score descending
  table.sort(scored, function(a, b)
    if a[4] ~= b[4] then return a[4] > b[4] end
    return a[3] < b[3]
  end)

  return scored[1][1]
end

-- ── split ─────────────────────────────────────────────────────────────────────
--- Split a raw colon-separated MANPATH string into a deduplicated list of
--- non-empty, whitespace-trimmed path strings.
---
--- The empty sentinel that a trailing colon produces (BSD "append dynamic
--- default" convention) is dropped: we replace that sentinel with explicit
--- resolved paths ourselves.
---
--- @param raw string|nil
--- @return string[]
function M.split(raw)
  if not raw or raw == "" then return {} end

  local seen = {}
  local result = {}

  for segment in (raw .. ":"):gmatch("([^:]*):") do
    local path = segment:gsub("^%s+", ""):gsub("%s+$", "")
    if path ~= "" and not seen[path] then
      seen[path] = true
      result[#result + 1] = path
    end
  end

  return result
end

-- ── join ──────────────────────────────────────────────────────────────────────
--- Join a list of path strings into a colon-separated MANPATH value.
---
--- @param paths string[]
--- @return string
function M.join(paths)
  return table.concat(paths or {}, ":")
end

-- ── flags ─────────────────────────────────────────────────────────────────────
--- Probe the real filesystem and return a bitmask describing `path`.
---
--- Impure (reads the filesystem via vim.uv). Inject a fake probe in tests.
---
--- @param path string
--- @return integer
function M.flags(path)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "directory" then return 0 end

  local f = M.PATH_EXISTS

  -- Scan subdirectories for man trees (man1 through man9, mann)
  local handle = vim.uv.fs_scandir(path)
  if handle then
    while true do
      local name, ftype = vim.uv.fs_scandir_next(handle)
      if not name then break end
      if ftype == "directory" and name:match("^man[%dn]") then
        f = bor(f, M.HAS_MAN)
        if name == "man2" then
          f = bor(f, M.HAS_MAN2)
        elseif name == "man3" then
          f = bor(f, M.HAS_MAN3)
        end
      end
    end
  end

  -- Verify libc presence via standard canary pages
  if band(f, bor(M.HAS_MAN2, M.HAS_MAN3)) ~= 0 then
    for _, canary in ipairs(LIBC_CANARIES) do
      if vim.uv.fs_stat(path .. canary) then
        f = bor(f, M.HAS_LIBC)
        break
      end
    end
  end

  return f
end

-- ── resolve ───────────────────────────────────────────────────────────────────
--- Resolve a raw MANPATH string into an ordered, deduplicated path list.
---
--- Pure functional pipeline:
---   1. Tokenize into candidates via `split`.
---   2. Populate capability matrix rows via `probe_fn`.
---   3. Drop non-existent paths (PATH_EXISTS == 0).
---   4. Column reduction across matrix: if HAS_LIBC is missing, inject the best SDK path.
---   5. Score surviving rows via matrix dot product (M[i] · W) and stable-sort descending.
---
--- @param raw      string|nil         colon-separated MANPATH
--- @param probe_fn? fun(path: string): integer  path → flag bitmask (injectable for TDD)
--- @return string[]
function M.resolve(raw, probe_fn)
  probe_fn = probe_fn or M.flags

  local candidates = M.split(raw or "")
  local scored = {}
  local seen = {}
  local flags_list = {}

  for idx, path in ipairs(candidates) do
    if not seen[path] then
      seen[path] = true
      local f = probe_fn(path)
      if band(f, M.PATH_EXISTS) ~= 0 then
        scored[#scored + 1] = { path, f, idx }
        flags_list[#flags_list + 1] = f
      end
    end
  end

  -- Matrix column reduction: test if libc capability is present anywhere
  local aggregate = M.matrix_col_reduce(flags_list)
  if band(aggregate, M.HAS_LIBC) == 0 then
    for _, sdk in ipairs(SDK_CANDIDATES) do
      if not seen[sdk] then
        local f = probe_fn(sdk)
        if band(f, M.HAS_LIBC) ~= 0 or band(f, M.HAS_MAN3) ~= 0 then
          seen[sdk] = true
          -- Placed with index 0 to ensure it takes priority in stable tiebreaking
          scored[#scored + 1] = { sdk, f, 0 }
          break
        end
      end
    end
  end

  -- Stable sort by matrix score descending
  table.sort(scored, function(a, b)
    local sa, sb = M.matrix_score(a[2]), M.matrix_score(b[2])
    if sa ~= sb then return sa > sb end
    return a[3] < b[3]
  end)

  local result = {}
  for i, triple in ipairs(scored) do
    result[i] = triple[1]
  end
  return result
end

-- ── Filesystem Indexing & Probes ─────────────────────────────────────────────
--
-- Fast-event safety
-- ─────────────────
-- Snacks runs its picker finder inside a libuv fast-event callback.
-- Reading vim.env (which calls the C getenv()) is forbidden there and raises
-- E5560.  To avoid the error we capture the resolved MANPATH as a plain Lua
-- string (_cached_manpath) during apply() — which runs at startup in the
-- normal scheduler context — and use that in build_index() instead of
-- touching vim.env at call time.
--
-- Invariant: _cached_manpath is ALWAYS a plain Lua string (never nil after
-- apply() has run).  Reading a Lua module-level variable from a fast-event
-- callback is safe because no C getenv() call is involved.

--- Module-level manpath cache — set by apply() in the safe startup context.
--- Plain Lua string: safe to read from libuv fast-event callbacks.
local _cached_manpath = ""

--- Expose the cache setter so TDD specs can prime it without calling apply()
--- (which requires a real filesystem and vim.system).
---
--- @param str string  colon-separated MANPATH string (may be empty)
function M.set_manpath_cache(str)
  _cached_manpath = str or ""
end

--- The resolved manpath directories apply() last settled on.
--- @return string[]
function M.resolve_cached()
  return M.resolve(_cached_manpath)
end

--- Build an in-memory lookup index of man pages across resolved manpath directories.
--- Typically completes in ~10–15 ms for ~18,000 files.
---
--- Fast-event safe: when called with no argument it resolves from
--- _cached_manpath (a plain Lua string) rather than vim.env.MANPATH.
---
--- @param manpaths string[]|nil  explicit list; if nil, uses _cached_manpath
--- @return table index { exact = table<string, boolean>, canonical = table<string, string>, manpaths = table<string, boolean> }
function M.build_index(manpaths)
  -- Use the cached string — never vim.env — so this is callable from
  -- a libuv fast-event context without triggering E5560.
  manpaths = manpaths or M.resolve(_cached_manpath)
  local exact = {}
  local canonical = {}
  local paths_set = {}

  for _, dir in ipairs(manpaths or {}) do
    paths_set[dir] = true
    local handle = vim.uv.fs_scandir(dir)
    if handle then
      while true do
        local name, ftype = vim.uv.fs_scandir_next(handle)
        if not name then break end
        if ftype == "directory" and name:match("^man") then
          local sect = name:sub(4)
          local sect_handle = vim.uv.fs_scandir(dir .. "/" .. name)
          if sect_handle then
            while true do
              local fname, _ = vim.uv.fs_scandir_next(sect_handle)
              if not fname then break end
              local base = fname:gsub("%.[glx]z$", ""):gsub("%.bz2$", "")
              local page = base:match("^(.-)%.[^.]+$") or base
              local key = sect .. ":" .. page
              exact[key] = true
              local lower_key = sect .. ":" .. M.to_lower(page)
              if not canonical[lower_key] then
                canonical[lower_key] = page
              end
            end
          end
        end
      end
    end
  end

  return {
    exact = exact,
    canonical = canonical,
    manpaths = paths_set,
  }
end

-- ── parallel index build ─────────────────────────────────────────────────────
-- Scanning the manual is a dozen independent directory trees and ~26,000
-- files, and on one thread that cost 56-106 ms depending on how warm the
-- filesystem cache was. The trees never refer to each other, which makes
-- this one of the few places in an editor where libuv's worker pool is
-- honest rather than decorative.
--
-- Two properties have to survive the split, or the speedup is just a
-- different answer arriving sooner:
--
--   1. Which page wins a case collision. `canonical` keeps the *first*
--      spelling seen, so the shares are merged in path order rather than in
--      whichever order the workers happen to finish.
--   2. Everything else about the result. test/manpath_parallel_spec.lua
--      compares the two builds field by field against a fixture that
--      contains the awkward cases on purpose.

--- Split `paths` into at most `workers` contiguous shares, in order and
--- with no empty ones.
---
--- Delegates to utils.parallel, which owns this arithmetic for every
--- parallel job in the configuration. Kept as a named function here because
--- the property it provides is load-bearing for *this* job in particular:
--- contiguous and in order is what preserves which spelling wins a case
--- collision (property 1 above).
---
--- @param paths string[]|nil
--- @param workers number
--- @return string[][]
function M.partition_paths(paths, workers)
  return require("ported.utils.parallel").partition(paths, workers)
end

--- What a worker thread runs. It gets a newline-joined list of directories
--- and returns newline-joined "exact-key \t canonical-key \t page" records.
---
--- It returns finished *keys*, not raw names, and that is the point. The
--- main thread's share of this job is whatever it cannot hand off, so every
--- string operation that can happen out here does: the section prefix, the
--- concatenation, and the case fold. Measured on this machine's manual, the
--- parsing and lowercasing left on the main thread cost 51 ms of a 56 ms
--- merge — more than the entire parallel scan. Moving it out leaves the main
--- thread with two table stores per page and nothing else.
---
--- A worker runs in its own lua_State with no `vim` in it, so it talks to
--- the filesystem through luv and cannot call M.to_lower. The ASCII fold is
--- therefore spelled out again here, by the same rule — bit 5 distinguishes
--- 'A'-'Z' from 'a'-'z', so `byte | 0x20` lowercases and nothing outside
--- A-Z is touched. test_the_workers_fold_case_the_way_to_lower_does keeps
--- the two copies honest.
---
--- Returning one string rather than a table is not a style choice: a worker
--- can only hand back primitives.
local function scan_worker(joined)
  local ok, uv = pcall(require, "luv")
  if not ok then return "" end

  local function fold(str)
    local needs_work = false
    for i = 1, #str do
      local b = string.byte(str, i)
      if b >= 65 and b <= 90 then needs_work = true; break end
    end
    if not needs_work then return str end
    local bytes = { string.byte(str, 1, #str) }
    for i, b in ipairs(bytes) do
      if b >= 65 and b <= 90 then bytes[i] = b + 32 end
    end
    return string.char(unpack(bytes))
  end

  local records = {}
  for dir in joined:gmatch("[^\n]+") do
    local handle = uv.fs_scandir(dir)
    if handle then
      while true do
        local name, ftype = uv.fs_scandir_next(handle)
        if not name then break end
        if ftype == "directory" and name:match("^man") then
          local section = name:sub(4)
          local section_handle = uv.fs_scandir(dir .. "/" .. name)
          if section_handle then
            while true do
              local fname = uv.fs_scandir_next(section_handle)
              if not fname then break end
              local base = fname:gsub("%.[glx]z$", ""):gsub("%.bz2$", "")
              local page = base:match("^(.-)%.[^.]+$") or base
              local lower = fold(page)
              records[#records + 1] = section .. ":" .. page
                .. "\t" .. (lower == page and "" or section .. ":" .. lower)
                .. "\t" .. page
            end
          end
        end
      end
    end
  end
  return table.concat(records, "\n")
end

--- Fold one worker's records into the index under construction.
---
--- Two table stores per page and one pattern over the whole share. An empty
--- canonical field means the page was already lowercase, so its exact key
--- serves as both — which is the common case and saves carrying the same
--- string twice across the thread boundary.
local function absorb(index, records)
  local exact, canonical = index.exact, index.canonical
  for exact_key, canonical_key, page in (records or ""):gmatch("([^\t\n]*)\t([^\t\n]*)\t([^\n]*)") do
    exact[exact_key] = true
    local key = canonical_key ~= "" and canonical_key or exact_key
    if not canonical[key] then canonical[key] = page end
  end
end

--- Build the index across worker threads, calling `done` with it.
---
--- Falls back to the serial build when there is nothing to parallelise or a
--- worker cannot be created — the answer matters more than the thread count.
---
--- `done` always runs in the normal scheduler context, never in the libuv
--- fast event the last worker finishes in. That is a guarantee and not a
--- convenience: a `done` that opens a window, reads an option or notifies —
--- which is every caller there is — fails with E5560 in a fast event, and it
--- fails *only sometimes*, because whether the caller is in one depends on
--- which of its several pending answers happened to arrive last. The manual
--- picker is where that came due. It waited on this scan and on a `man -k`
--- subprocess, assembled on whichever finished second, and `man -k` always
--- did — so the window was always opened from `vim.system`'s scheduled
--- callback and the latent half of the bug never ran. Showing the scan's
--- own answer as soon as it existed put the window in the fast event, where
--- it threw, was swallowed by the error boundary, and left the picker
--- waiting for the subprocess after all.
---
--- @param manpaths string[]|nil  explicit list; if nil, uses _cached_manpath
--- @param done fun(index: table)
function M.build_index_async(manpaths, done)
  manpaths = manpaths or M.resolve(_cached_manpath)

  local answer = done
  done = function(index) vim.schedule(function() answer(index) end) end

  local index = { exact = {}, canonical = {}, manpaths = {} }
  -- Recorded up front and from the full list, so a directory that does not
  -- exist still counts as a manpath exactly as the serial build has it.
  for _, dir in ipairs(manpaths) do index.manpaths[dir] = true end

  local partitions = M.partition_paths(manpaths, require("ported.utils.parallel").shares())
  if #partitions == 0 then return done(index) end

  local results, outstanding = {}, #partitions
  local function finish()
    -- In share order, never in completion order: this is what keeps the
    -- winner of a case collision the same as the serial scan's.
    for position = 1, #partitions do absorb(index, results[position]) end
    done(index)
  end

  for position, share in ipairs(partitions) do
    local joined = table.concat(share, "\n")
    local ok = pcall(function()
      local work
      work = vim.uv.new_work(scan_worker, function(records)
        results[position] = records
        outstanding = outstanding - 1
        if outstanding == 0 then finish() end
      end)
      work:queue(joined)
    end)
    if not ok then
      -- No worker available: do this share here rather than losing it.
      results[position] = scan_worker(joined)
      outstanding = outstanding - 1
      if outstanding == 0 then finish() end
    end
  end
end

local _cached_index = nil
--- Callers waiting on an index that is already being built, so a burst of
--- requests scans the manual once rather than once each.
local _index_waiters = nil

--- Retrieve or lazily construct the cached filesystem manpage index.
---
--- Synchronous, and therefore the slow way in: it is kept for callers that
--- genuinely cannot wait (index_probe, when nothing has warmed the cache)
--- and for the specs. Prefer get_index_async.
---
--- @param refresh boolean|nil  force a rebuild even when a cache exists
--- @return table
function M.get_index(refresh)
  if refresh or not _cached_index then
    _cached_index = M.build_index()
  end
  return _cached_index
end

--- True when the index has been built. Startup asserts against this: the
--- scan costs more than everything else in startup put together, and most
--- sessions never open a man page.
--- @return boolean
function M.has_index()
  return _cached_index ~= nil
end

--- Drop the cached index, so the next request rescans.
function M.forget_index()
  _cached_index = nil
end

--- Take an index built elsewhere — by another editor, shared through `kv` —
--- as this editor's own, unless one is already in hand.
--- @param index { exact: table, canonical: table, manpaths: table }
function M.adopt_index(index)
  if not _cached_index then _cached_index = index end
end

--- The index, built across worker threads if it is not already in hand.
---
--- Several callers can ask at once — the picker and a preview, say — and
--- they share one scan: the first request starts it, the rest queue behind
--- the same result.
---
--- @param refresh boolean|nil
--- @param done fun(index: table)
function M.get_index_async(refresh, done)
  if _cached_index and not refresh then return done(_cached_index) end

  if _index_waiters then
    _index_waiters[#_index_waiters + 1] = done
    return
  end
  _index_waiters = { done }

  M.build_index_async(nil, function(index)
    _cached_index = index
    local waiting = _index_waiters
    _index_waiters = nil
    for _, callback in ipairs(waiting) do callback(index) end
  end)
end

--- Create a pure probe function from an in-memory index table.
--- Classifies candidate queries with bitwise CAND_* flags.
---
--- Design invariant (bitwise)
--- ──────────────────────────
--- CAND_EXISTS is set iff the candidate string IS the canonical disk filename.
--- Rationale: probe("NFS","5") where disk holds "nfs" must return 0 for
--- CAND_EXISTS so that resolve_page's matrix sort selects "nfs" (which
--- returns CAND_EXISTS | CAND_CANONICAL) instead of issuing `man 5 NFS`.
--- Non-canonical variants still receive CAND_SECT_MATCH | CAND_IN_PATH
--- (the section exists in the manpath) for tiebreaking purposes.
---
--- Matrix truth table for candidate "X" queried against disk entry "y":
---   case                         EXISTS  CANONICAL  SECT  IN_PATH
---   exact key hit (X == y)         1        1        1      1
---   canon match  (X == canon)      1        1        1      1
---   canon mismatch (X != canon)    0        0        1      1
---   no entry                       0        0        0      0
---
--- @alias ManProbeFn fun(cand: string, sect: string): integer

--- @class ManProbe
--- @field any fun(name: string, sect: string): boolean
--- @overload fun(cand: string, sect: string): integer

--- @param index table|nil
--- @return ManProbe
function M.index_probe(index)
  local function probe(cand, sect)
    local idx = index or M.get_index()
    local f = 0
    local key = sect .. ":" .. cand
    if idx.exact and idx.exact[key] then
      -- Exact-key hit: the queried casing IS the file on disk.
      f = bor(f, M.CAND_EXISTS, M.CAND_SECT_MATCH, M.CAND_CANONICAL, M.CAND_IN_PATH)
    else
      local lower_key = sect .. ":" .. M.to_lower(cand)
      local canon = idx.canonical and idx.canonical[lower_key]
      if canon then
        -- Section exists in the manpath. Signal section + path regardless.
        f = bor(f, M.CAND_SECT_MATCH, M.CAND_IN_PATH)
        -- CAND_EXISTS only when this candidate's casing equals the disk name.
        -- Bitwise note: (canon == cand) is equivalent to testing that the
        -- XOR of their byte sequences is the zero vector — identity under ⊕.
        if canon == cand then
          f = bor(f, M.CAND_EXISTS, M.CAND_CANONICAL)
        end
      end
    end
    return f
  end

  -- Callable table rather than a bare function, so it can carry the
  -- prefilter resolve_page consults. `canonical` is keyed by the lowercase
  -- page name and build_index fills it for every file it also puts in
  -- `exact`, so a missing lowercase key proves every candidate absent.
  return setmetatable({
    any = function(name, sect)
      local idx = index or M.get_index()
      return (idx.canonical and idx.canonical[sect .. ":" .. M.to_lower(name)]) ~= nil
    end,
  }, { __call = function(_, cand, sect) return probe(cand, sect) end })
end

-- ── parse_line ────────────────────────────────────────────────────────────────
--- Parse a raw line from `man -k` or `whatis` into a list of man entry records.
--- Handles both single-symbol lines `page(sec) - desc` and BSD multi-symbol
--- lines `page1(sec1), page2(sec2), ... - desc`.
--- Optionally resolves candidate page names against disk casing via `probe_fn`.
---
--- @param line string
--- @param probe_fn? ManProbe|ManProbeFn
--- @return table[] List of { page: string, section: string, desc: string, ref: string, text: string }
function M.parse_line(line, probe_fn)
  if not line or line == "" then return {} end

  local names_part, desc = line:match("^(.-)%s+-%s+(.+)$")
  if not names_part or not desc then return {} end

  local entries = {}
  for item in names_part:gmatch("[^,]+") do
    local page, sec = item:match("([%w_%.%-%+:]+)%s*%(([^%)]+)%)")
    if page and sec then
      local resolved_page = page
      if probe_fn then
        resolved_page = M.resolve_page(page, sec, probe_fn)
      end
      local ref = string.format("%s(%s)", resolved_page, sec)
      local text
      if resolved_page ~= page then
        text = string.format("%s(%s) %s %s", resolved_page, sec, page, desc)
      else
        text = string.format("%s(%s) %s", page, sec, desc)
      end
      entries[#entries + 1] = {
        page = resolved_page,
        section = sec,
        desc = desc,
        ref = ref,
        text = text,
      }
    end
  end
  return entries
end

-- ── parse_whatis ──────────────────────────────────────────────────────────────
--- Parse multi-line output from `man -k .` or whatis into a flat, deduplicated
--- list of entries.
---
--- @param raw string
--- @param probe_fn? ManProbe|ManProbeFn
--- @return table[]
function M.parse_whatis(raw, probe_fn)
  local entries = {}
  local seen = {}
  for line in (raw or ""):gmatch("[^\r\n]+") do
    if not line:match("^makewhatis:") then
      for _, entry in ipairs(M.parse_line(line, probe_fn)) do
        if not seen[entry.ref] then
          seen[entry.ref] = true
          entries[#entries + 1] = entry
        end
      end
    end
  end
  return entries
end

-- ── apply ─────────────────────────────────────────────────────────────────────
--- Resolve the full MANPATH, write it back into vim.env.MANPATH, and
--- pre-warm the filesystem index for fast-event safety.
---
--- Impure entry-point called once during editor startup (safe context).
--- Sources (in priority order):
---   1. Output of `manpath -q` (BSD/macOS, resolves the full dynamic list)
---   2. Output of `man -w`     (Linux / fallback)
---   3. Current $MANPATH       (last resort)
---
--- Fast-event safety guarantee
--- ───────────────────────────
--- After this function returns the module holds two caches:
---   _cached_manpath  — plain Lua string, readable from any context
---   _cached_index    — pre-built (via vim.schedule) before any picker fires
--- Both are set here, in the normal scheduler context, so no subsequent
--- code path needs to call vim.env from inside a libuv fast-event callback.
---
--- @return nil
function M.apply()
  -- Step one, synchronously and without a subprocess: whatever the
  -- environment already says, resolved — which is the step that injects the
  -- Xcode SDK paths macOS leaves out. It costs about 0.1 ms, and it means
  -- :Man typed immediately after startup has a usable MANPATH rather than
  -- an empty one.
  local immediate = M.join(M.resolve(vim.env.MANPATH or ""))
  M.set_manpath_cache(immediate)
  if immediate ~= "" then
    vim.env.MANPATH = immediate
  end

  -- Step two, in the background: ask the system for its own full list and
  -- upgrade to it. `manpath -q` took 18.5 ms of a 48 ms startup when it was
  -- waited on, and nothing before the first keystroke needs its answer.
  local function adopt(raw)
    if not raw or raw == "" then return end
    local joined = M.join(M.resolve(raw))
    if joined == "" or joined == _cached_manpath then return end
    M.set_manpath_cache(joined)
    vim.env.MANPATH = joined
    -- An index built against the old list is now stale. It is only dropped,
    -- not rebuilt: whoever needs it next will ask.
    M.forget_index()
  end

  --- Run `cmd`, handing its trimmed stdout to `next` (nil when it failed).
  local function run(cmd, next)
    local ok = pcall(vim.system, cmd, { text = true }, function(result)
      vim.schedule(function()
        local out = result.code == 0 and result.stdout and result.stdout:gsub("%s+$", "") or nil
        next(out ~= "" and out or nil)
      end)
    end)
    if not ok then next(nil) end
  end

  -- Scheduled rather than spawned here. `vim.system` is asynchronous in its
  -- *answer*, not in its asking: the fork and exec happen on the calling
  -- thread before it returns, and that cost 1.4 ms of a 31.6 ms startup,
  -- measured by putting the immediate spawn back — a twentieth of the whole
  -- thing, spent asking a question whose answer
  -- nothing reads until a `:Man`. The schedule puts the spawn after the
  -- first screen is drawn; step one above has already left a usable
  -- MANPATH behind, so a `:Man` typed in between is answered from it.
  vim.schedule(function()
    run({ "manpath", "-q" }, function(out)
      if out then return adopt(out) end
      -- Linux and anything without manpath(1): `man -w` answers the same
      -- question.
      run({ "man", "-w" }, adopt)
    end)
  end)
end




return M
