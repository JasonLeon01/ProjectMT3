---@meta Source.Gameplay.SpecialAbilities.BurnAbility

---@class Source.Gameplay.SpecialAbilities.BurnAbility: GlobalCore.GameplayAbility
---@field new fun(): Source.Gameplay.SpecialAbilities.BurnAbility
local BurnAbility = {}

---@param attack integer
---@return integer
function BurnAbility.NextAttack(attack) end

function BurnAbility:init() end

---@param abilitySystem GlobalCore.AbilitySystemComponent
---@param eventData     GlobalCore.GameplayEventData
---@return GlobalCore.GameplayAbilityResult
function BurnAbility:activate(abilitySystem, eventData) end

return BurnAbility
