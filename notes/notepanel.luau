--!nonstrict
-- The Notes panel: the note list with the editor beside it.
--
-- It is one fixed-size attached panel, so picking a note only fills the editor
-- column in place: the surface stays open and the list keeps its place. When
-- no note is open the editor column shows a hint instead of a blank card.
--
-- It is an ordinary attached panel, so it drops from the bar widget the user
-- clicked the way every other plugin panel does, and outside clicks do not
-- dismiss it, so a stray click cannot close a note while it is being written.
-- The list is listview.luau and the editor column is editorview.luau.
--
-- Other entries (launcher.luau, notes.luau) cannot reach this script's state,
-- so they ask through the coordinator (panels.luau): `notes_open` carries the
-- requested note (`note:<name>` / `scratchpad` open that note here, `home` /
-- `list` closes the note, and an empty request starts on the list).

local editor = require("./editorview.luau")
local listView = require("./listview.luau")
local panels = require("./panels.luau")

-- The editor column keeps a comfortable writing width; the list takes the rest.
-- Both columns end up about the same size.
local EDITOR_WIDTH = 380

local openPanel = false
local current = nil -- filename the editor column holds

-- IPC contexts, typed queries and wiki links name notes too. They share the
-- same validation as rename: reject separators, control characters, a leading
-- dot (which would hide the file) and names over NAME_MAX instead of silently
-- rewriting them into a different note.
local function resolveName(raw)
  local name = noctalia.string.trim(raw or "")
  if name == "" then
    return nil, false, "empty"
  end
  local existing = listView.findNote(name)
  if existing ~= nil then
    return existing, false, nil
  end
  local draft = listView.fileNameFor(name)
  if draft == nil then
    return nil, false, "invalid"
  end
  return draft, true, nil
end

-- The editor column without a note: the surface keeps its size, so the empty
-- half says what to do instead of leaving a blank card.
local function placeholder()
  return ui.column({
    flexGrow = 1,
    gap = 8,
    paddingV = 22,
    align = "center",
    justify = "center",
  }, {
    ui.glyph({ name = "notes", size = 28, color = "on_surface_variant/0.45" }),
    ui.label({ text = noctalia.tr("pick_note"), fontSize = 12, color = "on_surface_variant" }),
  })
end

local function render()
  -- Two columns: the editor keeps a fixed writing width and the list takes
  -- the rest, so a long line in the note cannot squeeze the list.
  local editorColumn = ui.column({ width = EDITOR_WIDTH, align = "stretch" }, {
    editor.build() or placeholder(),
  })
  panel.render(ui.row({ gap = 12, align = "stretch", flexGrow = 1 }, {
    listView.build(),
    editorColumn,
  }))
end

-- The column only takes the note when the editor could actually open it; a
-- failed open leaves the previous note (and its highlight) in place.
local function openNote(file, allowDraft)
  local previous = current
  -- Set first so the editor's own render already sees the new selection (the
  -- list highlight is built from it); restore if the open is refused.
  current = file
  if editor.open(file, allowDraft) == false then
    current = previous
    return false
  end
  return true
end

-- The list deleted a note: the editor drops the text with it instead of
-- writing the buffer back, which would recreate the file.
local function dropNote(file)
  if current ~= file then
    return
  end
  current = nil
  editor.drop(file)
end

-- The editor column is gone (note deleted here or outside): refresh the list
-- and show the placeholder instead of leaving an empty editor behind.
local function noteGone(file)
  if not openPanel or current ~= file then
    return
  end
  current = nil
  listView.reloaded()
  render()
end

-- Closes the note column: the editor saves and clears, the list stays.
local function showList()
  current = nil
  editor.closeNote()
end

-- `note:<name>` and `scratchpad` open a note, `home`/`list` closes the note,
-- and an empty request leaves the list and hint. Returns true when a note is
-- open in the editor column.
local function applyContext(context)
  local target = noctalia.string.trim(context or "")
  if target == "" then
    if current ~= nil and listView.findNote(current) ~= nil then
      openNote(current, false)
      return current ~= nil
    end
    -- Nothing to show: leave the list and the hint.
    showList()
    return false
  end
  if target == "home" or target == "list" then
    showList()
    return false
  end
  if target == "scratchpad" then
    openNote(listView.scratchName(), true)
    return current ~= nil
  end
  local noteName = target:match("^note:(.+)$")
  if noteName ~= nil then
    local file, draft, err = resolveName(noteName)
    if err == "invalid" then
      noctalia.notifyError(noctalia.tr("title"), noctalia.tr("invalid_name"))
      return current ~= nil
    end
    if file == nil then
      showList()
      return false
    end
    openNote(file, draft)
    return current ~= nil
  end
  -- A bare context opens an existing note and otherwise falls back to the list.
  local existing = listView.findNote(target)
  if existing ~= nil then
    openNote(existing, false)
  else
    showList()
  end
  return current ~= nil
