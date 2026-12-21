--- The compiler's task tags, taken out of jdtls's diagnostics.
---
--- Eclipse's compiler reports every `TODO`, `FIXME` and `XXX` in a comment as
--- a problem of its own (`IProblem.Task`), and jdtls publishes each one as
--- an information diagnostic: a sign, an underline over the whole comment,
--- and the comment's text again as virtual text after the line. `qol.todo`
--- already paints the same comment as a note, with its own sign and colour,
--- and lists it in `;it`, `;iT` and `]t`. So each one was there twice, and
--- the underline sat under the note's own message.
---
--- Taken out where the diagnostics arrive, rather than switched off in the
--- server, because jdtls has no setting for it: the task tags are an Eclipse
--- compiler preference, reachable only through a preferences file.
local M = {}

--- `IProblem.Task`: `IProblem.Internal` (0x20000000) + 450.
M.TASK = 536871362

--- Whether `diagnostic` is a task tag. jdtls sends the code as a number;
--- compared as text, so a server that sends it as a string is answered too.
--- @param diagnostic {code: integer|string|nil}
--- @return boolean
function M.is_task(diagnostic)
  return diagnostic.code ~= nil and tostring(diagnostic.code) == tostring(M.TASK)
end

--- `diagnostics` without the task tags, as a new list.
--- @param diagnostics table[]|nil
--- @return table[]
function M.without(diagnostics)
  local kept = {}
  for _, diagnostic in ipairs(diagnostics or {}) do
    if not M.is_task(diagnostic) then kept[#kept + 1] = diagnostic end
  end
  return kept
end

--- A `textDocument/publishDiagnostics` handler that drops the task tags and
--- hands the rest to `inner`, Neovim's own handler when none is given.
--- @param inner function|nil
--- @return function
function M.handler(inner)
  return function(err, result, ctx, config)
    if result and result.diagnostics then
      result = vim.tbl_extend("force", result, { diagnostics = M.without(result.diagnostics) })
    end
    local handle = inner or vim.lsp.handlers["textDocument/publishDiagnostics"]
    return handle(err, result, ctx, config)
  end
end

return M
