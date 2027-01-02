local Engine = require("Engine")
local GlobalCore = require("GlobalCore")
local StairDirection = require("Enums.StairDirection")
local ConditionalActor = require("Source.MapActors.ConditionalActor")
local EnemyDamageUpdates = require("Source.MapActors.EnemyDamageUpdates")
local GameSystem = require("Source.System")
local Teleporter = require("Source.MapActors.Teleporter")
local RegionDict = require("Source.Configs.RegionDict")
local MapConstants = require("Source.Configs.MapConstants")
local MapPath = require("Global.Utils.MapPath")
local MapBuilder = require("Source.SceneComponents.MapBuilder")
local FloorPreparation = require("Source.Mota.FloorPreparation")
local LocaleCore = require("Source.Locale.Core")
local ChildActors = require("Source.Utils.GameInstance.ChildActors")

local AudioManager = GlobalCore.AudioManager
local Transition = GlobalCore.Transition

local MAP_TRANSITION_NAME = ""
local MAP_TRANSITION_TIME = 0.5
local MAP_TRANSFER_WORK_SECONDS = 0.004

---@type table<Engine.Actor, Engine.BillboardItem[]>
local billboardSourceItems = setmetatable({}, { __mode = "k" })

---@param actor Engine.Actor
---@return Engine.BillboardComponent | nil
local function findBillboard(actor)
    for _, component in ipairs(actor.components) do
        if Class.isInstance(component, Engine.BillboardComponent) then
            ---@cast component Engine.BillboardComponent
            return component
        end
    end
    return nil
end

---@param gameMap GameMap
local function refreshBillboardLocales(gameMap)
    for _, actor in ipairs(gameMap:getAllActors()) do
        local component = findBillboard(actor)
        if component ~= nil then
            local source = billboardSourceItems[actor]
            if source == nil then
                source = component.items
                billboardSourceItems[actor] = source
            end
            local items = {}
            for index, item in ipairs(source) do
                items[index] = Engine.BillboardItem.new({
                    kind = item.kind,
                    text = item.kind == "text" and LocaleCore.ApplyStringLocaleFormat(item.text) or item.text,
                    fontSize = item.fontSize,
                    color = item.color,
                    image = item.image,
                })
            end
            component.items = items
        end
    end
end

---@class (partial) Source.Scenes.SceneMap.MapSession
local MapSession = {}

function MapSession:init(scene, environment, preparedEntry)
    self._scene = scene
    self._environment = environment
    self._mapBuilder = MapBuilder.new()
    self._floors = FloorPreparation.new(self._mapBuilder)
    self._collectDuringTransition = false
    self._preparedEntry = preparedEntry
    self._gameMap = nil
    self._mapFile = nil
    self._currentRegion = nil
    self._pendingTeleporterTransfer = nil
    self._pendingWorldTransfer = nil
    self._mapTransferInProgress = false
end

function MapSession:getGameMap()
    return assert(self._gameMap, "Scene map is not loaded")
end

function MapSession:peekGameMap()
    return self._gameMap
end

function MapSession:getMapFile()
    return self._mapFile
end

function MapSession:getCurrentRegionMap()
    return self._mapFile or self._scene:getGameInstance():getCurrentMapPath() or GameSystem.GetStartMap()
end

---@param gameMap GameMap
local function releaseMap(gameMap)
    EnemyDamageUpdates.ReleaseMap(gameMap)
    ConditionalActor.ReleaseMapMonitors(gameMap)
    gameMap:disposeStreaming()
end

