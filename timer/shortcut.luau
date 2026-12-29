--!nonstrict
-- Timer — control-center quick tile.
--
-- Mirrors state from the headless timer service and toggles the main panel.
-- Left / right click: silence any active ring and toggle the panel.

local PANEL_ID = "noctalia/timer:panel"
local tr = noctalia.tr

local sw = { state = "IDLE" }
local tmr = { state = "IDLE" }
local pomo = { state = "IDLE" }
local ringing = nil

local function render()
    local isRinging = type(ringing) == "table"
    local isActive = tmr.state ~= "IDLE" or pomo.state ~= "IDLE" or pomo.waiting or sw.state ~= "IDLE"

    shortcut.setLabel(isRinging and tr("bar.ringing") or tr("panel.title"))
    shortcut.setIcon(isRinging and "alarm" or "clock", "clock")
    shortcut.setActive(isRinging or isActive)
    shortcut.setEnabled(true)
end

local function toggle()
    if type(ringing) == "table" then
        noctalia.state.set("timer.cmd", { mode = "ring", action = "stop", nonce = math.floor(noctalia.nowMs()) * 1000 })
    end
    noctalia.togglePanel(PANEL_ID)
end

noctalia.state.watch("timer.sw", function(v)
    if v then
        sw = v
    end
    render()
end)

noctalia.state.watch("timer.timer", function(v)
    if v then
        tmr = v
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

function onClick()
    toggle()
end

function onRightClick()
    toggle()
end

sw = noctalia.state.get("timer.sw") or sw
tmr = noctalia.state.get("timer.timer") or tmr
pomo = noctalia.state.get("timer.pomo") or pomo
ringing = noctalia.state.get("timer.ringing")

render()
