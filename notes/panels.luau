--!nonstrict
-- Entry points that open the Notes panel.
--
-- The plugin has one panel entry (`panel`): the note list with the editor
-- beside it. Opening a note only changes the editor column in place, so the
-- surface never closes or reopens while you switch notes.
--
-- The bar widget, the launcher and the panel run in separate Lua states, so
-- everything travels through the plugin's shared state:
--   notes_open   context the next open applies (`note:<name>`, `scratchpad`,
--                `home`/`list`, empty for "start on the list")
--   notes_live   the entry the host currently has on screen, "" when closed
--   notes_bump   bumped when a note file changed outside the panel

local M = {}

-- Entry id (the IPC contract: noctalia/notes:panel).
M.PANEL_ID = "noctalia/notes:panel"

M.OPEN_KEY = "notes_open"
M.LIVE_KEY = "notes_live"
M.BUMP_KEY = "notes_bump"

local function stored(key)
  return noctalia.state.get(key)
end

-- The entry the host has on screen, "" when the panel is closed.
function M.liveId()
  local value = stored(M.LIVE_KEY)
  return type(value) == "string" and value or ""
end

function M.isLive()
  return M.liveId() ~= ""
end

-- Signals entries that a note file changed outside the panel (the launcher).
function M.bump()
  local bump = stored(M.BUMP_KEY)
  noctalia.state.set(M.BUMP_KEY, (type(bump) == "number" and bump or 0) + 1)
end

-- Opens the panel with `context`, or leaves a request for the open panel to
-- pick up through `notes_open`.
function M.open(context)
  if context ~= nil then
    noctalia.state.set(M.OPEN_KEY, context)
  end
  if M.isLive() then
    return
  end
  noctalia.togglePanel(M.PANEL_ID)
end

-- The bar widget's click: close what is open, or open the panel.
function M.toggle()
  if M.isLive() then
    noctalia.togglePanel(M.PANEL_ID)
    return
  end
  M.open(nil)
end

-- Closes the panel on screen (the panel's close button).
function M.close()
  if M.isLive() then
    noctalia.togglePanel(M.PANEL_ID)
  end
end

-- The panel was opened: it now owns the shared state.
function M.live()
  noctalia.state.set(M.LIVE_KEY, M.PANEL_ID)
end

-- The panel closed.
function M.closed()
  if M.liveId() == M.PANEL_ID then
    noctalia.state.set(M.LIVE_KEY, "")
  end
end

return M
