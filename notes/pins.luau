--!nonstrict
-- The pinned-notes sidecar (.pinned.json) next to the notes.
--
-- Both panels read it: the list to order its rows, the editor to keep a pin
-- with its note across a rename. Entries share no Lua memory, so the file is
-- the source of truth.

local dirs = require("./dirs.luau")

local M = {}

local FILENAME = ".pinned.json"
local lastInvalidRaw = nil
local warnedUnreadable = false

local function path(dir)
  return dir .. "/" .. FILENAME
end

local function warnInvalid(raw)
  if lastInvalidRaw == raw then
    return
  end
  lastInvalidRaw = raw
  noctalia.notifyError(noctalia.tr("title"), noctalia.tr("pins_invalid"))
end

-- filename -> true for every pinned note in `dir`.
function M.load(dir)
  local out = {}
  local target = path(dir)
  local raw = noctalia.readFile(target)
  if raw ~= nil then
    if raw ~= "" then
      local decoded = noctalia.json.decode(raw)
      if type(decoded) == "table" then
        for name, value in pairs(decoded) do
          if type(name) == "string" and value == true then
            out[name] = true
          end
        end
      else
        warnInvalid(raw)
      end
    end
  elseif dirs.exists(target) and not warnedUnreadable then
    warnedUnreadable = true
    noctalia.notifyError(noctalia.tr("title"), noctalia.tr("pins_invalid"))
  end
  return out
end

function M.save(dir, pins)
  local target = path(dir)
  local existing = noctalia.readFile(target)
  if existing == nil then
    if dirs.exists(target) then
      noctalia.notifyError(noctalia.tr("title"), noctalia.tr("pins_invalid"))
      return false
    end
  elseif existing ~= "" and type(noctalia.json.decode(existing)) ~= "table" then
    -- Never overwrite a sidecar we cannot understand; the user can inspect or
    -- remove it without losing the records inside.
    noctalia.notifyError(noctalia.tr("title"), noctalia.tr("pins_invalid"))
    return false
  end
  local encoded, encodeErr = noctalia.json.encode(pins)
  if encoded == nil then
    noctalia.notifyError(noctalia.tr("title"), encodeErr or noctalia.tr("save_failed"))
    return false
  end
  local ok, err = dirs.writeFileAtomic(target, encoded)
  if not ok then
    noctalia.notifyError(noctalia.tr("title"), err or noctalia.tr("save_failed"))
    return false
  end
  return true
end

-- Drops the pin of a deleted note.
function M.remove(dir, name)
  local pins = M.load(dir)
  if pins[name] == nil then
    return true
  end
  pins[name] = nil
  return M.save(dir, pins)
end

-- Moves the pin from `from` to `to` after a rename.
function M.rename(dir, from, to)
  local pins = M.load(dir)
  if pins[from] == nil then
    return true
  end
  pins[from] = nil
  pins[to] = true
  return M.save(dir, pins)
end

return M
