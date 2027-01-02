local Engine = require("Engine")
local GlobalCore = require("GlobalCore")
local GlobalFunctions = require("GlobalFunctions")
local PlayerChangeKind = require("Enums.PlayerChangeKind")
local EventKey = require("Enums.EventKey")
local Logging = require("Global.Utils.Logging")
local GameSystem = require("Source.System")
local GameplayScene = require("Source.Gameplay.GameplayScene")
local MapBuilder = require("Source.SceneComponents.MapBuilder")
local MapCover = require("Source.Scenes.SceneMap.MapCover")
local MapSession = require("Source.Scenes.SceneMap.MapSession")
local Dialogue = require("Source.Scenes.SceneMap.Dialogue")
local Windows = require("Source.Scenes.SceneMap.Windows")
local Environment = require("Source.Scenes.SceneMap.Environment")
local RegionTitleController = require("Source.Scenes.SceneMap.RegionTitle.Controller")
local PlayerAttrHUD = require("Source.Windows.HUDPlayerAttr")
local TutorialController = require("Source.SceneComponents.Tutorial")
local MapMessages = require("Source.SceneComponents.MapMessages")
local MapMessageGesture = require("Source.SceneComponents.MapMessageGesture")
local MapClickAutoPath = require("Source.SceneComponents.MapClickAutoPath")
local MapPath = require("Global.Utils.MapPath")

local Display = GlobalCore.Display
local Graphics = GlobalCore.Graphics
local SceneManager = GlobalCore.SceneManager
local Transition = GlobalCore.Transition
local Input = Engine.Input
local ManagerFunctions = GlobalFunctions.Manager

---@param sceneRef Source.Scenes.SceneMap.SceneMap[]
---@param action   fun(scene: Source.Scenes.SceneMap.SceneMap): boolean
---@return fun(): boolean
local function bindSceneShortcut(sceneRef, action)
    return function ()
        local scene = sceneRef[1]
        if scene ~= nil and not scene._maps:hasPendingTransfer() then
            return action(scene)
        end
        return false
    end
end

---@class Source.Scenes.SceneMap.SceneMap: Source.Gameplay.GameplayScene
local Scene = {}

function Scene:setInst(inst)
    self:cancelBattle()
    self._gameOverRequest = nil
    self.inst = inst
end

function Scene:enterWhenReady(enter)
    if PLATFORM ~= "web" then
        enter()
        return nil
    end
    ---@async
    local function prepareEntry()
        asyncio.sleep(0.0)
        local startMap = self.inst:getCurrentMapPath() or GameSystem.GetStartMap()
        self._preparedEntry = MapBuilder.new():prepareInitialMap(startMap)
        enter()
    end
    return asyncio.create_required_task(prepareEntry)
end

