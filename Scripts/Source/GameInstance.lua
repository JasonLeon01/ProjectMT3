local Engine = require("Engine")
local H5Mota = require("Global.H5Mota")
local EventKey = require("Enums.EventKey")
local GameVariables = require("Source.Configs.GameVariables")
local GameInstanceRecords = require("Source.Utils.GameInstance.Records")
local GameInstanceSaveCodec = require("Source.Utils.GameInstance.SaveCodec")
local GameInstanceShops = require("Source.Utils.GameInstance.Shops")
local GameInstanceWorldPersistence = require("Source.Utils.GameInstance.WorldPersistence")
local MapPath = require("Global.Utils.MapPath")
---@class (partial) Source.GameInstance.GameInstance
local GameInstance = {}

GameInstance.EnableShopRecord = true

function GameInstance:init(skipDefaultPlayer)
    self._playerKeys = {}
    self._players = {}
    self._currentRegion = ""
    ---@type table<string, Source.GameInstance.RecordValue>
    self._variables = deepcopy(GameVariables)
    self._cachedMaps = {}
    self._cachedNewItem = {}
    self._cachedAddedActors = {}
    self._cachedActorPositions = {}
    self._cachedWorldMovedActors = {}
    self._cachedDestroyedActors = {}
    self._cachedTerrainDestructions = {}
    self._cachedTelepoints = {}
    self._shops = {}
    self._triggeredTutorials = list()
    self._screenshot = nil
    self._newGame = not skipDefaultPlayer
    if skipDefaultPlayer then
        return
    end
    local Player = require("Source.MapActors.Player")
    local GameSystem = require("Source.System")

    self._currentRegion = GameSystem.GetStartRegion()
    local firstPlayer = Player.InitPlayer(GameSystem.GetStartPlayerClassPath())
    local startPos = GameSystem.GetStartPos()
    firstPlayer:setMapPosition(sf.Vector2f.new(startPos.x, startPos.y))
    GameInstanceRecords.AppendPlayer(self._players, self._playerKeys, firstPlayer)
    self._cachedMaps[GameInstanceRecords.RequirePlayerKey(firstPlayer)] = MapPath.Normalise(GameSystem.GetStartMap())
end

function GameInstance:beginPlayTime()
    if not H5Mota.IsEnabled() or self._timing then
        return
    end
    local hard = self._variables.H5MotaDifficulty
    if not Class.isInstance(hard, "string") then
        hard = ""
    end
    ---@cast hard string
    local ms = self._variables.H5MotaPlayMs
    if not math.isFinite(ms) then
        ms = 0
    end
    ---@cast ms number
    H5Mota.BeginGame(self._newGame, hard, math.max(0, math.floor(ms)))
    self._newGame = false
    self._timing = true
end

function GameInstance:endPlayTime()
    if self._timing then
        H5Mota.EndGame()
        self._variables.H5MotaPlayMs = H5Mota.GetPlayTime()
        self._timing = false
    end
end

function GameInstance:asDict(includeScreenshot)
    local screenshot
    if includeScreenshot ~= false then
        screenshot = self:getScreenshot()
    end
    local data = GameInstanceSaveCodec.Encode({
        playerKeys = self._playerKeys,
        players = self._players,
        currentRegion = self._currentRegion,
        variables = self._variables,
        currentMaps = self._cachedMaps,
        addedActors = self._cachedAddedActors,
        actorPositions = self._cachedActorPositions,
        worldMovedActors = self._cachedWorldMovedActors,
        destroyedActors = self._cachedDestroyedActors,
        terrainDestructions = self._cachedTerrainDestructions,
        obtainedItems = self._cachedNewItem,
        telepoints = self._cachedTelepoints,
        shops = self._shops,
        triggeredTutorials = self._triggeredTutorials,
        screenshot = screenshot,
    })
    if self._timing then
        data.variables.H5MotaPlayMs = H5Mota.GetPlayTime()
    end
    return data
end

function GameInstance.FromDict(data)
    local instance = GameInstance.new(true)
    instance:restoreFromData(data)
    return instance
end

