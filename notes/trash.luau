--!nonstrict
-- Staging for the last deleted note. Deleting moves the file into `.notes-trash/`
-- (atomic on the same filesystem) so the inline Undo bar can put it back; the
-- staged copy is removed when the undo window expires, the panel closes, or
-- another delete replaces it.

local dirs = require("./dirs.luau")

local M = {}

local UNDO_MS = 8000
local pending = nil -- { file, trash, pinned, expires }

local function trashDir(dir)
  return dir .. "/.notes-trash"
end

local function uniqueTrashPath(dir, file)
  local prefix = noctalia.formatTime("%Y-%m-%d %H.%M.%S") .. " - "
  local function nameFor(counter)
    local extra = counter > 1 and (" (" .. tostring(counter) .. ")") or ""
    local limit = dirs.MAX_FILENAME_BYTES - #prefix - #extra
    return prefix .. dirs.clipBytes(file, math.max(0, limit)) .. extra
  end
  local counter = 1
  local name = nameFor(counter)
  local path = trashDir(dir) .. "/" .. name
  while dirs.exists(path) do
    counter += 1
    name = nameFor(counter)
    path = trashDir(dir) .. "/" .. name
  end
  return path
end

-- Drops the staged copy of the previous delete (if any).
function M.finalize()
  local entry = pending
  pending = nil
  if entry ~= nil and entry.trash ~= nil then
    noctalia.removeFile(entry.trash)
  end
end

local function isStagedName(name)
  return name:match("^%d%d%d%d%-%d%d%-%d%d %d%d%.%d%d%.%d%d - ") ~= nil
end

-- Removes staged leftovers from an earlier panel lifetime. Called when the
-- panel opens; a normal close already finalized through M.finalize(). Only
-- files matching the timestamped staging pattern are touched, so a user's
-- unrelated files in the same directory are never deleted.
function M.clean(dir)
  pending = nil
  if dir == nil or dir == "" then
    return
  end
  local list = noctalia.listDir(trashDir(dir))
  if list ~= nil then
    for _, name in ipairs(list) do
      local path = trashDir(dir) .. "/" .. name
      if isStagedName(name) and dirs.isFile(path) then
        noctalia.removeFile(path)
      end
    end
  end
end

-- Moves `file` into the trash. Returns true, or nil and an error. A file that
-- is already gone is treated as deleted (nothing to stage).
function M.delete(dir, file, pinned)
  M.finalize()
  local path = dir .. "/" .. file
  if not dirs.exists(path) then
    return true
  end
  if not dirs.isFile(path) then
    return nil, noctalia.tr("invalid_name")
  end
  local ok, err = noctalia.mkdirAll(trashDir(dir))
  if not ok then
    return nil, err
  end
  local dest = uniqueTrashPath(dir, file)
  local moved, moveErr = noctalia.renameFile(path, dest)
  if not moved then
    return nil, moveErr
  end
  pending = {
    file = file,
    trash = dest,
    pinned = pinned == true,
    expires = noctalia.nowMs() + UNDO_MS,
  }
  return true
end

-- The delete waiting for undo, or nil.
function M.pending()
  return pending
end

-- A stable identity for the list tree cache while the undo bar is shown.
function M.key()
  if pending == nil then
    return ""
  end
  return pending.trash .. "\0" .. tostring(pending.expires)
end

-- Hides the bar and deletes the staged copy once the window has elapsed.
-- Returns true when that happened, so the caller can re-render.
function M.expire(now)
  if pending ~= nil and (now or noctalia.nowMs()) >= pending.expires then
    M.finalize()
    return true
  end
  return false
end

-- Restores the staged note. Returns the restored entry, or nil and "exists"
-- when a note with that name appeared in the meantime, or nil and an error.
function M.undo(dir)
  local entry = pending
  if entry == nil or entry.trash == nil then
    return nil, "none"
  end
  local target = dir .. "/" .. entry.file
  if dirs.exists(target) then
    return nil, "exists"
  end
  if not dirs.isFile(entry.trash) then
    pending = nil
    return nil, "missing"
  end
  local ok, err = noctalia.renameFile(entry.trash, target)
  if not ok then
    return nil, err
  end
  pending = nil
  return entry
end

return M
