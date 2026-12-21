--- Any image this viewer knows, as a PNG the terminal can read.
---
--- The graphics protocol takes PNG (`f=100`) and raw pixels; everything else
--- is converted once and kept under `stdpath("cache")/image/`, named by the
--- file's path, size, modification time and orientation, so an edit to the
--- file is a new name and a stale picture is never shown. A PNG that is
--- already upright is sent as it is.
---
--- `sips` (macOS) does the work: it reads every format here, and it is what
--- turns an EXIF-rotated photo upright (`image/orient.lua`). Elsewhere
--- `ffmpeg` converts, and the orientation is left as stored — said in the
--- card, not hidden.
---
--- A picture larger than the screen is made screen-sized on the way
--- (`target`): nothing is drawn larger than its window — there is no
--- panning — so the pixels past the screen's are never seen, and they were
--- most of what was sent. A 7007 px photo was a 35 MB PNG, 47 MB as the
--- base64 the terminal is given, per window: ~40 s over an ssh link that
--- moves 1 MB/s, where the 1920 px one is 2.3 MB.
---
--- `target`, `key`, `commands` and `evict` are pure; `png` runs the
--- commands with `vim.system`, one after another, and never blocks the
--- editor.
local fit = require("ported.image.fit")
local uf = require("ported.utils.file")
local orient = require("ported.image.orient")

local M = {}

--- The cache is trimmed back to this many bytes after each conversion, the
--- least recently converted first.
M.CACHE_LIMIT = 200 * 1024 * 1024

--- Where converted files are kept; `g:image_cache_dir` moves it (the specs
--- do, so they never write into the real cache).
function M.cache_dir()
  return vim.g.image_cache_dir or (vim.fn.stdpath("cache") .. "/image")
end

--- The longest edge a converted picture is given, in pixels: the first
--- step at or above what the screen shows, so a window or font a little
--- larger or smaller is the same file and not another conversion.
M.STEPS = { 640, 960, 1280, 1920, 2560, 3840, 5120 }