function GameInstance:restoreFromData(data)
    local state = GameInstanceSaveCodec.Decode(data)
    GameInstanceWorldPersistence.ValidateWorldActorRecordTags(state.addedActors, state.worldMovedActors)
    self._newGame = false
    self._playerKeys = state.playerKeys
    self._players = state.players
    self._currentRegion = state.currentRegion
    self._variables = state.variables
    self._cachedMaps = state.currentMaps
    self._cachedAddedActors = state.addedActors
    self._cachedActorPositions = state.actorPositions
    self._cachedWorldMovedActors = state.worldMovedActors
    self._cachedDestroyedActors = state.destroyedActors
    self._cachedTerrainDestructions = state.terrainDestructions
    self._cachedNewItem = state.obtainedItems
    self._cachedTelepoints = state.telepoints
    self._shops = state.shops
    self._triggeredTutorials = state.triggeredTutorials
    self:setScreenshot(state.screenshot)
    -- Saves made after the reunion in earlier builds will not replay its Blueprint.
    local phase = self._variables.floor25Phase
    if Class.isInstance(phase, "number") and phase >= 2 then
        self:retireShop("MT3_017.json", "{DN_ELDER}")
        self:retireShop("MT3_009.json", "{DN_THIEF}")
    end
end

function GameInstance:getCurrentMapPath()
    return self._cachedMaps[self._playerKeys[1]]
end

function GameInstance:getVisitedMapPaths()
    return table.orderedStringKeys(self._cachedTelepoints[self._playerKeys[1]] or {})
end

function GameInstance:getCurrentRegion()
    return self._currentRegion
end

function GameInstance:setCurrentRegion(region)
    self._currentRegion = region
end

function GameInstance:setScreenshot(screenshot)
    self._screenshotWrites = nil
    self._committedScreenshot = nil
    self._screenshot = screenshot
end

---@param instance Source.GameInstance.GameInstance
local function collectScreenshotWrites(instance)
    if instance._screenshotWrites == nil then
        return
    end
    for index = #instance._screenshotWrites, 1, -1 do
        local request = instance._screenshotWrites[index]
        local status = request:getStatus()
        if status == "ready" then
            instance._committedScreenshot = request
            instance._screenshot = nil
            local remaining = {}
            for pending = index + 1, #instance._screenshotWrites do
                table.insert(remaining, instance._screenshotWrites[pending])
            end
            instance._screenshotWrites = remaining
            break
        elseif status == "failed" then
            table.remove(instance._screenshotWrites, index)
        end
    end
end

function GameInstance:trackSaveScreenshot(request)
    collectScreenshotWrites(self)
    self._screenshotWrites = self._screenshotWrites or {}
    table.insert(self._screenshotWrites, request)
end

function GameInstance:getScreenshot()
    collectScreenshotWrites(self)
    if self._committedScreenshot ~= nil then
        self._screenshot = self._committedScreenshot:getScreenshot()
        self._committedScreenshot = nil
    end
    return self._screenshot
end

function GameInstance:getVariables()
    return self._variables
end

function GameInstance:getVariable(name)
    return self._variables[name]
end

function GameInstance:setVariable(name, value)
    self._variables[name] = value
end

function GameInstance:getPlayer()
    return self._players[self._playerKeys[1]]
end

function GameInstance:setPlayer(playerKey)
    assert(self._players[playerKey] ~= nil, "Player does not exist: " .. tostring(playerKey))
    local index = table.index(self._playerKeys, playerKey)
    if index ~= nil then
        if index > 1 then
            table.remove(self._playerKeys, index)
            table.insert(self._playerKeys, 1, playerKey)
            Engine.publish(EventKey.PartyChanged, { instance = self })
        end
        return
    end
    error("Player key is missing from playerKeys: " .. playerKey)
end

function GameInstance:setPlayerByClass(playerClass)
    for index, playerKey in ipairs(self._playerKeys) do
        local player = self:getPlayerByIndex(index - 1)
        if player:getClassPath() == playerClass then
            self:setPlayer(playerKey)
            return
        end
    end
    error("Player class is not in the party: " .. tostring(playerClass))
end

function GameInstance:getPlayers()
    return self._players
end

function GameInstance:rotatePlayers(right)
    if #self._playerKeys < 2 then
        return false
    end
    if right then
        table.insert(self._playerKeys, 1, table.remove(self._playerKeys))
    else
        table.insert(self._playerKeys, table.remove(self._playerKeys, 1))
    end
    Engine.publish(EventKey.PartyChanged, { instance = self })
    return true
end

