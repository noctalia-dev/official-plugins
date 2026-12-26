--!nonstrict
-- Shared parser and row builder for customizable +/- duration adjust buttons.
-- Format: comma-separated tokens, semicolon-separated rows
-- (e.g. "-5m,-1m,-30s,+30s,+1m,+5m" or "-5m,-1m,+1m,+5m;+10m,+30m").

local M = {}

M.DEFAULT_STEPS = "-5m,-1m,-30s,+30s,+1m,+5m"
M.MAX_ROWS = 3
M.MAX_PER_ROW = 8
M.MAX_DELTA_SECONDS = 24 * 3600
local MAX_SHOWN_INVALID = 4

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function formatDelta(delta)
    local sign = delta < 0 and "-" or "+"
    local rem = math.abs(delta)
    local h = rem // 3600
    rem = rem % 3600
    local m = rem // 60
    local sec = rem % 60
    local parts = {}
    if h > 0 then
        table.insert(parts, h .. "h")
    end
    if m > 0 then
        table.insert(parts, m .. "m")
    end
    if sec > 0 then
        table.insert(parts, sec .. "s")
    end
    return sign .. table.concat(parts)
end

-- Strict parser mirroring alarms.luau:parseField():
--   - Single optional leading + or - (no --5m / +-5m)
--   - Bare integer seconds: digits only (no hex 0x10, scientific 1e5, decimals, or junk)
--   - Units: full string consumed strictly as <num><h|m|s> with no duplicate units
--   - Clamped to 1 .. MAX_DELTA_SECONDS (24h)
function M.parseDelta(token)
    if type(token) ~= "string" then
        return nil
    end
    local s = trim(token):lower()
    if s == "" then
        return nil
    end

    local signStr, rest = s:match("^([+-]?)(.*)$")
    if not rest or rest == "" then
        return nil
    end
    local sign = signStr == "-" and -1 or 1

    -- Reject a second sign (e.g. "--5m", "+-5m")
    if rest:sub(1, 1) == "+" or rest:sub(1, 1) == "-" then
        return nil
    end

    -- Bare integer seconds only.
    if rest:match("^%d+$") then
        local num = tonumber(rest)
        if not num or num <= 0 or num > M.MAX_DELTA_SECONDS then
            return nil
        end
        return sign * num
    end

    -- Unit form: consume the entire string strictly as <number><h|m|s> segments.
    local pos = 1
    local len = #rest
    local seen = {}
    local total = 0
    local matched = false

    while pos <= len do
        local _, nextPos, numStr, unit = rest:find("^%s*(%d+%.?%d*)%s*([hms])", pos)
        if not nextPos then
            return nil
        end
        if seen[unit] then
            return nil
        end
        local num = tonumber(numStr)
        if not num or num < 0 or num >= math.huge then
            return nil
        end
        seen[unit] = true
        if unit == "h" then
            total += num * 3600
        elseif unit == "m" then
            total += num * 60
        else
            total += num
        end
        matched = true
        pos = nextPos + 1
    end

    if not matched then
        return nil
    end

    local secs = math.floor(total)
    if secs <= 0 or secs > M.MAX_DELTA_SECONDS then
        return nil
    end
    return sign * secs
end

-- Returns (parsedRows, invalidTokens, usedFallback).
function M.parseRows(raw)
    local isBlank = type(raw) ~= "string" or trim(raw) == ""
    local src = isBlank and M.DEFAULT_STEPS or raw
    local parsedRows = {}
    local invalid = {}

    for rowStr in src:gmatch("[^;]+") do
        if #parsedRows >= M.MAX_ROWS then
            break
        end
        local btns = {}
        for tok in rowStr:gmatch("[^,]+") do
            if #btns >= M.MAX_PER_ROW then
                break
            end
            local cleaned = trim(tok)
            if cleaned ~= "" then
                local delta = M.parseDelta(cleaned)
                if delta then
                    table.insert(btns, { label = formatDelta(delta), delta = delta })
                else
                    table.insert(invalid, cleaned)
                end
            end
        end
        if #btns > 0 then
            table.insert(parsedRows, btns)
        end
    end

    if #parsedRows == 0 and not isBlank then
        local defaultRows = M.parseRows(M.DEFAULT_STEPS)
        return defaultRows, invalid, true
    end
    return parsedRows, invalid, false
end

local function formatInvalidList(invalid)
    local shown = {}
    local limit = math.min(#invalid, MAX_SHOWN_INVALID)
    for i = 1, limit do
        table.insert(shown, invalid[i])
    end
    local summary = table.concat(shown, ", ")
    if #invalid > MAX_SHOWN_INVALID then
        summary = summary .. string.format(" (+%d)", #invalid - MAX_SHOWN_INVALID)
    end
    return summary
end

-- Returns one keyed ui.column wrapping all adjust rows and an optional invalid-token hint.
-- Keeping a single container node prevents dynamic row counts from shifting sibling indices.
function M.section(raw, keyPrefix, onAdjust, gap)
    local tr = noctalia.tr
    local parsed, invalid, usedFallback = M.parseRows(raw)
    local rowGap = gap or 6
    local children = {}

    for rIdx, btns in ipairs(parsed) do
        local rowBtns = {}
        for bIdx, b in ipairs(btns) do
            table.insert(
                rowBtns,
                ui.button({
                    key = string.format("%s-%d-%d-%d", keyPrefix, rIdx, bIdx, b.delta),
                    text = b.label,
                    variant = "ghost",
                    controlSize = "sm",
                    onClick = function()
                        onAdjust(b.delta)
                    end,
                })
            )
        end
        table.insert(
            children,
            ui.row({ key = string.format("%s-row-%d", keyPrefix, rIdx), gap = rowGap, justify = "center" }, rowBtns)
        )
    end

    if #invalid > 0 then
        local msgKey = usedFallback and "adjust.invalid_fallback" or "adjust.invalid_skipped"
        table.insert(
            children,
            ui.label({
                key = keyPrefix .. "-invalid-hint",
                text = tr(msgKey, { tokens = formatInvalidList(invalid) }),
                fontSize = 11,
                color = "error",
                textAlign = "center",
            })
        )
    end

    return ui.column({ key = keyPrefix .. "-section", gap = rowGap, align = "center" }, children)
end

return M
