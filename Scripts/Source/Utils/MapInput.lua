local Engine = require("Engine")

local MapInput = {}

function MapInput.GetMapPosition(gameMap, position)
    local worldPos = gameMap:screenToWorldPosition(position)
    if worldPos == nil then
        return nil
    end
    return sf.Vector2i.new(math.floor(worldPos.x / Engine.GetCellSize()), math.floor(worldPos.y / Engine.GetCellSize()))
end

return MapInput
