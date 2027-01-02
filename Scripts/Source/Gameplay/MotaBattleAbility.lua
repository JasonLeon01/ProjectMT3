local GlobalCore = require("GlobalCore")
local BattleResultCode = require("Enums.BattleResultCode")
local CriticalResultCode = require("Enums.CriticalResultCode")
local Special = require("Enums.GeneralData.Special")
local Effects = require("Source.Gameplay.Effects")
local GameplayConstants = require("Source.Configs.GameplayConstants")
local BurnAbility = require("Source.Gameplay.SpecialAbilities.BurnAbility")

local GameplayAbility = GlobalCore.GameplayAbility
local GameplayAbilityResult = GlobalCore.GameplayAbilityResult
local GameplayEventData = GlobalCore.GameplayEventData

---@class Source.Gameplay.MotaBattleAbility: GlobalCore.GameplayAbility
local MotaBattleAbility = {}

MotaBattleAbility.id = "Ability.Combat.MotaBattle"

local function dispatchCombatEvent(abilitySystem, eventTag, instigator, target, payload)
    if #abilitySystem:getGameplayEventAbilities(eventTag) > 0 then
        abilitySystem:handleGameplayEvent(GameplayEventData.new(instigator, target, eventTag, payload))
    end
    return payload
end

local function resolveAttack(attacker, defender)
    local abilitySystem = attacker:getAbilitySystemComponent()
    return math.max(
        0,
        dispatchCombatEvent(abilitySystem, GameplayConstants.COMBAT_RESOLVE_ATTACK_EVENT, attacker, defender, {
            value = attacker:getAttr("ATK"),
            opponentAbilitySystem = defender:getAbilitySystemComponent(),
        }).value
    )
end

local function resolveDefense(defender, attacker, attackerATK)
    local abilitySystem = defender:getAbilitySystemComponent()
    return math.max(
        0,
        dispatchCombatEvent(abilitySystem, GameplayConstants.COMBAT_RESOLVE_DEFENSE_EVENT, defender, attacker, {
            value = defender:getAttr("DEF"),
            attackerATK = attackerATK,
        }).value
    )
end

local function resolveHitCount(attacker, defender)
    local abilitySystem = attacker:getAbilitySystemComponent()
    local eventTag = GameplayConstants.COMBAT_RESOLVE_HIT_COUNT_EVENT
    return dispatchCombatEvent(abilitySystem, eventTag, attacker, defender, { value = 1 }).value
end

function MotaBattleAbility:init()
    GameplayAbility.init(self, {})
    self.id = MotaBattleAbility.id
end

local function resolveBattleRules(enemy, player, counterDamage)
    local payload = {
        counterDamage = counterDamage,
        ---@type boolean
        burn = false,
        vampireHealing = 0,
        firstStrike = false,
        fixedDamage = 0,
        playerAbilitySystem = player:getAbilitySystemComponent(),
        enemyAbilitySystem = enemy:getAbilitySystemComponent(),
    }
    return dispatchCombatEvent(
        enemy:getAbilitySystemComponent(), GameplayConstants.BATTLE_RULES_EVENT, enemy, player, payload
    )
end

local function calculateCounterRounds(enemyMAXHP, attackDamage, vampireHealing)
    if attackDamage >= enemyMAXHP then
        return 0
    end
    if attackDamage <= 0 or attackDamage <= vampireHealing then
        return nil
    end
    return math.max(0, math.ceil((enemyMAXHP - attackDamage) / (attackDamage - vampireHealing)))
end

local function calculateRound(attacker, defender, attackerATK)
    local defenderDEF = resolveDefense(defender, attacker, attackerATK)
    local payload = dispatchCombatEvent(
        attacker:getAbilitySystemComponent(), GameplayConstants.COMBAT_RESOLVE_DAMAGE_EVENT, attacker, defender,
        { attackerATK = attackerATK, defenderDEF = defenderDEF }
    )
    local hitCount = resolveHitCount(attacker, defender)
    ---@type number
    local perHit = math.max(0, payload.attackerATK - payload.defenderDEF)
    ---@cast perHit integer
    local damage = perHit > math.maxinteger // hitCount and math.maxinteger or perHit * hitCount
    local incomingPayload = dispatchCombatEvent(
        defender:getAbilitySystemComponent(), GameplayConstants.COMBAT_RESOLVE_INCOMING_DAMAGE_EVENT, attacker, defender,
        { value = damage }
    )
    return incomingPayload.value, {
            attackerATK = payload.attackerATK,
            defenderDEF = payload.defenderDEF,
            hitCount = hitCount
        }
end

function MotaBattleAbility.CalculateDamagePerRound(attacker, defender)
    return calculateRound(attacker, defender, resolveAttack(attacker, defender))
end

local function calculateBurnDamage(enemy, player, attack, rounds, rules)
    local total = rules.fixedDamage
    local damage = rules.counterDamage
    for round = 1, rounds do
        if round > 1 then
            attack = BurnAbility.NextAttack(attack)
            damage = calculateRound(enemy, player, attack)
        end
        if damage >= math.maxinteger - total then
            return math.maxinteger
        end
        total = total + damage
    end
    return total
end

