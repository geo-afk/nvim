--- A server's edit that asks to be confirmed is shown before it is applied.
---
--- `workspace/applyEdit` may mark its changes `needsConfirmation` — VS Code
--- shows them in a refactor preview first. Neovim (0.12) asks a bare "Apply
--- all changes? Yes/No" with the change's name and nothing of what it
--- changes, and prints the edit's label after it. Spring Boot Tools asks
--- "preview changes before applying, or apply right away?" before a
--- project-wide fix, and its Preview was that question again, followed by
--- "Workspace edit org.openrewrite.rewrite".
---
--- Here an edit that asks is a diff of every file it changes, in a window
--- titled with what it does: `a` applies it, `q` or closing the window
--- discards it, and the server is told which. An edit that does not ask is
--- applied as before, without the label: the name of a recipe is nobody's
--- business. The handler waits for the answer on the coroutine Neovim runs
--- a server's request on, so nothing else waits with it.
---
--- `needs_confirmation` and `preview_lines` read the edit; `handler` is the
--- boundary.
local M = {}

local window = require("ported.ui.window")
local buffers = require("ported.utils.buffers")
local geometry = require("ported.ui.geometry")

M.DISCARDED = "Discarded in the preview"

--- Whether `edit` asks to be confirmed, and what it calls the change that
--- does.
--- @param edit table  a WorkspaceEdit
--- @return boolean
--- @return string|nil label
function M.needs_confirmation(edit)
  for _, annotation in pairs(edit and edit.changeAnnotations or {}) do
    if type(annotation) == "table" and annotation.needsConfirmation == true then
      return true, annotation.label
    end
  end
  return false
end

