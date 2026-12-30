--!nonstrict
-- The note list column of the notes panel.
--
-- Notes are plain text files (.md by default) in the configured notes
-- directory. This column lists them with a preview of their first line and
-- filters them while you type; selecting a note opens it in the editor column
-- beside the list, which stays usable while you read or write. Pins keep a
-- note at the top of the list, + opens the editor on a timestamp-named note
-- and deleting asks for an inline confirmation.

local dirs = require("./dirs.luau")
local links = require("./links.luau")
local panels = require("./panels.luau")
local pinStore = require("./pins.luau")
local trash = require("./trash.luau")

-- Preview length in UTF-8 bytes. How much of a note the filter searches is
-- shared with the launcher through dirs.SEARCH_BYTES.
local SNIPPET_BYTES = 120

local M = {}

local env = nil -- { render, openNote, dropNote, currentNote? }

local notesDir = ""
local suffixes = { ".md" } -- "." .. each configured extension, resolved in configure()
local defaultSuffix = ".md"
local files = {}
local pendingDelete = nil -- filename awaiting the second (confirm) click
local sortByDate = false
local pins = {} -- filename -> true; persisted in a sidecar next to the notes
local hoveredKey = nil
local lastMinute = "" -- clock bucket of the last list render, for relative stamps
local cornerRadiusScale = 1.0
local closeButton = true
local watchedSignature = "" -- note directory signature when it was last checked
local dataRev = 0 -- bumped when files, pins or previews change, to rebuild the list
local buildKey = nil -- state the cached list tree was built from
local buildTree = nil -- the cached list tree, re-sent unchanged between edits
local query = "" -- live filter typed in the search field
local searchKey = 0 -- bumped to remount the search field with an empty value
-- The field takes the keyboard when it is (re)created: opening the panel on the
-- list starts straight into typing, and clearing the filter puts the cursor back.
local focusSearch = false
local mtimes = {} -- filename -> mtime seconds, for the relative stamps
local snippets = {} -- filename -> first non-empty line, for the preview
local searchText = {} -- filename -> lowercased title and body, for the filter
local bodies = {} -- filename -> full text, for the line a filter matched
local cacheStamp = {} -- filename -> mtime:size the per-note caches were read at
local backlinksRev = -1 -- dataRev the backlink index was built for
local backlinksIndex = {} -- lowercased link target -> list of files linking to it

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

local function hasSuffix(name)
  return matchSuffix(name) ~= nil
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
-- Comparing it once per tick costs one listDir + one fileInfo per note and
-- catches new, deleted, renamed and edited notes without filesystem watches.
-- The folder fingerprint is shared with the editor, which polls the same folder
-- on the same tick (dirs.signature caches it for the second).
local function dirSignature()
  return dirs.signature(notesDir, suffixes)
end

local function scratchName()
  return dirs.SCRATCHPAD_BASE .. defaultSuffix
end

local function loadPins()
  pins = pinStore.load(notesDir)
end

