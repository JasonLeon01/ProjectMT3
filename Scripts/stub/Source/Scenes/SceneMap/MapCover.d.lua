---@meta Source.Scenes.SceneMap.MapCover

---@class Source.Scenes.SceneMap.MapCover: Internal.UIBase.UiController
---@field new                fun(): Source.Scenes.SceneMap.MapCover
---@field ui                 Internal.UI.MapCover
---@field _covered           boolean
---@field _firstArrivalFrame boolean
local MapCover = {}

function MapCover:init() end

---@param rect sf.IntRect
function MapCover:depart(rect) end

---@return boolean
function MapCover:isCovered() end

---@param rect       sf.IntRect
---@param onRevealed fun()
function MapCover:arrive(rect, onRevealed) end

function MapCover:cancel() end

---@param deltaTime number
function MapCover:update(deltaTime) end

function MapCover:draw() end

return MapCover
