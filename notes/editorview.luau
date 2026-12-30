--!nonstrict
-- The note editor column of the notes panel.
--
-- The list (see listview.luau) and this editor live in the same panel, side
-- by side, so picking a note never hides the list. Switching notes saves the
-- one being left first, so nothing typed is lost on the way to another note.
--
-- Edits autosave after a short idle pause, when switching notes, and on close.
-- Outside changes are merged in (see merge.luau); when both sides changed the
-- same text the local buffer is copied under .conflicts/ before the disk text
-- takes over, so nothing typed here is lost.

local AUTOSAVE_IDLE_TICKS = 2

local dirs = require("./dirs.luau")
local links = require("./links.luau")
local merge = require("./merge.luau")
local panels = require("./panels.luau")
local pinStore = require("./pins.luau")
local trash = require("./trash.luau")

local M = {}

local env = nil -- { render, scratchName, renamed, closeNote, gone }

local notesDir = ""
local suffixes = { ".md" } -- "." .. each configured extension, resolved in configure()
local defaultSuffix = ".md"
local cornerRadiusScale = 1.0

local current = nil -- filename the editor holds, nil when empty
local fileExisted = false -- the current note has a file on disk (not an unsaved draft)
local buffer = ""
local loadedContent = "" -- text the buffer was last read from or written to
local editorRev = 0
local dirty = false
local idleTicks = 0
local pendingDelete = nil -- filename awaiting the second (confirm) click
local conflictNote = nil
local conflictRemote = nil
local conflictCopyState = nil
local readErrorPath = nil -- path whose read error was already reported
local writeErrorPath = nil -- path whose write error was already reported
local watchedSignature = "" -- note directory signature when it was last checked
local fallbackReads = 0 -- ticks since the open note was last read as a safety net
local linksExpanded = false -- show all wiki-link chips instead of the first few

local function tr(key)
  return noctalia.tr(key)
end

-- The configured suffix `file` ends with, or nil when it matches none.
local function matchSuffix(file)
  return dirs.matchSuffix(file, suffixes)
end

local function displayName(file)
  return dirs.displayName(file, suffixes)
end

local function clipLabel(text, maxBytes)
  if #text <= maxBytes then
    return text
  end
  local cut = maxBytes
  while cut > 0 do
    local byte = text:byte(cut + 1)
    if byte == nil or byte < 0x80 or byte >= 0xC0 then
      break
    end
    cut -= 1
  end
  return text:sub(1, cut) .. "\u{2026}"
end

local function notePath(file)
  return notesDir .. "/" .. file
end

-- The watch setting only controls polling. Saves always merge with the disk
-- version, and the launcher's "notes_bump" signal is handled either way.
local function watchEnabled()
  return noctalia.getConfig("watch") ~= false
end

-- Cheap fingerprint of the note directory: name, mtime and size of every note.
-- The signature has second granularity, so an in-place rewrite of the same size
-- within the same second is only visible by reading the open note.
-- Shared with the list: both poll the same folder on the same tick, and
-- dirs.signature hands back the fingerprint the other one just computed.
local function dirSignature()
  return dirs.signature(notesDir, suffixes)
end

-- Reads a note, treating a missing file as empty. A nil result means an entry
-- exists but could not be read right now (sync tools, permissions, a directory
-- or a rewrite in progress); callers must skip instead of assuming the note was
-- emptied.
local function readNote(path)
  local info = noctalia.fileInfo(path)
  if info ~= nil and info.isDir then
    return nil, tr("invalid_name")
  end
  local contents, err = noctalia.readFile(path)
  if contents ~= nil then
    return contents, nil
  end
  if info == nil and not noctalia.fileExists(path) then
    return "", nil
  end
  return nil, err
end

-- Writes the editor text to a copy under .conflicts/ so nothing is lost when the
-- note changed on disk in a way that cannot be merged. Returns the copy path.
local function conflictCopy(file, contents)
  local dir = notesDir .. "/.conflicts"
  if not noctalia.mkdirAll(dir) then
    return nil
  end
  local base = displayName(file)
  local suffix = matchSuffix(file) or defaultSuffix
  local stamp = noctalia.formatTime("%Y-%m-%d %H.%M.%S")
  local function nameFor(counter)
    local extra = counter > 1 and (" " .. tostring(counter)) or ""
    local tail = " (" .. stamp .. extra .. ")" .. suffix
    local limit = dirs.MAX_FILENAME_BYTES - #tail
    return dirs.clipBytes(base, math.max(0, limit)) .. tail
  end
  local counter = 1
  local name = nameFor(counter)
  local path = dir .. "/" .. name
  while dirs.exists(path) do
    counter += 1
    name = nameFor(counter)
    path = dir .. "/" .. name
  end
  local ok = dirs.writeFileAtomic(path, contents)
  return ok and path or nil
