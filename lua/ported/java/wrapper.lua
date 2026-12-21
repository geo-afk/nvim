--- Whether a project's Gradle wrapper is Gradle's, so jdtls can be told.
---
--- jdtls will not run a `gradle-wrapper.jar` it does not recognise — rightly:
--- it is a program checked into a repository and run by opening a file — and
--- it recognises one by its SHA-256, from a list it was built with. A wrapper
--- newer than the server is not on that list, so every project generated
--- today opens with
---
---   Security Warning! The gradle wrapper '…/gradle-wrapper.jar' could be
---   malicious. If you trust it, please add {"sha256": "…", "allowed": true}
---   to the `java.imports.gradle.wrapper.checksums` preference.
---
--- and is imported with some other Gradle than the one it pins.
---
--- Pasting the hash from the warning into a setting is trusting the file
--- because it asked. What the warning wants to know has an answer, and Gradle
--- publishes it: `gradle-<version>-wrapper.jar.sha256` beside every
--- distribution. So the jar is hashed here, compared with what Gradle
--- published for the versions it could honestly be, and only a jar that
--- matches is put on jdtls's list. One that matches nothing is left to the
--- warning, which is then true.
---
--- "The versions it could be" is two. `gradle wrapper --gradle-version X`
--- writes X into the properties and copies the jar from the Gradle that *ran*
--- the task, so a wrapper's jar is either the pinned version's (a project
--- from start.spring.io, or one whose wrapper task was run twice) or the
--- installed Gradle's (one this editor added the wrapper to).
---
--- What was verified is remembered by hash, so a jar is asked about once.
local uf = require("ported.utils.file")

local M = {}

M.CHECKSUMS = "https://services.gradle.org/distributions/gradle-%s-wrapper.jar.sha256"

--- Seconds one request for a published checksum may take. jdtls
--- starts after it, and on a machine with no network must not wait long.
M.TIMEOUT = 3

-- ---------------------------------------------------------------------------
-- Pure
-- ---------------------------------------------------------------------------

