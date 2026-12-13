local Engine = require("Engine")
local Net = require("Global.Net")
local NetError = require("Common.Enums.NetError")
local NetModule = require("Common.Enums.NetModule")
local NetRpc = require("Common.Enums.NetRpc")
local Guest = require("Source.Net.Guest")
local Logging = require("Global.Utils.Logging")

local remote = Net.DefineModule(NetModule.MAP_MESSAGES)
local MessagePublisher = {}
---@type Source.Net.MessagePublisher.Pending | nil
local pending = nil
---@type Source.Net.MessagePublisher.Listener | nil
local listener = nil
local nextListener = 0

local function notifyPending()
    if listener ~= nil then
        listener.onChanged(pending ~= nil)
    end
end

---@param attempt Source.Net.MessagePublisher.Pending
---@param result  Source.Net.MessagePublisher.Result
local function finish(attempt, result)
    if pending ~= attempt then
        return
    end
    pending = nil
    if attempt.retry then attempt.retry:cancel() end
    notifyPending()
    if listener ~= nil and listener.token == attempt.owner then
        listener.onCompleted(attempt.messageId, result)
    end
end

---@param value    Global.Net.Value
---@param expected Source.SceneComponents.MessageRecord
---@return boolean
local function matchesRecord(value, expected)
    if not Class.isInstance(value, "table") then
        return false
    end
    ---@cast value table<Global.Net.Key, Global.Net.Value>
    return value.mapFile == expected.mapFile and value.templateKey == expected.templateKey
        and value.wordKey == expected.wordKey and value.x == expected.x
        and value.y == expected.y
end

function MessagePublisher.List(mapFile, callback)
    return remote.CallAsync(NetRpc.LIST, callback, mapFile)
end

function MessagePublisher.IsPending()
    return pending ~= nil
end

local function confirmationFailed(attempt, code, retryAfterSeconds)
    attempt.reading = false
    if code == NetError.AUTHENTICATION_FAILED or code == NetError.DISABLED or code == NetError.INVALID_ARGUMENT then
        finish(attempt, { ok = false, code = code, message = "Cannot confirm map message." })
        return
    end
    attempt.nextReadAt = perfCounter() + (retryAfterSeconds or 3)
end

function MessagePublisher.Reconcile()
    local attempt = pending
    if attempt == nil or attempt.reading or attempt.nextReadAt == nil or perfCounter() < attempt.nextReadAt then
        return
    end
    attempt.reading = true
    Guest.Authenticate(function (errorCode)
        if errorCode ~= nil then
            confirmationFailed(attempt, errorCode)
            return
        end
        local operation = remote.CallAsync(NetRpc.GET, function (result)
            if not result.ok then
                confirmationFailed(attempt, result.code, result.retryAfterSeconds)
                return
            end
            if matchesRecord(result.values and result.values[1], attempt.record) then
                finish(attempt, { ok = true, code = "None", message = "" })
            else
                finish(attempt, { ok = false, code = "WriteUnconfirmed", message = "Map message not found." })
            end
        end, attempt.record.mapFile, attempt.messageId)
        if operation == nil then
            finish(attempt, { ok = false, code = NetError.DISABLED, message = "" })
        end
    end)
end

function MessagePublisher.Attach(onChanged, onCompleted)
    nextListener = nextListener + 1
    listener = { token = nextListener, onChanged = onChanged, onCompleted = onCompleted }
    return nextListener
end

function MessagePublisher.Detach(token)
    if listener ~= nil and listener.token == token then
        listener = nil
    end
end

function MessagePublisher.Publish(owner, messageId, record)
    if pending ~= nil or listener == nil or listener.token ~= owner then
        return false
    end
    ---@type Source.Net.MessagePublisher.Pending
    local attempt = {
        owner = owner,
        messageId = messageId,
        record = copy(record),
        reading = false
    }
    pending = attempt
    notifyPending()
    local operation = remote.CallAsync(NetRpc.PUBLISH, function (result)
        if result.ok and result.values and result.values[1] == messageId then
            finish(attempt, result)
        elseif result.code == NetError.RATE_LIMITED or result.code == NetError.INVALID_ARGUMENT
            or result.code == NetError.AUTHENTICATION_FAILED or result.code == NetError.AUTHENTICATION_REQUIRED
            or result.code == NetError.DISABLED or result.code == NetError.QUEUE_FULL then
            finish(attempt, result)
        else
            -- A lost reply can follow a committed write. Only repeat the read.
            Logging.warning("Map message %s needs confirmation: %s", messageId, result.code)
            attempt.nextReadAt = perfCounter()
            attempt.retry = Engine.AsyncOperation.new(MessagePublisher.Reconcile)
        end
    end, messageId, attempt.record)
    if operation == nil then
        finish(attempt, { ok = false, code = NetError.DISABLED, message = "" })
    end
    return true
end

return MessagePublisher
