local GlobalCore = require("GlobalCore")
local Special = require("Enums.GeneralData.Special")
local GameplayConstants = require("Source.Configs.GameplayConstants")
local CombatResolutionCode = require("Enums.CombatResolutionCode")

local GameplayAbility = GlobalCore.GameplayAbility
local GameplayAbilityResult = GlobalCore.GameplayAbilityResult

---@class (partial) Source.Gameplay.SpecialAbilities.BurnAbility
local BurnAbility = {}

function BurnAbility.NextAttack(attack)
    -- A long damage preview can outlive the player by hundreds of turns.
    if attack > math.maxinteger // 2 then
        return math.maxinteger
    end
    return attack * 2
end

function BurnAbility:init()
    GameplayAbility.init(self, {})
    self.id = GameplayConstants.SPECIAL_PREFIX .. Special.Burn
    self.triggerTags = { GameplayConstants.BATTLE_RULES_EVENT }
end

---@diagnostic disable-next-line: unused, Gameplay Ability override intentionally ignores its receiver
function BurnAbility:activate(_abilitySystem, eventData)
    eventData.payload.burn = true
    return assert(GameplayAbilityResult.Success(CombatResolutionCode.BATTLE_RULES, eventData.payload))
end

return class(BurnAbility, GameplayAbility)
