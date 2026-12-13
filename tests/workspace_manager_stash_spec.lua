-- Integration test: exercises the ACTUAL shipped stash/restore/terminate
-- code (not a standalone reproduction) against a real terminal job, because
-- this is the one guarantee the whole feature exists to make.
local function assert_ok(value, message)
  if not value then
    error(message or "assertion failed")
  end
end

-- Liveness without /proc: jobwait with a 0 timeout returns -1 while the job is
-- still running, and the exit status (or -3 once the id has been reaped) after
-- it has finished. Works identically on Windows, macOS and Linux, unlike the
-- /proc/<pid> probe this spec used to rely on, which made it Linux-only.
local function job_alive(job_id)
  return vim.fn.jobwait({ job_id }, 0)[1] == -1
end

-- A long-running process to stand in for "npm run dev". Windows has no sleep(1),
-- so use ping's interval as the timer there.
local function long_running_command()
  if vim.fn.has("win32") == 1 then
    return { "cmd.exe", "/c", "ping -n 61 127.0.0.1 >nul" }
  end
  return { "sleep", "60" }
end

local actions = require("custom.workspace_manager.actions")
local state = require("custom.workspace_manager.state")

for i = #state.stack, 1, -1 do
  table.remove(state.stack, i)
end
state.next_id = 1

-- A real, long-running job — the exact "npm run dev" scenario from the README.
vim.cmd("split")
local win = vim.api.nvim_get_current_win()
local job_id = vim.fn.jobstart(long_running_command(), { term = true })
local buf = vim.api.nvim_get_current_buf()
assert_ok(job_id > 0, "precondition: the test job should start")
vim.wait(400, function()
  return job_alive(job_id)
end)
assert_ok(job_alive(job_id), "precondition: process should be alive right after jobstart")
assert_ok(vim.bo[buf].buftype == "terminal", "precondition: jobstart{term} should give a terminal buffer")

-- Stash: window goes away, buffer + job must not.
local id = actions.stash({ win = win, notify = false })
assert_ok(id ~= nil, "stash() should succeed for a terminal window")
assert_ok(not vim.api.nvim_win_is_valid(win), "the original window should be gone after stash")
assert_ok(vim.api.nvim_buf_is_valid(buf), "the buffer must survive stash")
vim.wait(100)
assert_ok(job_alive(job_id), "the terminal job must still be running while stashed")
assert_ok(state.count() == 1, "the registry should have exactly one stashed item")

-- Restore: same buffer, same job, focused.
local restored = actions.restore({ id = id, notify = false })
assert_ok(restored, "restore() should succeed")
assert_ok(state.count() == 0, "the registry should be empty after restore")
assert_ok(vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win()) == buf, "restore() should focus the original buffer")
assert_ok(vim.bo[buf].channel > 0, "restored buffer should keep its terminal channel")
assert_ok(job_alive(job_id), "the terminal job must still be running after restore")

-- Stash again, then terminate for real: this is the one path that SHOULD kill it.
local id2 = actions.stash({ win = vim.api.nvim_get_current_win(), notify = false })
assert_ok(id2 ~= nil, "second stash should succeed")
actions.terminate(id2)
vim.wait(2000, function()
  return not job_alive(job_id)
end)
assert_ok(not job_alive(job_id), "terminate() should actually kill the process")
assert_ok(state.count() == 0, "terminate() should remove the item from the registry")

-- A modified, listed source buffer must never be swept up by the generic
-- catch-all provider's default (non-forced) stash path.
vim.cmd("new")
local src_buf = vim.api.nvim_get_current_buf()
local src_win = vim.api.nvim_get_current_win()
vim.api.nvim_buf_set_lines(src_buf, 0, -1, false, { "unsaved content" })
local before = state.count()
local blocked_id = actions.stash({ win = src_win, notify = false })
assert_ok(blocked_id == nil, "stashing a regular source window should be a no-op by default")
assert_ok(state.count() == before, "a blocked stash must not touch the registry")
assert_ok(vim.api.nvim_win_is_valid(src_win), "a blocked stash must not touch the window")

-- ...unless explicitly forced.
local forced_id = actions.stash({ win = src_win, notify = false, force = true })
assert_ok(forced_id ~= nil, "force = true should allow stashing a source window")
actions.remove(forced_id) -- don't bother restoring; just drop the registry entry

print("workspace_manager stash/restore/terminate integration tests passed!")
