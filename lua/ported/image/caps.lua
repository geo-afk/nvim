--- Whether the terminal behind this editor can show an image, and how.
---
--- Pure: facts in, `{ protocol, reason }` out. `protocol` is
---   "kitty"       write the commands as they are
---   "kitty-tmux"  wrap each in tmux's passthrough
---   "sixel"       DEC sixel painted over blank cells (`image/sixel.lua`);
---                 `reason` says why not kitty
---   "blocks"      no graphics: the picture drawn in text, two pixels per
---                 cell (`image/blocks.lua`); `reason` says why not kitty
---   "none"        show the details card only, and `reason` says why
---
--- The facts are gathered by `image/init.lua`:
---   ui_tty         some attached UI writes `nvim_ui_send` to a terminal (a
---                  TUI, not a GUI or a headless run)
---   termguicolors  the placeholder's colour *is* the image id, and the
---                  text pixels are 24-bit colours
---   term, term_program   the environment Neovim was started in
---   tmux           inside tmux; `tmux_term` is the outer terminal tmux
---                  reports for this client (`#{client_termname}`)
---   passthrough    tmux's `allow-passthrough` value
---   tmux_features  tmux's `#{client_termfeatures}`: without RGB, tmux
---                  turns 24-bit colours into 256 on the way out
---   wt_session     $WT_SESSION: Windows Terminal, which WSL passes on too
---   cell           the cell's size in pixels, from tmux or `g:image_cell`;
---                  sixel is pixels, so without it there is no sixel
---   ffmpeg         this editor can run ffmpeg, which "sixel" and "blocks"
---                  read with
---   override       `vim.g.image_protocol`, when set
---
--- Only terminals that draw kitty's Unicode placeholders are named: kitty,
--- Ghostty and Rio (whose sixel, through tmux, stayed blank). WezTerm
--- speaks the graphics protocol but not the placeholders, and a placement
--- that is never drawn is worse than an honest card. Terminals known to draw
--- sixel get it: Windows Terminal, foot, WezTerm, and tmux when its client
--- reports the `sixel` feature (tmux built with sixel, before a terminal
--- with it). Every other terminal with 24-bit colour gets the picture in
--- text, which needs nothing of it.
local M = {}

local KNOWN = { ghostty = true, kitty = true, rio = true }

--- The terminal a name belongs to: "xterm-ghostty" and "ghostty" are both
--- Ghostty, "xterm-kitty" is kitty. A whole word of the name: "scenario" is
--- not Rio.
local function family(name)
  if type(name) ~= "string" then return nil end
  name = name:lower()
  for known in pairs(KNOWN) do
    if name:find("%f[%w]" .. known .. "%f[%W]") then return known end
  end
  return nil
end

--- The kitty route, or nil and why not.
local function kitty(facts)
  if facts.tmux then
    if (facts.tmux_term or "") == "" then return nil, "no tmux client is attached to say what terminal it is" end
    if not family(facts.tmux_term) then
      return nil, ("tmux's terminal (%s) does not draw kitty placeholders"):format(tostring(facts.tmux_term))
    end
    if facts.passthrough ~= "on" and facts.passthrough ~= "all" then
      return nil, "tmux needs: set -g allow-passthrough on"
    end
    return "kitty-tmux"
  end
  if family(facts.term) or family(facts.term_program) then return "kitty" end
  return nil, ("this terminal (%s) does not draw kitty placeholders"):format(tostring(facts.term_program or facts.term))
end

local function has_feature(features, name)
  return type(features) == "string" and ("," .. features .. ","):find("," .. name .. ",", 1, true) ~= nil
end

--- Whether the terminal draws sixel.
local function sixel_terminal(facts)
  if facts.tmux then return has_feature(facts.tmux_features, "sixel") end
  if facts.wt_session then return true end
  local term, program = tostring(facts.term or ""):lower(), tostring(facts.term_program or ""):lower()
  return term:find("foot", 1, true) ~= nil or program == "wezterm"
end

local function known_cell(facts)
  local cell = facts.cell
  return type(cell) == "table" and (tonumber(cell.width) or 0) > 0 and (tonumber(cell.height) or 0) > 0
end

--- The picture in text, said with `why` it is not the real one.
local function text(facts, why)
  if not facts.ffmpeg then return { protocol = "none", reason = why .. "; drawing it in text needs ffmpeg" } end
  -- No client attached (a detached server) reports no features and no
  -- terminal: nothing is known to be missing.
  local features = facts.tmux and facts.tmux_features
  if type(features) == "string" and features ~= "" and not has_feature(features, "RGB") then
    local term = (facts.tmux_term or "") ~= "" and facts.tmux_term or "*"
    why = why .. ("; tmux sends 256 colours: set -as terminal-features ',%s:RGB'"):format(term)
  end
  return { protocol = "blocks", reason = why }
end

--- @param facts table|nil
--- @return { protocol: string, reason: string|nil }
function M.detect(facts)
  facts = facts or {}
  local override = facts.override
  if override == "none" then return { protocol = "none", reason = "turned off by g:image_protocol" } end
  if not facts.ui_tty then return { protocol = "none", reason = "no terminal attached (GUI or headless)" } end
  if not facts.termguicolors then return { protocol = "none", reason = "needs 'termguicolors'" } end
  if override == "kitty" or override == "kitty-tmux" then return { protocol = override } end
  if override == "blocks" then return text(facts, "chosen by g:image_protocol") end

  local protocol, why
  if override == "sixel" then
    why = "chosen by g:image_protocol"
  else
    protocol, why = kitty(facts)
    if protocol then return { protocol = protocol } end
  end
  if override == "sixel" or sixel_terminal(facts) then
    if not facts.ffmpeg then return { protocol = "none", reason = why .. "; drawing it in sixel needs ffmpeg" } end
    if known_cell(facts) then return { protocol = "sixel", reason = why } end
    return text(facts, why .. "; for sixel, say the cell's size in pixels: let g:image_cell = [w, h]")
  end
  return text(facts, why)
end

return M