end

listView.init({
  render = render,
  openNote = function(file, allowDraft)
    -- A row picked here switches the note in place; the surface stays open.
    -- The scratchpad row (and Enter on it) may open a file that does not exist
    -- yet: the editor creates it on the first edit.
    openNote(file, allowDraft == true)
  end,
  newNote = function()
    -- Created on the first edit, not on the click.
    openNote(listView.uniqueName(), true)
  end,
  -- A query that matched nothing: the same naming rules applyContext uses.
  openDraft = function(name)
    local file, draft, err = resolveName(name)
    if err == "invalid" then
      noctalia.notifyError(noctalia.tr("title"), noctalia.tr("invalid_name"))
      return
    end
    if file ~= nil then
      openNote(file, draft)
    end
  end,
  dropNote = dropNote,
  -- Highlights the row of the note this column holds.
  currentNote = function()
    return current
  end,
})

editor.init({
  render = render,
  scratchName = listView.scratchName,
  renamed = function(file)
    current = file
    -- The row and its pin follow the new name right away instead of waiting
    -- for the once-a-second directory poll.
    listView.reloaded()
  end,
  -- The editor header's back arrow: save the note and return to the hint.
  closeNote = showList,
  -- The editor deleted its note (header trash or an outside delete): the
  -- column is already reset, so just refresh the list and show the hint.
  gone = noteGone,
  -- A [[wiki link]] chip: open the note, or start a draft under that name.
  openLink = function(target)
    local file, draft, err = resolveName(target)
    if err == "invalid" then
      noctalia.notifyError(noctalia.tr("title"), noctalia.tr("invalid_name"))
      return
    end
    if file ~= nil then
      openNote(file, draft)
    end
  end,
  backlinks = function(file)
    return listView.backlinksTo(file)
  end,
})

function onOpen(context)
  openPanel = true
  panels.live()
  panel.setWantsSecondTicks(true)
  local requested = noctalia.string.trim(context or "")
  -- `togglePanel` takes no context, so a request from another entry waits in
  -- `notes_open`; consume it here, once. An explicit context wins over a
  -- leftover request, which must still be cleared so a later plain open cannot
  -- replay it.
  local pending = noctalia.state.get(panels.OPEN_KEY)
  noctalia.state.set(panels.OPEN_KEY, "")
  if requested == "" and type(pending) == "string" then
    requested = noctalia.string.trim(pending)
  end
  -- Opened from the widget, the launcher or `noctalia msg`: show what was asked
  -- for, or start on the list. The search field takes the caret when no note
  -- is requested; a requested note puts it in the editor body.
  local wantsSearch = requested == "" or requested == "home" or requested == "list"
  listView.configure({ focusSearch = wantsSearch })
  editor.configure()
  applyContext(requested)
  render()
end

function onClose()
  openPanel = false
  panels.closed()
  -- The note is saved and forgotten, so the next open starts on the list.
  listView.suspend()
  editor.suspend()
  current = nil
  panel.setWantsSecondTicks(false)
end

function update()
  listView.tick()
  editor.tick()
end

-- Declared in the manifest as a captured chord: a new note from the keyboard,
-- in place, while a note is open.
function onKey(chord, pressed)
  if pressed ~= true and pressed ~= "true" then
    return
  end
  if chord == "ctrl+n" then
    openNote(listView.uniqueName(), true)
  elseif chord == "ctrl+f" then
    listView.focusFilter()
  end
end

-- A note written by another entry (the launcher's quick capture) is folded
-- into the open editor without re-reading the list.
noctalia.state.watch(panels.BUMP_KEY, function(_value)
  if not openPanel then
    return
  end
  listView.reloaded()
  editor.externalChange()
  render()
end)

-- Notes requested by another entry while this surface is already open. The
-- slot is consumed before applying, so closing the panel and reopening it from
-- the widget starts on the list instead of replaying the last request.
noctalia.state.watch(panels.OPEN_KEY, function(_value)
  if not openPanel then
    return
  end
  local request = noctalia.string.trim(noctalia.state.get(panels.OPEN_KEY) or "")
  if request == "" then
    return
  end
  noctalia.state.set(panels.OPEN_KEY, "")
  applyContext(request)
  if request == "home" or request == "list" then
    listView.focusFilter()
  end
end)