--- The edit's changes as { uri, edits } per document, and its file
--- operations as sentences.
local function changes_of(edit)
  local documents, operations = {}, {}
  for _, change in ipairs(edit.documentChanges or {}) do
    if change.kind == "create" then
      operations[#operations + 1] = "Create " .. vim.uri.to_fname(change.uri)
    elseif change.kind == "rename" then
      operations[#operations + 1] = ("Rename %s to %s"):format(vim.uri.to_fname(change.oldUri), vim.uri.to_fname(change.newUri))
    elseif change.kind == "delete" then
      operations[#operations + 1] = "Delete " .. vim.uri.to_fname(change.uri)
    elseif change.textDocument then
      documents[#documents + 1] = { uri = change.textDocument.uri, edits = change.edits or {} }
    end
  end
  for uri, text_edits in pairs(edit.changes or {}) do
    documents[#documents + 1] = { uri = uri, edits = text_edits }
  end
  return documents, operations
end

--- A document's lines as they are now: its buffer's when it is loaded,
--- the disk's otherwise.
local function current_lines(path)
  return buffers.lines(path) or {}
end

--- `lines` with `text_edits` applied, worked out in a scratch buffer. Their
--- annotations are left behind: Neovim refuses an annotated edit without
--- the annotations, and asks about one that needs confirming.
--- `project_action` works out each file it changes this way too.
--- @param lines string[]
--- @param text_edits table[]
--- @param encoding string
--- @return string[]
function M.applied(lines, text_edits, encoding)
  local plain = {}
  for index, text_edit in ipairs(text_edits) do
    plain[index] = { range = text_edit.range, newText = text_edit.newText }
  end
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, lines)
  pcall(vim.lsp.util.apply_text_edits, plain, scratch, encoding)
  local out = vim.api.nvim_buf_get_lines(scratch, 0, -1, false)
  vim.api.nvim_buf_delete(scratch, { force = true })
  return out
end

--- What `edit` would do, as lines of a unified diff per file, its file
--- operations first.
--- @param edit table  a WorkspaceEdit
--- @param encoding string  the client's offset encoding
--- @return string[]
function M.preview_lines(edit, encoding)
  local documents, operations = changes_of(edit)
  local out = vim.list_extend({}, operations)
  if #operations > 0 and #documents > 0 then out[#out + 1] = "" end
  for _, document in ipairs(documents) do
    local path = vim.uri.to_fname(document.uri)
    local before = current_lines(path)
    local after = M.applied(before, document.edits, encoding)
    local name = vim.fn.fnamemodify(path, ":~:.")
    local diff = vim.text.diff(table.concat(before, "\n") .. "\n", table.concat(after, "\n") .. "\n", { ctxlen = 3 }) --[[@as string]]
    out[#out + 1] = "--- " .. name
    out[#out + 1] = "+++ " .. name
    local text = (diff or ""):gsub("\n$", "")
    vim.list_extend(out, vim.split(text, "\n", { plain = true }))
  end
  return out
end

--- Show `lines` titled `title`; `decide(apply)` once, with what was chosen.
local function show(lines, title, decide)
  local buffer = window.scratch(nil, "diff")
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  vim.bo[buffer].modifiable = false
  local widest = 0
  for _, line in ipairs(lines) do widest = math.max(widest, vim.fn.strdisplaywidth(line)) end
  local width = math.min(vim.o.columns - 6, math.max(60, widest + 2))
  local height = math.min(vim.o.lines - 6, math.max(3, #lines))
  local rect = geometry.rect((vim.o.columns - width) / 2, (vim.o.lines - height) / 2 - 1, width, height)
  local win = window.float(buffer, rect, { title = title, footer = " a apply · q discard " })

  local decided = false
  local function finish(apply)
    if decided then return end
    decided = true
    window.close(win)
    decide(apply)
  end
  for _, key in ipairs({ "a", "<CR>" }) do
    vim.keymap.set("n", key, function() finish(true) end, { buffer = buffer, nowait = true, desc = "Apply the edit" })
  end
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, function() finish(false) end, { buffer = buffer, nowait = true, desc = "Discard the edit" })
  end
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function() vim.schedule(function() finish(false) end) end,
  })
end

--- Wait for `start(done)` to call `done(value)`, and return the value: on a
--- coroutine by yielding it, elsewhere by waiting.
local function await(start)
  local co = coroutine.running()
  local finished, value = false, nil
  start(function(result)
    if finished then return end
    finished, value = true, result
    if co and coroutine.status(co) == "suspended" then
      local ok, err = coroutine.resume(co)
      if not ok then vim.notify(tostring(err), vim.log.levels.ERROR) end
    end
  end)
  if not finished then
    if co then
      coroutine.yield()
    else
      vim.wait(10 * 60 * 1000, function() return finished end, 20)
    end
  end
  return value
end

--- Clients whose next edit to confirm is discarded without being shown.
--- @type table<integer, boolean>
local declined = {}

--- Discard the next edit `client_id` asks to have confirmed, unseen: the
--- question it was about was closed unanswered (`spring_tools.preview_question`).
--- @param client_id integer
function M.decline_next(client_id)
  declined[client_id] = true
end

--- `edit` with nothing left to confirm: Neovim's own `apply_text_edits` asks
--- a bare "Apply all changes? Yes/No" of an annotation that needs it, and
--- the preview has asked already.
local function confirmed(edit)
  local copy = vim.deepcopy(edit)
  for _, annotation in pairs(copy.changeAnnotations or {}) do
    if type(annotation) == "table" then annotation.needsConfirmation = false end
  end
  return copy
end

--- `workspace/applyEdit`, with an edit that asks to be confirmed shown first.
--- @param params table  ApplyWorkspaceEditParams
--- @param ctx table
--- @return table  ApplyWorkspaceEditResult
function M.handler(_, params, ctx)
  local client = assert(vim.lsp.get_client_by_id(ctx.client_id))
  local edit = params and params.edit or {}
  local asks, label = M.needs_confirmation(edit)
  if asks and declined[ctx.client_id] then
    declined[ctx.client_id] = nil
    return { applied = false, failureReason = M.DISCARDED }
  end
  if asks then
    local lines = M.preview_lines(edit, client.offset_encoding)
    local apply = await(function(done) show(lines, label or params.label or "Changes", done) end)
    if not apply then return { applied = false, failureReason = M.DISCARDED } end
    edit = confirmed(edit)
  end
  local ok, err = pcall(vim.lsp.util.apply_workspace_edit, edit, client.offset_encoding)
  if not ok then return { applied = false, failureReason = tostring(err) } end
  return { applied = true }
end

--- Handle every server's `workspace/applyEdit` here.
function M.setup()
  vim.lsp.handlers["workspace/applyEdit"] = M.handler
end

return M