function GameInstance:getPlayerKeys()
    return self._playerKeys
end

function GameInstance:getPlayerByIndex(index)
    ---@diagnostic disable-next-line: return-type-mismatch, need-check-nil
    return self._players[self._playerKeys[index + 1]]
end

function GameInstance:getPlayerByTag(tag)
    for index in ipairs(self._playerKeys) do
        local player = self:getPlayerByIndex(index - 1)
        if player.tag == tag then
            return player
        end
    end
    return nil
end

function GameInstance:addPlayerByClass(playerClass, mapPath, position)
    assert(Class.isInstance(mapPath, "string") and bool(mapPath), "Added player map path must be a non-empty string")
    assert(position ~= nil, "Added player position is required")
    local Player = require("Source.MapActors.Player")
    local player = Player.InitPlayer(playerClass)
    player:setMapPosition(sf.Vector2f.new(position.x, position.y))
    GameInstanceRecords.AppendPlayer(self._players, self._playerKeys, player)
    self._cachedMaps[GameInstanceRecords.RequirePlayerKey(player)] = MapPath.Normalise(mapPath)
    Engine.publish(EventKey.PartyChanged, { instance = self })
end

function GameInstance:removePlayerByClass(playerClass)
    if #self._playerKeys <= 1 then
        return
    end
    for index, playerKey in ipairs(self._playerKeys) do
        local player = self:getPlayerByIndex(index - 1)
        if player:getClassPath() == playerClass then
            table.remove(self._playerKeys, index)
            self._players[playerKey] = nil
            self._cachedMaps[playerKey] = nil
            self._cachedTelepoints[playerKey] = nil
            self._shops[playerKey] = nil
            Engine.publish(EventKey.PartyChanged, { instance = self })
            return
        end
    end
end

function GameInstance:applyMapInfo(mapPath, position)
    if bool(mapPath) then
        self._cachedMaps[self._playerKeys[1]] = MapPath.Normalise(mapPath)
    end
    if position ~= nil then
        self:getPlayer():setMapPosition(sf.Vector2f.new(position.x, position.y))
    end
end

function GameInstance:recordAddedActor(mapPath, actor, layerName)
    local actorRecord = GameInstanceRecords.BuildAddedActorRecord(actor, layerName)
    if actorRecord == nil then
        return
    end
    mapPath = MapPath.Normalise(mapPath)
    local records = self._cachedAddedActors[mapPath] or {}
    self._cachedAddedActors[mapPath] = records
    GameInstanceRecords.UpsertTaggedRecord(records, actorRecord)
end

function GameInstance:recordTerrainDestruction(mapPath, layerName, position, tileID)
    GameInstanceRecords.StoreTerrainChange(
        self._cachedTerrainDestructions, MapPath.Normalise(mapPath), layerName, position, tileID
    )
end

function GameInstance:getTerrainDestructions(mapPath)
    mapPath = MapPath.Normalise(mapPath)
    return self._cachedTerrainDestructions[mapPath] or {}
end

function GameInstance:recordTelepoint(mapPath, position, tag)
    mapPath = MapPath.Normalise(mapPath)
    local playerKey = self._playerKeys[1]
    self._cachedTelepoints[playerKey] = self._cachedTelepoints[playerKey] or {}
    local points = self._cachedTelepoints[playerKey][mapPath] or {}
    self._cachedTelepoints[playerKey][mapPath] = points
    GameInstanceRecords.AppendUniqueTelepoint(points, position, tag)
end

function GameInstance:getTelepointsForMap(mapKey)
    local target = MapPath.WithoutExtension(mapKey)
    for _, mapPath in ipairs(self:getVisitedMapPaths()) do
        if MapPath.WithoutExtension(mapPath) == target then
            return deepcopy(self:getTelepoints(mapPath))
        end
    end
    return {}
end

function GameInstance:getTelepoints(mapPath)
    return (self._cachedTelepoints[self._playerKeys[1]] or {})[MapPath.Normalise(mapPath)] or {}
end

function GameInstance:getShops()
    return deepcopy(self._shops[self._playerKeys[1]] or {})
end

function GameInstance:recordShop(mapPath, mapTag)
    if not GameInstance.EnableShopRecord then
        return false
    end
    local playerKey = self._playerKeys[1]
    self._shops[playerKey] = self._shops[playerKey] or {}
    local changed = GameInstanceShops.Append(self._shops[playerKey], mapPath, mapTag)
    if changed then
        Engine.publish(EventKey.ShopRecordsChanged, { instance = self, playerKey = playerKey })
    end
    return changed