function Scene:onCreate()
    self._gameplayRequestsActive = true
    self._gameOverRequest = nil
    self._mapClickMoveBlockedUntilLateTick = false
    self._mapInputBlockFrames = 0
    local uiManager = assert(self:getUIManager(), "Scene map UI manager is unavailable")
    uiManager:setFocusNavigationEnabled(true)
    self.player = self.inst:getPlayer()
    self._environment = Environment.new()
    self._mapCover = MapCover.new()
    self._maps = MapSession.new(self, self._environment, self._mapCover, self._preparedEntry)
    self._preparedEntry = nil
    self._dialogue = Dialogue.new(self)
    self._mapMessages = MapMessages.new(self)
    self._messageGesture = MapMessageGesture.new(self)
    self._windows = Windows.new(self)
    self._tutorials = TutorialController.new(self)
    ---@type Source.Scenes.SceneMap.SceneMap[]
    local sceneRef = setmetatable({ self }, { __mode = "v" })
    self._playerHUD = PlayerAttrHUD.new(
        self.inst,
        function ()
            local scene = sceneRef[1]
            if scene ~= nil and not scene._maps:hasPendingTransfer() then
                scene:openMenu()
            end
        end,
        function (right)
            local scene = sceneRef[1]
            if scene ~= nil and not scene._maps:hasPendingTransfer() then
                return scene:switchPlayer(right)
            end
            return false
        end,
        function ()
            local scene = sceneRef[1]
            if scene ~= nil and not scene._maps:hasPendingTransfer() then scene:showHotkeys() end
        end,
        {
            enemyBook = bindSceneShortcut(sceneRef, Scene.showEnemyBook),
            floorTeleporter = bindSceneShortcut(sceneRef, Scene.showFloorTeleporter),
            shopRecords = bindSceneShortcut(sceneRef, Scene.showShopRecords),
            magicDoor = bindSceneShortcut(sceneRef, Scene.showMagicDoor),
            bottle = bindSceneShortcut(sceneRef, Scene.showBottle),
        }
    )
    self._regionTitleUI = RegionTitleController.new(Display.getGameSize())
    self._regionTitleUI:prepare()
    self._playerHUD:mount(uiManager)
    self._localeChangedToken = Engine.subscribe(EventKey.LocaleChanged, function ()
        local scene = sceneRef[1]
        if scene ~= nil then
            scene:refreshLocale()
        end
    end)
    local startMap = self.inst:getCurrentMapPath() or GameSystem.GetStartMap()
    self:gotoMapAndPos(startMap, nil, true)
end

---@param visible boolean
local function setVirtualJoystickVisible(visible)
    local joystick = VIRTUAL_JOYSTICK_OBJ
    if joystick ~= nil then
        joystick:setVisible(visible)
    end
end

function Scene:onEnter()
    setVirtualJoystickVisible(true)
    self._environment:enter(self:getGameMap(), self.player)
    self.inst:beginPlayTime()
    Transition.setTransition()
end

function Scene:_interruptGameClear(resumePlay)
    local session = self._gameClear
    if session == nil then
        return
    end
    session.operation:cancel()
    asyncio.cancel_task(session.task)
    self._gameClear = nil
    if resumePlay and self:canSubmitScore() then
        self.inst:beginPlayTime()
    end
end

function Scene:_cancelInteractions()
    self:_interruptGameClear(false)
    self:_updateVirtualJoystickMovement(false)
    self._messageGesture:cancel()
    self._mapMessages:cancel()
    self._windows:closeShortcuts()
    self:cancelBattle()
    self:cancelTimers()
    self._gameOverRequest = nil
    self._dialogue:cancel()
    self._windows:cancelAsyncOperations()
    self._maps:cancelActorOperations()
    self._tutorials:cancel()
end

function Scene:_cancelPendingRequests()
    self._windows:cancelPendingRequests()
    self._maps:cancelPendingTransfers()
end

function Scene:onQuit()
    setVirtualJoystickVisible(false)
    self.inst:endPlayTime()
    self:_cancelPendingRequests()
    self:_cancelInteractions()
    ManagerFunctions.stopVoice()
    self._environment:quit()
end

function Scene:onDestroy()
    self:_cancelPendingRequests()
    self:_cancelInteractions()
    self._gameplayRequestsActive = false
    if self._localeChangedToken ~= nil then
        Engine.unsubscribe(self._localeChangedToken)
        self._localeChangedToken = nil
    end
    ManagerFunctions.stopVoice()
    self._tutorials:dispose()
    self._maps:dispose()
    self._dialogue:dispose()
    self._windows:dispose()
    self._environment:dispose()
    self._playerHUD:dispose()
    self._mapCover:dispose()
    self._regionTitleUI:dispose()
end

function Scene:refreshLocale()
    self._maps:refreshLocale()
    self._mapMessages:refreshLocale()
    self._tutorials:refreshLocale()
    self._dialogue:refreshLocale()
    self._windows:refreshLocale()
end

function Scene:onFixedTick(fixedDelta)
    if not self._maps:isTransferInProgress() then
        self:getGameMap():onFixedTick(fixedDelta)
    end
    return super(Scene, self).onFixedTick(fixedDelta)
end

