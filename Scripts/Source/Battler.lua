local Engine = require("Engine")
local GlobalCore = require("GlobalCore")
local AbilitySystemChangeKind = require("Enums.AbilitySystemChangeKind")
local Data = require("Global.Data")
local EventKey = require("Enums.EventKey")

local AbilitySystemComponent = GlobalCore.AbilitySystemComponent
local AttributeSet = GlobalCore.AttributeSet

local Battler = {}

local function onAttributeWrite(oldValue, newValue, abilitySystem, name)
    if abilitySystem ~= nil then
        abilitySystem:onAttributeWrite(name, oldValue, newValue)
    end
end

local function onNumericAttributeChanged(oldValue, newValue, _change, battler, name)
    if battler == nil then
        return
    end
    if battler.getLoading ~= nil and battler:getLoading() then
        return
    end
    if oldValue == newValue then
        return
    end
    Engine.publish(EventKey.AbilitySystemChanged, {
        owner = battler,
        kind = AbilitySystemChangeKind.Attribute,
        name = name,
    })
end

function Battler:init(attributes)
    assert(Class.isInstance(attributes, AttributeSet), "Battler requires a generated AttributeSet")
    self.attributes = attributes
    local abilitySystem = AbilitySystemComponent.new(self, attributes)
    self._abilitySystemComponent = abilitySystem
    self._attributeMonitorParams = {}
    self._attributeChangeListenerParams = {}
    local numericBases = abilitySystem:getNumericAttributeBases()
    for _, name in ipairs(attributes:getAttributeNames()) do
        if numericBases[name] ~= nil then
            local params = setmetatable({ abilitySystem, name }, { __mode = "v" })
            self._attributeMonitorParams[#self._attributeMonitorParams + 1] = params
            Class.monitor(attributes, name, onAttributeWrite, params, true)
            local listenerParams = setmetatable({ self, name }, { __mode = "v" })
            self._attributeChangeListenerParams[#self._attributeChangeListenerParams + 1] = listenerParams
            abilitySystem:addAttributeChangeListener(name, onNumericAttributeChanged, listenerParams)
        end
    end
end

function Battler:getAbilitySystemComponent()
    return self._abilitySystemComponent
end

function Battler:getAttr(name, base)
    local abilitySystem = self:getAbilitySystemComponent()
    if base then
        return abilitySystem:getNumericAttributeBase(name)
    end
    return abilitySystem:getNumericAttribute(name)
end

function Battler:setAttr(name, value)
    self:getAbilitySystemComponent():setNumericAttributeBase(name, value)
end

function Battler:addAttr(name, delta)
    self:setAttr(name, self:getAttr(name, true) + delta)
end

function Battler:playAttackAnimationAt(scene, targetPosition)
    local halfCell = Engine.GetCellSize() * 0.5
    local offset = sf.Vector2f.new(halfCell, halfCell)
    local centre = targetPosition + offset
    local duration = 0.0
    if bool(self.attributes.animationKey) then
        local animation = GlobalCore.Animation.new(Data.GetAnimation(self.attributes.animationKey), true)
        animation:setPosition(centre)
        scene:addAnim(animation)
        duration = animation:getVisualDuration()
    end
    if bool(self.attributes.particleKey) then
        local sourcePosition
        if Class.isInstance(self, Engine.Actor) then
            ---@cast self Engine.Actor
            sourcePosition = self:getPosition() + offset
        end
        local emissionDuration = scene
            :getGameMap()
            :playParticleOnce(self.attributes.particleKey, centre, nil, sourcePosition)
        duration = math.max(duration, emissionDuration)
    end
    return duration
end

return class(Battler)
