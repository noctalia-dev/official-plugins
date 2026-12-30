--!nonstrict
-- Launcher quick-capture and note search.
--
-- `nt <text>` offers: append <text> to the scratchpad, create a new note from
-- it, or open an existing note whose name fuzzy-matches. With no text, it
-- lists the notes. Opening a note shows it in the Notes panel (see panels.luau),
-- leaving the note list untouched.

local dirs = require("./dirs.luau")
local panels = require("./panels.luau")
local pinStore = require("./pins.luau")

local MAX_MATCHES = 8
local SCRATCHPAD_BASE = dirs.SCRATCHPAD_BASE
local displayName = dirs.displayName

local lastText = ""

-- Per-file body cache, keyed by mtime:size, so typing in the launcher searches
-- note text without re-reading every file on every keystroke.
local cacheDir = nil
local cacheStamp = {}
local cacheText = {}
local cacheBody = {}
local cacheState = {}

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function settings()
  local suffixes = dirs.extensions()
  return dirs.resolveNotesDir(), suffixes, suffixes[1]
end

local function noteFiles(dir, suffixes)
  local out = dirs.listNoteFiles(dir, suffixes)
  table.sort(out)
  return out
end

local function openInPanel(file)
  panels.open("note:" .. file)
end

-- Creates a timestamp-named note holding `content` and opens it in the panel.
local function createNote(content)
  local dir, _, defaultSuffix = settings()
  local ok, err = noctalia.mkdirAll(dir)
  if not ok then
    noctalia.notifyError(tr("title"), err or "")
    return
  end
  local base = noctalia.formatTime("%Y-%m-%d %H.%M.%S")
  local name = base .. defaultSuffix
  local counter = 2
  while dirs.exists(dir .. "/" .. name) do
    name = base .. " (" .. counter .. ")" .. defaultSuffix
    counter += 1
  end
  local body = content
  if body ~= "" and body:sub(-1) ~= "\n" then
    body ..= "\n"
  end
  local wrote, werr = dirs.writeFileAtomic(dir .. "/" .. name, body)
  if not wrote then
    noctalia.notifyError(tr("title"), werr or "")
    return
  end
  panels.bump()
  openInPanel(name)
end

local function tokensOf(text)
  local tokens = {}
  for token in string.lower(text):gmatch("%S+") do
    table.insert(tokens, token)
  end
  return tokens
end

local function containsAll(haystack, tokens)
  if haystack == nil then
    return false
  end
  for _, token in ipairs(tokens) do
    if haystack:find(token, 1, true) == nil then
      return false
    end
  end
  return true
end

-- Single-line, length-capped preview safe against cutting a UTF-8 sequence.
local function previewLine(text)
  local line = noctalia.string.trim(text):gsub("%s+", " ")
  if #line <= 60 then
    return line
  end
  local cut = 60
  while cut > 1 and line:byte(cut + 1) ~= nil and line:byte(cut + 1) >= 0x80 and line:byte(cut + 1) < 0xC0 do
    cut -= 1
  end
  return line:sub(1, cut) .. "…"
end

local function firstLineSnippet(contents)
  for line in contents:gmatch("[^\r\n]+") do
    local text = noctalia.string.trim(line):gsub("^#+%s*", ""):gsub("^[-*+]%s+", "")
    if text ~= "" then
      return previewLine(text)
    end
  end
  return ""
end

-- The matched line, preferring one that carries every query word. Falls back
-- to the first matching line when the words live in different lines.
local function matchedSnippet(contents, tokens)
  if contents == "" or #tokens == 0 then
    return ""
  end
  local fallback = ""
  for line in contents:gmatch("[^\r\n]+") do
    local text = noctalia.string.trim(line):gsub("^#+%s*", ""):gsub("^[-*+]%s+", "")
    if text ~= "" then
      local lower = string.lower(text)
      local firstAt = nil
      local all = true
      for _, token in ipairs(tokens) do
        local at = lower:find(token, 1, true)
        if at == nil then
          all = false
        elseif firstAt == nil or at < firstAt then
          firstAt = at
        end
      end
      if firstAt ~= nil then
        local start = math.max(1, firstAt - 20)
        while start > 1 and start <= #text do
          local byte = text:byte(start)
          if byte == nil or byte < 0x80 or byte >= 0xC0 then
            break
          end
          start += 1
        end
        local piece = previewLine(text:sub(start))
        if start > 1 then
          piece = "\u{2026}" .. piece
        end
        if all then
          return piece
        end
        if fallback == "" then
          fallback = piece
        end
      end
    end
  end
  return fallback
end

local function cacheNotes(dir, suffixes, names)
  if cacheDir ~= dir then
    cacheDir = dir
    cacheStamp, cacheText, cacheBody, cacheState = {}, {}, {}, {}
  end
  local keep = {}
  for _, name in ipairs(names) do
    keep[name] = true
    local path = dir .. "/" .. name
    local info = noctalia.fileInfo(path)
    local stamp = info ~= nil and (tostring(info.mtime) .. ":" .. tostring(info.size)) or "missing"
    if cacheStamp[name] ~= stamp then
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
      cacheBody[name] = contents
      cacheText[name] = string.lower(displayName(name, suffixes) .. "\n" .. contents)
      cacheState[name] = state
      cacheStamp[name] = stamp
    end
  end
  for name in pairs(cacheStamp) do
    if keep[name] == nil then
      cacheStamp[name] = nil
      cacheText[name] = nil
      cacheBody[name] = nil
      cacheState[name] = nil
    end
  end
