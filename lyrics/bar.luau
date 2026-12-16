--!nonstrict
-- A compact client of the lyrics service. Playback comes from the host, so
-- extra bar placements never poll MPRIS or make their own lyrics requests.

local playback = require("./playback.luau")

local WIDTH = math.clamp(noctalia.getConfig("width") or 320, 100, 1000)
local AUTO_SIZE = noctalia.getConfig("auto_size") == true
local MAX_WIDTH = math.clamp(noctalia.getConfig("max_width") or 500, 100, 1000)
local MIN_WIDTH = math.clamp(noctalia.getConfig("min_width") or 100, 100, MAX_WIDTH)
local SHOW_GLYPH = noctalia.getConfig("show_glyph") ~= false
local DISPLAY_MODE = noctalia.getConfig("display_mode") or "toggle"
local TRACK_FALLBACK = DISPLAY_MODE ~= "track" and noctalia.getConfig("track_fallback") == true
local COLOR = noctalia.getConfig("color") or "on_surface_variant"
local ACTIVE_COLOR = noctalia.getConfig("active_color") or "primary"
local HIDE_WHEN_NO_MEDIA = noctalia.getConfig("hide_when_no_media") ~= false
local HIDE_WHEN_IDLE = noctalia.getConfig("hide_when_idle") == true
local HIDE_WHEN_LOADING = noctalia.getConfig("hide_when_loading") == true
local HIDE_WHEN_NO_LYRICS = noctalia.getConfig("hide_when_no_lyrics") == true
local IDLE_INTERVAL_MS = 250
local ANIMATION_INTERVAL_MS = 33
local LEAD_MS = ANIMATION_INTERVAL_MS
local HOLD_MS = 2 * ANIMATION_INTERVAL_MS

local lyrics = nil
local lineRanges, lastWordEnd = {}, {}
local shownLine = nil
local showTrack = DISPLAY_MODE == "track"
local visible = true
local intervalMs = 0
local lastTooltip = nil
local rendered = nil

local function trackText(player)
  local title = player.title ~= "" and player.title or player.identity
  local artist = table.concat(player.artists or {}, ", ")
  return if artist ~= "" then title .. " — " .. artist else title
end

local function render(text, ranges, progress, isLyric, playing, vertical)
  if vertical then
    text, ranges, progress, isLyric = "", nil, 0, false
  end
  -- Keep the retained label and its shaping intact when only the fill changes.
  local roundedProgress = math.floor(progress * 10000 + 0.5)
  if rendered
    and rendered.text == text
    and rendered.ranges == ranges
    and rendered.progress == roundedProgress
    and rendered.isLyric == isLyric
    and rendered.playing == playing
    and rendered.vertical == vertical
  then
    return
  end
  rendered = {
    text = text,
    ranges = ranges,
    progress = roundedProgress,
    isLyric = isLyric,
    playing = playing,
    vertical = vertical,
  }
  local children = {}
  if SHOW_GLYPH or vertical then
    table.insert(children, ui.glyph({
      key = "glyph",
      name = "microphone-2",
      color = playing and ACTIVE_COLOR or COLOR,
    }))
  end
  if not vertical then
    -- Auto size uses the label's measured width, capped so long lines still ellipsize.
    local textWidth = (if AUTO_SIZE then MAX_WIDTH else WIDTH) - (SHOW_GLYPH and 24 or 0)
    table.insert(children, ui.fillLabel({
      key = "line",
      text = text,
      width = if AUTO_SIZE then nil else textWidth,
      maxWidth = textWidth,
      color = isLyric and COLOR or "on_surface",
      fillColor = ACTIVE_COLOR,
      fillRanges = ranges,
      fillProgress = progress,
    }))
  end
  barWidget.render(ui.row({
    width = if vertical or AUTO_SIZE then nil else WIDTH,
    minWidth = if not vertical and AUTO_SIZE then MIN_WIDTH else nil,
    gap = 8,
    align = "center",
    opacity = playing and 1 or 0.65,
  }, children))
end

