--!nonstrict
local M = {}
local utils = require("./utils.luau")
local flags = require("./flags.luau")

local sw = {
    state = "IDLE",
    elapsed = 0,
    startedAt = 0,
    flags = {},
    nextFlagId = 1,
}

local VALID_STATES = { IDLE = true, PAUSED = true, RUNNING = true }

local persist = function() end
function M.setPersistCallback(cb)
    persist = cb or function() end
end

local function liveElapsed()
    if sw.state == "RUNNING" then
        return math.max(0, sw.elapsed + (utils.now() - sw.startedAt))
    end
    return sw.elapsed
end

function M.serialize()
    return {
        state = sw.state,
        elapsed = sw.elapsed,
        startedAt = sw.startedAt,
        flags = sw.flags,
        nextFlagId = sw.nextFlagId,
    }
end

local function snapshot()
    local live = liveElapsed()
    return {
        state = sw.state,
        elapsed = live,
        display = utils.fmtTime(live),
        flags = sw.flags,
    }
end

function M.publish()
    noctalia.state.set("timer.sw", snapshot())
end

function M.getState()
    return sw.state
end

function M.start()
    if sw.state == "IDLE" or sw.state == "PAUSED" then
        sw.startedAt = utils.now()
        sw.state = "RUNNING"
        persist()
    end
end

function M.pause()
    if sw.state == "RUNNING" then
        sw.elapsed = sw.elapsed + (utils.now() - sw.startedAt)
        sw.state = "PAUSED"
        persist()
    end
end

function M.reset()
    sw.state = "IDLE"
    sw.elapsed = 0
    sw.startedAt = 0
    sw.flags = {}
    sw.nextFlagId = 1
    persist()
end

function M.flag(name)
    local live = liveElapsed()
    if flags.add(sw, name, { elapsed = live, display = utils.fmtTime(live) }) then
        persist()
    end
end

function M.renameFlag(id, newName)
    if flags.rename(sw, id, newName) then
        persist()
    end
end

function M.tick()
    if sw.state == "RUNNING" then
        M.publish()
    end
end

function M.load(saved)
    if type(saved) ~= "table" or type(saved.stopwatch) ~= "table" then
        return false
    end
    local d = saved.stopwatch
    local state = VALID_STATES[d.state] and d.state or "IDLE"
    local elapsed = math.max(0, math.floor(tonumber(d.elapsed) or 0))
    local startedAt = math.floor(tonumber(d.startedAt) or 0)
    sw.flags, sw.nextFlagId = flags.sanitize(d.flags, d.nextFlagId)

    local changed = false
    if state == "RUNNING" then
        if startedAt > 0 then
            sw.state = "RUNNING"
            sw.elapsed = elapsed
            sw.startedAt = startedAt
        else
            sw.state = elapsed > 0 and "PAUSED" or "IDLE"
            sw.elapsed = elapsed
            sw.startedAt = 0
            changed = true
        end
    elseif state == "PAUSED" then
        if elapsed > 0 then
            sw.state = "PAUSED"
            sw.elapsed = elapsed
            sw.startedAt = 0
        else
            sw.state = "IDLE"
            sw.elapsed = 0
            sw.startedAt = 0
            changed = true
        end
    else
        sw.state = "IDLE"
        sw.elapsed = 0
        sw.startedAt = 0
    end
    return changed
end

return M
