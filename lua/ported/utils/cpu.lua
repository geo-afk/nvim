--- How many cores this machine has, and how each build tool is asked for them.
---
--- A build is the one thing an editor starts that can genuinely use a whole
--- machine, and most of these tools sit on one core until told otherwise.
--- `make` in particular has defaulted to serial since 1988 and will stay
--- there forever unless someone types `-j`.
---
--- `parallelize` is pure — a command string in, a command string out — so
--- what each tool is asked for is a table of rules rather than a flag
--- scattered across six call sites.
local M = {}

--- Cores held back for the editor. A build that saturates every core makes
--- the editor it was started from stutter, and the last core buys far less
--- build time than it costs in responsiveness. Per system, in
--- perf/profile.lua.
M.RESERVED = 1

-- ---------------------------------------------------------------------------
-- Counting
-- ---------------------------------------------------------------------------

--- The number of cores available to this process.
---
--- `available_parallelism` rather than `#cpu_info`: it respects CPU affinity
--- masks and container quotas, so a container limited to two cores is told
--- two rather than the host's count.
--- @return number
function M.count()
  local ok, parallelism = pcall(function() return vim.uv.available_parallelism() end)
  if ok and type(parallelism) == "number" and parallelism >= 1 then
    return math.floor(parallelism)
  end
  local info = vim.uv.cpu_info()
  return math.max(1, #(info or {}))
end

--- How many parallel jobs a build should be asked for.
---
--- `vim.g.build_jobs` overrides it: set it to 1 for a serial build — which
--- is the escape hatch for a Makefile with a missing prerequisite, where
--- parallelism exposes a latent bug rather than causing one — or to any
--- other number to pin it.
---
--- @param cores number|nil  defaults to this machine's count
--- @return number  at least 1
function M.jobs(cores)
  local pinned = tonumber(vim.g.build_jobs)
  if pinned then return math.max(1, math.floor(pinned)) end
  cores = math.floor(tonumber(cores) or M.count())
  return math.max(1, cores - M.RESERVED)
end

-- ---------------------------------------------------------------------------
-- Asking for them
-- ---------------------------------------------------------------------------

--- One rule per tool: how to recognise its command, whether it is already
--- asking for parallelism, and what to append when it is not.
---
--- `match` is tested against the command's first word with its directory
--- stripped, so `./gradlew`, `/abs/path/gradlew` and `gradlew` are one tool.
--- `insert` exists only for make, whose job flag has to precede the target
--- for readability; everything else appends.
---
--- Deliberately absent: cargo (defaults to the core count), go (parallel by
--- GOMAXPROCS) and ninja (cores + 2). Adding a flag to those is noise that
--- can only make things worse.
local RULES = {
  {
    tool = "^g?n?make$",
    asking = "%-%-?j",
    format = function(jobs) return "-j" .. jobs end,
    after_tool = true,
  },
  {
    tool = "^cmake$",
    -- --parallel is a build option; on a configure line it is an error, so
    -- only a `cmake --build` invocation qualifies as a build at all.
    requires = "%-%-build",
    asking = "%-%-parallel",
    format = function(jobs) return "--parallel " .. jobs end,
  },
  {
    tool = "^ctest$",
    asking = "%-j",
    format = function(jobs) return "-j" .. jobs end,
  },
  {
    tool = "^meson$",
    requires = "compile",
    asking = "%-j",
    format = function(jobs) return "-j " .. jobs end,
  },
  {
    tool = "^gradlew?$",
    asking = "%-%-parallel",
    -- Gradle decides its own worker count from the machine; --parallel is
    -- what lets it use them across independent project modules at all.
    format = function() return "--parallel" end,
  },
  {
    tool = "^mvn$",
    asking = "%-T",
    -- "1C" is one thread per core, which is Maven's own way of spelling it.
    format = function() return "-T 1C" end,
  },
}

--- The tool a command invokes: its first word, without a directory or quotes.
local function tool_of(segment)
  local first = segment:match("^%s*([^%s]+)")
  if not first then return nil end
  first = first:gsub("^['\"]", ""):gsub("['\"]$", "")
  -- `cd /some/dir && tool ...` is the shape kmp.workflow and
  -- java.spring_workflow emit; the interesting word is past the cd.
  return (first:match("([^/]+)$") or first)
end

--- Add the parallel flag to one simple command, if it takes one.
local function parallelize_segment(segment, jobs)
  local tool = tool_of(segment)
  if not tool then return segment end

  for _, rule in ipairs(RULES) do
    if tool:match(rule.tool) then
      if rule.requires and not segment:match(rule.requires) then return segment end
      if segment:match(rule.asking) then return segment end

      local flag = rule.format(jobs)
      if rule.after_tool then
        -- `make -j8 debug` reads better than `make debug -j8`, and make
        -- itself accepts either.
        local leading, rest = segment:match("^(%s*[^%s]+)(.*)$")
        return leading .. " " .. flag .. rest
      end
      return segment:gsub("%s*$", "") .. " " .. flag
    end
  end
  return segment
end

--- Ask whichever build tool `command` invokes to use `jobs` cores.
---
--- Returns the command unchanged when the tool is already parallel by
--- default, is already being asked, or is not a build tool at all. A
--- compound command is handled part by part, because `cmake -S . -B build &&
--- cmake --build build` is a configure step and a build step, and only one
--- of them takes a flag.
---
--- @param command string|nil
--- @param jobs number|nil  defaults to M.jobs()
--- @return string
function M.parallelize(command, jobs)
  command = tostring(command or "")
  if command == "" then return command end

  jobs = math.max(1, math.floor(tonumber(jobs) or M.jobs()))
  -- One job is a serial build, and a serial build is exactly what someone
  -- pinning it to one asked for.
  if jobs <= 1 then return command end

  -- Split on the shell's sequencing operators, keeping them, so each simple
  -- command is considered on its own.
  local out, position = {}, 1
  while true do
    local from, to = command:find("%s*[&|;]+%s*", position)
    if not from then
      out[#out + 1] = parallelize_segment(command:sub(position), jobs)
      break
    end
    out[#out + 1] = parallelize_segment(command:sub(position, from - 1), jobs)
    out[#out + 1] = command:sub(from, to)
    position = to + 1
  end
  return table.concat(out)
end

return M