---@param enemy  Source.MapActors.Enemy
---@param player Source.MapActors.Player.Player
---@return Enums.BattleResultCode, Source.Gameplay.MotaBattleData
local function resolveBattle(enemy, player)
    local attackDamage, playerAttack = MotaBattleAbility.CalculateDamagePerRound(player, enemy)
    local counterDamage, enemyAttack = MotaBattleAbility.CalculateDamagePerRound(enemy, player)
    local battleRules = resolveBattleRules(enemy, player, counterDamage)
    local counterRounds = calculateCounterRounds(enemy.attributes.MAXHP, attackDamage, battleRules.vampireHealing)
    local firstStrikeDamage = battleRules.firstStrike and counterDamage or 0
    local damage = 0
    if counterRounds ~= nil then
        if battleRules.burn then
            local rounds = counterRounds + (battleRules.firstStrike and 1 or 0)
            damage = calculateBurnDamage(enemy, player, enemyAttack.attackerATK, rounds, battleRules)
        else
            damage = math.max(0, counterRounds * counterDamage + firstStrikeDamage + battleRules.fixedDamage)
        end
    end
    local code = BattleResultCode.WIN
    if counterRounds == nil then
        code = BattleResultCode.CANNOT_DAMAGE
    elseif damage >= player.attributes.HP then
        code = BattleResultCode.LETHAL_COUNTER_DAMAGE
    end
    return code, {
            damage = damage,
            attackDamage = attackDamage,
            counterDamage = counterDamage,
            counterRounds = counterRounds,
            vampireHealing = battleRules.vampireHealing,
            firstStrikeDamage = firstStrikeDamage,
            fixedDamage = battleRules.fixedDamage,
            playerAttack = playerAttack,
            enemyAttack = enemyAttack,
            enemy = enemy,
            player = player,
            committed = false
        }
end

function MotaBattleAbility.PreviewDamage(enemy, player)
    local code, result = resolveBattle(enemy, player)
    if code == BattleResultCode.CANNOT_DAMAGE then
        return nil
    end
    return result.damage
end

---@diagnostic disable-next-line: unused, Gameplay Ability override intentionally ignores its receiver
function MotaBattleAbility:calculate(abilitySystem, eventData)
    local enemy = abilitySystem:getOwner()
    local player = assert(eventData.target, "Mota Battle requires a target")
    local code, resultData = resolveBattle(enemy, player)
    local damage = resultData.damage
    local playerAbilitySystem = player:getAbilitySystemComponent()
    if damage > 0 then
        resultData.damageEffectSpec = Effects.CreateInstantModifierSpec(
            "Combat.CounterDamage", "HP", GlobalCore.GameplayModifier.OPERATION_ADD, -damage, eventData
        )
        playerAbilitySystem:validateGameplayEffectSpec(resultData.damageEffectSpec)
    end
    if code ~= BattleResultCode.WIN then
        resultData.gameOverEffectSpec = Effects.CreateInstantModifierSpec(
            "Combat.GameOver", "HP", GlobalCore.GameplayModifier.OPERATION_OVERRIDE, 0, eventData
        )
        playerAbilitySystem:validateGameplayEffectSpec(resultData.gameOverEffectSpec)
    end
    return assert(GameplayAbilityResult.Success(code, resultData))
end

function MotaBattleAbility:activate(abilitySystem, eventData)
    local result = self:calculate(abilitySystem, eventData)
    if eventData.payload.commit then
        MotaBattleAbility.CommitResult(result)
    end
    return result
end

function MotaBattleAbility.CommitResult(result)
    assert(Class.isInstance(result, GameplayAbilityResult), "Mota Battle commit requires a GameplayAbilityResult")
    assert(not result.data.committed, "Mota Battle result was already committed")
    if result.data.damageEffectSpec ~= nil then
        result.data.player:getAbilitySystemComponent():applyGameplayEffectSpec(result.data.damageEffectSpec)
    end
    result.data.committed = true
end

function MotaBattleAbility.CalculateCriticalValue(enemy, player)
    local attackDamage, playerAttack = MotaBattleAbility.CalculateDamagePerRound(player, enemy)
    local counterDamage = MotaBattleAbility.CalculateDamagePerRound(enemy, player)
    local battleRules = resolveBattleRules(enemy, player, counterDamage)
    if attackDamage >= enemy.attributes.MAXHP then
        return assert(GameplayAbilityResult.Success(CriticalResultCode.NOT_NEEDED))
    end
    if enemy:getAbilitySystemComponent():hasMatchingGameplayTag(GameplayConstants.SPECIAL_PREFIX .. Special.Hard) then
        return assert(GameplayAbilityResult.Success(CriticalResultCode.UNKNOWN))
    end
    local hitCount = math.max(1, playerAttack.hitCount)
    local counterRounds = calculateCounterRounds(enemy.attributes.MAXHP, attackDamage, battleRules.vampireHealing)
    if counterRounds == nil then
        local requiredDamage = battleRules.vampireHealing + 1
        return assert(GameplayAbilityResult.Success(CriticalResultCode.VALUE, {
                value = math.ceil(requiredDamage / hitCount) + playerAttack.defenderDEF,
            }))
    end
    local requiredDamage = math.ceil(
        (enemy.attributes.MAXHP + (counterRounds - 1) * battleRules.vampireHealing) / counterRounds
    )
    return assert(GameplayAbilityResult.Success(CriticalResultCode.VALUE, {
            value = math.ceil(requiredDamage / hitCount) + playerAttack.defenderDEF,
        }))
end

return class(MotaBattleAbility, GameplayAbility)
