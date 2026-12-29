--!nonstrict
-- Timer — bar widget.
--
-- Shows active timers based on display mode (smart, all).

local PANEL_ID = "noctalia/timer:panel"
local tr = noctalia.tr

local sw = { state = "IDLE", display = "00:00" }
local tmr = { state = "IDLE", display = "00:00" }
local pomo = { state = "IDLE", display = "25:00", stageType = "work", stageLabel = tr("pomo.stage.work") }
local ringing = nil -- { mode, label, since } while an alert is ringing

local DEFAULT_ORDER = "timer,sw,pomo"
local KNOWN = { timer = true, pomo = true, sw = true }
local orderCache = { key = nil, list = nil }

-- `priority_order` is one of six fixed permutations, e.g. "timer,sw,pomo".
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

local function getTimerData(mode)
    if mode == "timer" then
        if tmr.state == "RUNNING" or tmr.state == "PAUSED" then
            return {
                display = tmr.display,
                glyph = "hourglass",
            }
        elseif tmr.state == "DONE" then
            return { display = "00:00", glyph = "hourglass", color = "error" }
        end
    elseif mode == "pomo" then
        if pomo.state == "RUNNING" or pomo.state == "PAUSED" or pomo.waiting then
            return {
                display = pomo.display,
                glyph = pomo.stageType == "work" and "brain" or "coffee",
            }
        elseif pomo.state == "DONE" then
            return { display = "00:00", glyph = "brain", color = "error" }
        end
    elseif mode == "sw" then
        if sw.state == "RUNNING" or sw.state == "PAUSED" then
            return {
                display = sw.display,
                glyph = "stopwatch",
            }
        end
    end
    return nil
end

local function stateLabel(state)
    if state == "RUNNING" then
        return tr("bar.state_running")
    end
    if state == "PAUSED" then
        return tr("bar.state_paused")
    end
    if state == "DONE" then
        return tr("bar.state_done")
    end
    return ""
end

local function render()
    local mode = noctalia.getConfig("bar_display_mode") or "smart"
    local showTime = noctalia.getConfig("show_time") ~= false

    local hideWhenIdle = noctalia.getConfig("hide_when_idle") == true

    local hasActiveItem = type(ringing) == "table"

    if not hasActiveItem then
        for _, timer in pairs({ tmr, pomo, sw }) do
            if timer.state ~= "IDLE" then
                hasActiveItem = true
                break
            end
        end
    end
    if not hasActiveItem and pomo.waiting then
        hasActiveItem = true
    end

    barWidget.setVisible(not hideWhenIdle or hasActiveItem)

    -- An active ring overrides everything: alarm bell + label, click to silence.
    if type(ringing) == "table" then
        local liveDisplay = ringing.label
        local liveGlyph = "alarm"
        local liveColor = "error"

        local isVertical = barWidget.isVertical()
        if isVertical then
            local content = { ui.glyph({ name = liveGlyph, color = liveColor }) }
            if showTime and liveDisplay and liveDisplay ~= "" then
                table.insert(
                    content,
                    ui.label({ text = liveDisplay, color = liveColor, textAlign = "center", fontSize = 10 })
                )
            end
            barWidget.render(ui.column({ gap = 2, align = "center" }, content))
        else
            local content = { ui.glyph({ name = liveGlyph, color = liveColor }) }
            if showTime and liveDisplay and liveDisplay ~= "" then
                table.insert(content, ui.label({ text = liveDisplay, fontWeight = "bold", color = liveColor }))
            end
            barWidget.render(ui.row({ gap = 4, align = "center" }, content))
        end
    else
        local activeItems = {}
        local order = mode == "smart" and getPriorityList() or { "timer", "pomo", "sw" }

        for _, k in ipairs(order) do
            local data = getTimerData(k)
            if data then
                table.insert(activeItems, data)
                if mode == "smart" then
                    break
                end
            end
        end

        if #activeItems == 0 then
            activeItems = { { display = nil, glyph = "clock" } }
        end

        local isVertical = barWidget.isVertical()
        local content = {}

        for i, item in ipairs(activeItems) do
            if i > 1 then
                table.insert(content, ui.label({ text = "•" }))
            end
            table.insert(content, ui.glyph({ name = item.glyph, color = item.color }))
            if showTime and item.display then
                if isVertical then
                    table.insert(
                        content,
                        ui.label({ text = item.display, color = item.color, textAlign = "center", fontSize = 10 })
                    )
                else
                    table.insert(content, ui.label({ text = item.display, fontWeight = "bold", color = item.color }))
                end
            end
        end

        if isVertical then
            barWidget.render(ui.column({ gap = 2, align = "center" }, content))
        else
            barWidget.render(ui.row({ gap = 4, align = "center" }, content))
        end
    end

    local tooltipRows = {}
    if tmr.state ~= "IDLE" then
        table.insert(tooltipRows, { key = tr("tab.timer"), value = tmr.display .. " (" .. stateLabel(tmr.state) .. ")" })
    end
    if pomo.state ~= "IDLE" or pomo.waiting then
        table.insert(tooltipRows, { key = tr("tab.pomodoro"), value = pomo.display .. " · " .. (pomo.stageLabel or "") })
    end
    if sw.state ~= "IDLE" then
        table.insert(tooltipRows, { key = tr("tab.stopwatch"), value = sw.display })
    end
    if type(ringing) == "table" then
        local modeLabel = ringing.mode == "alarm" and tr("tab.alarms")
            or (
                ringing.mode == "timer" and tr("tab.timer")
                or (ringing.mode == "pomo" and tr("tab.pomodoro") or tr("ring.alert_default"))
            )
        local ringLabel = (ringing.label and ringing.label ~= "") and ringing.label or modeLabel
        table.insert(tooltipRows, 1, {
            key = tr("bar.ringing"),
            value = tr("bar.ringing_tip", { label = ringLabel }),
        })
    end
    if #tooltipRows > 0 then
        barWidget.setTooltip(tooltipRows)
    else
        barWidget.setTooltip(tr("bar.click_to_open"))
    end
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

function update()
    render()
end

function onClick()
    if type(ringing) == "table" then
        noctalia.state.set("timer.cmd", { mode = "ring", action = "stop", nonce = math.floor(noctalia.nowMs()) * 1000 })
    end
    noctalia.togglePanel(PANEL_ID)
end

sw = noctalia.state.get("timer.sw") or sw
tmr = noctalia.state.get("timer.timer") or tmr
pomo = noctalia.state.get("timer.pomo") or pomo
ringing = noctalia.state.get("timer.ringing")

render()
