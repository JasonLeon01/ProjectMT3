local NetError = require("Common.Enums.NetError")
local NetRpc = require("Common.Enums.NetRpc")
local Phrases = require("Common.MessagePhrases")

local INTERVAL = 180
local LIMIT = 5
local remaining = {}
local templates = {}
local words = {}
for _, key in ipairs(Phrases.TEMPLATES) do templates[key] = true end
for _, key in ipairs(Phrases.WORDS) do words[key] = true end

-- MapPath.Normalise keeps the relative directory and file extension.
local sizes = {
    ["BSecret/_world.json"] = { 256, 192 },
    ["PSecret/_world.json"] = { 256, 192 },
    ["MT3_017_secret.json"] = { 11, 11 }
}
local function floors(prefix, first, last, size)
    for i = first, last do
        sizes[string.format("%s_%03d.json", prefix, i)] = { size, size }
    end
end
floors("MT3", 0, 25, 11)
floors("BMTS", 1, 10, 11)
floors("PMTS", 1, 10, 11)
floors("TMT3", 1, 6, 11)
floors("TMT3", 7, 9, 15)

local function invalid()
    error({ code = NetError.INVALID_ARGUMENT, message = "Invalid map message." }, 0)
end

local function checkId(id)
    if type(id) ~= "string" or #id ~= 39 or not id:match("^mt3msg_[0-9a-f]+$") then
        invalid()
    end
end

local function validCell(value, limit)
    return type(value) == "number" and math.type(value) == "integer" and value >= 0 and value < limit
end

---@param context LudorkServer.Context
local function list(context, mapFile, ...)
    if select("#", ...) ~= 0 or not sizes[mapFile] then invalid() end
    local category = "messages:" .. mapFile
    local result = {}
    for _, id in ipairs(context.Storage:ListAccounts(LIMIT, category)) do
        local entry = context.Storage:ReadField(id, category, "message").value
        if type(entry) == "table" then
            result[id] = entry.record
        end
    end
    return result
end

---@param context LudorkServer.Context
local function get(context, mapFile, id, ...)
    if select("#", ...) ~= 0 or not sizes[mapFile] then invalid() end
    checkId(id)
    return context:WithLocks({ id }, function ()
        local entry = context.Storage:ReadField(id, "messages:" .. mapFile, "message").value
        if type(entry) == "table" and entry.owner == context.AccountId then
            return entry.record
        end
        return nil
    end)
end

---@param context LudorkServer.Context
local function publish(context, id, record, ...)
    checkId(id)
    if select("#", ...) ~= 0 or type(record) ~= "table" then invalid() end
    local size = sizes[record.mapFile]
    if not size or not templates[record.templateKey] or not words[record.wordKey]
        or not validCell(record.x, size[1]) or not validCell(record.y, size[2]) then
        invalid()
    end
    local owner = assert(context.AccountId)
    local category = "messages:" .. record.mapFile
    local address = context.ClientAddress
    return context:WithLocks({ id, "ip." .. address }, function ()
        local existing = context.Storage:ReadField(id, category, "message").value
        if type(existing) == "table" then
            local saved = existing.record
            if existing.owner ~= owner or saved.x ~= record.x or saved.y ~= record.y
                or saved.templateKey ~= record.templateKey or saved.wordKey ~= record.wordKey then
                invalid()
            end
            return id
        end
        if remaining[address] then
            error({
                code = NetError.RATE_LIMITED,
                message = "Please wait before posting another message.",
                retryAfterSeconds = remaining[address]
            }, 0)
        end
        -- Start at admission, independently of other visitors' timer phases.
        ---@type integer
        local timer
        timer = context:Every(1000, function (tick)
            local left = remaining[address] - 1
            if left == 0 then
                remaining[address] = nil
                tick:CancelTimer(timer)
            else
                remaining[address] = left
            end
        end)
        remaining[address] = INTERVAL
        context.Storage:WriteField(id, category, "message", {
            owner = owner,
            record = {
                mapFile = record.mapFile,
                templateKey = record.templateKey,
                wordKey = record.wordKey,
                x = record.x,
                y = record.y
            }
        })
        return id
    end)
end

return {
    Rpc = {
        [NetRpc.LIST] = list,
        [NetRpc.PUBLISH] = publish,
        [NetRpc.GET] = get
    }
}