end

-- Copies the current editor text to .conflicts/ and tells the user. The copy is
-- refreshed on every conflicting save, so text typed after the first report is
-- not lost; only the notification is deduplicated per (note, remote text).
-- Returns the copy path when the text is safe on disk.
local function reportConflict(remote)
  local same = conflictNote == current and conflictRemote == remote
  local path = conflictCopy(current, buffer)
  if path == nil then
    conflictNote = current
    conflictRemote = remote
    if not same or conflictCopyState ~= "failed" then
      conflictCopyState = "failed"
      noctalia.notifyError(tr("title"), tr("conflict_copy_failed"))
    end
    return nil
  end
  if not same or conflictCopyState ~= "saved" then
    noctalia.notifyError(tr("title"), tr("conflict"))
    noctalia.notify(tr("title"), tr("conflict_saved"))
  end
  conflictNote = current
  conflictRemote = remote
  conflictCopyState = "saved"
  return path
end

-- Resolves a conflict once the copy exists: the disk text takes over the
-- editor, and the unsaved local text stays in .conflicts/. When the copy cannot
-- be written the buffer is kept and the next save retries.
local function settleConflict(remote)
  if reportConflict(remote) == nil then
    return false
  end
  buffer = remote
  loadedContent = remote
  fileExisted = dirs.isFile(notePath(current))
  dirty = false
  idleTicks = 0
  editorRev += 1
  conflictNote = nil
  conflictRemote = nil
  conflictCopyState = nil
  return true
end

-- Defined after resetEditor; flush calls the delete handler, so these need
-- forward declarations.
local resetEditor
local handleExternalDelete

-- Saves the editor. If the file changed on disk since it was last read or
-- written, a 3-way merge decides first: compatible appends are folded into the
-- buffer; an incompatible change saves the local text under .conflicts/ and
-- only then loads the disk version. A file deleted outside is never recreated:
-- the unsaved text is copied to .conflicts/ and the editor closes. Returns true
-- when the buffer is safe to discard (saved or copied), false when navigation
-- must keep it.
local function flush()
  if not dirty or current == nil then
    return true
  end
  local path = notePath(current)
  if fileExisted and not dirs.isFile(path) then
    return handleExternalDelete()
  end
  local remote, readErr = readNote(path)
  if remote == nil then
    -- Do not write over a file we cannot read: keep the buffer and retry on the
    -- next autosave instead of reporting a bogus save.
    if readErrorPath ~= path then
      readErrorPath = path
      noctalia.notifyError(tr("title"), readErr or tr("save_failed"))
    end
    return false
  end
  readErrorPath = nil
  if remote ~= loadedContent then
    local r = merge.resolve(loadedContent, buffer, remote)
    if r.status == "conflict" then
      return settleConflict(remote)
    end
    if r.content ~= buffer then
      buffer = r.content
      editorRev += 1
    end
  end
  local ok, err = dirs.writeFileAtomic(path, buffer)
  if not ok then
    -- Retried on the next autosave tick; one notification per failing path,
    -- not one every two seconds while the disk stays full.
    if writeErrorPath ~= path then
      writeErrorPath = path
      noctalia.notifyError(tr("title"), err or tr("save_failed"))
    end
    return false
  end
  writeErrorPath = nil
  loadedContent = buffer
  fileExisted = true
  dirty = false
  conflictNote = nil
  conflictRemote = nil
  conflictCopyState = nil
  return true
end

-- A save that failed (read-only notes folder, full disk) must not silently
-- discard the buffer when the panel closes. Keep a copy in .conflicts/ and say
-- so; true means the text is safe on disk.
local function preserveUnsaved()
  if current == nil or not dirty or buffer == loadedContent then
    return true
  end
  local path = conflictCopy(current, buffer)
  if path == nil then
    if conflictCopyState ~= "failed" then
      conflictCopyState = "failed"
      noctalia.notifyError(tr("title"), tr("conflict_copy_failed"))
    end
    return false
  end
  noctalia.notify(tr("title"), tr("conflict_saved"))
  conflictCopyState = "saved"
  dirty = false
  return true