local function refresh()
  local player = noctalia.mediaPlayer()
  local hasTrack = player ~= nil
    and player.status ~= "Stopped"
    and (player.title ~= "" or string.sub(player.url, 1, 7) == "file://")
  local playing = hasTrack and player.status == "Playing" or false
  local status = hasTrack and playback.appliesTo(lyrics, player) and lyrics.status or nil
  local lines = lyrics and lyrics.lines or {}
  local plain = lyrics and lyrics.plain or {}
  local loading = hasTrack and (status == nil or status == "idle" or status == "loading")
  local noLyrics = status == "not_found"
    or (status == "ready" and (lyrics.instrumental or (#lines == 0 and #plain == 0)))
  local nextVisible = (not HIDE_WHEN_NO_MEDIA or player ~= nil)
    and (not HIDE_WHEN_IDLE or playing)
    and (not HIDE_WHEN_LOADING or not loading)
    and (not HIDE_WHEN_NO_LYRICS or not noLyrics)
  if nextVisible ~= visible then
    visible = nextVisible
    barWidget.setVisible(visible)
  end

  local vertical = barWidget.isVertical()
  local text = ""
  local nextText = nil
  local ranges = nil
  local progress = 0
  local isLyric = false
  local wakeMs = IDLE_INTERVAL_MS
  local current = nil

  if not hasTrack then
    text = noctalia.tr("status.nothing-playing")
  elseif status == nil or status == "idle" or status == "loading" then
    text = noctalia.tr("status.loading")
  elseif status == "not_found" or status == "offline" or status == "error" then
    text = noctalia.tr("status." .. status)
  elseif lyrics.instrumental then
    text = noctalia.tr("status.instrumental")
  elseif #lines > 0 then
    local positionMs = player.positionMs + (lyrics.offsetMs or 0)
    current = playback.selectLine(lines, positionMs, shownLine, lastWordEnd, LEAD_MS, HOLD_MS)
    local index = current or 1
    local line = lines[index]
    text = line.text
    isLyric = text ~= ""
    if current and isLyric then
      progress = playback.lineProgress(lines, current, positionMs, LEAD_MS, HOLD_MS)
      ranges = lineRanges[current] or nil
      local segments = ranges and #ranges / 2 or 1
      if visible and not vertical and not showTrack and playing and (player.rate or 1) > 0 and progress < segments then
        wakeMs = ANIMATION_INTERVAL_MS
      end
    end
    if text == "" then
      text = noctalia.tr("status.interlude")
    end
    local upcoming = lines[if current then current + 1 else 1]
    if upcoming then
      nextText = upcoming.text ~= "" and upcoming.text or nil
      if playing and (player.rate or 1) > 0 and wakeMs ~= ANIMATION_INTERVAL_MS then
        local handover = upcoming.timeMs - LEAD_MS
        local wordsEnd = current and lastWordEnd[current]
        if wordsEnd then
          handover = math.max(handover, wordsEnd + HOLD_MS)
        end
        wakeMs = math.clamp(math.ceil((handover - positionMs) / (player.rate or 1)), 16, IDLE_INTERVAL_MS)
      end
    end
  elseif #plain > 0 then
    text = plain[1]
    isLyric = true
    nextText = plain[2]
  else
    text = noctalia.tr("status.not_found")
  end
  shownLine = current

  local tooltip = {}
  local track = hasTrack and trackText(player) or ""
  if track ~= "" then
    table.insert(tooltip, track)
    table.insert(tooltip, "")
  end
  table.insert(tooltip, text)
  if nextText then
    table.insert(tooltip, noctalia.tr("bar.next", { text = nextText }))
  end
  if DISPLAY_MODE == "toggle" then
    table.insert(tooltip, "")
    table.insert(tooltip, noctalia.tr(if showTrack then "bar.show_lyrics" else "bar.show_track"))
  end
  local tooltipText = table.concat(tooltip, "\n")
  if tooltipText ~= lastTooltip then
    lastTooltip = tooltipText
    barWidget.setTooltip(tooltipText)
  end

  local unavailable = loading or noLyrics or status == "offline" or status == "error"
  if (showTrack or (TRACK_FALLBACK and unavailable)) and hasTrack then
    text, ranges, progress, isLyric = track, nil, 0, false
  end
  if visible then
    render(text, ranges, progress, isLyric, playing, vertical)
  end
  if wakeMs ~= intervalMs then
    intervalMs = wakeMs
    noctalia.setUpdateInterval(wakeMs)
  end
end

function update()
  refresh()
end

function onClick()
  if DISPLAY_MODE == "toggle" then
    showTrack = not showTrack
    refresh()
  end
end

noctalia.state.watch("lyrics", function(value)
  lyrics = value
  lineRanges, lastWordEnd = playback.prepare(value and value.lines or {})
  shownLine = nil
  refresh()
end)

lyrics = noctalia.state.get("lyrics")
lineRanges, lastWordEnd = playback.prepare(lyrics and lyrics.lines or {})
refresh()
