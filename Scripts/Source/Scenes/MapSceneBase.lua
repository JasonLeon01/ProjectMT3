local GlobalCore = require("GlobalCore")

local SceneBase = GlobalCore.SceneBase
local SceneManager = GlobalCore.SceneManager

---@class (partial) Source.Scenes.MapSceneBase
local Scene = {}

function Scene:isGameplayRequestActive()
    return self._gameplayRequestsActive and SceneManager.getScene() == self
end

function Scene:getGameInstance()
    return self.inst
end

function Scene:getPlayer()
    return self.player
end

function Scene:peekGameMap()
    if not Class.hasOwnField(self, "_maps") then
        return nil
    end
    return self._maps:peekGameMap()
end

function Scene:getGameMap()
    return self._maps:getGameMap()
end

return class(Scene, SceneBase)