end

-- Drops the editor state without writing anything back.
resetEditor = function()
  current = nil
  fileExisted = false
  buffer = ""
  loadedContent = ""
  dirty = false
  idleTicks = 0
  pendingDelete = nil
  conflictNote = nil
  conflictRemote = nil
  conflictCopyState = nil
  readErrorPath = nil
  writeErrorPath = nil
  linksExpanded = false
end

-- The open note disappeared (deleted or renamed outside, or its path was
-- replaced by a directory). Preserve any unsaved text in .conflicts/ first,
-- then close the editor instead of leaving a blank note or recreating the file.
-- Returns true when the text is safe and the editor was closed; false when the
-- copy failed and the buffer must stay for a retry.
handleExternalDelete = function()
  if current == nil then
    return true
  end
  if buffer ~= loadedContent then
    if conflictCopy(current, buffer) == nil then
      if conflictCopyState ~= "failed" then
        conflictCopyState = "failed"
        noctalia.notifyError(tr("title"), tr("conflict_copy_failed"))
      end
      return false
    end
    noctalia.notify(tr("title"), tr("conflict_saved"))
  end
  noctalia.notify(tr("title"), tr("note_deleted"))
  local gone = current
  resetEditor()
  if env.gone ~= nil then
    env.gone(gone)
  else
    env.render()
  end
  return true
end

-- Loads `file` into the editor. `allowDraft` lets a name without a file open
-- as an empty note that the first save creates.
local function openNote(file, allowDraft)
  if not flush() then
    return false
  end
  local path = notePath(file)
  local info = noctalia.fileInfo(path)
  if info ~= nil and info.isDir then
    noctalia.notifyError(tr("title"), tr("invalid_name"))
    return false
  end
  local exists = info ~= nil
  if not allowDraft and not exists then
    return false
  end
  local contents, err = readNote(path)
  if contents == nil then
    noctalia.notifyError(tr("title"), err or tr("save_failed"))
    return false
  end
  current = file
  fileExisted = exists
  buffer = contents
  loadedContent = contents
  dirty = false
  idleTicks = 0
  pendingDelete = nil
  conflictNote = nil
  conflictRemote = nil
  conflictCopyState = nil
  readErrorPath = nil
  writeErrorPath = nil
  linksExpanded = false
  editorRev += 1
  env.render()
  return true
end

-- Forgets a note that was deleted: its text is gone with the file, so the
-- buffer must not be written back.
local function dropNote(file)
  if current ~= file then
    return
  end
  resetEditor()
  env.render()
end

local function editorDelete(file)
  pendingDelete = nil
  local pinned = pinStore.load(notesDir)[file] == true
  local ok, err = trash.delete(notesDir, file, pinned)
  if not ok then
    noctalia.notifyError(tr("title"), err or tr("save_failed"))
    env.render()
    return
  end
  pinStore.remove(notesDir, file)
  dropNote(file)
  if env.gone ~= nil then
    env.gone(file)
  end
end

-- Words, not a check and a cross: deleting a note is the one action here that
-- cannot be undone, so the button says what it does and looks destructive.
-- Cancel keeps the slot the trash had, so the click that opened the question
-- cannot land on the answer.
local function deleteControls(file)
  return {
    ui.button({
      key = "note-delete-confirm",
      text = tr("delete"),
      variant = "destructive",
      controlSize = "sm",
      onClick = function()
        editorDelete(file)
      end,
    }),
    ui.button({
      key = "note-delete-cancel",
      text = tr("cancel"),
      variant = "ghost",
      controlSize = "sm",
      onClick = function()
        pendingDelete = nil
        env.render()
      end,
    }),
  }
end

local function editorStatusLine()
  local words = select(2, buffer:gsub("%S+", ""))
  local chars = utf8.len(buffer) or #buffer
  local status = dirty and tr("editing") or tr("saved")
  return status .. " · " .. noctalia.tr("counts", { words = words, chars = chars })
end