function MapSession:replaceMap(mapPath, initialPosition)
    if self._pendingTeleporterTransfer ~= nil then
        if self._pendingTeleporterTransfer.entering then
            self._pendingTeleporterTransfer.entering = nil
        else
            self:cancelPendingTransfers()
        end
    end
    local instance = self._scene:getGameInstance()
    local prepared = self._preparedEntry
    self._preparedEntry = nil
    local mapFile
    ---@type Global.GameMap.MapData | Global.WorldGameMap.WorldMapData
    local mapData
    ---@type GameMap
    local gameMap
    if prepared ~= nil and prepared.file == mapPath then
        mapFile, mapData = prepared.file, prepared.data
        gameMap = self._mapBuilder:generateGameMap(mapData, nil, false, nil, prepared.tilemap, prepared.actors)
    else
        mapFile, mapData = self._mapBuilder:loadMapData(mapPath, self:getCurrentRegionMap())
        if mapData.type == MapConstants.WORLD_MAP_TYPE then
            ---@cast mapData Global.WorldGameMap.WorldMapData
            gameMap = self._mapBuilder:generateWorldGameMap(mapFile, mapData, instance, initialPosition)
        else
            ---@cast mapData Global.GameMap.MapData
            gameMap = self._mapBuilder:generateGameMap(mapData, nil, false)
        end
    end
    if self._gameMap ~= nil then
        releaseMap(self._gameMap)
    end
    self._gameMap = gameMap
    self._mapFile = mapFile
    gameMap:setScene(self._scene)
    instance:applyMapInfo(mapFile, initialPosition)
    if not gameMap:isWorldMap() then
        self._mapBuilder:applyPersistentState(gameMap, instance, mapFile)
    end
    local player = self._scene:getPlayer()
    ChildActors.PreparePlayer(player)
    gameMap:setPlayer(player)
    gameMap:spawnActor(player, "default")
    refreshBillboardLocales(gameMap)
    return mapFile, mapData
end

function MapSession:refreshLocale()
    if self._gameMap ~= nil then
        refreshBillboardLocales(self._gameMap)
    end
end

function MapSession:updateRegion()
    local region = MapSession.FindRegionForMap(assert(self._mapFile, "Scene map path is not loaded"))
    self._scene:getGameInstance():setCurrentRegion(region or "")
    self._floors:clear()
    if region == self._currentRegion then
        return nil
    end
    self._currentRegion = region
    return region
end

function MapSession:invalidateLoadedMap()
    self._mapFile = nil
    self._currentRegion = nil
end

function MapSession:cancelActorOperations()
    if self._gameMap ~= nil then
        for _, actor in ipairs(self._gameMap:getAllActors()) do
            actor:cancelAsyncOperations()
        end
    end
end

function MapSession:hasPendingTransfer()
    return self._mapTransferInProgress or self._pendingTeleporterTransfer ~= nil or self._pendingWorldTransfer ~= nil
end

function MapSession:isTransferInProgress()
    return self._mapTransferInProgress
end

function MapSession:cancelPendingTransfers()
    self._collectDuringTransition = false
    self._floors:clear()
    if self._pendingTeleporterTransfer ~= nil then
        self:_cancelTeleporterTransfer(
            self._pendingTeleporterTransfer.player, self._pendingTeleporterTransfer.moveEnabled
        )
    elseif self._pendingWorldTransfer ~= nil then
        self:_cancelTeleporterTransfer(self._pendingWorldTransfer.player, self._pendingWorldTransfer.moveEnabled)
    end
    self._mapTransferInProgress = false
end

function MapSession:freezeTeleporterDepartureFrame()
    if self._pendingTeleporterTransfer ~= nil and not Transition.isTransitionBackgroundFrozen()
        and not Transition.isTransitionBackgroundFreezePending() then
        Transition.freezeTransitionBackground()
    end
end

function MapSession:_advanceFloor(pending, departing)
    -- Keep an automatic GC cycle out of this construction slice. Restore the
    -- caller's collector before returning to the frame loop, even on failure.
    local resume = pending.floor ~= nil and collectgarbage("isrunning")
    if resume then
        collectgarbage("stop")
    end
    local ok, failure = pcall(function ()
        if pending.floor ~= nil and pending.prepared == nil then
            pending.prepared = self._floors:advance(pending.floor, departing)
            if pending.prepared == nil then
                return
            end
        end
        if not departing and self._pendingTeleporterTransfer == pending then
            self:_processTeleporterTransfer(pending)
        end
    end)
    if resume then
        collectgarbage("restart")
    end
    if not ok then
        if self._pendingTeleporterTransfer == pending
            or (self._pendingTeleporterTransfer == nil and self._pendingWorldTransfer == nil
                and self:isTransferInProgress()) then
            self._preparedEntry = nil
            self._floors:clear()
            self:_cancelTeleporterTransfer(pending.player, pending.moveEnabled)
        end
        error(failure, 0)
    end
end