--- The Gradle version a `gradle-wrapper.properties` pins, or nil.
--- @param properties string|nil
--- @return string|nil
function M.pinned(properties)
  if type(properties) ~= "string" then return nil end
  for line in (properties .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    local url = line:match("^%s*distributionUrl%s*[=:]%s*(.-)%s*$")
    if url then return url:match("gradle%-([%w%.%-]-)%-%a+%.zip$") end
  end
  return nil
end

--- The Gradle version of a distribution, from the jars in its `lib`.
--- @param names string[]  the file names in `<home>/lib`
--- @return string|nil
function M.installed(names)
  for _, name in ipairs(names or {}) do
    local version = name:match("^gradle%-launcher%-(.+)%.jar$")
    if version then return version end
  end
  return nil
end

--- Where Gradle publishes a version's wrapper checksum, or nil for something
--- that is not a version — it becomes part of a URL.
--- @param version string|nil
--- @return string|nil
function M.checksum_url(version)
  if type(version) ~= "string" or not version:match("^%d[%w%.%-]*$") then return nil end
  return M.CHECKSUMS:format(version)
end

--- The SHA-256 in a response, or nil when it is anything else: an error
--- page, a redirect's body, nothing.
--- @param body string|nil
--- @return string|nil
function M.digest_in(body)
  if type(body) ~= "string" then return nil end
  local digest = body:match("^%s*(%x+)%s*$") or body:match("^%s*(%x+)%s")
  if not digest or #digest ~= 64 then return nil end
  return digest:lower()
end

--- jdtls's setting for the wrappers that were verified, or nil for none.
--- @param known table<string, string>  sha256 -> the version it is
--- @return table|nil
function M.settings(known)
  local digests = {}
  for digest in pairs(known or {}) do digests[#digests + 1] = digest end
  if #digests == 0 then return nil end
  table.sort(digests)
  local checksums = {}
  for index, digest in ipairs(digests) do checksums[index] = { sha256 = digest, allowed = true } end
  return { java = { imports = { gradle = { wrapper = { checksums = checksums } } } } }
end

--- Decide whether a wrapper jar is Gradle's.
---
--- @param facts { digest: string|nil, known: table<string, string>|nil, versions: (string|nil)[] }
--- @param published fun(version: string): string|nil  the checksum Gradle published
--- @return string|nil version  the version the jar is, when it is one
--- @return boolean learned  whether that was just found out, rather than remembered
function M.judge(facts, published)
  local digest = facts.digest and facts.digest:lower()
  if not digest then return nil, false end
  local remembered = (facts.known or {})[digest]
  if remembered then return remembered, false end

  local asked = {}
  for index = 1, table.maxn(facts.versions or {}) do
    local version = facts.versions[index]
    if version and not asked[version] and M.checksum_url(version) then
      asked[version] = true
      if published(version) == digest then return version, true end
    end
  end
  return nil, false
end

-- ---------------------------------------------------------------------------
-- The boundary
-- ---------------------------------------------------------------------------

local function store_path()
  return vim.fs.joinpath(vim.fn.stdpath("data"), "gradle-wrapper-checksums.json")
end

--- The wrappers verified so far: sha256 -> version.
--- @return table<string, string>
function M.known()
  local decoded = uf.read_json(store_path())
  if type(decoded) ~= "table" then return {} end
  local known = {}
  for digest, version in pairs(decoded) do
    if type(digest) == "string" and #digest == 64 and type(version) == "string" then known[digest] = version end
  end
  return known
end

--- Add one verified wrapper to the file as it is now (another editor may
--- have verified others since), under utils.file's lock.
local function remember(digest, version)
  uf.save_json(store_path(), function(known)
    if type(known) ~= "table" or vim.islist(known) and next(known) ~= nil then known = {} end
    known[digest] = version
    return known
  end)
end

--- Run `argv` and answer on the main loop: its result, or nil when it could
--- not be started.
local function run(argv, done)
  local ok = pcall(vim.system, argv, { text = true, timeout = 10000 }, vim.schedule_wrap(done))
  if not ok then done(nil) end
end

--- The SHA-256 of a file, or nil. The system's tool rather than
--- `vim.fn.sha256`, which takes a string and a jar is not one.
local function digest_of(path, done)
  local function try(index)
    local command = ({ { "shasum", "-a", "256", path }, { "sha256sum", path } })[index]
    if not command then return done(nil) end
    if vim.fn.executable(command[1]) ~= 1 then return try(index + 1) end
    run(command, function(result)
      local digest = result and result.code == 0 and M.digest_in(result.stdout)
      if digest then return done(digest) end
      try(index + 1)
    end)
  end
  try(1)
end

--- The checksums Gradle published for `versions`, asked for all at once:
--- version -> sha256, without the ones that did not answer.
local function published(versions, done)
  local answers, urls = {}, {}
  for _, version in pairs(versions) do urls[version] = M.checksum_url(version) end
  local left = vim.tbl_count(urls)
  if left == 0 or vim.fn.executable("curl") ~= 1 then return done(answers) end
  for version, url in pairs(urls) do
    run({ "curl", "-fsSL", "--connect-timeout", tostring(M.TIMEOUT), "-m", tostring(M.TIMEOUT), url }, function(result)
      answers[version] = result and result.code == 0 and M.digest_in(result.stdout) or nil
      left = left - 1
      if left == 0 then done(answers) end
    end)
  end
end

local read = require("ported.utils.file").read

--- Answered this session, and being answered, by the jar's path and state:
--- true, or the callbacks waiting. A jar that could not be verified is not
--- asked about for every Java file opened; the next session asks again.
local asked, waiting = {}, {}

--- jdtls's setting for a project about to be opened: every wrapper verified
--- before, and this project's when it verifies now. Nothing here waits:
--- `done(settings, version)` is called on the main loop, at once when there
--- is nothing to ask. `version` is what the wrapper was just verified as.
---
--- @param root string|nil  the project
--- @param gradle_home string|nil  the installed Gradle, as `java.gradle` finds it
--- @param done fun(settings: table|nil, version: string|nil)
function M.verify(root, gradle_home, done)
  local jar = root and vim.fs.joinpath(root, "gradle", "wrapper", "gradle-wrapper.jar")
  local stat = jar and vim.uv.fs_stat(jar)
  local key = stat and ("%s:%d:%d:%d"):format(jar, stat.size, stat.mtime.sec, stat.mtime.nsec)
  if not key or asked[key] then return done(M.settings(M.known()), nil) end
  if waiting[key] then
    table.insert(waiting[key], done)
    return
  end
  waiting[key] = { done }

  local function answer(version)
    asked[key] = true
    local callbacks = waiting[key]
    waiting[key] = nil
    for index, callback in ipairs(callbacks) do
      -- Said once, however many buffers were waiting; and one that fails
      -- does not keep the server from the rest.
      local ok, err = pcall(callback, M.settings(M.known()), index == 1 and version or nil)
      if not ok then require("ported.errors").report("jdtls", tostring(err), vim.log.levels.ERROR) end
    end
  end

  digest_of(jar, function(digest)
    local known = M.known()
    if not digest or known[digest] then return answer(nil) end
    local names = {}
    if gradle_home then
      for name in vim.fs.dir(vim.fs.joinpath(gradle_home, "lib")) do names[#names + 1] = name end
    end
    local versions = {
      M.pinned(read(vim.fs.joinpath(root, "gradle", "wrapper", "gradle-wrapper.properties"))),
      M.installed(names),
    }
    published(versions, function(answers)
      local version, learned = M.judge({ digest = digest, known = M.known(), versions = versions },
        function(wanted) return answers[wanted] end)
      if version and learned then remember(digest, version) end
      answer(learned and version or nil)
    end)
  end)
end

--- Have `jdtls.start_or_attach` wait for the wrapper's check, while the
--- editor does not: the import that reads the answer begins as jdtls starts,
--- so it cannot be sent later. In `init_options` as well as the settings,
--- because that import starts before the settings are sent.
--- @param jdtls table  nvim-jdtls
--- @param gradle_home fun(): string|nil
function M.install(jdtls, gradle_home)
  if jdtls._wrapper_checked then return end
  jdtls._wrapper_checked = true
  local start = jdtls.start_or_attach
  function jdtls.start_or_attach(config, opts, start_opts)
    local buffer = start_opts and start_opts.bufnr or vim.api.nvim_get_current_buf()
    if buffer == 0 then buffer = vim.api.nvim_get_current_buf() end
    M.verify(config.root_dir, gradle_home(), function(trusted, verified)
      if not vim.api.nvim_buf_is_valid(buffer) then return end
      if trusted then
        config.settings = vim.tbl_deep_extend("force", config.settings or {}, trusted)
        config.init_options = vim.tbl_deep_extend("force", config.init_options or {}, { settings = trusted })
      end
      if verified then
        require("ported.errors").report("jdtls", ("The Gradle wrapper is Gradle %s's own, checked against gradle.org"):format(verified),
          vim.log.levels.INFO)
      end
      -- In the buffer it was asked for: the user may have moved on since.
      vim.api.nvim_buf_call(buffer, function()
        start(config, opts, vim.tbl_extend("force", start_opts or {}, { bufnr = buffer }))
      end)
    end)
  end
end

return M
