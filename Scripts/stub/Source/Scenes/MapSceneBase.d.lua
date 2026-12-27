---@meta Source.Scenes.MapSceneBase

---@class Source.Scenes.MapSceneBase: GlobalCore.SceneBase
---@field inst                              Source.GameInstance.GameInstance
---@field player                            Source.MapActors.Player.Player
---@field protected _gameplayRequestsActive boolean
---@field protected _maps                   Source.Scenes.SceneMap.MapSession
local Scene = {}

---@return boolean
function Scene:isGameplayRequestActive() end

---@return Source.GameInstance.GameInstance
function Scene:getGameInstance() end

---@return Source.MapActors.Player.Player
function Scene:getPlayer() end

--- Inspect the loaded map without requiring the session to be ready.
---@return GameMap | nil
function Scene:peekGameMap() end

---@return GameMap
function Scene:getGameMap() end

return Scene