-- `text` cut to `maxBytes` without splitting a UTF-8 sequence, then ellipsized.
local function clip(text, maxBytes)
  if #text <= maxBytes then
    return text
  end
  local cut = math.min(maxBytes, #text)
  -- A continuation byte right after the cut means the cut would split a
  -- character, so back off to that character's lead byte.
  while cut > 0 do
    local byte = text:byte(cut + 1)
    if byte == nil or byte < 0x80 or byte >= 0xC0 then
      break
    end
    cut -= 1
  end
  return text:sub(1, cut) .. "\u{2026}"
end

-- The first non-empty line of a note, minus the markdown marks that would only
-- add noise in a one-line preview.
local function firstLine(contents)
  for line in contents:gmatch("[^\r\n]+") do
    local text = noctalia.string.trim(line)
    if text ~= "" then
      text = text:gsub("^#+%s*", ""):gsub("^[-*+]%s+", "")
      if text ~= "" then
        return clip(text, SNIPPET_BYTES)
      end
    end
  end
  return ""
end

-- Fills the preview and filter caches, re-reading only the notes whose mtime or
-- size moved since they were last read.
local function cacheNotes()
  local keep = {}
  local names = {}
  for _, file in ipairs(files) do
    table.insert(names, file)
  end
  table.insert(names, scratchName())
  for _, file in ipairs(names) do
    local path = notePath(file)
    local info = noctalia.fileInfo(path)
    local stamp = "missing"
    if info ~= nil and not info.isDir then
      stamp = tostring(info.mtime) .. ":" .. tostring(info.size)
    end
    if cacheStamp[file] ~= stamp then
      -- A note bigger than the search budget is listed by title only: reading
      -- it whole to preview one line would stall the open. An unreadable file
      -- keeps its row too, but says so instead of pretending to be empty.
      local contents = ""
      local state = nil
      if info ~= nil and not info.isDir then
        if info.size > dirs.SEARCH_BYTES then
          state = "large"
        else
          local raw = noctalia.readFile(path)
          if raw ~= nil then
            contents = raw
          elseif noctalia.fileExists(path) then
            state = "unreadable"
          end
        end
      end
      if state == "large" then
        snippets[file] = tr("large_note")
      elseif state == "unreadable" then
        snippets[file] = tr("unreadable_note")
      else
        snippets[file] = firstLine(contents)
      end
      searchText[file] = string.lower(displayName(file) .. "\n" .. contents)
      bodies[file] = contents
      mtimes[file] = info ~= nil and not info.isDir and info.mtime or 0
      cacheStamp[file] = stamp
    end
    keep[file] = true
  end
  for name in pairs(cacheStamp) do
    if keep[name] == nil then
      cacheStamp[name] = nil
      snippets[name] = nil
      searchText[name] = nil
      bodies[name] = nil
      mtimes[name] = nil
    end
  end
end

local function refreshFiles()
  files = {}
  for _, name in ipairs(dirs.listNoteFiles(notesDir, suffixes)) do
    if name ~= scratchName() then
      table.insert(files, name)
    end
  end
  cacheNotes()
  dataRev += 1
  -- Pinned notes first, then the selected order within each group.
  table.sort(files, function(a, b)
    local aPinned = pins[a] == true
    local bPinned = pins[b] == true
    if aPinned ~= bPinned then
      return aPinned
    end
    if sortByDate and mtimes[a] ~= mtimes[b] then
      return mtimes[a] > mtimes[b]
    end
    -- Case-insensitive, or a capitalised name would land before every
    -- lowercase one and the list would not read as alphabetical at all.
    local la, lb = string.lower(a), string.lower(b)
    if la ~= lb then
      return la < lb
    end
    return a < b
  end)
end

local function linkKey(target)
  local name = hasSuffix(target) and displayName(target) or target
  return string.lower(noctalia.string.trim(name))
end

-- Rebuilds the backlink index when the note cache changed. Scanning every
-- body once per directory refresh is fine; the editor asks for this on every
-- keystroke, so it must reuse the index while dataRev is unchanged.
local function ensureBacklinks()
  if backlinksRev == dataRev then
    return
  end
  backlinksRev = dataRev
  backlinksIndex = {}
  local names = { scratchName() }
  for _, file in ipairs(files) do
    table.insert(names, file)
  end
  for _, file in ipairs(names) do
    local body = bodies[file]
    if body ~= nil and body ~= "" then
      local seen = {}
      for _, target in ipairs(links.targets(body)) do
        local key = linkKey(target)
        if key ~= "" and not seen[key] then
          seen[key] = true
          local list = backlinksIndex[key]
          if list == nil then
            list = {}
            backlinksIndex[key] = list
          end
          table.insert(list, file)
        end
      end
    end
  end
end

local function uniqueNoteName()
  local base = noctalia.formatTime("%Y-%m-%d %H.%M.%S")
  local name = base .. defaultSuffix
  local counter = 2
  while dirs.exists(notePath(name)) do
    name = base .. " (" .. counter .. ")" .. defaultSuffix
    counter += 1
  end
  return name
end

local function findNote(name)
  local lower = string.lower(name)
  local loose = nil
  for _, file in ipairs(files) do
    if file == name or displayName(file) == name then
      return file
    end
    if loose == nil
      and (string.lower(displayName(file)) == lower or string.lower(file) == lower) then
      loose = file
    end
  end
  return loose
end

local function editorDelete(file)
  -- The buffer is intentionally not flushed: writing it back would
  -- recreate the file that is being deleted. The file is staged in
  -- .notes-trash/ so the undo bar can restore it.
  local pinned = pins[file] == true
  local ok, err = trash.delete(notesDir, file, pinned)
  if not ok then
    noctalia.notifyError(tr("title"), err or tr("save_failed"))
    pendingDelete = nil
    env.render()
    return
  end
  if pinned then
    pins[file] = nil
    pinStore.save(notesDir, pins)
  end
  env.dropNote(file)
  pendingDelete = nil
  refreshFiles()
  env.render()
end

-- Words instead of a check and a cross: at this point a misread glyph deletes
-- a file. Cancel goes last, in the corner the trash occupied, so the click that
-- opened the question cannot land on the button that answers it.
local function deleteControls(file, onRowHover)
  return {
    ui.button({
      key = "confirm-delete-" .. file,
      text = tr("delete"),
      variant = "destructive",
      controlSize = "sm",
      onHover = onRowHover,
      onClick = function()
        editorDelete(file)
      end,
    }),
    ui.button({
      key = "cancel-delete-" .. file,
      text = tr("cancel"),
      variant = "ghost",
      controlSize = "sm",
      onHover = onRowHover,
      onClick = function()
        pendingDelete = nil
        env.render()
      end,
    }),
  }
end

local function togglePin(file)
  local wasKey = "note-" .. file .. (pins[file] == true and "-pinned" or "")
  local before = pins[file]
  pins[file] = not before and true or nil
  if not pinStore.save(notesDir, pins) then
    pins[file] = before
    return
  end
  -- The row key carries the pin state; keep the pointer's row hovered across
  -- the flip so the hidden actions do not blink away under the cursor.
  if hoveredKey == wasKey then
    hoveredKey = "note-" .. file .. (pins[file] == true and "-pinned" or "")
  end
  refreshFiles()
  env.render()
end

-- The last deleted note waits in .notes-trash/ for a few seconds; this bar is
-- the one-click way back. It stays in the list column, so a delete from the
-- editor is undoable too.
local function undoBar()
  local entry = trash.pending()
  if entry == nil then
    return nil
  end
  local label = entry.file == scratchName() and tr("scratchpad") or displayName(entry.file)
  return ui.row({
    key = "undo-delete",
    gap = 8,
    paddingH = 10,
    paddingV = 1,
    align = "center",
    fill = "on_surface/0.08",
    radius = 10 * cornerRadiusScale,
  }, {
    ui.label({
      text = noctalia.tr("deleted_note", { name = label }),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
      flexGrow = 1,
    }),
    ui.button({
      key = "undo-delete-button",
      text = tr("undo"),
      glyph = "restore",
      variant = "ghost",
      controlSize = "sm",
      onClick = function()
        local restored, err = trash.undo(notesDir)
        if restored == nil then
          noctalia.notifyError(
            tr("title"),
            err == "exists" and tr("rename_exists") or tr("restore_failed")
          )
          env.render()
          return
        end
        if restored.pinned then
          loadPins()
          pins[restored.file] = true
          pinStore.save(notesDir, pins)
        end
        refreshFiles()
        dirs.invalidateSignature()
        watchedSignature = dirSignature()
        env.render()
      end,
    }),
  })
end

-- The host reports hover from the innermost target only: a row that contains a
-- clickable column or a button stops reporting as soon as the pointer is over
-- that child. So every interactive part of a row reports the row's own key
-- through this closure, and the row keeps its cue wherever the pointer is.
local function rowHoverFor(rowKey)
  return function(state)
    local nextKey = (state == "true") and rowKey or nil
    -- Enter and leave fire together for a fast pointer; only a real change is
    -- worth a render.
    if nextKey == hoveredKey then
      return
    end
    hoveredKey = nextKey
    env.render()
  end
end

-- "3m", "2h", "5d", then a date: short enough to sit beside the title. A
-- dated section already says which day the row belongs to, so there the stamp
-- carries what the heading cannot: the clock time today/yesterday, a date for
-- the older groups.
local function relativeTime(file, group)
  local mtime = mtimes[file]
  if mtime == nil or mtime <= 0 then
    return ""
  end
  if group == "today" or group == "yesterday" then
    return noctalia.formatTime("%H:%M", mtime)
  end
  if group == "past_7_days" or group == "earlier" then
    return noctalia.formatTime("%b %d", mtime)
  end
  local diff = noctalia.nowMs() / 1000 - mtime
  if diff < 60 then
    return tr("now")
  end
  if diff < 3600 then
    return tostring(math.floor(diff / 60)) .. "m"
  end
  if diff < 86400 then
    return tostring(math.floor(diff / 3600)) .. "h"
  end
  if diff < 604800 then
    return tostring(math.floor(diff / 86400)) .. "d"
  end
  return noctalia.formatTime("%b %d", mtime)
end

local function isSelected(file)
  return env.currentNote ~= nil and env.currentNote() == file
end

-- The unfiltered list reads as sections: pinned notes first, then either one
-- "All notes" block in name order or the date buckets of a phone notes list.
-- Search results stay flat, so a query starts with its first match.
local function groupFor(file, isScratch, now, today, yesterday)
  if isScratch or pins[file] == true then
    return "pinned"
  end
  if not sortByDate then
    return "all_notes"
  end
  local mtime = mtimes[file]
  if mtime == nil or mtime <= 0 then
    return "earlier"
  end
  local noteDay = noctalia.formatTime("%Y-%m-%d", mtime)
  if noteDay == today then
    return "today"
  end
  if noteDay == yesterday then
    return "yesterday"
  end
  if now - mtime < 7 * 86400 then
    return "past_7_days"
  end
  return "earlier"
end

local function groupHeader(group)
  return ui.row({
    key = "group-" .. group,
    paddingH = 8,
    paddingV = 6,
    align = "center",
  }, {
    ui.label({
      text = tr(group),
      fontSize = 11,
      fontWeight = "semibold",
      color = "on_surface_variant/0.86",
      maxLines = 1,
    }),
  })
end

-- Lowercased once per typed query, not once per note. Several words are an
-- AND: every one has to appear, in any order, so "plugins noctalia" finds a
-- note titled the other way round.
local needleSource = nil
local needleTokens = {}

local function refreshNeedles()
  if needleSource == query then
    return
  end
  needleSource = query
  needleTokens = {}
  for token in string.lower(query):gmatch("%S+") do
    table.insert(needleTokens, token)
  end
end

local function matches(file)
  if query == "" then
    return true
  end
  refreshNeedles()
  local haystack = searchText[file]
  if haystack == nil then
    return false
  end
  for _, token in ipairs(needleTokens) do
    if haystack:find(token, 1, true) == nil then
      return false
    end
  end
  return true
end

-- The matched line around `at`, cut to the preview budget. The window starts
-- a little before the hit, so a match deep in a long line is not cut off, and
-- never starts on a UTF-8 continuation byte.
local function matchSnippet(text, at)
  local start = math.max(1, at - 20)
  while start > 1 and start <= #text do
    local byte = text:byte(start)
    if byte == nil or byte < 0x80 or byte >= 0xC0 then
      break
    end
    start += 1
  end
  local piece = clip(text:sub(start), SNIPPET_BYTES)
  return start > 1 and ("\u{2026}" .. piece) or piece
end

-- While filtering, a row previews the line it matched instead of the note's
-- first line, so the results say why they are there. A line carrying every
-- query word wins over a line carrying only one of them.
local function matchPreview(file)
  if query == "" then
    return nil
  end
  refreshNeedles()
  if #needleTokens == 0 then
    return nil
  end
  local body = bodies[file]
  if body == nil then
    return nil
  end
  local fallback = nil
  for line in body:gmatch("[^\r\n]+") do
    local text = noctalia.string.trim(line):gsub("^#+%s*", ""):gsub("^[-*+]%s+", "")
    if text ~= "" then
      local lower = string.lower(text)
      local firstAt = nil
      local all = true
      for _, token in ipairs(needleTokens) do
        local at = lower:find(token, 1, true)
        if at == nil then
          all = false
        elseif firstAt == nil or at < firstAt then
          firstAt = at
        end
      end
      if firstAt ~= nil then
        if all then
          return matchSnippet(text, firstAt)
        end
        if fallback == nil then
          fallback = matchSnippet(text, firstAt)
        end
      end
    end
  end
  return fallback
end

-- One row: title, relative stamp, first-line preview and the pin/delete
-- actions. The whole row is the hover target; the actions are hidden while it
-- is not hovered, so the text gets the full width the rest of the time.
local function listRow(file, isScratch, group)
  local pinned = not isScratch and pins[file] == true
  -- Pin state is part of the key: retained buttons keep a previously set glyph,
  -- so the row is recreated when it flips. Every hoverable part of the row
  -- reports this key, so the row compares against it instead of the file name.
  local rowKey = "note-" .. file .. (pinned and "-pinned" or "")
  local onRowHover = rowHoverFor(rowKey)
  local isHovered = hoveredKey == rowKey
  local selected = isSelected(file)
  -- Hover is a neutral wash on the row's own surface, not a block of the
  -- palette's hover colour: that role is a saturated accent and, filled behind
  -- a whole row, it fights every wallpaper-derived palette. The accent stays
  -- where it means something - the selected row - so hover and selection read
  -- as two different things instead of two intensities of one block.
  local titleColor = "on_surface"
  local metaColor = isHovered and "on_surface/0.9" or "on_surface_variant"
  local rowFill = nil
  if selected then
    rowFill = isHovered and "primary/0.24" or "primary/0.16"
  elseif isHovered then
    rowFill = "on_surface/0.11"
  end

  -- Title (plus its pin mark) on the left, the stamp on the right.
  local nameRow = {}
  if isScratch then
    table.insert(nameRow, ui.glyph({ name = "sparkles", size = 12, color = titleColor }))
  end
  table.insert(nameRow, ui.label({
    text = isScratch and tr("scratchpad") or displayName(file),
    fontSize = 13,
    fontWeight = (selected or pinned or isScratch) and "semibold" or "medium",
    color = titleColor,
    maxLines = 1,
    flexGrow = 1,
  }))
  if pinned then
    table.insert(nameRow, ui.glyph({
      name = "pinned",
      size = 11,
      color = "primary",
    }))
  end
  local titleRow = {
    ui.row({ flexGrow = 1, gap = 4, align = "center" }, nameRow),
    ui.label({
      text = relativeTime(file, group),
      fontSize = 10.5,
      color = metaColor,
      maxLines = 1,
    }),
  }

  -- Confirming keeps the title, so the row still says which note is about to
  -- go; the question takes the preview's line instead of deleting the note's
  -- name along with the file.
  local secondLine
  if pendingDelete == file then
    secondLine = ui.label({
      text = tr("confirm_delete"),
      fontSize = 11,
      color = "error",
      maxLines = 1,
    })
  else
    -- Filtering previews the line that matched; an empty note still gets a line,
    -- so rows keep the same height either way.
    local preview = matchPreview(file) or snippets[file]
    local hasPreview = preview ~= nil and preview ~= ""
    secondLine = ui.label({
      text = hasPreview and preview or tr("empty_note"),
      fontSize = 11,
      color = hasPreview and metaColor or "on_surface_variant/0.5",
      maxLines = 1,
    })
  end
  -- Label elides natively with maxLines=1.
  local children = {
    ui.column({
      key = file,
      flexGrow = 1,
      gap = 1,
      align = "stretch",
      onHover = onRowHover,
    }, {
      ui.row({ gap = 6, align = "center" }, titleRow),
      secondLine,
    }),
  }
  if pendingDelete == file then
    for _, node in ipairs(deleteControls(file, onRowHover)) do
      table.insert(children, node)
    end
  elseif not isScratch then
    -- Kept mounted and hidden instead of added on hover: the host names click
    -- and hover handlers after the rendered tree, so a render that drops the
    -- buttons also drops the enter callback fired as the pointer crosses into
    -- one - the row flickers and the cursor bounces between hand and arrow.
    table.insert(children, ui.row({
      key = "actions-" .. file,
      gap = 2,
      align = "center",
      visible = isHovered,
    }, {
      ui.button({
        key = "pin-" .. tostring(pinned) .. "-" .. file,
        glyph = pinned and "pinned-off" or "pin",
        variant = "ghost",
        controlSize = "sm",
        tooltip = pinned and tr("unpin") or tr("pin"),
        onHover = onRowHover,
        onClick = function()
          togglePin(file)
        end,
      }),
      ui.button({
        key = "delete-" .. file,
        glyph = "trash",
        variant = "ghost",
        controlSize = "sm",
        tooltip = tr("delete_note"),
        onHover = onRowHover,
        onClick = function()
          pendingDelete = file
          env.render()
        end,
      }),
    }))
  end
  return ui.row({
    key = rowKey,
    gap = 8,
    paddingV = 6,
    paddingH = 8,
    align = "center",
    fill = rowFill,
    radius = 8 * cornerRadiusScale,
    onHover = onRowHover,
    -- The whole row is the target, padding included: a strip that does nothing
    -- reads as a broken row. While a delete is pending, a click on the row
    -- backs out of it instead of opening the note under the question.
    onClick = function()
      if pendingDelete == file then
        pendingDelete = nil
        env.render()
        return
      end
      pendingDelete = nil
      env.openNote(file, isScratch)
    end,
  }, children)
end

-- A note that does not exist yet: the entry that owns the editor creates it on
-- the first edit, so a query turned into a note leaves no empty file behind.
local function openDraft(name)
  if env.openDraft ~= nil then
    env.openDraft(name)
    return
  end
  env.openNote(name, false)
end

-- What the list shows when the filter matches nothing: the query itself becomes
-- a note, so the search box is also the way to start one.
local function createRow(name)
  local rowKey = "create-note"
  local isHovered = hoveredKey == rowKey
  -- The accent is this row's whole point, so it keeps its colour and only
  -- deepens the tint: no colour flip that makes the label unreadable mid-hover.
  local labelColor = "primary"
  local rowFill = isHovered and "primary/0.26" or "primary/0.12"
  return ui.row({
    key = rowKey,
    gap = 8,
    paddingV = 6,
    paddingH = 8,
    align = "center",
    fill = rowFill,
    radius = 8 * cornerRadiusScale,
    onHover = rowHoverFor(rowKey),
    onClick = function()
      openDraft(name)
    end,
  }, {
    ui.glyph({ name = "plus", size = 12, color = labelColor }),
    ui.label({
      text = noctalia.tr("create_note", { name = name }),
      fontSize = 12.5,
      fontWeight = "medium",
      color = labelColor,
      maxLines = 1,
      flexGrow = 1,
    }),
  })
end

-- + opens the editor on a name that does not exist yet: the entry that owns the
-- editor creates the file on the first edit, so a click leaves no empty file
-- behind in the list.
local function createNote()
  env.newNote()
end

-- Every row a filter can show: the scratchpad (when it matches) plus the
-- matching notes. The header counts the same rows the list shows.
local function matchedCount()
  local count = matches(scratchName()) and 1 or 0
  for _, file in ipairs(files) do
    if matches(file) then
      count += 1
    end
  end
  return count
end

-- What Enter in the search field acts on: the first row it shows, or the note
-- the query would become. An empty filter does nothing, so opening the panel and
-- pressing Enter never opens a note nobody asked for.
local function activateTop()
  pendingDelete = nil
  if query == "" then
    return
  end
  if matches(scratchName()) then
    env.openNote(scratchName(), true)
    return
  end
  for _, file in ipairs(files) do
    if matches(file) then
      env.openNote(file, false)
      return
    end
  end
  local name = noctalia.string.trim(query)
  if name ~= "" then
    if dirs.fileNameFor(name, suffixes, defaultSuffix) ~= nil then
      openDraft(name)
    else
      noctalia.notifyError(tr("title"), tr("invalid_name"))
    end
  end
end

local function clearSearch()
  query = ""
  -- The field is uncontrolled: a new key remounts it with an empty value, and
  -- the remount puts the caret back in it so typing can start over.
  searchKey += 1
  focusSearch = true
  env.render()
end

local function emptyState()
  return ui.column({
    gap = 8,
    paddingV = 22,
    align = "center",
  }, {
    ui.glyph({ name = "notes", size = 28, color = "on_surface_variant/0.45" }),
    ui.label({ text = tr("empty"), fontSize = 12, color = "on_surface_variant" }),
    ui.button({
      key = "empty-new",
      text = tr("new_note"),
      glyph = "plus",
      variant = "primary",
      controlSize = "sm",
      onClick = createNote,
    }),
  })
end

local function noResultsState()
  return ui.column({
    gap = 8,
    paddingV = 22,
    align = "center",
  }, {
    ui.glyph({ name = "search", size = 24, color = "on_surface_variant/0.45" }),
    ui.label({
      text = tr("no_results"),
      fontSize = 12,
      color = "on_surface_variant",
      textAlign = "center",
    }),
    ui.button({
      key = "no-results-clear",
      text = tr("clear"),
      variant = "ghost",
      controlSize = "sm",
      onClick = clearSearch,
    }),
  })
end

local function searchField()
  local children = {
    ui.glyph({ name = "search", size = 13, color = "on_surface_variant" }),
    ui.input({
      key = "notes-search-" .. searchKey,
      value = query,
      placeholder = tr("search"),
      fontSize = 12,
      height = 26,
      frameVisible = false,
      flexGrow = 1,
      -- Opening on the list starts with the caret already in here: click the
      -- bar widget, type, Enter. A retained field keeps its own focus afterwards.
      focus = focusSearch,
      onChange = function(value)
        -- A field holding only spaces is no filter at all.
        query = noctalia.string.trim(value) == "" and "" or value
        env.render()
      end,
      onSubmit = function(value)
        query = noctalia.string.trim(value) == "" and "" or value
        activateTop()
      end,
    }),
  }
  if query ~= "" then
    table.insert(children, ui.button({
      key = "search-clear",
      glyph = "close",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("clear"),
      onClick = clearSearch,
    }))
  end
  return ui.row({
    gap = 6,
    paddingH = 10,
    paddingV = 1,
    align = "center",
    -- A faint wash of the text colour: the container roles need API 43 and this
    -- plugin supports API 27.
    fill = "on_surface/0.06",
    radius = 10 * cornerRadiusScale,
  }, children)
end

local function listView()
  local rows = {}
  local showGroups = query == ""
  local now = noctalia.nowMs() / 1000
  local today = noctalia.formatTime("%Y-%m-%d", now)
  local yesterday = noctalia.formatTime("%Y-%m-%d", now - 86400)
  local lastGroup = nil
  local shown = 0
  local function appendRow(file, isScratch)
    local group = nil
    if showGroups then
      group = groupFor(file, isScratch, now, today, yesterday)
      if group ~= lastGroup then
        table.insert(rows, groupHeader(group))
        lastGroup = group
      end
    end
    table.insert(rows, listRow(file, isScratch, group))
  end
  -- The scratchpad is always present (created on first write) and not
  -- deletable from here. While filtering it only shows up when it matches, and
  -- then it counts as the first result - the same row Enter opens.
  if query == "" or matches(scratchName()) then
    appendRow(scratchName(), true)
    if query ~= "" then
      shown += 1
    end
  end
  for _, file in ipairs(files) do
    if matches(file) then
      appendRow(file, false)
      shown += 1
    end
  end
  if query == "" then
    if #files == 0 then
      table.insert(rows, emptyState())
    end
  elseif shown == 0 then
    -- Nothing matched: the query becomes a note instead of a dead end, unless
    -- the name is not usable as a note file name at all.
    local name = noctalia.string.trim(query)
    if name ~= "" and dirs.fileNameFor(name, suffixes, defaultSuffix) ~= nil then
      table.insert(rows, createRow(name))
    else
      table.insert(rows, noResultsState())
    end
  end
  return ui.scroll({ flexGrow = 1, gap = 2 }, rows)
end

-- "Notes" plus a count that turns into "shown of total" while filtering.
local function subtitleText()
  if query ~= "" then
    return noctalia.tr("search_results", {
      shown = tostring(matchedCount()),
      total = tostring(#files + 1),
    })
  end
  return noctalia.trp("note_count", #files)
end

local function listHeader()
  local children = {
    ui.column({ flexGrow = 1, gap = 1, align = "start" }, {
      ui.label({ text = tr("title"), fontSize = 19, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = subtitleText(), fontSize = 10.5, color = "on_surface_variant" }),
    }),
    ui.button({
      key = "header-new",
      glyph = "plus",
      variant = "primary",
      controlSize = "sm",
      tooltip = tr("new_note"),
      onClick = createNote,
    }),
    -- The button carries the order that is on, not just the one a click would
    -- pick: two words next to the icon say more than a glyph that flips.
    ui.button({
      key = "header-sort",
      glyph = sortByDate and "history" or "sort-ascending-letters",
      text = sortByDate and tr("sort_date_short") or tr("sort_name_short"),
      variant = "ghost",
      controlSize = "sm",
      tooltip = sortByDate and tr("sort_by_name") or tr("sort_by_date"),
      onClick = function()
        sortByDate = not sortByDate
        refreshFiles()
        env.render()
      end,
    }),
  }
  -- One close button per panel, always in the corner: with a note open the
  -- editor column owns it, so this one steps aside instead of sitting at the
  -- seam between the columns.
  if closeButton and (env.currentNote == nil or env.currentNote() == nil) then
    table.insert(children, ui.button({
      key = "header-close",
      glyph = "close",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("close_panel"),
      onClick = function()
        panels.close()
      end,
    }))
  end
  return ui.row({ align = "center", gap = 6 }, children)
end

-- The clock bucket the stamps and date groups are rendered for: a new minute
-- refreshes relative times, a new day moves notes between date sections.
local function clockKey()
  return noctalia.formatTime("%Y-%m-%d %H:%M", noctalia.nowMs() / 1000)
end

-- Resolves the configured extensions and the note names once per panel open.
-- `opts.focusSearch` puts the caret in the search field of the next tree: the
-- panel does when it opens on the list, while a requested note takes keyboard
-- focus into the editor body.
function M.configure(opts)
  focusSearch = opts ~= nil and opts.focusSearch == true
  notesDir = dirs.resolveNotesDir()
  defaultSuffix = ".md"
  cornerRadiusScale = noctalia.getSetting("shell.corner_radius_scale") or 1.0
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  local invalid
  suffixes, invalid = dirs.extensions()
  if invalid then
    noctalia.notifyError(tr("title"), tr("bad_extension"))
  end
  defaultSuffix = suffixes[1]
  local ok, err = noctalia.mkdirAll(notesDir)
  if not ok then
    noctalia.notifyError(tr("title"), err or "")
  end
  trash.clean(notesDir)
  dirs.cleanupTempFiles(notesDir)
  loadPins()
  query = ""
  searchKey += 1
  lastMinute = clockKey()
  mtimes = {}
  snippets = {}
  searchText = {}
  bodies = {}
  cacheStamp = {}
  buildKey = nil
  buildTree = nil
  refreshFiles()
  dirs.invalidateSignature()
  watchedSignature = dirSignature()
  pendingDelete = nil
end

function M.init(callbacks)
  env = callbacks
end

function M.uniqueName()
  return uniqueNoteName()
end

-- Ctrl+F from the entry: put the caret back in the filter without clearing it.
-- The field is uncontrolled, so a new key remounts it with the same text.
function M.focusFilter()
  focusSearch = true
  searchKey += 1
  env.render()
end

function M.scratchName()
  return scratchName()
end

function M.findNote(name)
  -- The directory is resolved by configure().
  if notesDir == "" then
    return nil
  end
  local file = findNote(name)
  if file ~= nil then
    return file
  end
  -- A name that is not listed yet may still name a file on disk.
  if dirs.validNoteFileName(name, suffixes) and dirs.isFile(notePath(name)) then
    return name
  end
  return nil
end

-- Notes whose text links to `file` with [[name]], sorted by display name.
function M.backlinksTo(file)
  if file == nil or notesDir == "" then
    return {}
  end
  ensureBacklinks()
  local keys = {
    string.lower(hasSuffix(file) and displayName(file) or file),
    string.lower(file),
  }
  local seen = {}
  local out = {}
  for _, key in ipairs(keys) do
    local list = backlinksIndex[key]
    if list ~= nil then
      for _, other in ipairs(list) do
        if other ~= file and not seen[other] then
          seen[other] = true
          table.insert(out, {
            file = other,
            label = other == scratchName() and tr("scratchpad") or displayName(other),
          })
        end
      end
    end
  end
  table.sort(out, function(a, b)
    local la, lb = string.lower(a.label), string.lower(b.label)
    if la ~= lb then
      return la < lb
    end
    return a.file < b.file
  end)
  return out
end

-- The filename a bare `name` gets in this notes directory, or nil when the name
-- is unusable (separators, control characters, leading dot, over 255 bytes).
function M.fileNameFor(raw)
  return dirs.fileNameFor(raw, suffixes, defaultSuffix)
end

-- The full path of a note file.
function M.path(file)
  return notePath(file)
end

-- The tree is plain data: rebuilding it for a render that changes nothing here
-- (every keystroke in the editor, the pointer moving over the editor) is
-- wasted work, so the last tree is reused until something it shows changes.
function M.build()
  local selected = env.currentNote ~= nil and env.currentNote() or nil
  local key = table.concat({
    tostring(hoveredKey),
    query,
    tostring(selected),
    tostring(pendingDelete),
    tostring(sortByDate),
    tostring(dataRev),
    tostring(searchKey),
    clockKey(),
    trash.key(),
  }, "\0")
  if buildTree ~= nil and buildKey == key then
    return buildTree
  end
  local children = {
    listHeader(),
    searchField(),
  }
  local undo = undoBar()
  if undo ~= nil then
    table.insert(children, undo)
  end
  table.insert(children, listView())
  -- With no note in the editor column there is room for a line of hints.
  if selected == nil then
    table.insert(children, ui.row({ justify = "end", paddingH = 2 }, {
      ui.label({ text = tr("list_hints"), fontSize = 10, color = "on_surface_variant/0.55" }),
    }))
  end
  buildTree = ui.column({ flexGrow = 1, gap = 10, align = "stretch" }, children)
  buildKey = key
  -- Focus only applies while the field is being created; every later render
  -- must leave the keyboard where the user put it.
  focusSearch = false
  return buildTree
end

-- Re-reads pins and note names after another entry (the launcher) wrote files.
function M.reloaded()
  loadPins()
  refreshFiles()
  dirs.invalidateSignature()
  watchedSignature = dirSignature()
end

-- The panel is closing: a staged delete loses its undo window.
function M.suspend()
  trash.finalize()
end

-- Outside edits (another editor, a sync tool, the launcher) change the note
-- files behind the list. The directory signature catches new, renamed and
-- deleted notes; the list only re-renders when something actually changed.
function M.tick()
  if trash.expire(noctalia.nowMs()) then
    env.render()
  end
  -- Relative times and date groups age while the panel sits open.
  local clock = clockKey()
  if clock ~= lastMinute then
    lastMinute = clock
    env.render()
  end
  if notesDir == "" or not watchEnabled() then
    return
  end
  local sig = dirSignature()
  if sig ~= watchedSignature then
    watchedSignature = sig
    loadPins()
    refreshFiles()
    env.render()
  end
end

return M