function Scene:onInput()
    if self._maps:hasPendingTransfer() or self:isInputBlocked() or self:areMapShortcutsBlocked() then
        return
    end
    if Input.isAnyJoystickButtonTriggered(Engine.JoystickButton.getY(), false) and self:showMessages() then
        Input.isAnyJoystickButtonTriggered(Engine.JoystickButton.getY(), true)
    elseif Input.isAnyJoystickButtonTriggered(Engine.JoystickButton.getX(), false) and self:showHotkeys() then
        Input.isAnyJoystickButtonTriggered(Engine.JoystickButton.getX(), true)
    end
    if not (Input.isKeyPressed() or Input.isKeyReleased()) then
        return
    end
    local HotKey = require("Source.Configs.HotKey")

    for key, hotKeyConfig in pairs(HotKey) do
        if Class.isInstance(self, hotKeyConfig.Scene) and hotKeyConfig.Filter ~= nil
            and table.contains(hotKeyConfig.Filter, "casual") then
            local functionWhenPressed = hotKeyConfig.FunctionWhenPressed
            if functionWhenPressed ~= nil and Input.getKeyPressed(key, false) then
                if functionWhenPressed(self) then
                    Input.getKeyPressed(key, true)
                end
            end
            local functionWhenReleased = hotKeyConfig.FunctionWhenReleased
            if functionWhenReleased ~= nil and Input.getKeyReleased(key, false) then
                if functionWhenReleased(self) then
                    Input.getKeyReleased(key, true)
                end
            end
        end
    end
end

function Scene:onTick(deltaTime)
    if self._gameClear ~= nil and not self:canSubmitScore() then
        self:_interruptGameClear(false)
    end
    self._mapCover:update(deltaTime)
    self._regionTitleUI:update(deltaTime)
    self._tutorials:update()
    self._messageGesture:update()
    self._environment:updateAudio(deltaTime)
    self._dialogue:update()
    if LUDORK_ENABLE_VIRTUAL_JOYSTICK then
        self._playerHUD:setVirtualJoystickBounds(Input.getVirtualJoystickBounds())
    end
    if self._maps:isTransferInProgress() then
        self:_updateVirtualJoystickMovement(false)
        self:blockMapInput(1)
        return super(Scene, self).onTick(deltaTime)
    end
    self._mapClickMoveBlockedUntilLateTick = self:isMapClickMoveBlocked()
    self:_updateVirtualJoystickMovement(not self._mapClickMoveBlockedUntilLateTick)
    local gameMap = self:getGameMap()
    gameMap:onTick(deltaTime)
    gameMap:updateAutoTileAnimation(deltaTime)
    self._environment:updateWorld(self:getGameMap(), self.player, deltaTime)
    if not self._maps:hasPendingTransfer() and self._windows:canOpenMenu() and Scene.IsMenuOpenTriggered() then
        self:openMenu()
    end
    return super(Scene, self).onTick(deltaTime)
end

function Scene:onLateTick(deltaTime)
    self._maps:collectAfterFloorChange()
    if self._maps:isTransferInProgress() then
        return super(Scene, self).onLateTick(deltaTime)
    end
    if self._mapClickMoveBlockedUntilLateTick or self:isMapClickMoveBlocked() then
        Scene.ConsumeMapClickMoveInput()
        self._mapClickMoveBlockedUntilLateTick = false
    end
    if self._mapInputBlockFrames > 0 then
        Scene.ConsumeMapClickMoveInput()
        self._mapInputBlockFrames = self._mapInputBlockFrames - 1
    end
    self:getGameMap():onLateTick(deltaTime)
    return super(Scene, self).onLateTick(deltaTime)
end

