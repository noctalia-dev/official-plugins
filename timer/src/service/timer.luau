--!nonstrict
local M = {}
local utils = require("./utils.luau")
local ring = require("./ring.luau")
local flags = require("./flags.luau")
local tr = noctalia.tr

local tmr = {
    state = "IDLE",
    remaining = 0,
    duration = 0,
    endsAt = 0,
    flags = {},
    nextFlagId = 1,
}

local MAX_SECONDS = utils.MAX_SECONDS
local VALID_STATES = { IDLE = true, PAUSED = true, RUNNING = true, DONE = true }

local persist = function() end
function M.setPersistCallback(cb)
    persist = cb or function() end
end

local function liveRemaining()
    if tmr.state == "RUNNING" then
        return math.min(MAX_SECONDS, math.max(0, tmr.endsAt - utils.now()))
    end
    return tmr.remaining
end

function M.serialize()
    return {
        state = tmr.state,
        remaining = tmr.state == "RUNNING" and liveRemaining() or tmr.remaining,
        duration = tmr.duration,
        endsAt = tmr.endsAt,
        flags = tmr.flags,
        nextFlagId = tmr.nextFlagId,
    }
end

function M.publish()
    local r = liveRemaining()
    noctalia.state.set("timer.timer", {
        state = tmr.state,
        remaining = r,
        duration = tmr.duration,
        display = utils.fmtTime(r),
        flags = tmr.flags,
    })
end

function M.getState()
    return tmr.state
end

function M.getRemaining()
    return liveRemaining()
end

function M.clearFlags()
    tmr.flags = {}
    tmr.nextFlagId = 1
end

function M.startCountdown(seconds)
    seconds = math.min(MAX_SECONDS, math.max(1, math.floor(seconds)))
    M.clearFlags()
    tmr.remaining = seconds
    tmr.duration = seconds
    tmr.endsAt = utils.now() + seconds
    tmr.state = "RUNNING"
    persist()
end

function M.start()
    if tmr.remaining > 0 and (tmr.state == "IDLE" or tmr.state == "PAUSED") then
        if tmr.state == "IDLE" then
            tmr.duration = tmr.remaining
            M.clearFlags()
        end
        tmr.endsAt = utils.now() + tmr.remaining
        tmr.state = "RUNNING"
        persist()
    end
end

function M.pause()
    if tmr.state == "RUNNING" then
        tmr.remaining = liveRemaining()
        tmr.state = "PAUSED"
        persist()
    end
end

local function clear()
    tmr.state = "IDLE"
    tmr.remaining = 0
    tmr.duration = 0
    tmr.endsAt = 0
end

function M.reset()
    clear()
    persist()
end

function M.set(seconds)
    if tmr.state == "IDLE" then
        tmr.remaining = math.min(MAX_SECONDS, math.max(0, math.floor(seconds)))
        tmr.duration = tmr.remaining
        persist()
    end
end

function M.adjust(delta)
    if tmr.state == "RUNNING" then
        local old = liveRemaining()
        local r = math.min(MAX_SECONDS, math.max(0, old + delta))
        if r ~= old then
            tmr.endsAt = utils.now() + r
            persist()
        end
    else
        local r = math.min(MAX_SECONDS, math.max(0, tmr.remaining + delta))
        if r ~= tmr.remaining then
            tmr.remaining = r
            if tmr.state == "IDLE" then
                tmr.duration = r
            end
            persist()
        end
    end
end

function M.flag(name)
    local r = liveRemaining()
    if flags.add(tmr, name, { remaining = r, display = utils.fmtTime(r) }) then
        persist()
    end
end

function M.renameFlag(id, newName)
    if flags.rename(tmr, id, newName) then
        persist()
    end
end

function M.tick()
    if tmr.state == "RUNNING" then
        if utils.now() >= tmr.endsAt then
            tmr.state = "DONE"
            tmr.remaining = 0
            tmr.endsAt = 0
            ring.alertFor("timer", tr("timer.notif_title"), tr("timer.done_body"), tr("timer.done_body"))
            persist()
        end
        M.publish()
    end
end

function M.load(saved)
    if type(saved) ~= "table" or type(saved.timer) ~= "table" then
        return false
    end
    local d = saved.timer
    local state = VALID_STATES[d.state] and d.state or "IDLE"
    local duration = math.min(MAX_SECONDS, math.max(0, math.floor(tonumber(d.duration) or 0)))
    local remaining = math.min(MAX_SECONDS, math.max(0, math.floor(tonumber(d.remaining) or 0)))
    local endsAt = math.floor(tonumber(d.endsAt) or 0)
    tmr.flags, tmr.nextFlagId = flags.sanitize(d.flags, d.nextFlagId)

    local changed = false
    if state == "RUNNING" then
        local now = utils.now()
        if endsAt > now then
            local rawRem = endsAt - now
            tmr.state = "RUNNING"
            tmr.endsAt = endsAt
            tmr.remaining = math.min(MAX_SECONDS, rawRem)
            -- Don't permanently inflate duration on pre-NTP backward clock skew.
            tmr.duration = rawRem <= MAX_SECONDS and math.max(duration, tmr.remaining) or (duration > 0 and duration or tmr.remaining)
        elseif endsAt > 0 then
            if utils.isMissed(endsAt, now) then
                noctalia.notifyError(tr("timer.missed_title"), tr("timer.missed_body"))
                clear()
            else
                tmr.state = "DONE"
                tmr.remaining = 0
                tmr.duration = duration
                tmr.endsAt = 0
                ring.alertFor("timer", tr("timer.notif_title"), tr("timer.done_body"), tr("timer.done_body"))
            end
            changed = true
        else
            clear()
            changed = true
        end
    elseif state == "PAUSED" then
        if remaining > 0 then
            tmr.state = "PAUSED"
            tmr.remaining = remaining
            tmr.duration = math.max(duration, remaining)
            tmr.endsAt = 0
        else
            clear()
            changed = true
        end
    elseif state == "DONE" then
        clear()
        changed = true
    else
        tmr.state = "IDLE"
        tmr.remaining = remaining
        tmr.duration = duration
        tmr.endsAt = 0
    end
    return changed
end

return M