function MapSession:processPendingTransfers()
    if not Transition.isTransitionBackgroundFrozen() then
        return
    end
    if self._pendingTeleporterTransfer ~= nil then
        if self._pendingTeleporterTransfer.floor ~= nil then
            if not self._pendingTeleporterTransfer.departed then
                self._pendingTeleporterTransfer.departed = true
                self:_advanceFloor(self._pendingTeleporterTransfer, true)
            end
            return
        end
        if self._pendingTeleporterTransfer.preparation ~= nil then
            self._mapTransferInProgress = true
            return
        end
        self:_advanceFloor(self._pendingTeleporterTransfer, false)
    end
    if self._pendingWorldTransfer ~= nil and Transition.isTransitionBackgroundFrozen() then
        self:_processWorldTransfer(self._pendingWorldTransfer)
    end
end

function MapSession:updateFloorPreparation()
    if not self:hasPendingTransfer() then
        self._floors:warm(self:getCurrentRegionMap(), self._currentRegion and RegionDict[self._currentRegion])
    elseif self._pendingTeleporterTransfer ~= nil and self._pendingTeleporterTransfer.departed then
        self:_advanceFloor(self._pendingTeleporterTransfer, false)
    end
end

function MapSession:collectAfterFloorChange()
    if not self._collectDuringTransition then
        return
    end
    if not Transition.isInTransition() then
        self._collectDuringTransition = false
        return
    end
    if collectgarbage("isrunning") then
        -- A single incremental step can exceed the budget. Never start
        -- another step once the budget is spent or the cycle finishes.
        local deadline = perfCounter() + 0.0002
        for _ = 1, 2 do
            if collectgarbage("step") or perfCounter() >= deadline then
                break
            end
        end
    end
end

function MapSession:dispose()
    self:cancelPendingTransfers()
    if self._gameMap ~= nil then
        releaseMap(self._gameMap)
        self._gameMap = nil
    end
end

function MapSession:resolveRegionMapPath(mapKey)
    return self._mapBuilder:resolveRegionMapPath(mapKey, self:getCurrentRegionMap())
end

function MapSession:buildFloorMapPreview(mapKey, telepoint, previewSize, previewScale, showTelepointMarker)
    return self._mapBuilder:buildFloorMapPreview(
        self._scene:getGameInstance(), self:getCurrentRegionMap(), mapKey, telepoint, previewSize, previewScale,
        showTelepointMarker, self:getGameMap()
    )
end

function MapSession:getFloorMapPreviewState(mapKey)
    local currentMap = self:getCurrentRegionMap()
    if self._previewPaths == nil or self._previewPaths.mapKey ~= mapKey or self._previewPaths.currentMap ~= currentMap then
        self._previewPaths = {
            mapKey = mapKey,
            currentMap = currentMap,
            mapPath = self._mapBuilder:resolveMapPath(mapKey, currentMap),
            currentPath = self._mapBuilder:resolveMapPath(currentMap, nil),
        }
    end
    local revision = self._previewPaths.mapPath == self._previewPaths.currentPath
        and self:getGameMap():getVisibilityRevision()
        or 0
    return self._previewPaths.mapPath, revision,
        self._mapBuilder:getFloorMapPreviewConditionRevision(self._scene:getGameInstance())
end

function MapSession:clearFloorMapPreviewCache()
    self._previewPaths = nil
    self._mapBuilder:clearFloorMapPreviewCache()
end

function MapSession.FindRegionForMap(mapFile)
    local currentName = MapSession.NormaliseRegionMapName(mapFile)
    local currentBaseName = os.path.basename(currentName)
    for region, regionMaps in pairs(RegionDict) do
        for _, regionMap in ipairs(regionMaps) do
            local regionMapName = MapSession.NormaliseRegionMapName(regionMap)
            if regionMapName == currentName
                or (not regionMapName:find("/", 1, true) and regionMapName == currentBaseName) then
                return region
            end
        end
    end
    return nil
end

function MapSession.NormaliseRegionMapName(mapPath)
    return (os.path.splitext(MapPath.Normalise(mapPath)))
end

function MapSession:_canRequestTeleporterTransfer(teleporter)
    if not self._scene:isGameplayRequestActive() or self:hasPendingTransfer() or self._gameMap == nil
        or teleporter:isDestroyed() or not teleporter:isVisibleInHierarchy() or teleporter:getMap() ~= self._gameMap then
        return false
    end
    return self._gameMap:getPlayer() ~= nil and bool(self._mapFile)
end

