--- The editor changed size: who has to move, and in which order.
---
--- One autocmd and one list, the windows before the floats over them. Each
--- panel had a `VimResized` of its own, and which ran first was which had
--- been opened first.
local M = {}

M._keep = { "followers" }

--- name → { callback, rank }
local followers = {}

--- Tell everyone, lowest rank first. One that fails does not stop the rest.
function M.changed()
  local order = {}
  for name, follower in pairs(followers) do order[#order + 1] = { name = name, rank = follower.rank } end
  table.sort(order, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    return a.name < b.name
  end)
  for _, entry in ipairs(order) do
    local follower = followers[entry.name]
    if follower then require("ported.core.safe").call("Resize: " .. entry.name, follower.callback) end
  end
end

--- Call `callback` whenever the editor's size changes. The same `name` again
--- replaces what it had. `rank` defaults to after the windows.
--- @param name string
--- @param callback fun()
--- @param rank integer|nil
function M.follow(name, callback, rank)
  followers[name] = { callback = callback, rank = rank or 10 }
  -- Made again each time: a live update takes back what a setup stops making.
  vim.api.nvim_create_autocmd("VimResized", {
    group = vim.api.nvim_create_augroup("UiResize", { clear = true }),
    desc = "Fit every window to the editor's new size",
    callback = function() require("ported.ui.resize").changed() end,
  })
end

--- @param name string
function M.forget(name) followers[name] = nil end

return M
