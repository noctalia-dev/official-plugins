--!nonstrict
-- Shared flag/lap helpers for stopwatch, timer and pomodoro.
-- `owner` is the mode table; it must have `flags` and `nextFlagId`.
local M = {}
local utils = require("./utils.luau")
local tr = noctalia.tr

local MAX_FLAGS = 200
local MAX_NAME = 40

function M.cleanName(name)
    if type(name) ~= "string" then
        return ""
    end
    return utils.truncate(name, MAX_NAME)
end

function M.add(owner, name, extra)
    if #owner.flags >= MAX_FLAGS then
        return false
    end
    local nowS = math.floor(noctalia.nowMs() / 1000)
    local clean = M.cleanName(name)
    local entry = {
        id = owner.nextFlagId,
        name = clean ~= "" and clean or tr("flag_default", { n = owner.nextFlagId }),
        ts = nowS,
        tsWall = noctalia.formatTime("%H:%M:%S", nowS),
    }
    for k, v in pairs(extra) do
        entry[k] = v
    end
    table.insert(owner.flags, entry)
    owner.nextFlagId += 1
    return true
end

function M.rename(owner, id, newName)
    local clean = M.cleanName(newName)
    if clean == "" then
        return false
    end
    for _, f in ipairs(owner.flags) do
        if f.id == id then
            f.name = clean
            return true
        end
    end
    return false
end

function M.sanitize(rawFlags, rawNextId)
    if type(rawFlags) ~= "table" then
        return {}, 1
    end
    local clean, seen = {}, {}
    local maxId = 0
    for _, f in ipairs(rawFlags) do
        if type(f) == "table" and #clean < MAX_FLAGS then
            local id = tonumber(f.id)
            if not id or id < 1 or id ~= math.floor(id) or seen[id] then
                id = maxId + 1
            end
            seen[id] = true
            if id > maxId then
                maxId = id
            end
            local name = M.cleanName(f.name)
            local entry = {
                id = id,
                name = name ~= "" and name or tr("flag_default", { n = id }),
            }
            if type(f.ts) == "number" then
                entry.ts = f.ts
            end
            if type(f.elapsed) == "number" then
                entry.elapsed = f.elapsed
            end
            if type(f.remaining) == "number" then
                entry.remaining = f.remaining
            end
            if type(f.tsWall) == "string" then
                entry.tsWall = f.tsWall
            end
            if type(f.display) == "string" then
                entry.display = f.display
            end
            if type(f.stageLabel) == "string" then
                entry.stageLabel = f.stageLabel
            end
            table.insert(clean, entry)
        end
    end
    local nextId = tonumber(rawNextId)
    if not nextId or nextId ~= math.floor(nextId) or nextId <= maxId then
        nextId = maxId + 1
    end
    return clean, nextId
end

return M
