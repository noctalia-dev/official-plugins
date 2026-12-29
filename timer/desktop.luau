--!nonstrict
-- Countdown Timer & Unified Desktop Widget — [[desktop_widget]] client.
--
-- Reflects state from the headless timer service and allows mouse-based control.
-- Modes:
--   - "timer" (default): Countdown Timer
--   - "stopwatch": Stopwatch with lap tracking
--   - "pomodoro": Pomodoro with focus/break cycle
--   - "smart": Automatically shows the active mode

local desktopTimer = require("./src/desktop/timer.luau")
local desktopSw = require("./src/desktop/stopwatch.luau")
local desktopPomo = require("./src/desktop/pomodoro.luau")
local common = require("./src/desktop/common.luau")

local mode = noctalia.getConfig("mode") or "timer"
local color = noctalia.getConfig("color") or "primary"
local showHeader = noctalia.getConfig("show_header") ~= false
local showProgress = noctalia.getConfig("show_progress") ~= false
local showFlags = noctalia.getConfig("show_flags") == true
local showAdjust = noctalia.getConfig("show_adjust") ~= false
local adjustSteps = noctalia.getConfig("desktop_adjust_steps")
local showControls = noctalia.getConfig("show_controls") ~= false
local showDots = noctalia.getConfig("show_dots") ~= false

local tmr = { state = "IDLE", remaining = 0, duration = 0, display = "00:00", flags = {} }
local sw = { state = "IDLE", elapsed = 0, display = "00:00", flags = {} }
local pomo = { state = "IDLE", remaining = 1500, duration = 1500, display = "25:00", stageLabel = noctalia.tr("pomo.stage.work") }
local ringing = nil

local DEFAULT_ORDER = "timer,sw,pomo"
local KNOWN = { timer = true, sw = true, pomo = true }
local orderCache = { key = nil, list = nil }

local function getPriorityList()
    local raw = noctalia.getConfig("priority_order")
    if raw == orderCache.key and orderCache.list then
        return orderCache.list
    end
    local function parse(str)
        local list, seen = {}, {}
        for item in string.gmatch(str, "[^,]+") do
            if not KNOWN[item] or seen[item] then
                return nil
            end
            seen[item] = true
            table.insert(list, item)
        end
        return #list == 3 and list or nil
    end
    local list = (type(raw) == "string" and parse(raw)) or parse(DEFAULT_ORDER)
    orderCache.key, orderCache.list = raw, list
    return list
end

local function isModeActive(k)
    if k == "timer" then
        return tmr.state == "RUNNING" or tmr.state == "PAUSED" or tmr.state == "DONE"
    elseif k == "pomo" then
        return pomo.state == "RUNNING" or pomo.state == "PAUSED" or pomo.state == "DONE" or pomo.waiting
    elseif k == "sw" then
        return sw.state == "RUNNING" or sw.state == "PAUSED"
    end
    return false
end

local function render()
    local resolvedMode = mode

    if resolvedMode == "smart" then
        local order = getPriorityList()
        if type(ringing) == "table" and ringing.mode then
            resolvedMode = ringing.mode
        else
            resolvedMode = order[1]
            for _, k in ipairs(order) do
                if isModeActive(k) then
                    resolvedMode = k
                    break
                end
            end
        end
    end

    local showRing = type(ringing) == "table"
        and (
            mode == "smart"
            or ringing.mode == "alarm"
            or (mode == "timer" and ringing.mode == "timer")
            or (mode == "pomodoro" and ringing.mode == "pomo")
        )

    local tree
    if showRing then
        tree = common.ringBanner(ringing)
    elseif resolvedMode == "stopwatch" or resolvedMode == "sw" then
        tree = desktopSw.render(sw, { color = color, showHeader = showHeader, showFlags = showFlags, showControls = showControls })
    elseif resolvedMode == "pomodoro" or resolvedMode == "pomo" then
        tree = desktopPomo.render(pomo, ringing, {
            color = color,
            showHeader = showHeader,
            showProgress = showProgress,
            showAdjust = showAdjust,
            adjustSteps = adjustSteps,
            showControls = showControls,
            showDots = showDots,
        })
    else
        tree = desktopTimer.render(tmr, ringing, {
            color = color,
            showHeader = showHeader,
            showProgress = showProgress,
            showFlags = showFlags,
            showAdjust = showAdjust,
            adjustSteps = adjustSteps,
            showControls = showControls,
        })
    end

    desktopWidget.render(ui.column({
        padding = 12,
        align = "center",
        justify = "center",
    }, { tree }))
end

noctalia.state.watch("timer.timer", function(v)
    if v then
        tmr = v
    end
    render()
end)

noctalia.state.watch("timer.sw", function(v)
    if v then
        sw = v
    end
    render()
end)

noctalia.state.watch("timer.pomo", function(v)
    if v then
        pomo = v
    end
    render()
end)

noctalia.state.watch("timer.ringing", function(v)
    ringing = v
    render()
end)

tmr = noctalia.state.get("timer.timer") or tmr
sw = noctalia.state.get("timer.sw") or sw
pomo = noctalia.state.get("timer.pomo") or pomo
ringing = noctalia.state.get("timer.ringing")

render()