end

function onQuery(query)
  local text = noctalia.string.trim(query)
  lastText = text
  local dir, suffixes, defaultSuffix = settings()
  local rows = {}

  if text ~= "" then
    table.insert(rows, {
      id = "append",
      title = tr("launcher.append_title"),
      subtitle = text,
      glyph = "pencil-plus",
    })
    table.insert(rows, {
      id = "create",
      title = tr("launcher.new_title"),
      subtitle = text,
      glyph = "file-plus",
    })
  else
    table.insert(rows, {
      id = "open:" .. SCRATCHPAD_BASE .. defaultSuffix,
      title = tr("scratchpad"),
      subtitle = tr("launcher.open_subtitle"),
      glyph = "pinned",
    })
    table.insert(rows, {
      id = "home",
      title = tr("launcher.home_title"),
      subtitle = tr("launcher.home_subtitle"),
      glyph = "notes",
    })
    local clip = noctalia.clipboardText()
    if type(clip) == "string" and noctalia.string.trim(clip) ~= "" then
      table.insert(rows, {
        id = "clip",
        title = tr("launcher.clip_title"),
        subtitle = previewLine(clip),
        glyph = "clipboard-plus",
      })
    end
  end

  local pins = pinStore.load(dir)
  local names = noteFiles(dir, suffixes)
  cacheNotes(dir, suffixes, names)
  local queryTokens = text ~= "" and tokensOf(text) or nil
  local matches = {}
  for _, name in ipairs(names) do
    if name ~= SCRATCHPAD_BASE .. defaultSuffix then
      local display = displayName(name, suffixes)
      local titleScore = text == "" and 0 or noctalia.fuzzyScore(text, display)
      local bodyHit = text ~= "" and titleScore == nil and containsAll(cacheText[name], queryTokens)
      if titleScore ~= nil or bodyHit then
        local snippet
        local state = cacheState[name]
        if state == "large" then
          snippet = tr("large_note")
        elseif state == "unreadable" then
          snippet = tr("unreadable_note")
        elseif text == "" or queryTokens == nil then
          snippet = firstLineSnippet(cacheBody[name])
        else
          snippet = matchedSnippet(cacheBody[name], queryTokens)
          if snippet == "" then
            snippet = firstLineSnippet(cacheBody[name])
          end
        end
        local info = noctalia.fileInfo(dir .. "/" .. name)
        table.insert(matches, {
          name = name,
          display = display,
          score = titleScore or 0,
          titleMatch = text ~= "" and titleScore ~= nil,
          pinned = pins[name] == true,
          mtime = info ~= nil and info.mtime or 0,
          snippet = snippet,
        })
      end
    end
  end
  table.sort(matches, function(a, b)
    if a.titleMatch ~= b.titleMatch then
      return a.titleMatch
    end
    if a.titleMatch and a.score ~= b.score then
      return a.score > b.score
    end
    if a.pinned ~= b.pinned then
      return a.pinned
    end
    if text ~= "" and not a.titleMatch and a.mtime ~= b.mtime then
      return a.mtime > b.mtime
    end
    return a.display < b.display
  end)
  for i = 1, math.min(#matches, MAX_MATCHES) do
    table.insert(rows, {
      id = "open:" .. matches[i].name,
      title = matches[i].display,
      subtitle = matches[i].snippet ~= "" and matches[i].snippet or tr("launcher.open_subtitle"),
      glyph = matches[i].pinned and "pinned" or "notes",
    })
  end
  if #matches > MAX_MATCHES then
    table.insert(rows, {
      id = "more",
      title = tr("launcher.more_results", { count = tostring(#matches - MAX_MATCHES) }),
      glyph = "notes",
    })
  end

  launcher.setResults(query, rows)
end

function onActivate(id)
  local dir, _, defaultSuffix = settings()

  if id == "append" then
    if lastText == "" then
      return
    end
    local ok, err = noctalia.mkdirAll(dir)
    if not ok then
      noctalia.notifyError(tr("title"), err or "")
      return
    end
    local path = dir .. "/" .. SCRATCHPAD_BASE .. defaultSuffix
    local contents, readErr = noctalia.readFile(path)
    if contents == nil then
      if dirs.exists(path) then
        noctalia.notifyError(tr("title"), readErr or tr("save_failed"))
        return
      end
      contents = ""
    end
    local sep = (contents == "" or contents:sub(-1) == "\n") and "" or "\n"
    local wrote, werr = dirs.writeFileAtomic(path, contents .. sep .. lastText .. "\n")
    if not wrote then
      noctalia.notifyError(tr("title"), werr or "")
      return
    end
    panels.bump()
    noctalia.notify(tr("title"), tr("launcher.appended"))
    return
  end

  if id == "create" then
    if lastText ~= "" then
      createNote(lastText)
    end
    return
  end

  if id == "home" or id == "more" then
    panels.open("home")
    return
  end

  if id == "clip" then
    local clip = noctalia.clipboardText()
    if type(clip) == "string" and noctalia.string.trim(clip) ~= "" then
      createNote(clip)
    end
    return
  end

  local file = id:match("^open:(.+)$")
  if file ~= nil then
    openInPanel(file)
  end
end