end

---@param self      Source.GameInstance.GameInstance
---@param playerKey string
---@param mapPath   string
---@param mapTag    string
local function removeShopForPlayer(self, playerKey, mapPath, mapTag)
    local changed = GameInstanceShops.Remove(self._shops[playerKey] or {}, mapPath, mapTag)
    if changed then
        Engine.publish(EventKey.ShopRecordsChanged, { instance = self, playerKey = playerKey })
    end
    return changed
end

function GameInstance:removeShop(mapPath, mapTag)
    local playerKey = self._playerKeys[1]
    return playerKey ~= nil and removeShopForPlayer(self, playerKey, mapPath, mapTag)
end

function GameInstance:retireShop(mapPath, mapTag)
    self:recordDestroyedActorTag(mapPath, mapTag)
    for _, playerKey in ipairs(self._playerKeys) do
        removeShopForPlayer(self, playerKey, mapPath, mapTag)
    end
end

---@param actor            Engine.Actor
---@param definitionRegion string
---@param currentRegion    string
---@param layerName        string
---@param actorPosition    sf.Vector2i
---@return Source.GameInstance.WorldMovedActorRecord | nil
---@diagnostic disable-next-line: unused
function GameInstance:_buildWorldMovedActorRecord(actor, definitionRegion, currentRegion, layerName, actorPosition)
    return GameInstanceRecords.BuildWorldMovedActorRecord(
        actor, definitionRegion, currentRegion, layerName, actorPosition
    )
end

function GameInstance:getCachedNewItem(itemID)
    return self._cachedNewItem[itemID] == true
end

function GameInstance:setCachedNewItem(itemID)
    self._cachedNewItem[itemID] = true
end

function GameInstance:hasTriggeredTutorial(key)
    return self._triggeredTutorials:contains(key)
end

function GameInstance:recordTriggeredTutorial(key)
    assert(Class.isInstance(key, "string") and bool(key), "Tutorial key must be a non-empty string")
    if not self._triggeredTutorials:contains(key) then
        self._triggeredTutorials:append(key)
    end
end

function GameInstance:getAddedActors(mapPath)
    return GameInstanceWorldPersistence.GetAddedActors(self, mapPath)
end

function GameInstance:recordAddedActorPosition(mapPath, actor, actorPosition)
    return GameInstanceWorldPersistence.RecordAddedActorPosition(self, mapPath, actor, actorPosition)
end

function GameInstance:recordActorPosition(mapPath, actor, actorPosition)
    return GameInstanceWorldPersistence.RecordActorPosition(self, mapPath, actor, actorPosition)
end

function GameInstance:getActorPositions(mapPath)
    return GameInstanceWorldPersistence.GetActorPositions(self, mapPath)
end

function GameInstance:recordWorldMovedActor(worldPath, actor, definitionRegion, currentRegion, layerName, actorPosition)
    return GameInstanceWorldPersistence.RecordWorldMovedActor(
        self, worldPath, actor, definitionRegion, currentRegion, layerName, actorPosition
    )
end

function GameInstance:removeWorldMovedActor(worldPath, actorTag)
    return GameInstanceWorldPersistence.RemoveWorldMovedActor(self, worldPath, actorTag)
end

function GameInstance:getWorldMovedActors(worldPath)
    return GameInstanceWorldPersistence.GetWorldMovedActors(self, worldPath)
end

function GameInstance:_validateWorldActorRecordTags()
    return GameInstanceWorldPersistence.ValidateWorldActorRecordTags(
        self._cachedAddedActors, self._cachedWorldMovedActors
    )
end

function GameInstance:recordDestroyedActorTag(mapPath, actorTag)
    return GameInstanceWorldPersistence.RecordDestroyedActorTag(self, mapPath, actorTag)
end

function GameInstance:recordDestroyedActor(mapPath, actor)
    return GameInstanceWorldPersistence.RecordDestroyedActor(self, mapPath, actor)
end

function GameInstance:getDestroyedActors(mapPath)
    return GameInstanceWorldPersistence.GetDestroyedActors(self, mapPath)
end

return class(GameInstance)
