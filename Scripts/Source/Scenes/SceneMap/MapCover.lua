local GlobalCore = require("GlobalCore")
local Ui = require("Internal.UIBase.Ui")
local View = require("Internal.UI.MapCover")

---@class Source.Scenes.SceneMap.MapCover: Internal.UIBase.UiController
local MapCover = {}

function MapCover:init()
    super(MapCover, self).init(nil, nil)
    self._covered = false
    self._firstArrivalFrame = false
end

function MapCover:depart(rect)
    self:prepare(sf.Vector2u.new(rect.size.x, rect.size.y))
    self.root:setPosition(sf.Vector2f.new(rect.position.x, rect.position.y))
    self.ui.controls.Cover:setVisible(true)
    self:playAnimation("Departure", "Cover", function ()
        self._covered = true
    end)
end

function MapCover:isCovered()
    return self._covered
end

function MapCover:arrive(rect, onRevealed)
    self._covered = false
    self.root:setPosition(sf.Vector2f.new(rect.position.x, rect.position.y))
    self._firstArrivalFrame = true
    self:playAnimation("Arrival", "Cover", function ()
        self.ui.controls.Cover:setVisible(false)
        onRevealed()
    end)
end

function MapCover:cancel()
    self:stopAnimation("Departure", "Cover")
    self:stopAnimation("Arrival", "Cover")
    self._covered = false
    self._firstArrivalFrame = false
    self.ui.controls.Cover:setVisible(false)
end

function MapCover:update(deltaTime)
    -- The first delta after loading includes time spent constructing the new map.
    if self.ui.controls.Cover:getVisible() and not self._firstArrivalFrame then
        self.ui.root:update(deltaTime)
    end
end

function MapCover:draw()
    if not self.ui.controls.Cover:getVisible() then return end
    self.ui.root:render()
    GlobalCore.Graphics.draw(self.ui.root)
    self._firstArrivalFrame = false
end

return Ui.Define(View, MapCover)
