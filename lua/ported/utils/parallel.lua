--- Running one of this configuration's own pure functions over many inputs
--- at once.
---
--- The manual-page index already scans across libuv's worker pool, but it
--- had to reimplement its case fold inside the worker, because a worker runs
--- in its own lua_State with no access to the modules the editor has loaded.
--- It turns out that was avoidable: a worker can set `package.path` to the
--- project root and `require` the real module, and it is given enough of
--- `vim` — `vim.json`, `vim.fs`, `vim.uv` — to carry structured results
--- back. So the pattern is reusable rather than bespoke, and a caller
--- parallelises a function by naming it instead of by rewriting it.
---
--- What a worker may run
--- ─────────────────────
--- A pure function of one JSON-encodable value returning another. `vim.api`
--- exists in the worker state but addresses no editor: touching a buffer,
--- a window or an option from a thread is meaningless at best. Anything
--- needing the editor belongs on the main thread, in the callback.

local M = {}

--- Where this configuration lives, so a worker can find its modules.
---
--- Derived from this file's own location rather than from the working
--- directory, which is wherever the user happens to be editing.
local ROOT = (function()
  local source = debug.getinfo(1, "S").source:sub(2)
  -- .../lua/ported/utils/parallel.lua -> ...
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(source))))
end)()

--- How many shares to cut a job into on this machine.
---
--- The pool's thread count times the profile's split: one share per thread
--- where every core is alike, more where some are faster than others, so a
--- fast core that finishes early has another share to take.
--- @return number
function M.shares()
  local ok, n = pcall(function() return vim.uv.available_parallelism() end)
  return (ok and type(n) == "number" and n >= 1) and math.floor(n) or 4
end

--- Split `items` into at most `workers` contiguous shares, in order and with
--- no empty ones.
---
--- Contiguous and in order is what lets the results be reassembled into the
--- caller's own ordering: concatenating the shares gives back the input.
--- Sizes differ by at most one, so no worker is left holding the batch while
--- the others idle.
---
--- @param items any[]|nil
--- @param workers number
--- @return any[][]
function M.partition(items, workers)
  items = items or {}
  local count = #items
  if count == 0 then return {} end

  local shares = math.max(1, math.min(math.floor(workers or 1), count))
  local per, remainder = math.floor(count / shares), count % shares

  local partitions, index = {}, 1
  for share = 1, shares do
    -- The first `remainder` shares take one extra.
    local size = per + (share <= remainder and 1 or 0)
    local bucket = {}
    for _ = 1, size do
      bucket[#bucket + 1] = items[index]
      index = index + 1
    end
    partitions[#partitions + 1] = bucket
  end
  return partitions
end

--- What every worker runs.
---
--- Takes the project root, a module name, a function name and one share of
--- inputs as JSON; returns the results as JSON. Defined at module level and
--- free of upvalues, because `new_work` dumps the function to bytecode and
--- loads it in a state where this file's locals do not exist.
local function worker(root, module_name, fn_name, encoded)
  package.path = table.concat({
    root .. "/lua/?.lua",
    root .. "/lua/?/init.lua",
    package.path,
  }, ";")

  local function fail(message)
    return vim.json.encode({ error = message })
  end

  local loaded, module = pcall(require, module_name)
  if not loaded then return fail(tostring(module)) end
  if type(module) ~= "table" or type(module[fn_name]) ~= "function" then
    return fail(("%s.%s is not a function"):format(module_name, fn_name))
  end

  local decoded = vim.json.decode(encoded)
  local results, failures = {}, {}
  for _, entry in ipairs(decoded) do
    -- One input failing loses that input, not the share: a worker holding
    -- a twentieth of the batch should not throw the other nineteen away.
    local ok, value = pcall(module[fn_name], entry.input)
    if ok then
      results[#results + 1] = { position = entry.position, value = value }
    else
      failures[#failures + 1] = { position = entry.position, error = tostring(value) }
    end
  end
  return vim.json.encode({ results = results, failures = failures })
end

--- Run `module.fn` over every input, across worker threads.
---
--- `done(results, failures)` receives the results in *input* order — with
--- holes where an input failed — and a list of `{ position, error }`. Both
--- are always called back, including when there is nothing to do.
---
--- opts: { module, fn, inputs, jobs }
--- @param opts table
--- @param done fun(results: any[], failures: table[])
function M.map(opts, done)
  local inputs = opts.inputs or {}
  -- Scheduled even when there is nothing to do, so a caller sees one
  -- consistent contract rather than a callback that is sometimes immediate.
  if #inputs == 0 then return vim.schedule(function() done({}, {}) end) end

  -- Each input is tagged with where it came from, so the results can be put
  -- back in the caller's order rather than in whichever order finished.
  local tagged = {}
  for position, input in ipairs(inputs) do
    tagged[position] = { position = position, input = input }
  end

  local shares = M.partition(tagged, opts.jobs or M.shares())
  local results, failures, outstanding = {}, {}, #shares

  local function absorb(encoded)
    local ok, payload = pcall(vim.json.decode, encoded)
    if not ok or type(payload) ~= "table" then
      failures[#failures + 1] = { error = "unreadable worker result: " .. tostring(encoded) }
      return
    end
    if payload.error then
      failures[#failures + 1] = { error = payload.error }
      return
    end
    for _, entry in ipairs(payload.results or {}) do
      results[entry.position] = entry.value
    end
    for _, entry in ipairs(payload.failures or {}) do
      failures[#failures + 1] = entry
    end
  end

  local collected = {}
  local function finish()
    -- Absorbed in share order, so a caller comparing two runs sees the same
    -- failures in the same sequence.
    for position = 1, #shares do
      if collected[position] then absorb(collected[position]) end
    end
    -- Scheduled, not called here. A worker's completion callback runs in a
    -- libuv fast-event context, where most of the editor API — vim.notify
    -- among them — raises E5560. Every caller would otherwise have to know
    -- that and wrap its own callback; one schedule here means none of them
    -- do.
    vim.schedule(function() done(results, failures) end)
  end

  for position, share in ipairs(shares) do
    local encoded = vim.json.encode(share)
    local started = pcall(function()
      local handle
      handle = vim.uv.new_work(worker, function(payload)
        collected[position] = payload
        outstanding = outstanding - 1
        if outstanding == 0 then finish() end
      end)
      handle:queue(ROOT, opts.module, opts.fn, encoded)
    end)
    if not started then
      -- No worker available: do this share here rather than losing it.
      collected[position] = worker(ROOT, opts.module, opts.fn, encoded)
      outstanding = outstanding - 1
      if outstanding == 0 then finish() end
    end
  end
end

return M
