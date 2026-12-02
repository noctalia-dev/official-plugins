--!nonstrict
-- Shared playback timing for the desktop and bar widgets. No lookups or timers.

local M = {}
local BACKWARD_SLACK_MS = 500

function M.appliesTo(lyrics, player)
  return lyrics ~= nil
    and lyrics.key ~= ""
    and lyrics.busName == player.busName
    and (lyrics.trackId == player.trackId or lyrics.title == player.title)
end

function M.prepare(lines)
  local ranges, lastWordEnd = {}, {}
  for i, line in lines do
    local words = line.words
    if words and #words > 0 then
      local segments = table.create(#words * 2)
      for _, word in words do
        table.insert(segments, word.first)
        table.insert(segments, word.last)
      end
      ranges[i] = segments
      lastWordEnd[i] = words[#words].endMs
    else
      ranges[i] = false
      lastWordEnd[i] = false
    end
  end
  return ranges, lastWordEnd
end

-- Index of the last line due at positionMs, or nil before the first line.
function M.dueLine(lines, positionMs)
  local low, high = 1, #lines
  local found = nil
  while low <= high do
    local mid = (low + high) // 2
    if lines[mid].timeMs <= positionMs then
      found = mid
      low = mid + 1
    else
      high = mid - 1
    end
  end
  return found
end

-- Keep a word-timed line until its last word has been shown filled. Small
-- position corrections must not bounce backwards; a real seek still does.
function M.selectLine(lines, positionMs, shown, lastWordEnd, leadMs, holdMs)
  local target = M.dueLine(lines, positionMs + leadMs)
  if shown and shown <= #lines then
    local backwards = target == nil or target < shown
    if backwards and positionMs + leadMs >= lines[shown].timeMs - BACKWARD_SLACK_MS then
      return shown
    end
    local wordsEnd = lastWordEnd[shown]
    if target and target > shown and wordsEnd and positionMs < wordsEnd + holdMs then
      return shown
    end
  end
  return target
end

-- Whole words plus the fraction being sung, or an approximate line sweep that
-- finishes early enough for the filled line to be seen before the next one.
function M.lineProgress(lines, index, positionMs, leadMs, holdMs)
  local line = lines[index]
  local words = line.words
  if words and #words > 0 then
    for i, word in words do
      if positionMs < word.startMs then
        return i - 1
      end
      if positionMs < word.endMs then
        return i - 1 + (positionMs - word.startMs) / (word.endMs - word.startMs)
      end
    end
    return #words
  end
  local nextLine = lines[index + 1]
  local finish = line.endMs or (nextLine and nextLine.timeMs)
  if not finish or finish <= line.timeMs then
    return 1
  end
  local early = math.clamp(leadMs + holdMs, 0, (finish - line.timeMs) // 2)
  return math.clamp((positionMs - line.timeMs) / (finish - early - line.timeMs), 0, 1)
end

return M
