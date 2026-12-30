--!nonstrict
-- Resolves the notes_dir setting and the note naming helpers. Shared by the
-- launcher and panel entries, which each load their own copy (entries share no
-- Lua memory).

local M = {}

M.SCRATCHPAD_BASE = "scratchpad"

-- Linux NAME_MAX: a single filename is at most 255 bytes. New names and the
-- plugin's own copies (conflicts, trash) are checked or clipped to fit.
M.MAX_FILENAME_BYTES = 255
-- Notes up to this size are read for previews, filtering and backlinks.
M.SEARCH_BYTES = 262144

local DEFAULT_NOTES_DIR = "$XDG_DOCUMENTS_DIR/Notes"
-- Default before 1.1.0. Kept when it already exists so upgrading users on a localized system don't lose sight of
-- their notes.
local LEGACY_NOTES_DIR = "~/Documents/Notes"

-- The notes_dir default is "$XDG_DOCUMENTS_DIR/Notes": the variable stands for the user's localized Documents folder
-- (XDG_DOCUMENTS_DIR from user-dirs.dirs, e.g. ~/Documentos on a Spanish system).
local cachedDocumentsDir = nil

local function documentsDir()
  if cachedDocumentsDir ~= nil then
    return cachedDocumentsDir
  end
  local home = noctalia.expandPath("~")
  local configHome = noctalia.getenv("XDG_CONFIG_HOME")
  if configHome == nil or configHome == "" then
    configHome = home .. "/.config"
  end
  local dir = nil
  local raw = noctalia.readFile(configHome .. "/user-dirs.dirs")
  if raw ~= nil then
    for line in raw:gmatch("[^\n]+") do
      local value = line:match('^%s*XDG_DOCUMENTS_DIR%s*=%s*"([^"]*)"')
      if value ~= nil then
        if value:sub(1, 5) == "$HOME" then
          value = home .. value:sub(6)
        end
        value = value:gsub("/+$", "")
        -- An empty value or $HOME itself means the directory is disabled.
        if value ~= "" and value ~= home then
          dir = value
        end
        break
      end
    end
  end
  cachedDocumentsDir = dir or (home .. "/Documents")
  return cachedDocumentsDir
end

local function isDir(path)
  local info = noctalia.fileInfo(path)
  return info ~= nil and info.isDir
end

-- Whether any filesystem entry (file or directory) exists at `path`.
function M.exists(path)
  return noctalia.fileExists(path) or noctalia.fileInfo(path) ~= nil
end

-- Existing and not a directory. The host file API only reports `isDir`, so
-- directories are the one special file type it can tell apart.
function M.isFile(path)
  local info = noctalia.fileInfo(path)
  return info ~= nil and not info.isDir
end

-- Whether `name` is a valid single-file note name typed by the user: no
-- separators, control characters or leading dot. Returns false for "".
function M.validNoteName(name)
  if type(name) ~= "string" or name == "" then
    return false
  end
  if name:sub(1, 1) == "." or name:find("%c") then
    return false
  end
  if name:find("/", 1, true) or name:find("\\", 1, true) then
    return false
  end
  return true
end