function MapSession:requestFloorStep(teleporter, step, sameCoordinate)
    assert(step == 1 or step == -1, "Floor transfer step must be 1 or -1")
    if not self:_canRequestTeleporterTransfer(teleporter) then
        return false
    end
    ---@cast self._mapFile string
    local region = MapSession.FindRegionForMap(self._mapFile)
    local regionMaps = region ~= nil and RegionDict[region] or {}
    local currentIndex = Teleporter.FindCurrentMapIndex(regionMaps, self._mapFile)
    if currentIndex == nil then
        return false
    end
    local targetIndex = currentIndex + step
    if targetIndex < 1 or targetIndex > #regionMaps then
        return false
    end
    local targetMapKey = regionMaps[targetIndex]
    ---@cast targetMapKey string
    local targetMap = self:resolveRegionMapPath(targetMapKey)
    if sameCoordinate then
        return self:_startTeleporterTransfer(teleporter, targetMap, teleporter:getMapCell(), false, false)
    end
    local anchorPosition = teleporter:getTeleportPosition()
    local targetStairDirection = step == 1 and StairDirection.Down or StairDirection.Up
    return self:_startTeleporterTransfer(teleporter, targetMap, anchorPosition, true, true, targetStairDirection)
end

function MapSession:requestMapTransfer(teleporter, mapPath, position, record)
    if not self:_canRequestTeleporterTransfer(teleporter) or not bool(mapPath) then
        return false
    end
    local targetMap, targetPosition = self._mapBuilder:resolveMapDestination(
        mapPath, self:getCurrentRegionMap(), position
    )
    assert(targetPosition ~= nil, "Teleporter transfer requires a target position")
    return self:_startTeleporterTransfer(teleporter, targetMap, targetPosition, false, record ~= false)
end

function MapSession:_startTeleporterTransfer(
    teleporter, targetMap, targetPosition, findNearest, record, targetStairDirection
)
    local player = self:getGameMap():getPlayer()
    assert(player ~= nil, "Teleporter transfer requires a player")
    local moveEnabled = player:getMoveEnabled()
    player:setMoveEnabled(false)
    if not self:requestTeleporterTransfer(
        targetMap, targetPosition, moveEnabled, findNearest, record, targetStairDirection
    ) then
        player:setMoveEnabled(moveEnabled)
        return false
    end
    if record then
        local sourcePosition = teleporter:getTeleportPosition()
        local sourceTelepoint = sf.Vector2u.new(sourcePosition.x, sourcePosition.y)
        ---@cast sourceTelepoint sf.Vector2u
        self._scene:getGameInstance():recordTelepoint(assert(self._mapFile), sourceTelepoint, teleporter:getMapTag())
    end
    AudioManager.playSound(teleporter.stairSE)
    return true
end

function MapSession:requestTeleporterTransfer(
    targetMap, targetPosition, moveEnabled, findNearest, record, targetStairDirection
)
    if self:hasPendingTransfer() then
        return false
    end
    local savedPosition = targetPosition:copy()
    ---@type Source.Scenes.SceneMap.MapSession.PendingTeleporterTransfer
    local pending = {
        player = self._scene:getPlayer(),
        targetMap = targetMap,
        targetPosition = savedPosition,
        moveEnabled = moveEnabled,
        findNearest = findNearest,
        record = record,
        targetStairDirection = targetStairDirection,
    }
    self._pendingTeleporterTransfer = pending
    if findNearest and targetMap ~= self._mapFile and not self:getGameMap():isWorldMap() then
        local ok, floor = pcall(self._floors.take, self._floors, targetMap)
        if not ok then
            self:cancelPendingTransfers()
            error(floor, 0)
        end
        pending.floor = floor
        self._mapTransferInProgress = pending.floor ~= nil
    end
    if PLATFORM == "web" and targetMap ~= self._mapFile
        and os.path.basename(targetMap) ~= MapConstants.WORLD_MANIFEST_FILE then
        ---@async
        local function prepareTransfer()
            pending.prepared = self._mapBuilder:prepareInitialMap(targetMap, MAP_TRANSFER_WORK_SECONDS)
            pending.preparation = nil
        end
        pending.preparation = asyncio.create_required_task(prepareTransfer)
    end
    return true
end

