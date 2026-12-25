--!nonstrict
-- Shared parser and row builder for customizable +/- duration adjust buttons.
-- Format: comma-separated tokens, semicolon-separated rows
-- (e.g. "-5m,-1m,-30s,+30s,+1m,+5m" or "-5m,-1m,+1m,+5m;+10m,+30m").

local M = {}

M.DEFAULT_STEPS = "-5m,-1m,-30s,+30s,+1m,+5m"
local MAX_ROWS = 3
local MAX_PER_ROW = 8

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function parseDelta(token)
    local s = trim(token):lower()
    if s == "" then
        return nil
    end

    local sign = 1
    local first = s:sub(1, 1)
    if first == "-" then
        sign = -1
        s = s:sub(2)
    elseif first == "+" then
        s = s:sub(2)
    end

    if s:find("[hms]") then
        local total = 0
        local matched = false
        local h = s:match("(%d+%.?%d*)%s*h")
        if h then
            total += (tonumber(h) or 0) * 3600
            matched = true
        end
        local m = s:match("(%d+%.?%d*)%s*m")
        if m then
            total += (tonumber(m) or 0) * 60
            matched = true
        end
        local sec = s:match("(%d+%.?%d*)%s*s")
        if sec then
            total += (tonumber(sec) or 0)
            matched = true
        end
        if matched and total > 0 then
            return sign * math.floor(total)
        end
        return nil
    end

    local num = tonumber(s)
    if num and num > 0 and num < math.huge then
        return sign * math.floor(num)
    end
    return nil
end

function M.parseRows(raw)
    local src = (type(raw) == "string" and trim(raw) ~= "") and raw or M.DEFAULT_STEPS
    local parsedRows = {}

    for rowStr in src:gmatch("[^;]+") do
        if #parsedRows >= MAX_ROWS then
            break
        end
        local btns = {}
        for tok in rowStr:gmatch("[^,]+") do
            if #btns >= MAX_PER_ROW then
                break
            end
            local label = trim(tok)
            local delta = parseDelta(label)
            if delta and delta ~= 0 then
                table.insert(btns, { label = label, delta = delta })
            end
        end
        if #btns > 0 then
            table.insert(parsedRows, btns)
        end
    end

    if #parsedRows == 0 and src ~= M.DEFAULT_STEPS then
        return M.parseRows(M.DEFAULT_STEPS)
    end
    return parsedRows
end

function M.rows(raw, keyPrefix, onAdjust, gap)
    local nodes = {}
    local parsed = M.parseRows(raw)
    for rIdx, btns in ipairs(parsed) do
        local children = {}
        for bIdx, b in ipairs(btns) do
            table.insert(
                children,
                ui.button({
                    key = string.format("%s-%d-%d", keyPrefix, rIdx, bIdx),
                    text = b.label,
                    variant = "ghost",
                    controlSize = "sm",
                    onClick = function()
                        onAdjust(b.delta)
                    end,
                })
            )
        end
        table.insert(nodes, ui.row({ key = string.format("%s-row-%d", keyPrefix, rIdx), gap = gap or 6, justify = "center" }, children))
    end
    return nodes
end

return M