-- Cuts `text` to at most `maxBytes` without splitting a UTF-8 sequence.
function M.clipBytes(text, maxBytes)
  if maxBytes <= 0 then
    return ""
  end
  if #text <= maxBytes then
    return text
  end
  local cut = math.min(maxBytes, #text)
  while cut > 0 do
    local byte = text:byte(cut + 1)
    if byte == nil or byte < 0x80 or byte >= 0xC0 then
      break
    end
    cut -= 1
  end
  return text:sub(1, cut)
end

-- One directory fingerprint per second, shared by the list and the editor.
-- Both poll the same folder, so stat()ing every note twice a second is
-- wasted work: the editor asks for the same signature the list already
-- computed and gets the cached value.
local signatureKey = nil
local signatureAt = nil
local signatureValue = ""
local SIGNATURE_TTL_MS = 900

-- Drops the cached fingerprint so the next signature() reads the folder again.
-- Entries call this when they open, where a fingerprint cached before an
-- outside change would become the baseline for spotting the next one.
function M.invalidateSignature()
  signatureKey = nil
  signatureAt = nil
  signatureValue = ""
end

-- Fingerprint of the note files in `dir` for `suffixes`: name, mtime and size
-- of every listed note (directories and hidden files are ignored, matching the
-- list). The cache key includes the suffixes so callers with different
-- configured extensions never share a stale value.
function M.signature(dir, suffixes)
  if dir == "" then
    return ""
  end
  local key = dir .. "\0" .. table.concat(suffixes or {}, "\0")
  local now = noctalia.nowMs()
  if signatureKey == key and signatureAt ~= nil and now - signatureAt < SIGNATURE_TTL_MS then
    return signatureValue
  end
  local parts = {}
  local list = noctalia.listDir(dir)
  if list ~= nil then
    for _, name in ipairs(list) do
      if M.isNoteFileName(name, suffixes) then
        local info = noctalia.fileInfo(dir .. "/" .. name)
        -- A directory named like a note is not listed, so it must not keep
        -- changing the fingerprint either.
        if info == nil or not info.isDir then
          local mtime = info ~= nil and info.mtime or 0
          local size = info ~= nil and info.size or 0
          table.insert(parts, name .. ":" .. tostring(mtime) .. ":" .. tostring(size))
        end
      end
    end
  end
  table.sort(parts)
  signatureKey = key
  signatureAt = now
  signatureValue = table.concat(parts, "|")
  return signatureValue
end

-- The configured note extensions as suffixes (".md", ...), in order. Falls back
-- to md when the setting names none or names an unsafe suffix (a path
-- separator, control character, leading dot or overlong token); `invalid`
-- tells the caller to warn.
function M.extensions()
  local raw = noctalia.string.trim(noctalia.getConfig("extension") or "")
  local suffixes = {}
  local invalid = false
  for ext in raw:gmatch("[^,%s]+") do
    local clean = ext:gsub("^%.", "")
    if clean ~= "" and #clean <= 64 and clean:sub(1, 1) ~= "."
      and not clean:find("[/\\%c]") then
      table.insert(suffixes, "." .. clean)
    else
      invalid = true
    end
  end
  if #suffixes == 0 or invalid then
    return { ".md" }, true
  end
  return suffixes, false
end

-- The configured suffix `file` ends with, or nil when it matches none.
function M.matchSuffix(file, suffixes)
  for _, s in ipairs(suffixes) do
    if #file > #s and file:sub(-#s) == s then
      return s
    end
  end
  return nil
end

function M.displayName(file, suffixes)
  local s = M.matchSuffix(file, suffixes)
  return s ~= nil and file:sub(1, #file - #s) or file
end

-- Whether `name` is a note file name the list shows: a configured suffix, not
-- hidden.
function M.isNoteFileName(name, suffixes)
  return M.matchSuffix(name, suffixes) ~= nil and name:sub(1, 1) ~= "."
end

-- Names of the note files in `dir`: configured suffix, not hidden, and not a
-- directory that happens to carry a note suffix.
function M.listNoteFiles(dir, suffixes)
  local out = {}
  local list = noctalia.listDir(dir)
  if list ~= nil then
    for _, name in ipairs(list) do
      if M.isNoteFileName(name, suffixes) then
        local info = noctalia.fileInfo(dir .. "/" .. name)
        if info ~= nil and not info.isDir then
          table.insert(out, name)
        end
      end
    end
  end
  return out
end

-- Whether `name` is a complete existing-style note file name: safe single-file
-- name, within NAME_MAX, with one of the configured suffixes.
function M.validNoteFileName(name, suffixes)
  return M.validNoteName(name)
    and #name <= M.MAX_FILENAME_BYTES
    and M.isNoteFileName(name, suffixes)
end

-- Turns a typed name into a note file name: trimmed, validated, and given
-- `fallbackSuffix` unless it already carries a configured suffix. Returns nil
-- when the name is not usable or the resulting file name is too long.
function M.fileNameFor(raw, suffixes, fallbackSuffix)
  local name = noctalia.string.trim(raw or "")
  if not M.validNoteName(name) then
    return nil
  end
  if M.matchSuffix(name, suffixes) == nil then
    name = name .. fallbackSuffix
  end
  if #name > M.MAX_FILENAME_BYTES then
    return nil
  end
  return name
end

local tempSeq = 0
local TEMP_PREFIX = ".notes-tmp-"
local TEMP_NAME_PATTERN = "^%.notes%-tmp%-%d+%-%d+$"

-- Writes through a hidden sibling temp file and renames it into place, so a
-- crash mid-write cannot truncate an existing note. The temp name is unique
-- per write, not derived from the target name (long note names stay short and
-- a leftover file cannot block a save). A failed write leaves the old file
-- untouched; a failed rename removes the temp copy.
function M.writeFileAtomic(path, content)
  local dir, name = path:match("^(.*)/([^/]+)$")
  if dir == nil or name == nil then
    return noctalia.writeFile(path, content)
  end
  local temp
  repeat
    tempSeq += 1
    temp = dir .. "/" .. TEMP_PREFIX .. tostring(noctalia.nowMs()) .. "-" .. tostring(tempSeq)
  until not M.exists(temp)
  local ok, err = noctalia.writeFile(temp, content)
  if not ok then
    return false, err
  end
  local moved, moveErr = noctalia.renameFile(temp, path)
  if not moved then
    noctalia.removeFile(temp)
    return false, moveErr
  end
  return true
end

-- Removes temp files left by a crash between the write and rename. Only names
-- this plugin created are touched.
function M.cleanupTempFiles(dir)
  if dir == nil or dir == "" then
    return
  end
  local list = noctalia.listDir(dir)
  if list == nil then
    return
  end
  for _, name in ipairs(list) do
    if name:match(TEMP_NAME_PATTERN) then
      noctalia.removeFile(dir .. "/" .. name)
    end
  end
end

function M.resolveNotesDir()
  local configured = noctalia.getConfig("notes_dir") or ""
  if configured == "" then
    configured = DEFAULT_NOTES_DIR
  end
  if configured == DEFAULT_NOTES_DIR then
    local resolved = documentsDir() .. "/Notes"
    local legacy = noctalia.expandPath(LEGACY_NOTES_DIR)
    if resolved ~= legacy and not isDir(resolved) and isDir(legacy) then
      return legacy
    end
    return resolved
  end
  local rest = configured:match("^%$XDG_DOCUMENTS_DIR(.*)$")
  if rest ~= nil and (rest == "" or rest:sub(1, 1) == "/") then
    configured = documentsDir() .. rest
  end
  return noctalia.expandPath(configured)
end

return M