function MapSession:_processTeleporterTransfer(transferData)
    self._mapTransferInProgress = true
    local targetMap = transferData.targetMap
    local targetPos = transferData.targetPosition
    local moveEnabled = bool(transferData.moveEnabled)
    local sourceMap = self:getMapFile()
    local sourcePosition
    if sourceMap ~= targetMap then
        if transferData.findNearest and not transferData.player:isDestroyed() then
            sourcePosition = transferData.player:getMapCell()
        end
        self._preparedEntry = transferData.prepared
    end
    -- Authorise just the next replacement, even if there is no prepared map.
    -- A nested transfer or save load during creation cancels this request.
    transferData.entering = true
    if transferData.floor ~= nil then
        self._scene:loadMap(targetMap, targetPos)
    else
        self:_gotoMapAndPos(targetMap, targetPos, true)
    end
    if self._pendingTeleporterTransfer ~= transferData then
        return
    end
    self._pendingTeleporterTransfer = nil
    transferData.prepared = nil
    local targetGameMap = self:getGameMap()
    local targetPlayer = targetGameMap:getPlayer()
    local targetTeleporter
    if targetPlayer ~= nil and transferData.findNearest then
        targetTeleporter = Teleporter.FindNearestTeleporter(
            targetGameMap:getAllActors(), targetPlayer:getMapCell(), transferData.targetStairDirection
        )
    end
    if targetPlayer == nil or (transferData.findNearest and targetTeleporter == nil) then
        if sourceMap ~= nil and sourcePosition ~= nil then
            self:gotoMapAndPos(sourceMap, sourcePosition, true)
        end
        self:_cancelTeleporterTransfer(transferData.player, moveEnabled)
        return
    end
    local targetTag = ""
    if targetTeleporter ~= nil then
        targetPos = targetTeleporter:getTeleportPosition()
        targetTag = targetTeleporter:getMapTag()
    end
    if transferData.floor ~= nil then
        self._scene:getGameInstance():applyMapInfo(targetMap, targetPos)
        MapSession.StartPreparedTransition()
        self._collectDuringTransition = true
    else
        self:gotoMapAndPos(targetMap, targetPos)
    end
    if transferData.record and self._mapFile ~= nil then
        local savedTelepoint = sf.Vector2u.new(targetPos.x, targetPos.y)
        ---@cast savedTelepoint sf.Vector2u
        self._scene:getGameInstance():recordTelepoint(self._mapFile, savedTelepoint, targetTag)
    end
    ---@cast targetPlayer Source.MapActors.Player.Player
    targetPlayer:setMoveEnabled(moveEnabled)
    self._mapTransferInProgress = false
end

function MapSession:_cancelTeleporterTransfer(player, moveEnabled)
    self._collectDuringTransition = false
    if self._pendingTeleporterTransfer ~= nil then
        if self._pendingTeleporterTransfer.preparation ~= nil then
            asyncio.cancel_task(self._pendingTeleporterTransfer.preparation)
        end
        if self._preparedEntry == self._pendingTeleporterTransfer.prepared then
            self._preparedEntry = nil
        end
        self._pendingTeleporterTransfer.prepared = nil
    end
    self._pendingTeleporterTransfer = nil
    self._pendingWorldTransfer = nil
    self._mapTransferInProgress = false
    if not player:isDestroyed() then
        player:setMoveEnabled(moveEnabled)
    end
    Transition.cancelTransitionBackgroundFreeze()
    Transition.cancelPendingTransition()
end

function MapSession:_applyMapDestination(targetMap, targetPosition, blockTransition)
    if bool(targetMap) and self._mapFile ~= targetMap then
        local transferring = self:isTransferInProgress()
        self._scene:loadMap(targetMap, targetPosition or self._scene:getPlayer():getMapCell())
        -- Map creation may redirect or cancel the incoming transfer.
        if self._mapFile ~= targetMap or (transferring and not self:isTransferInProgress()) then
            return
        end
    end
    self._scene:getGameInstance():applyMapInfo(targetMap, targetPosition)
    if self._gameMap ~= nil and self._gameMap:isWorldMap() then
        assert(targetPosition ~= nil, "World map transfer requires a resolved target position: " .. targetMap)
        local worldMap = self:getGameMap()
        ---@cast worldMap Global.WorldGameMap.WorldGameMap
        worldMap:prepareViewportAt(targetPosition)
        self._environment:updateWorld(worldMap, self._scene:getPlayer(), 0, true)
    end
    if not blockTransition then
        Transition.requestTransition(MAP_TRANSITION_NAME, MAP_TRANSITION_TIME)
    end
