--- cacert/init.lua
--- Public API: :CaCerts and :CaVerify — the CA trust store, from the editor.
---   :CaCerts [bundle.pem]            browse a bundle's certificates (default: the system's)
---   :CaVerify chain.pem [bundle.pem] validate a leaf-first chain against it
---
--- The decisions are in pure modules (pem -> der -> x509 -> trust, with
--- report drawing them); this file reads files, asks openssl about signatures,
--- and opens windows.
local later = require("ported.core.later")
local plural = require("ported.ui.format").plural
local command = require("ported.core.command")
local openssl = require("ported.cacert.openssl")
local report = later.require("ported.cacert.report")
local source = later.require("ported.cacert.source")
local trust = later.require("ported.cacert.trust")

local M = {}

local panel = nil

local function warn(message)
  require("ported.errors").report("CA certificates", message, vim.log.levels.WARN)
end

--- One line of error, whatever shape the failure arrived in.
---
--- `source.load` and `M.load_store` both answer their second value two ways:
--- the list of blocks that did not parse when the file was read, and the
--- reason when it could not be. A caller that wants a sentence had to know
--- which it was holding, and the reads into the list were reads into a value
--- that might have been a string.
---
--- @param reason table[]|string|nil
--- @return string
local function message(reason)
  if type(reason) == "string" then return reason end
  local first = type(reason) == "table" and reason[1] or nil
  if first then return ("certificate #%s: %s"):format(first.index, first.error) end
  return "unknown error"
end

--- A store built from a bundle file, and what in it could not be read.
--- @param path string|nil  the system's bundle when nil
--- @return table|nil store
--- @return table[]|string skipped_or_error
function M.load_store(path)
  path = path or source.default()
  if not path then return nil, "no CA bundle found (set vim.g.cacert_bundle, or name one)" end
  local certs, skipped = source.load(path)
  if not certs then return nil, skipped end
  return trust.new(certs), skipped
end

--- Validate the chain in `chain_path` (leaf first) against a bundle.
--- @param chain_path string
--- @param bundle_path string|nil
--- @return table|nil verdict  { chain, store, anchor, error, now, openssl }
--- @return string|nil error
function M.check(chain_path, bundle_path)
  local chain, skipped = source.load(chain_path)
  if not chain then return nil, message(skipped) end
  if type(skipped) == "table" and #skipped > 0 then
    return nil, ("%s: %s"):format(chain_path, message(skipped))
  end
  if #chain == 0 then return nil, "no certificates in " .. chain_path end

  local store, rest = M.load_store(bundle_path)
  if not store then return nil, message(rest) end

  local now = os.time()
  local anchor, err = trust.validate(store, chain, now, openssl.verify)
  return { chain = chain, store = store, anchor = anchor, error = err, now = now, openssl = openssl.available() }
end

function M.close()
  if panel then require("ported.ui.window").close(panel.window) end
  panel = nil
end

local function open_panel(rows, name, title)
  M.close()
  panel = require("ported.ui.window").panel(rows, {
    name = name,
    title = require("ported.ui.title")(title),
    filetype = "cacert",
    cursorline = false,
    on_close = function() panel = nil end,
  })
end

local function width() return math.max(56, math.min(84, math.floor(vim.o.columns * 0.9) - 4)) end

--- :CaVerify
function M.verify(chain_path, bundle_path)
  local verdict, err = M.check(chain_path, bundle_path)
  if not verdict then return warn(err) end
  if verdict.error and verdict.error.kind == "bad_signature" and not verdict.openssl then
    warn("openssl was not found, so signatures cannot be verified (set vim.g.cacert_openssl)")
  end
  open_panel(report.verdict_rows(verdict.store, verdict.chain, verdict.anchor, verdict.error, verdict.now),
    "CaVerify", verdict.anchor and "chain trusted" or "chain not trusted")
end

--- :CaCerts
function M.list(bundle_path)
  local store, skipped = M.load_store(bundle_path)
  if not store then return warn(skipped) end
  if #skipped > 0 then
    warn(("%s could not be read (first: %s)")
      :format(plural(#skipped, "certificate"), skipped[1].error))
  end

  local now = os.time()
  local summary = report.summary(store, now)
  require("ported.ui.picker").open(report.items(store, now), {
    name = "CaCerts",
    title = require("ported.ui.title")("ca certificates", summary),
    prompt = "certificate",
    filter = true,
    empty = "no certificate matches",
    on_select = function(item)
      open_panel(report.detail_rows(store, item.cert, now, width()), "CaCert", "certificate")
    end,
  })
end

local function expand(path)
  return path and vim.fn.expand(path) or nil
end

function M.setup()
  command.register({
    {
      name = "CaCerts",
      callback = function(args) M.list(expand(args.fargs[1])) end,
      opts = { nargs = "?", complete = "file", force = true, desc = "Browse the CA certificates in a bundle" },
    },
    {
      name = "CaVerify",
      callback = function(args) M.verify(expand(args.fargs[1]), expand(args.fargs[2])) end,
      opts = { nargs = "+", complete = "file", force = true, desc = "Validate a leaf-first certificate chain against a CA bundle" },
    },
  })
end

return M