function Scene:loadMap(mapPath, initialPosition)
    self:_cancelInteractions()
    Logging.info("Loading map: %s", mapPath)
    local startTime = perfCounter()
    local mapFile, mapData = self._maps:replaceMap(mapPath, initialPosition)
    if self._maps:getMapFile() ~= mapFile then
        return assert(self._maps:getMapFile())
    end
    if not self:getGameMap():isWorldMap() and MapPath.BasenameWithoutExtension(mapFile) == "MT3_025"
        and self.inst:getVariable("floor25Phase") >= 2 then
        ---@cast mapData Global.GameMap.MapData
        mapData.bgm = "/Game/Assets/Musics/sound-3.mp3"
    end
    self._environment:applyMap(self:getGameMap(), mapData)
    local region = self._maps:updateRegion()
    if region ~= nil then
        Scene.ShowRegionTitle(region)
    end
    Engine.publish(EventKey.PlayerChanged, { owner = self.player, kind = PlayerChangeKind.Map })
    Logging.info("Loaded map %s in %.3fs", mapFile, perfCounter() - startTime)
    self._mapMessages:beginMap(self:getGameMap(), mapFile)
    return mapFile
end

function Scene:_drawSceneAnims()
    local animSnapshot = self:getAnims()
    if not bool(animSnapshot) then
        return
    end
    local gameMap = self:getGameMap()
    Graphics.setWindowMapView(gameMap:getMapViewRect())
    for _, anim in ipairs(animSnapshot) do
        local worldPosition = anim:getPosition()
        local drawPosition = gameMap:worldToMapViewPosition(worldPosition)
        anim:setPosition(drawPosition)
        Graphics.draw(anim)
        anim:setPosition(worldPosition)
    end
    Graphics.setWindowDefaultView()
end

function Scene:_drawCommonTipOverlay()
    super(Scene, self)._drawCommonTipOverlay()
    self._mapCover:draw()
    if self._regionTitleUI:getVisible() then
        self._regionTitleUI:draw()
    end
    self._tutorials:draw()
end

function Scene:_renderHandle(deltaTime)
    self._maps:updateFloorPreparation()
    self._tutorials:updateUI(deltaTime)
    self:getGameMap():show()
    super(Scene, self)._renderHandle(deltaTime)
    local renderedMap = self:getGameMap()
    self._maps:processPendingTransfers()
    if not self._maps:isTransferInProgress() and self:getGameMap() == renderedMap then
        self._windows:afterRender()
    end
end

function Scene.IsMenuOpenTriggered()
    return Input.isMouseButtonTriggered(sf.Mouse.Button.Right, true)
        or Input.isAnyJoystickButtonTriggered(Engine.JoystickButton.getMenu(), true)
end

function Scene.ConsumeMapClickMoveInput()
    Input.isMouseButtonTriggered(sf.Mouse.Button.Left, true)
    Input.isTouchTap(true)
    Input.isTouchTriggered(true)
end

function Scene:isMapClickMoveBlocked()
    return self:isTutorialBlocking() or self:isDialogueBlocking()
        or self._windows:isBlocking() or self._mapInputBlockFrames > 0
end

function Scene:_updateVirtualJoystickMovement(mapInputEnabled)
    if LUDORK_ENABLE_VIRTUAL_JOYSTICK then
        Input.setVirtualJoystickMovementEnabled(mapInputEnabled and not self:isInputBlocked()
                and not self._battleActive and self._gameOverRequest == nil
                and self.player:getMoveEnabled() and not self.player:getForbiddenMoving()
                and not Transition.isTransitionPending() and not Transition.isInTransition())
        self.player:setVirtualJoystickMoveOffset(Input.getVirtualJoystickMoveOffset())
    end
end

function Scene:blockMapInput(frames)
    self._mapInputBlockFrames = math.max(self._mapInputBlockFrames, frames or 1)
end

function Scene:isTutorialBlocking()
    return self._tutorials:isBlocking()
end

function Scene:isDialogueBlocking()
    return self._gameClear ~= nil or self._dialogue:isBlocking()
end

function Scene:canSubmitScore()
    return self:isGameplayRequestActive() and self._gameOverRequest == nil
        and not self.player:isDestroyed() and self.player.attributes.HP > 0
        and (self._gameClear == nil or self._gameClear.operation:getStatus() == Engine.AsyncOperation.PENDING)
end