end

function MapSession:_queueWorldTransfer(targetMap, targetPosition)
    assert(not self:hasPendingTransfer(), "A map transfer is already pending")
    self._pendingWorldTransfer = {
        targetMap = targetMap,
        targetPosition = targetPosition:copy(),
        player = self._scene:getPlayer(),
        moveEnabled = self._scene:getPlayer():getMoveEnabled(),
    }
    self._mapTransferInProgress = true
    Transition.freezeTransitionBackground()
end

function MapSession:_processWorldTransfer(transferData)
    self._pendingWorldTransfer = nil
    self:_applyMapDestination(transferData.targetMap, transferData.targetPosition, false)
    self._mapTransferInProgress = false
end

function MapSession:gotoMapAndPos(mapPath, pos, blockTransition)
    if self._pendingTeleporterTransfer ~= nil then
        self:cancelPendingTransfers()
    end
    self:_gotoMapAndPos(mapPath, pos, blockTransition)
end

function MapSession:_gotoMapAndPos(mapPath, pos, blockTransition)
    local targetMap = mapPath
    local targetPosition = pos
    if bool(mapPath) then
        local isChildEntry
        targetMap, targetPosition, isChildEntry = self._mapBuilder:resolveMapDestination(
            mapPath, self:getCurrentRegionMap(), pos
        )
        if targetPosition == nil and bool(isChildEntry) and self._gameMap ~= nil and self._gameMap:isWorldMap()
            and self._mapFile == targetMap then
            targetPosition = self._scene:getPlayer():getMapCell()
            local worldSize = self._gameMap:getSize()
            assert(targetPosition.x >= 0 and targetPosition.y >= 0
                    and targetPosition.x < worldSize.x and targetPosition.y < worldSize.y,
                "Current world position is outside the destination world")
        elseif targetPosition == nil
            and (bool(isChildEntry) or os.path.basename(targetMap) == MapConstants.WORLD_MANIFEST_FILE) then
            targetMap, targetPosition = self._mapBuilder:resolveMapDestination(
                mapPath, self:getCurrentRegionMap(), self._scene:getPlayer():getMapCell()
            )
        end
    end
    ---@cast targetMap string
    local isWorldTarget = bool(targetMap) and os.path.basename(targetMap) == MapConstants.WORLD_MANIFEST_FILE
    if isWorldTarget and not blockTransition and not Transition.isTransitionBackgroundFrozen() then
        assert(targetPosition ~= nil, "World map transfer requires a resolved target position: " .. targetMap)
        self:_queueWorldTransfer(targetMap, targetPosition)
        return
    end
    self:_applyMapDestination(targetMap, targetPosition, blockTransition == true)
end

function MapSession:tryCenterSymmetricTeleport()
    local gameMap = self:getGameMap()
    local player = gameMap:getPlayer()
    if player == nil then
        return false
    end
    local size = gameMap:getSize()
    local position = player:getMapCell()
    local targetPosition = sf.Vector2i.new(size.x - 1 - position.x, size.y - 1 - position.y)
    ---@cast targetPosition sf.Vector2i
    if not gameMap:isPassable(player, targetPosition) then
        return false
    end
    player:setMapPosition(sf.Vector2f.new(targetPosition:unpack()))
    gameMap:updateActorOccupancy(player)
    return true
end

function MapSession:tryAdjacentFloorSamePos(step)
    local gameMap = self:getGameMap()
    local player = gameMap:getPlayer()
    if player == nil then
        return false
    end
    if not bool(self._mapFile) then
        return false
    end
    local sourceMap = assert(self._mapFile)
    ---@type string[]
    local regionMaps = RegionDict[self._scene:getGameInstance():getCurrentRegion()] or {}
    local currentIndex = Teleporter.FindCurrentMapIndex(regionMaps, sourceMap)
    if currentIndex == nil then
        return false
    end
    local targetIndex = currentIndex + step
    if targetIndex < 1 or targetIndex > #regionMaps then
        return false
    end

    local targetMapKey = assert(regionMaps[targetIndex], "Adjacent region map index is unavailable")
    local targetMap = self:resolveRegionMapPath(targetMapKey)
    local sourcePosition = player:getMapCell()
    local targetPosition = sf.Vector2i.new(sourcePosition.x, sourcePosition.y)
    ---@cast targetPosition sf.Vector2i
    if not self:_isMapPositionPassable(targetMap, player, targetPosition) then
        return false
    end

    self:gotoMapAndPos(targetMap, targetPosition, true)
    local targetGameMap = self:getGameMap()
    local targetPlayer = targetGameMap:getPlayer()
    if targetPlayer == nil or not targetGameMap:isPassable(targetPlayer, targetPosition) then
        self:gotoMapAndPos(sourceMap, sourcePosition, true)
        return false
    end
    Transition.requestTransition(MAP_TRANSITION_NAME, MAP_TRANSITION_TIME)
    return true