-- The panel's close button. With a note open this column is the right edge of
-- the panel, so the close belongs here, in the corner, and the list column
-- drops its own while the note column is up.
local function closeControl()
  if noctalia.getSetting("shell.show_close_buttons") == false then
    return nil
  end
  return ui.button({
    key = "note-close",
    glyph = "close",
    variant = "ghost",
    controlSize = "sm",
    tooltip = tr("close_panel"),
    onClick = function()
      panels.close()
    end,
  })
end

local function editorHeader()
  local children = {}
  if pendingDelete == current then
    -- The question takes the title line, so the answer is a word rather than a
    -- check and a cross that look like every other icon in the row.
    table.insert(children, ui.label({
      text = tr("confirm_delete"),
      fontSize = 13,
      color = "on_surface",
      maxLines = 1,
      flexGrow = 1,
    }))
    for _, node in ipairs(deleteControls(current)) do
      table.insert(children, node)
    end
  else
    -- Back to the list: the note closes and the column shows its hint again.
    table.insert(children, ui.button({
      key = "note-back",
      glyph = "chevron-left",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("back_to_list"),
      onClick = function()
        -- Through the panel, so its `current` clears with the editor.
        env.closeNote()
      end,
    }))
    -- Frameless: the title reads like a document heading and is still the
    -- rename field (click it and type).
    table.insert(children, ui.input({
      key = "rename-" .. current,
      value = displayName(current),
      fontSize = 15,
      height = 26,
      frameVisible = false,
      onSubmit = function(value)
        M.onRename(value)
      end,
      -- The scratchpad's identity is its name; renaming it would just respawn it.
      enabled = current ~= env.scratchName(),
      flexGrow = 1,
    }))
    -- Closures, not string callbacks: the latter resolve in the entry script's
    -- globals, which do not know this module.
    table.insert(children, ui.button({
      key = "note-delete",
      glyph = "trash",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("delete_note"),
      onClick = function()
        M.onEditorDelete()
      end,
    }))
  end
  local close = closeControl()
  if close ~= nil then
    table.insert(children, close)
  end
  return ui.row({ gap = 4, align = "center" }, children)
end

-- Outgoing [[links]] in the live buffer and notes that link here, as compact
-- chips under the text. The rows only exist when there is a link to show.
local MAX_LINK_CHIPS = 3

