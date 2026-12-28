-- SPDX-License-Identifier: MIT
-- Decode large JSON containers cooperatively, keeping native decode calls small.
-- Strings, numbers, escapes and small subtrees still use Noctalia's JSON decoder.
local M = {}
M.maxBytes = 8 * 1024 * 1024
M.chunkBytes = 8192

function M.decode(text, pause, decode)
  decode = decode or noctalia.json.decode
  if type(text) ~= "string" or #text > M.maxBytes then
    error(noctalia.tr("error.catalogue_json_size"), 0)
  end
  local pos, length, scanned = 1, #text, 0
  local function advance()
    pos += 1
    scanned += 1
    if scanned >= 1024 then
      scanned = 0
      pause()
    end
  end
  local function whitespace()
    while pos <= length do
      local byte = text:byte(pos)
      if byte ~= 32 and byte ~= 9 and byte ~= 10 and byte ~= 13 then
        break
      end
      advance()
    end
  end
  local function expect(byte)
    whitespace()
    if text:byte(pos) ~= byte then
      error(noctalia.tr("error.catalogue_json_at", { byte = tostring(pos) }), 0)
    end
    advance()
  end

  -- Find a small complete value. Large containers are traversed recursively;
  -- a single oversized scalar is rejected instead of blocking a callback.
  local function smallValue(nesting)
    local start = pos
    local chunk = text:sub(start, start + M.chunkBytes - 1)
    local first = chunk:byte(1)
    local container = first == 123 or first == 91
    if not container and first ~= 34 then
      local boundary = chunk:find("[,%]%}%s]")
      local finish = boundary and boundary - 1 or #chunk
      if finish == 0 or (not boundary and start + finish <= length) then
        return nil
      end
      pos = start + finish
      return pos - 1
    end
    local cursor, depth, quoted, tokens = 1, 0, false, 0
    while cursor <= #chunk do
      -- Search bounded strings in native code instead of walking every byte in Luau.
      local at = chunk:find(quoted and '["\\]' or '["%[%]{}]', cursor)
      if not at then
        return nil
      end
      local byte = chunk:byte(at)
      cursor = at + 1
      if quoted then
        if byte == 92 then
          cursor += 1
        else
          quoted = false
        end
      elseif byte == 34 then
        quoted = true
      elseif byte == 123 or byte == 91 then
        depth += 1
        if nesting + depth > 64 then
          error(noctalia.tr("error.catalogue_json_depth"), 0)
        end
      else
        depth -= 1
      end
      if not quoted and ((container and depth == 0) or first == 34) then
        pos = start + at
        return pos - 1
      end
      tokens += 1
      if tokens % 64 == 0 then
        pause()
      end
    end
    return nil
  end

  local value
  value = function(depth)
    if depth > 64 then
      error(noctalia.tr("error.catalogue_json_depth"), 0)
    end
    whitespace()
    local start, first = pos, text:byte(pos)
    local finish = smallValue(depth)
    if finish then
      pause()
      local decoded, err = decode(text:sub(start, finish))
      if err then
        error(err, 0)
      end
      return decoded
    end
    if first ~= 123 and first ~= 91 then
      error(noctalia.tr("error.catalogue_json_value", { byte = tostring(start) }), 0)
    end
    advance()
    local out, index = {}, 0
    local closing = first == 123 and 125 or 93
    whitespace()
    if text:byte(pos) == closing then
      advance()
      return out
    end
    while true do
      local key
      if first == 123 then
        whitespace()
        if text:byte(pos) ~= 34 then
          error(noctalia.tr("error.catalogue_json_at", { byte = tostring(pos) }), 0)
        end
        key = value(depth + 1)
        expect(58)
      else
        index += 1
        key = index
      end
      out[key] = value(depth + 1)
      whitespace()
      if text:byte(pos) == closing then
        advance()
        return out
      end
      expect(44)
    end
  end
  local result = value(0)
  whitespace()
  if pos <= length then
    error(noctalia.tr("error.catalogue_json_trailing", { byte = tostring(pos) }), 0)
  end
  return result
end

return M