end

function MapSession:_isMapPositionPassable(mapPath, actor, position)
    local mapFile, mapData = self._mapBuilder:loadMapData(mapPath, self:getCurrentRegionMap())
    assert(
        mapData.type ~= MapConstants.WORLD_MAP_TYPE,
        "Floor passability preview does not support world manifests: " .. mapFile
    )
    ---@cast mapData Global.GameMap.MapData
    local gameMap = self._mapBuilder:generateGameMap(mapData, nil, false, true)
    self._mapBuilder:applyPersistentState(gameMap, self._scene:getGameInstance(), mapFile)
    local passable = gameMap:isPassable(actor, position)
    releaseMap(gameMap)
    return passable
end

function MapSession:recordAddedActor(actor)
    local layerName = self:getGameMap():getActorLayer(actor)
    if layerName ~= nil then
        assert(self._mapFile ~= nil, "Scene map path is not loaded")
        self._scene:getGameInstance():recordAddedActor(self._mapFile, actor, layerName)
    end
end

function MapSession:recordActorPosition(actor, position)
    assert(self._mapFile ~= nil, "Scene map path is not loaded")
    self._scene:getGameInstance():recordActorPosition(self._mapFile, actor, position)
    local gameMap = self:getGameMap()
    if gameMap:isWorldMap() then
        local worldMap = gameMap
        ---@cast worldMap Global.WorldGameMap.WorldGameMap
        worldMap:recordWorldActorPosition(actor, position)
    end
end

function MapSession:recordDestroyedActor(actor)
    assert(self._mapFile ~= nil, "Scene map path is not loaded")
    self._scene:getGameInstance():recordDestroyedActor(self._mapFile, actor)
end

function MapSession:recordDestroyedActorTag(actorTag)
    assert(self._mapFile ~= nil, "Scene map path is not loaded")
    if not self._scene:getGameInstance():recordDestroyedActorTag(self._mapFile, actorTag) then
        return
    end
    local gameMap = self:getGameMap()
    if not gameMap:isWorldMap() then
        return
    end
    local worldMap = gameMap
    ---@cast worldMap Global.WorldGameMap.WorldGameMap
    local actor = worldMap:getActorByTag(actorTag)
    if actor ~= nil then
        for _, listed in ipairs(actor:collectTree()) do
            if Class.isInstance(listed, ConditionalActor) then
                ---@cast listed Source.MapActors.ConditionalActor
                listed:releaseConditionMonitor()
            end
        end
    end
    worldMap:suppressActorTag(actorTag)
end

function MapSession:recordTerrainDestructions(layerName, positions)
    if not bool(positions) then
        return
    end
    assert(self._mapFile ~= nil, "Scene map path is not loaded")
    local gameMap = self:getGameMap()
    for _, position in ipairs(positions) do
        if gameMap:isWorldMap() then
            local worldMap = gameMap
            ---@cast worldMap Global.WorldGameMap.WorldGameMap
            local region, localPosition = worldMap:getRegionPosition(position)
            if region ~= nil then
                ---@cast localPosition sf.Vector2i
                self
                    ._scene
                    :getGameInstance()
                    :recordTerrainDestruction(region.path, layerName, localPosition, worldMap:getTerrainTile(
                        layerName, position
                    ))
            end
        else
            self
                ._scene
                :getGameInstance()
                :recordTerrainDestruction(self._mapFile, layerName, position, gameMap:getTerrainTile(
                    layerName, position
                ))
        end
    end
end

function MapSession.StartPreparedTransition()
    Transition.setTransition(nil, MAP_TRANSITION_TIME)
end

return class(MapSession)