local function editorLinks()
  local rows = {}
  local selfKey = current ~= nil and string.lower(displayName(current)) or ""
  local seen = {}
  local outgoing = {}
  for _, target in ipairs(links.targets(buffer)) do
    local key = string.lower((matchSuffix(target) ~= nil and displayName(target)) or target)
    if key ~= "" and key ~= selfKey and not seen[key] then
      seen[key] = true
      table.insert(outgoing, target)
    end
  end
  local backlinks = current ~= nil and env.backlinks ~= nil and env.backlinks(current) or {}

  local function addRow(glyphName, items, prefix, rowKey)
    if #items == 0 then
      return
    end
    local visible = #items
    if not linksExpanded and visible > MAX_LINK_CHIPS then
      visible = MAX_LINK_CHIPS
    end
    local chunk = 0
    for first = 1, visible, MAX_LINK_CHIPS do
      chunk += 1
      local last = math.min(first + MAX_LINK_CHIPS - 1, visible)
      local children = {
        ui.glyph({ name = glyphName, size = 11, color = "on_surface_variant/0.8" }),
      }
      for i = first, last do
        local item = items[i]
        table.insert(children, ui.button({
          key = prefix .. tostring(i),
          text = clipLabel(item.label, 18),
          variant = "ghost",
          controlSize = "sm",
          fontSize = 10.5,
          tooltip = tr("open_link"),
          onClick = function()
            if env.openLink ~= nil then
              env.openLink(item.target)
            end
          end,
        }))
      end
      if last == visible and visible < #items then
        table.insert(children, ui.button({
          key = prefix .. "more",
          text = "+" .. tostring(#items - visible),
          variant = "ghost",
          controlSize = "sm",
          fontSize = 10.5,
          tooltip = tr("show_more_links"),
          onClick = function()
            linksExpanded = true
            env.render()
          end,
        }))
      end
      local key = chunk == 1 and rowKey or (rowKey .. "-" .. tostring(chunk))
      table.insert(rows, ui.row({ key = key, gap = 4, align = "center" }, children))
    end
  end

  local outItems = {}
  for _, target in ipairs(outgoing) do
    table.insert(outItems, { label = target, target = target })
  end
  local backItems = {}
  for _, item in ipairs(backlinks) do
    table.insert(backItems, { label = item.label, target = item.file })
  end
  addRow("link", outItems, "link-out-", "editor-links")
  addRow("arrow-back-up", backItems, "link-back-", "editor-backlinks")
  if #rows == 0 then
    return nil
  end
  return ui.column({ gap = 2, align = "stretch" }, rows)
end

local function editorView()
  local rows = {
    editorHeader(),
    -- The writing surface: one soft card, no second frame around the text.
    ui.column({
      key = "editor-body",
      flexGrow = 1,
      align = "stretch",
      fill = "on_surface/0.09",
      radius = 10 * cornerRadiusScale,
      padding = 10,
    }, {
      ui.input({
        -- The rev reseeds the (uncontrolled) editor when the file changed under us.
        key = "editor-" .. current .. "-" .. editorRev,
        value = buffer,
        multiline = true,
        focus = true,
        flexGrow = 1,
        fontSize = 13,
        frameVisible = false,
        placeholder = tr("editor_placeholder"),
        onChange = function(value)
          M.onEdited(value)
        end,
        onSubmit = function(value)
          M.onFlushNow(value)
        end,
      }),
    }),
  }
  local linkColumn = editorLinks()
  if linkColumn ~= nil then
    table.insert(rows, linkColumn)
  end
  table.insert(rows, ui.row({ gap = 6, align = "center", paddingH = 2 }, {
    ui.box({
      key = "save-dot",
      width = 6,
      height = 6,
      radius = 3,
      fill = dirty and "tertiary" or "primary",
    }),
    ui.label({
      text = editorStatusLine(),
      fontSize = 10.5,
      color = "on_surface_variant",
      flexGrow = 1,
    }),
  }))
  return rows
end

function M.configure()
  notesDir = dirs.resolveNotesDir()
  cornerRadiusScale = noctalia.getSetting("shell.corner_radius_scale") or 1.0
  -- The list already warned about a bad extension setting; just fall back here.
  suffixes = dirs.extensions()
  defaultSuffix = suffixes[1]
  local ok, err = noctalia.mkdirAll(notesDir)
  if not ok then
    noctalia.notifyError(tr("title"), err or "")
  end
  if dirty then
    preserveUnsaved()
  end
  resetEditor()
  dirs.invalidateSignature()
  watchedSignature = dirSignature()
end

function M.init(callbacks)
  env = callbacks
end

-- Opens `file`; used by the list, which already decided it exists. Returns
-- false when the note could not be opened (the old note stays in the editor).
function M.open(file, draft)
  if current == file then
    env.render()
    return true
  end
  return openNote(file, draft or false)
end

function M.drop(file)
  dropNote(file)
end

-- The editor column, or nil while no note is open (the list then has the room).
function M.build()
  if current == nil then
    return nil
  end
  local rows = {}
  for _, node in ipairs(editorView()) do
    table.insert(rows, node)
  end
  return ui.column({ flexGrow = 1, gap = 8, align = "stretch" }, rows)
end

-- The panel is closing: save first, or keep the text in .conflicts/ when the
-- disk refuses the save so closing never loses it.
function M.suspend()
  if not flush() and dirty then
    preserveUnsaved()
  end
end

function M.closeNote()
  if not flush() then
    return
  end
  resetEditor()
  env.render()
end

function M.onEdited(value)
  buffer = value
  idleTicks = 0
  dirty = true
  -- Re-render on every edit: the status line carries the live word/char count.
  env.render()
end

function M.onFlushNow(value)
  buffer = value
  dirty = true
  flush()
  env.render()
end

-- A rename field turns typed text into a note file name. Reject names that
-- would leave the notes directory, hide the note from the list, carry control
-- characters or exceed NAME_MAX instead of silently rewriting them: stripping
-- the slash turned "a/b" into a different name, and a leading dot created a
-- file the list never shows again.
local function renameTarget(value, file)
  return dirs.fileNameFor(value, suffixes, matchSuffix(file) or defaultSuffix)
end

function M.onRename(value)
  if current == nil then
    return
  end
  local name = noctalia.string.trim(value or "")
  if name == "" or name == displayName(current) then
    env.render()
    return
  end
  local target = renameTarget(name, current)
  if target == nil then
    noctalia.notifyError(tr("title"), tr("invalid_name"))
    env.render()
    return
  end
  if target == current then
    env.render()
    return
  end
  if dirs.exists(notePath(target)) then
    noctalia.notifyError(tr("title"), tr("rename_exists"))
    env.render()
    return
  end
  if not flush() then
    env.render()
    return
  end
  if current == nil then
    -- The file disappeared outside while flushing; the delete handler already
    -- copied any unsaved text and cleared the editor.
    env.render()
    return
  end
  -- The flush may have created a draft file or encountered an outside change;
  -- check the destination again before the atomic rename can replace it.
  if dirs.exists(notePath(target)) then
    noctalia.notifyError(tr("title"), tr("rename_exists"))
    env.render()
    return
  end
  -- An unsaved draft (no file yet) is renamed in place; the first save creates it.
  local existed = dirs.isFile(notePath(current))
  if existed then
    local ok, err = noctalia.renameFile(notePath(current), notePath(target))
    if not ok then
      noctalia.notifyError(tr("title"), err or "")
      env.render()
      return
    end
  end
  fileExisted = existed
  pinStore.rename(notesDir, current, target)
  current = target
  if env.renamed ~= nil then
    env.renamed(target)
  end
  env.render()
end

function M.onEditorDelete()
  pendingDelete = current
  env.render()
end

-- The launcher entry bumps "notes_bump" after writing note files (quick-capture
-- appends, new notes). Fold external changes into the open editor: a disk text
-- that is the old content plus a tail is grafted onto whatever is being typed,
-- and a real conflict saves a copy and only then loads the disk text.
local function handleExternalChange()
  if current == nil or notesDir == "" then
    return
  end
  local path = notePath(current)
  if fileExisted and not dirs.isFile(path) then
    -- The note was deleted (or renamed) outside the panel. Preserve any
    -- unsaved text in .conflicts/, then close the column instead of leaving
    -- an empty editor pointing at a file that is gone.
    handleExternalDelete()
    return
  end
  local remote = readNote(path)
  if remote == nil or remote == loadedContent then
    -- Keep the editor as it is; the next tick or notes_bump retries.
    return
  end
  readErrorPath = nil
  local r = merge.resolve(loadedContent, buffer, remote)
  if r.status == "conflict" then
    settleConflict(remote)
    env.render()
    return
  end
  conflictNote = nil
  conflictRemote = nil
  conflictCopyState = nil
  local before = buffer
  buffer = r.content
  -- Whatever is on disk was what the merge started from; a merged result is
  -- newer than the disk, so it stays dirty and the autosave writes it back.
  loadedContent = remote
  dirty = buffer ~= remote
  idleTicks = 0
  if buffer ~= before then
    editorRev += 1
  end
  env.render()
end

local function checkExternalChanges()
  if notesDir == "" or not watchEnabled() then
    return
  end
  if current ~= nil and fileExisted and not dirs.isFile(notePath(current)) then
    -- A missing open note must be handled even when the folder signature did
    -- not move, and retried while a failed conflict copy keeps the buffer.
    local sig = dirSignature()
    if sig ~= watchedSignature then
      watchedSignature = sig
    end
    handleExternalDelete()
    return
  end
  local sig = dirSignature()
  if sig ~= watchedSignature then
    watchedSignature = sig
    handleExternalChange()
    return
  end
  if current == nil then
    return
  end
  -- The folder signature has whole-second granularity, so a rewrite of the same
  -- size within the same second is only visible by reading the open note.
  -- Reading it every second is wasted I/O for every other case; the safety net
  -- runs on every fifth tick.
  fallbackReads += 1
  if fallbackReads < 5 then
    return
  end
  fallbackReads = 0
  local remote = readNote(notePath(current))
  if remote ~= nil and remote ~= loadedContent then
    handleExternalChange()
  end
end

function M.externalChange()
  dirs.invalidateSignature()
  watchedSignature = dirSignature()
  handleExternalChange()
end

function M.tick()
  -- External deletes/changes are handled before autosave so an outside delete
  -- is never answered by writing the buffer back to the deleted path.
  checkExternalChanges()
  if dirty then
    idleTicks += 1
    if idleTicks >= AUTOSAVE_IDLE_TICKS then
      flush()
      env.render()
    end
  end
end

return M