function Scene:runGameClear(settle)
    if self._gameClear ~= nil then
        return self._gameClear.operation
    end
    local operation = Engine.AsyncOperation.new()
    if not self:canSubmitScore() then
        operation:cancel()
        return operation
    end
    local task = asyncio.create_required_task(function ()
        local enabled = self.player:getMoveEnabled()
        self.player:setMoveEnabled(false)
        local _ <close> = setmetatable({}, {
            __close = function ()
                self._gameClear = nil
                if not self.player:isDestroyed() then
                    self.player:setMoveEnabled(enabled)
                    self:blockMapInput(2)
                end
                if operation:getStatus() == Engine.AsyncOperation.PENDING then
                    operation:cancel()
                end
            end,
        })
        if self:canSubmitScore() then
            settle(self, self._windows, self._dialogue)
            if self:canSubmitScore() then
                operation:complete(true)
            end
        end
    end)
    self._gameClear = { operation = operation, task = task }
    return operation
end

function Scene:applyLoadedGame(inst)
    self:_cancelPendingRequests()
    self:_cancelInteractions()
    self.inst:endPlayTime()
    self.inst = inst
    self.player = inst:getPlayer()
    self._windows:rebindPlayer()
    self._playerHUD:setInstance(self.inst)
    self._maps:invalidateLoadedMap()
    self:gotoMapAndPos(inst:getCurrentMapPath() or GameSystem.GetStartMap(), self.player:getMapCell())
    inst:beginPlayTime()
end

function Scene:applyPrimaryPlayer()
    self:_cancelPendingRequests()
    self:_cancelInteractions()
    self.player = self.inst:getPlayer()
    self.inst:setVariable("princesspart", self.player.ID == "Princess")
    self._windows:rebindPlayer()
    self._playerHUD:setInstance(self.inst)
    self._maps:invalidateLoadedMap()
    local mapPath = assert(self.inst:getCurrentMapPath(), "Primary player has no stored map")
    self:gotoMapAndPos(mapPath, self.player:getMapCell())
end

function Scene:requestGameOver(player, delay)
    assert(math.isFinite(delay) and delay >= 0, "Game over delay must be finite and non-negative")
    local gameMap = self._maps:peekGameMap()
    if not self:isGameplayRequestActive() or gameMap == nil or player ~= self.player or gameMap:getPlayer() ~= player
        or player:isDestroyed() or player:getMap() ~= gameMap or self._gameOverRequest ~= nil then
        return
    end
    local request = { player = player, gameMap = gameMap }
    self._gameOverRequest = request
    self:_interruptGameClear(false)
    local function finishGameOver()
        if not self:isGameplayRequestActive() or self._gameOverRequest ~= request or self.player ~= request.player
            or self._maps:peekGameMap() ~= request.gameMap or request.gameMap:getPlayer() ~= request.player
            or request.player:isDestroyed() or request.player:getMap() ~= request.gameMap then
            return
        end
        local SceneGameOver = require("Source.Scenes.SceneGameOver")

        self._gameplayRequestsActive = false
        self._gameOverRequest = nil
        SceneManager.setScene(SceneGameOver.new())
    end
    if delay == 0 then
        finishGameOver()
    else
        self:addTimer(delay, finishGameOver)
    end
end

function Scene:showMessage(name, message, refActor, localeArgs)
    return self:showMessageWithContext(name, message, refActor, localeArgs, Dialogue.CaptureLocalVars())
end

function Scene:showMessageWithContext(name, message, refActor, localeArgs, localVars)
    self:_interruptGameClear(true)
    return self._dialogue:showMessage(name, message, refActor, localeArgs, localVars)
end

function Scene:showVoiceMessage(name, message, voiceFileName, refActor, minDistance, spatial)
    return self:showVoiceMessageWithContext(
        name, message, voiceFileName, refActor, minDistance, spatial, Dialogue.CaptureLocalVars()
    )
end

function Scene:showVoiceMessageWithContext(name, message, voiceFileName, refActor, minDistance, spatial, localVars)
    self:_interruptGameClear(true)
    return self._dialogue:showVoiceMessage(name, message, voiceFileName, refActor, minDistance, spatial, localVars)