--- The longest edge to make an upright `size` picture, or nil when it is
--- no larger than the screen already (or the step would not shrink it).
--- `oversample` multiplies the screen's pixels: 2 for a terminal that
--- counts cells in points on a Retina display (`g:image_oversample`).
--- @param size { width: integer, height: integer } upright, in pixels
--- @param cell { width: number, height: number }|nil
--- @param screen { cols: integer, rows: integer }
--- @param oversample number|nil
--- @return integer|nil
function M.target(size, cell, screen, oversample)
  if not cell or not cell.width or not cell.height or cell.width <= 0 or cell.height <= 0 then
    cell = fit.DEFAULT_CELL
  end
  local factor = oversample or 1
  local width = math.min(screen.cols, fit.MAX_CELLS) * cell.width * factor
  local height = math.min(screen.rows, fit.MAX_CELLS) * cell.height * factor
  local long = math.max(size.width, size.height)
  local scale = math.min(width / size.width, height / size.height)
  if scale >= 1 then return nil end
  local need = math.ceil(long * scale)
  local step = M.STEPS[#M.STEPS]
  for _, candidate in ipairs(M.STEPS) do
    if candidate >= need then step = candidate break end
  end
  if step >= long then return nil end
  return step
end

--- The cache file's name for `path` as it is now, at `target` px.
--- @param path string
--- @param stat { size: integer, mtime: { sec: integer, nsec: integer } }
--- @param orientation integer
--- @param target integer|nil
--- @return string
function M.key(path, stat, orientation, target)
  local mtime = stat.mtime or {}
  local parts = { path, stat.size or 0, mtime.sec or 0, mtime.nsec or 0, orientation or 1 }
  if target then parts[#parts + 1] = target end
  return vim.fn.sha256(table.concat(parts, "\0")) .. ".png"
end

--- Whether `path` can be shown without converting it.
--- @param target integer|nil
function M.as_is(info, target)
  return info.format == "png" and (info.orientation or 1) == 1 and target == nil
end

--- The commands that write `out` from `path`, in order, no longer than
--- `target` px on either edge when it is given. `tool` is "sips" or
--- "ffmpeg". Every one names its files as separate arguments, so no path
--- ever passes through a shell.
--- @param target integer|nil
--- @return string[][]
function M.commands(path, info, out, tool, target)
  if tool == "ffmpeg" then
    local argv = { "ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-i", path, "-frames:v", "1" }
    if target then
      vim.list_extend(argv, { "-vf", ("scale=%d:%d:force_original_aspect_ratio=decrease"):format(target, target) })
    end
    return { vim.list_extend(argv, { "-f", "image2", "-c:v", "png", out }) }
  end
  -- `-Z` bounds the longest edge, which a turn after it does not change.
  local first = { "sips", "-s", "format", "png" }
  if target then vim.list_extend(first, { "-Z", tostring(target) }) end
  local list = { vim.list_extend(first, { path, "--out", out }) }
  for _, step in ipairs(orient.steps(info.orientation)) do
    local argv = { "sips" }
    vim.list_extend(argv, orient.sips_args(step))
    argv[#argv + 1] = out
    list[#list + 1] = argv
  end
  return list
end

--- Ancillary PNG chunks that change how the pixels look; every other
--- ancillary chunk is metadata and is dropped.
local KEEP_CHUNKS = {
  tRNS = true, gAMA = true, cHRM = true, sRGB = true, iCCP = true, sBIT = true, bKGD = true, pHYs = true,
}

--- `data` (a PNG) without its metadata chunks, or nil if it is not a PNG.
---
--- `sips` copies a JPEG's EXIF orientation into the PNG it writes (an
--- `eXIf` chunk, and again in XMP inside `iTXt`) without turning a pixel.
--- After `orient.steps` have turned them, that tag is wrong: anything that
--- honours it turns the picture a second time — `sips` itself does, reading
--- the PNG back. Critical chunks (upper-case first letter) are always kept,
--- each copied whole with its CRC.
--- @param data string
--- @return string|nil
function M.strip_metadata(data)
  if data:sub(1, 8) ~= "\137PNG\r\n\26\n" then return nil end
  local out, i = { data:sub(1, 8) }, 9
  while i + 11 <= #data do
    local a, b, c, d = data:byte(i, i + 3)
    local length = ((a * 256 + b) * 256 + c) * 256 + d
    local kind = data:sub(i + 4, i + 7)
    local stop = i + 12 + length - 1
    if stop > #data then return nil end
    local first = kind:byte(1)
    if (first >= 65 and first <= 90) or KEEP_CHUNKS[kind] then out[#out + 1] = data:sub(i, stop) end
    i = stop + 1
    if kind == "IEND" then break end
  end
  return table.concat(out)
end

--- Read `from`, strip its metadata, write it to `to` (beside its final
--- name) and rename it into place. True on success.
local function keep(from, to)
  local data = uf.bytes(from)
  if not data then return false end
  local stripped = M.strip_metadata(data)
  if not stripped then return false end
  local partial = ("%s.partial-%d"):format(to, vim.uv.os_getpid())
  file = io.open(partial, "wb")
  if not file then return false end
  file:write(stripped)
  file:close()
  local ok = os.rename(partial, to)
  if not ok then os.remove(partial) end
  return ok ~= nil and ok ~= false
end

--- Which cache files to delete to bring `entries` (`{ name, size, mtime }`)
--- to `limit` bytes or under, oldest first. `keep` is never deleted: it is
--- the file just written.
--- @return string[]
function M.evict(entries, limit, keep)
  local total = 0
  for _, entry in ipairs(entries) do total = total + entry.size end
  local sorted = vim.deepcopy(entries)
  table.sort(sorted, function(a, b)
    if a.mtime ~= b.mtime then return a.mtime < b.mtime end
    return a.name < b.name
  end)
  local doomed = {}
  for _, entry in ipairs(sorted) do
    if total <= limit then break end
    if entry.name ~= keep then
      doomed[#doomed + 1] = entry.name
      total = total - entry.size
    end
  end
  return doomed
end

--- The tool this machine converts with, or nil.
function M.tool()
  if vim.fn.executable("sips") == 1 then return "sips" end
  if vim.fn.executable("ffmpeg") == 1 then return "ffmpeg" end
  return nil
end

local function trim(dir, keep)
  local entries = {}
  for name, kind in vim.fs.dir(dir) do
    -- Finished files only: a partial one belongs to a conversion running now.
    if kind == "file" and name:match("^%x+%.png$") then
      local stat = vim.uv.fs_stat(dir .. "/" .. name)
      if stat then entries[#entries + 1] = { name = name, size = stat.size, mtime = stat.mtime.sec } end
    end
  end
  for _, name in ipairs(M.evict(entries, M.CACHE_LIMIT, keep)) do os.remove(dir .. "/" .. name) end
end

--- Call `done(png_path)` — or `done(nil, reason)` — on the main loop once
--- `path` is a PNG, `opts.target` px at most on either edge. `opts.dir` and
--- `opts.tool` replace the cache directory and the tool, for the specs.
--- @param path string
--- @param info table  from `image.sniff.dimensions`
--- @param done fun(png: string|nil, reason: string|nil)
--- @param opts? { dir?: string, tool?: string, target?: integer }
function M.png(path, info, done, opts)
  opts = opts or {}
  done = vim.schedule_wrap(done)
  local target = opts.target
  if M.as_is(info, target) then return done(path) end

  local stat = vim.uv.fs_stat(path)
  if not stat then return done(nil, "the file is gone") end
  local tool = opts.tool or M.tool()
  if not tool then return done(nil, "converting " .. info.format:upper() .. " needs sips or ffmpeg") end

  local dir = opts.dir or M.cache_dir()
  vim.fn.mkdir(dir, "p")
  local name = M.key(path, stat, info.orientation, target)
  local out = dir .. "/" .. name
  if vim.uv.fs_stat(out) then
    -- Touched, so the eviction order is the order of use.
    local now = os.time()
    vim.uv.fs_utime(out, now, now)
    return done(out)
  end

  -- The tool writes into Neovim's own temporary directory, and this module
  -- moves the result into the cache. Not the cache itself: `sips` writes
  -- through a temporary of its own and renames it onto the name it was
  -- given, and from an editor started under tmux that rename into
  -- ~/.cache failed ("Cannot to rename temporary file") where the same
  -- command into $TMPDIR did not. `keep` writes the cache file with Lua and
  -- renames it within the one directory, so it is never seen half-written.
  local scratch = vim.fn.tempname() .. ".png"
  local steps = M.commands(path, info, scratch, tool, target)
  local function run(index)
    if index > #steps then
      local ok = keep(scratch, out)
      os.remove(scratch)
      if not ok then return done(nil, tool .. " did not write a PNG") end
      pcall(trim, dir, name)
      return done(out)
    end
    vim.system(steps[index], { text = true }, function(result)
      if result.code ~= 0 then
        os.remove(scratch)
        local reason = vim.trim((result.stderr or "") .. (result.stdout or ""))
        return done(nil, ("%s could not convert it%s"):format(tool, reason ~= "" and (": " .. reason:gsub("\n.*", "")) or ""))
      end
      run(index + 1)
    end)
  end
  run(1)
end

return M
