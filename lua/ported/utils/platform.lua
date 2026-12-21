--- utils/platform.lua
--- Which machine this is, asked once and answered in one vocabulary.
---
--- Every module that needs to know had been asking for itself, and each one
--- asked a slightly different question: `config.keymaps` compared
--- `uname.sysname` to `"Darwin"` for the Command-key maps, `config.options`
--- looked for `microsoft` in the release for the WSL clipboard, and a third
--- place called `vim.fn.has("win32")`. Three spellings of the same question
--- is three places to get it wrong, and one of them already was — nothing
--- here knew about Windows or the BSDs at all, so both fell into "unknown"
--- and every caller that asked fell back to a Linux assumption that does not
--- hold on either.
---
--- The classifiers are pure: a uname field goes in, a normalised answer
--- comes out. That is what makes the answers for machines this suite will
--- never run on testable, and `test/platform_spec.lua` checks all of them.
--- Only the values at the bottom read the machine.
---
--- Exposes:
---   platform.os          "mac" | "linux" | "windows" | "bsd" | "unknown"
---   platform.arch        "arm64" | "x86_64"
---   platform.is_mac / is_linux / is_windows / is_bsd
---   platform.is_unix     mac, linux or bsd — a POSIX shell and `/` paths
---   platform.is_wsl      a Linux kernel with Windows behind it
---   platform.wrapper(name)   `gradlew` → `gradlew.bat` on Windows
---   platform.path_delimiter() what separates `$PATH` entries
---   platform.at_root(path)   has an upward walk run out of parents
---
--- Deliberately absent: an `.exe` suffixer and a path separator. Neovim's
--- own `executable()` and `exepath()` already try `$PATHEXT` on Windows, and
--- `vim.fs.joinpath` already writes the right separator — a helper here
--- would be a second, worse answer to a question already answered. The
--- wrapper scripts are the exception, because finding one is an `fs_stat` of
--- a named file rather than a PATH lookup, and that leniency does not apply.

local M = {}

--- Kernel names, as libuv reports them, matched as substrings.
---
--- A substring rather than a prefix because the interesting names are not
--- bare: the Windows Unix layers report `MINGW64_NT-10.0-22631`, `MSYS_NT-…`
--- and `CYGWIN_NT-…`, with the Windows version glued on. They are Windows —
--- the paths have drive letters and the executables end in `.exe`, which is
--- the whole of what callers are asking. `bsd` catches Free, Open and Net;
--- `DragonFly` is the one BSD that does not say so in its name.
local KERNELS = {
  { "darwin", "mac" },
  { "linux", "linux" },
  { "windows", "windows" },
  { "mingw", "windows" },
  { "msys", "windows" },
  { "cygwin", "windows" },
  { "bsd", "bsd" },
  { "dragonfly", "bsd" },
}

--- The OS family a kernel name belongs to.
---
--- @param sysname string|nil  uname's sysname
--- @return string  "mac" | "linux" | "windows" | "bsd" | "unknown"
function M.classify(sysname)
  local name = tostring(sysname or ""):lower()
  if name == "" then return "unknown" end
  for _, entry in ipairs(KERNELS) do
    if name:find(entry[1], 1, true) then return entry[2] end
  end
  return "unknown"
end

--- Every spelling of the two architectures that matter, normalised. `uname -m`
--- says `arm64` on macOS and `aarch64` on Linux for the same chip.
local ARCHITECTURES = {
  arm64 = "arm64",
  aarch64 = "arm64",
  x86_64 = "x86_64",
  amd64 = "x86_64",
  x64 = "x86_64",
}

--- The CPU architecture, normalised.
---
--- An unrecognised machine string answers `x86_64` rather than "unknown", and
--- deliberately: the callers that ask are choosing a download URL or a
--- toolchain triple, and there is no "unknown" build to fetch. Guessing wrong
--- costs a failed download, which says so; answering "unknown" costs the
--- feature.
---
--- @param machine string|nil  uname's machine
--- @return string  "arm64" | "x86_64"
function M.architecture(machine)
  return ARCHITECTURES[tostring(machine or ""):lower()] or "x86_64"
end

--- Whether a Linux kernel release is Microsoft's.
---
--- WSL is a Linux kernel and classifies as Linux, which is right for paths
--- and for the shell and wrong for the clipboard: the one in front of the
--- person is Windows', reached through `clip.exe`. The vendor string
--- Microsoft builds into the release is the only thing that says so.
---
--- @param release string|nil  uname's release
--- @return boolean
function M.under_wsl(release)
  return tostring(release or ""):lower():find("microsoft", 1, true) ~= nil
end

--- The wrappers whose Windows form is not `<name>.bat`. Gradle ships
--- `gradlew.bat`, which is the rule; Maven ships `mvnw.cmd`, which is not.
local WRAPPERS = { mvnw = "mvnw.cmd" }

--- A build tool's checked-in wrapper script, by the name to run it.
---
--- Gradle and Maven ship a shell script and a batch file side by side. Both
--- are in the repository on every platform, so the shell script existing is
--- not evidence that it is the one to run.
---
--- @param name string  the Unix name, as `gradlew`
--- @param os_name? string  defaults to this machine
--- @return string
function M.wrapper(name, os_name)
  if (os_name or M.os) ~= "windows" then return name end
  return WRAPPERS[name] or (name .. ".bat")
end

--- What separates the entries of `$PATH`.
---
--- Not the path separator, and not interchangeable with it: Windows writes
--- `\` inside a path and `;` between paths, because `:` is already taken by
--- the drive letter. Prepending to `$PATH` with `":"` on Windows produces one
--- unusable entry rather than two, silently.
---
--- @param os_name? string  defaults to this machine
--- @return string
function M.path_delimiter(os_name)
  return (os_name or M.os) == "windows" and ";" or ":"
end

--- Whether an upward walk has run out of parents.
---
--- Every walk that looks for a project root compared against `"/"`, which is
--- true on Unix and not the question: `C:\` is a root and is not `"/"`, and a
--- UNC share root `\\server\share` has no parent either — stripping its last
--- component arrives at `\\server`, which is not a directory at all. An
--- empty path is where a walk ends up once it has stripped everything.
---
--- Pure, and deliberately not OS-conditional: a drive letter is a root
--- wherever the path came from, which matters for a path read out of a file
--- rather than off this filesystem.
---
--- @param path string|nil
--- @return boolean
function M.at_root(path)
  local text = tostring(path or "")
  if text == "" or text == "/" or text == "\\" then return true end
  -- A drive root: `C:`, `C:/`, `C:\`.
  if text:match("^%a:[/\\]?$") then return true end
  -- A UNC share root: two separators, a host, a share, and nothing after it.
  if text:match("^[/\\][/\\][^/\\]+[/\\][^/\\]+[/\\]?$") then return true end
  return false
end

-- ---------------------------------------------------------------------------
-- This machine
-- ---------------------------------------------------------------------------

local uname = assert(vim.uv.os_uname())

M.os = M.classify(uname.sysname)
M.arch = M.architecture(uname.machine)

M.is_mac = M.os == "mac"
M.is_linux = M.os == "linux"
M.is_windows = M.os == "windows"
M.is_bsd = M.os == "bsd"

--- The question most callers actually have: may a POSIX shell, `/`-separated
--- paths and `chmod` be expected. WSL answers yes, and is Linux.
M.is_unix = M.is_mac or M.is_linux or M.is_bsd

M.is_wsl = M.is_linux and M.under_wsl(uname.release)

return M