end

function Scene:showSelection(name, options, refActor, allowCancel, localeArgs)
    return self:showSelectionWithContext(name, options, refActor, allowCancel, localeArgs, Dialogue.CaptureLocalVars())
end

function Scene:showSelectionWithContext(name, options, refActor, allowCancel, localeArgs, localVars)
    self:_interruptGameClear(true)
    return self._dialogue:showSelection(name, options, refActor, allowCancel, localeArgs, localVars)
end

function Scene:requestFloorStep(teleporter, step, sameCoordinate)
    return self._maps:requestFloorStep(teleporter, step, sameCoordinate)
end

function Scene:requestMapTransfer(teleporter, mapPath, position, record)
    return self._maps:requestMapTransfer(teleporter, mapPath, position, record)
end

function Scene:requestTeleporterTransfer(
    targetMap, targetPosition, moveEnabled, findNearest, record, targetStairDirection
)
    return self._maps:requestTeleporterTransfer(
        targetMap, targetPosition, moveEnabled, findNearest, record, targetStairDirection
    )
end

function Scene:gotoMapAndPos(mapPath, pos, blockTransition)
    return self._maps:gotoMapAndPos(mapPath, pos, blockTransition)
end

function Scene:tryCenterSymmetricTeleport()
    return self._maps:tryCenterSymmetricTeleport()
end

function Scene:tryAdjacentFloorSamePos(step)
    return self._maps:tryAdjacentFloorSamePos(step)
end

function Scene:resolveRegionMapPath(mapKey)
    return self._maps:resolveRegionMapPath(mapKey)
end

function Scene:buildFloorMapPreview(mapKey, telepoint, previewSize, previewScale, showTelepointMarker)
    return self._maps:buildFloorMapPreview(mapKey, telepoint, previewSize, previewScale, showTelepointMarker)
end

function Scene:clearFloorMapPreviewCache()
    return self._maps:clearFloorMapPreviewCache()
end

function Scene:recordAddedActor(actor)
    return self._maps:recordAddedActor(actor)
end

function Scene:recordActorPosition(actor, position)
    return self._maps:recordActorPosition(actor, position)
end

function Scene:recordDestroyedActor(actor)
    return self._maps:recordDestroyedActor(actor)
end

function Scene:recordDestroyedActorTag(actorTag)
    return self._maps:recordDestroyedActorTag(actorTag)
end

function Scene:recordTerrainDestructions(layerName, positions)
    return self._maps:recordTerrainDestructions(layerName, positions)
end

function Scene:showEnemyBook()
    return self._windows:showEnemyBook()
end

function Scene:showFloorTeleporter()
    return self._windows:showFloorTeleporter()
end

function Scene:showShopRecords()
    return self._windows:showShopRecords()
end

function Scene:openMenu()
    return self._windows:openMenu()
end

function Scene:openSaveUI()
    return self._windows:openSaveUI()
end

function Scene:openLoadUI()
    return self._windows:openLoadUI()
end

function Scene:openItemUI()
    return self._windows:openItemUI()
end

function Scene:openEquipUI()
    return self._windows:openEquipUI()
end

function Scene:quickSave()
    return self._windows:quickSave()
end

function Scene:quickLoad()
    return self._windows:quickLoad()
end

function Scene:openPlayerName()
    return self._windows:openPlayerName()
end

function Scene:openShop(buyItemIDs, canSell, actor)
    return self._windows:openShop(buyItemIDs, canSell, actor)
end

function Scene:openAttrShop(actor, shopName, shopDescription, abilities, priceRef, priceIncrement, moneyName)
    return self._windows:openAttrShop(actor, shopName, shopDescription, abilities, priceRef, priceIncrement, moneyName)
end

function Scene:playBgm(bgm, bgmFilter)
    return self._environment:playBgm(bgm, bgmFilter)
end

function Scene:setBgmFilter(attr, value)
    return self._environment:setBgmFilter(attr, value)
end

function Scene:setBgsFilter(attr, value)
    return self._environment:setBgsFilter(attr, value)
end

function Scene:getFloorMapPreviewRevision(mapKey)
    return self._maps:getFloorMapPreviewState(mapKey)
end

function Scene.FindRegionForMap(mapFile)
    return MapSession.FindRegionForMap(mapFile)
end

function Scene.NormaliseRegionMapName(mapPath)
    return MapSession.NormaliseRegionMapName(mapPath)
end

function Scene.ShowRegionTitle(region)
    RegionTitleController.Publish({
        region = region,
    })
end

function Scene:areMapShortcutsBlocked()
    local gameMap = self._maps:peekGameMap()
    return gameMap ~= nil and (self.player:hasPendingMovementSpecials() or gameMap:hasPendingProjectiles())
end

function Scene:canUseMapShortcuts()
    return self:isGameplayRequestActive() and not self:isInputBlocked()
        and not self._battleActive and self._gameOverRequest == nil
        and not self._maps:hasPendingTransfer()
end

function Scene:isMapInputTemporarilyBlocked()
    return self._mapInputBlockFrames > 0
end

function Scene:isMapTransferInProgress()
    return self._maps:isTransferInProgress()
end

function Scene:getMapMessages()
    return self._mapMessages
end

function Scene:showMessages()
    if self._mapMessages.submitting then
        if not self._mapMessages.checking then
            self._mapMessages:checkConnection(nil, false)
        end
        self._mapMessages:tip("MESSAGES_SENDING")
        return true
    end
    return self._windows:showMessages()
end

function Scene:showMagicDoor()
    return self._windows:showMagicDoor()
end

function Scene:showBottle()
    return self._windows:showBottle()
end

function Scene:showHotkeys()
    return self._windows:showHotkeys()
end

function Scene:switchPlayer(right)
    if #self.inst:getPlayerKeys() < 2 or not self:canUseMapShortcuts() or not self._windows:canOpenMenu()
        or not self.player:getMoveEnabled() or self:isMapInputTemporarilyBlocked() then
        return false
    end
    if not self._windows:prepareMapShortcut() then
        return false
    end
    self.inst:rotatePlayers(right)
    self:applyPrimaryPlayer()
    self:blockMapInput(2)
    return true
end

function Scene:cancelAutoPath()
    MapClickAutoPath.CancelForMap(self:getGameMap())
end

function Scene:requestBattle(player, enemy)
    if self._battleActive or self:isInputBlocked() or self:isMapClickMoveBlocked() or player ~= self.player
        or self._gameOverRequest ~= nil then
        return false
    end
    self:cancelAutoPath()
    self._battleActive = true
    self._battleMovement = { player = player, enabled = player:getMoveEnabled() }
    player:setMoveEnabled(false)
    self._windows:openBattle(player, enemy, function (result, hp, breath, addedStates)
        self._battleActive = false
        player:setMoveEnabled(self._battleMovement.enabled)
        self._battleMovement = nil
        self:blockMapInput(2)
        if result == "win" then
            enemy:completeBattle(player, self, hp, breath, addedStates)
        elseif result == "lose" then
            player:setAttr("HP", 0)
            self:requestGameOver(player, 0)
        end
    end)
    return true
end

function Scene:cancelBattle()
    if not self._battleActive then
        return
    end
    self._battleActive = false
    self._windows:cancelBattle()
    if self._battleMovement ~= nil and not self._battleMovement.player:isDestroyed() then
        self._battleMovement.player:setMoveEnabled(self._battleMovement.enabled)
    end
    self._battleMovement = nil
end

function Scene:applyExternalBattleDamage(player, damage)
    if not self._battleActive or player ~= self.player then
        return nil
    end
    local hp = self._windows:applyExternalBattleDamage(player, damage)
    if hp ~= nil and hp <= 0 or player.attributes.HP <= 0 then
        self:cancelBattle()
    end
    return hp
end

return class(Scene, GameplayScene)
