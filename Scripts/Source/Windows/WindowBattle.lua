local Engine = require("Engine")
local GlobalCore = require("GlobalCore")
local Render = require("Global.Utils.Render")
local GlobalData = require("Global.Data")
local Data = require("Source.Data")
local GameSystem = require("Source.System")
local Battle = require("Source.Configs.Battle")
local Locale = require("Source.Locale.Core")
local InputPresentation = require("Source.Utils.InputPresentation")
local WindowBase = require("Internal.UIBase.WindowBase")
local Ui = require("Internal.UIBase.Ui")
local View = require("Internal.UI.WindowBattle")
local BattleTextParticle = require("Source.CustomParticles.BattleTextParticle")
local Effects = require("Source.Gameplay.Effects")
local SpecialAbilities = require("Source.Gameplay.SpecialAbilities")
local BurnAbility = require("Source.Gameplay.SpecialAbilities.BurnAbility")
local PoisonedAbility = require("Source.Gameplay.SpecialAbilities.PoisonedAbility")
local VampireAbility = require("Source.Gameplay.SpecialAbilities.VampireAbility")
local Special = require("Enums.GeneralData.Special")

---@type fun(value: string): string
local LOC = Locale.ApplyStringLocaleFormat
local Input = Engine.Input
local Animation = GlobalCore.Animation

---@class Source.Windows.WindowBattle.Controller
local Controller = {}
Controller.windowOptions = { hidden = true, focusable = true, returnButton = true }

---@param actor  Source.MapActors.Player.Player
---@param slot   string
---@param skills table<string, Source.Configs.Battle.Skill | nil>
---@return Source.Configs.Battle.Skill | nil
---@return string
---@return integer
---@return integer
local function resolveEquipSkill(actor, slot, skills)
    local equipID = actor:getEquipInfo(slot)
    if not bool(equipID) then
        return nil, "", 0, 0
    end
    ---@cast equipID string
    local skill = skills[equipID]
    if skill == nil then
        return nil, "", 0, 0
    end
    local equipData = Data.GetGeneralEquipData(equipID)
    local animationKey = equipData.AnimationKey
    return skill, bool(animationKey) and animationKey or "", equipData.fatiguePlus or 0, equipData.breathMinus or 0
end

---@param actor  Source.MapActors.Player.Player | Source.MapActors.Enemy
---@param player boolean
---@return Source.Windows.WindowBattle.BattlerState
local function createState(actor, player)
    local attributes = actor.attributes
    local states = Effects.GetStateStacks(actor)
    ---@type Source.Battler.Battler
    local battler = actor
    local abilitySystem = battler:getAbilitySystemComponent()
    ---@type Source.Configs.Battle.Rule
    local rule = player and assert(Battle.players[actor.ID], "Missing player battle config: " .. actor.ID)
        or Battle.enemy
    ---@type Source.Configs.Battle.Skill | nil
    local attackSkill = nil
    ---@type Source.Configs.Battle.Skill | nil
    local defenseSkill = nil
    local attackSkillAnimationKey = ""
    local defenseSkillAnimationKey = ""
    local attackSkillFatiguePlus = 0
    local defenseSkillFatiguePlus = 0
    local attackSkillBreathMinus = 0
    local defenseSkillBreathMinus = 0
    if player then
        ---@cast actor Source.MapActors.Player.Player
        attackSkill, attackSkillAnimationKey, attackSkillFatiguePlus, attackSkillBreathMinus = resolveEquipSkill(
            actor, "weapon", Battle.attackSkills
        )
        defenseSkill, defenseSkillAnimationKey, defenseSkillFatiguePlus, defenseSkillBreathMinus = resolveEquipSkill(
            actor, "shield", Battle.defenseSkills
        )
    end
    local attack = (not player and SpecialAbilities.GetMagnitude(abilitySystem, Special.Ambush) ~= nil)
        and attributes.ATK * 2
        or attributes.ATK
    return {
        HP = player and attributes.HP or attributes.MAXHP,
        MAXHP = attributes.MAXHP,
        ATK = attack,
        DEF = attributes.DEF,
        initialATK = attack,
        initialDEF = attributes.DEF,
        MAGIC = player and attributes.MAGIC or 0,
        breath = player and attributes.breath or 0,
        breathLimit = attributes.breathLimit,
        fatigue = 0,
        animationKey = attributes.animationKey,
        particleKey = attributes.particleKey,
        CritAnimationKey = attributes.CritAnimationKey,
        CritParticleKey = attributes.CritParticleKey,
        attackSkillAnimationKey = attackSkillAnimationKey,
        defenseSkillAnimationKey = defenseSkillAnimationKey,
        attackSkillFatiguePlus = attackSkillFatiguePlus,
        defenseSkillFatiguePlus = defenseSkillFatiguePlus,
        attackSkillBreathMinus = attackSkillBreathMinus,
        defenseSkillBreathMinus = defenseSkillBreathMinus,
        crit = rule.crit,
        attackSkill = attackSkill,
        defenseSkill = defenseSkill,
        isPlayer = player,
        poisoned = states.Poisoned or 0,
        weak = states.Weak or 0,
        addedStates = { Poisoned = 0, Weak = 0 },
        poisoning = SpecialAbilities.GetMagnitude(abilitySystem, Special.Poisoning) or 0,
        weaken = SpecialAbilities.GetMagnitude(abilitySystem, Special.Weaken) or 0,
        vampire = SpecialAbilities.GetMagnitude(abilitySystem, Special.Vampire) or 0,
        mucus = SpecialAbilities.GetMagnitude(abilitySystem, Special.Mucus) or 0,
        thunder = math.trunc(tonumber(SpecialAbilities.GetMagnitude(abilitySystem, Special.Thunder)) or 0),
        sureKill = SpecialAbilities.GetMagnitude(abilitySystem, Special.SureKill) ~= nil,
        berserk = SpecialAbilities.GetMagnitude(abilitySystem, Special.Berserk) ~= nil,
        hard = SpecialAbilities.GetMagnitude(abilitySystem, Special.Hard) ~= nil,
        magic = SpecialAbilities.GetMagnitude(abilitySystem, Special.Magic) ~= nil,
        compete = SpecialAbilities.GetMagnitude(abilitySystem, Special.Compete) ~= nil,
        first = SpecialAbilities.GetMagnitude(abilitySystem, Special.First) ~= nil,
        deathCurse = SpecialAbilities.GetMagnitude(abilitySystem, Special.DeathCurse) ~= nil,
        armorBreak = SpecialAbilities.GetMagnitude(abilitySystem, Special.ArmorBreak) ~= nil,
        burn = SpecialAbilities.GetMagnitude(abilitySystem, Special.Burn) ~= nil,
        auraField = SpecialAbilities.GetMagnitude(abilitySystem, Special.AuraField) ~= nil,
        frost = SpecialAbilities.GetMagnitude(abilitySystem, Special.Frost) ~= nil,
        frozenTurns = 0,
        hitCount = math.max(1, SpecialAbilities.GetMagnitude(abilitySystem, Special.MultiHit) or 1),
    }
end

function Controller:init(scene)
    self._scene = scene
    self._generation = 0
    self._running = false
    self._fastForward = false
    self._normalSpeed = 1
    self._inputDevice = nil
    self._attackSkillKeys = {
        Engine.InputActionKey.new({
            kind = Engine.ActionKind.JoystickAxis,
            code = sf.Joystick.Axis.PovX,
            threshold = -50,
            comparison = Engine.AxisComparison.Less,
        }),
    }
    self._defenseSkillKeys = {
        Engine.InputActionKey.new({
            kind = Engine.ActionKind.JoystickAxis,
            code = sf.Joystick.Axis.PovX,
            threshold = 50,
            comparison = Engine.AxisComparison.Greater,
        }),
    }
    self._criticalSelected = false
    self._attackSkillSelected = false
    self._defenseSkillSelected = false
    self._retreatRequested = false
    self._watchStops = {}
    self._actionButtonColours = {}
    self._fatigueColours = {}
    self._breathColours = { Lit = {}, Dim = {} }
    self._particles = self.ui.controls["Content"]:getParticleSystem()
end

function Controller:bind()
    for _, side in ipairs({ "Player", "Enemy" }) do
        self._fatigueColours[side] = self.ui.controls[side .. "FATIGUEValue"]:getColour():copy()
    end
    for name, method in pairs({
        AttackSkillButton = Controller.requestAttackSkill,
        CriticalButton = Controller.requestCritical,
        DefenseSkillButton = Controller.requestDefenseSkill,
        SpeedButton = Controller.toggleSpeed,
    }) do
        local action = self:bindCallback(method)
        self._actionButtonColours[name] = self.ui.controls[name]:getColour():copy()
        self.ui.controls[name]:setCanReceiveFocus(false)
        self.ui.controls[name]:addClickCallback(action)
        self.ui.controls[name]:addConfirmCallback(action)
        self.ui.controls[name]:addKeyDownCallback(self:bindCallback(Controller.onKeyDown))
    end
    self.ui.controls.SpeedHint:setHints({
        Engine.GamepadHint.new({ Button = Engine.JoystickButton.getRB(), Text = "", LongPress = false }),
    })
    self.ui.controls.RetreatHint:setHints({
        Engine.GamepadHint.new({ Button = Engine.JoystickButton.getB(), Text = "", LongPress = false }),
    })
    self:watch(self, "_fastForward", Controller.refreshSpeed)
    for _, kind in ipairs({ "Lit", "Dim" }) do
        for index = 1, self:getBreathBox(kind):getCount() do
            self._breathColours[kind][index] = self:getBreathCanvas(kind, index):getColour():copy()
        end
    end
    self:watch(self, "_criticalSelected", Controller.refreshCritical)
    self:watch(self, "_attackSkillSelected", Controller.refreshCritical)
    self:watch(self, "_defenseSkillSelected", Controller.refreshCritical)
    self:watch(self, "_retreatRequested", Controller.refreshCritical)
    self:watch(self, "_running", Controller.refreshCritical)
end

function Controller:refresh()
    self:refreshLocale()
end

function Controller:setBattleText(name, text)
    local control = assert(self.ui.controls[name])
    ---@cast control Engine.PlainText
    if name:match("Name$") then
        local area = assert(self.ui.controls[name .. "Area"])
        ---@cast area Engine.Canvas
        text = Engine.TextLayout.wrapPlainText(text, area:getSize().x, control)
    end
    self:setText(name, text)
    self.view:reflow()
end

function Controller:refreshLocale()
    for _, side in ipairs({ "Enemy", "Player" }) do
        for _, attribute in ipairs({ "HP", "ATK", "DEF", "FATIGUE", "BREATH" }) do
            local text = LOC(attribute == "FATIGUE" and "BATTLE_FATIGUE" or attribute)
            self:setBattleText(
                side .. attribute .. "Label", side == "Player" and attribute ~= "BREATH" and ":" .. text or text .. ":"
            )
        end
    end
    self:setText("RetreatText", LOC("BATTLE_RETREAT"))
    self:refreshInputHints()
    if self._playerActor ~= nil and self._enemyActor ~= nil then
        self:setBattleText("PlayerName", self._playerActor:getDisplayName())
        self:setBattleText("EnemyName", LOC(self._enemyActor.attributes.name))
    end
end

function Controller:open(player, enemy, onFinished)
    self:cancel()
    self._playerActor, self._enemyActor = player, enemy
    self._player = createState(player, true)
    local enemyState = createState(enemy, false)
    self._enemy = enemyState
    self._onFinished = onFinished
    self._criticalSelected = false
    self._attackSkillSelected = false
    self._defenseSkillSelected = false
    self._retreatRequested = false
    self._running = true
    self:observeState(self._player, "Player")
    self:observeState(self._enemy, "Enemy")
    self:setPortrait("PlayerPortrait", player)
    self:setPortrait("EnemyPortrait", enemy)
    self:refreshLocale()
    local rect = self._scene:getGameMap():getMapViewRect()
    local size = self.host:getSize()
    local bounds = Engine.ToFloatRect(rect.position.x, rect.position.y, rect.size.x, rect.size.y)
    local position = bounds:getCenter() - sf.Vector2f.new(size.x, size.y) / 2
    self.host:setPosition(sf.Vector2f.new(math.floor(position.x), math.floor(position.y)))
    self.host:showWithAnimation(
        "FadeIn",
        self:bindCallback(function (controller)
            if controller._running then
                controller.host:setActive(true)
                controller.host:requestKeyboardFocus()
                controller:schedule(Battle.startDelay, function ()
                    controller:beginTurn(not enemyState.first)
                end)
            end
        end)
    )
    self:playBreathAnimation()
end

function Controller:setPortrait(name, actor)
    local visual = Render.CaptureActorVisual(actor)
    local frameRect = assert(visual.rect or visual.textureRect)
    if name == "PlayerPortrait" then
        frameRect = Engine.ToIntRect(0, 0, frameRect.size.x, frameRect.size.y)
        visual.animatable = false
    end
    local portrait = assert(self.ui.controls[name])
    ---@cast portrait Engine.CharacterView
    portrait:setCharacter(
        visual.texture, frameRect, visual.scale, bool(visual.animatable), visual.switchInterval or 0.2, visual.material,
        visual.materialParameters, visual.surfaceProperties
    )
end

function Controller:observeState(state, side)
    ---@param controller Source.Windows.WindowBattle.Controller
    ---@param value      integer | nil
    ---@param oldValue   integer | Class.MissingValue | nil
    local function onHPChanged(controller, value, oldValue)
        -- HP exists before binding; immediate=false excludes the initial notification.
        ---@cast value integer
        ---@cast oldValue integer
        controller:onHPChanged(side, value - oldValue)
    end
    self._watchStops[#self._watchStops + 1] = self:watch(state, "HP", onHPChanged, false)
    for _, field in ipairs({ "HP", "ATK", "DEF", "fatigue" }) do
        self._watchStops[#self._watchStops + 1] = self:watch(state, field, function (controller, value)
            controller:setBattleText(side .. (field == "fatigue" and "FATIGUE" or field) .. "Value", tostring(value))
            if field == "ATK" or field == "DEF" then
                controller:refreshAttributeDelta(side, state, field)
            elseif field == "fatigue" then
                controller.ui.controls[side .. "FATIGUEValue"]:setColour(
                    state.fatigue >= Battle.skillFatigueLimit and sf.Color.Yellow or controller._fatigueColours[side]
                )
                if state.isPlayer and state.fatigue >= Battle.skillFatigueLimit then
                    controller._attackSkillSelected = false
                    controller._defenseSkillSelected = false
                end
            end
            controller:refreshCritical()
        end)
    end
    for _, field in ipairs({ "breath", "breathLimit" }) do
        self._watchStops[#self._watchStops + 1] = self:watch(state, field, function (controller)
            controller:refreshBreath(side, state)
            controller:refreshCritical()
        end)
    end
end

function Controller:refreshAttributeDelta(side, state, field)
    local delta = state[field] - state["initial" .. field]
    local name = side .. field .. "Delta"
    local label = assert(self.ui.controls[name])
    ---@cast label Engine.PlainText
    label:setVisible(delta ~= 0)
    label:setColour(delta > 0 and sf.Color.Green or sf.Color.Red)
    self:setBattleText(name, delta > 0 and "+" .. tostring(delta) or tostring(delta))
    self:layoutAttributeDeltas()
end

function Controller:layoutAttributeDeltas()
    for _, side in ipairs({ "Player", "Enemy" }) do
        for _, field in ipairs({ "ATK", "DEF" }) do
            local value = assert(self.ui.controls[side .. field .. "Value"])
            local label = assert(self.ui.controls[side .. field .. "Delta"])
            ---@cast value Engine.PlainText
            ---@cast label Engine.PlainText
            local bounds = value:getGlobalBounds()
            local labelSize = label:getSize()
            local middle = self.ui.controls["Content"]:getSize().x / 2
            local x = side == "Enemy" and bounds.position.x + bounds.size.x + 2 or bounds.position.x - labelSize.x - 2
            local y = bounds.position.y
            if (side == "Enemy" and x + labelSize.x > middle) or (side == "Player" and x < middle) then
                -- Keep long values and their small deltas out of the opposing column.
                x = side == "Enemy" and bounds.position.x + bounds.size.x - labelSize.x or bounds.position.x
                y = y - labelSize.y - 2
            end
            label:setPosition(sf.Vector2f.new(x, y))
        end
    end
end

function Controller:refreshInputHints()
    self._inputDevice = InputPresentation.GetDevice()
    local gamepad = self._inputDevice == Engine.InputHintDevice.Gamepad
    self.ui.controls.RetreatText:setVisible(self._inputDevice == Engine.InputHintDevice.KeyboardMouse)
    self.ui.controls.RetreatHint:setVisible(gamepad)
    self.ui.controls.SpeedHint:setVisible(gamepad)
end

function Controller:refreshSpeed()
    local x = self._fastForward and 24 or 0
    self.ui.controls.SpeedButton:setTextureRect(Engine.ToIntRect(x, 0, 24, 24))
end

function Controller:restoreSpeed()
    if self._fastForward then
        GlobalCore.TimeManager.setSpeed(self._normalSpeed)
        self._fastForward = false
    end
end

function Controller:toggleSpeed()
    if not self._running or self._retreatRequested then return end
    if self._fastForward then
        self:restoreSpeed()
    else
        self._normalSpeed = GlobalCore.TimeManager.getSpeed()
        GlobalCore.TimeManager.setSpeed(Battle.fastForwardSpeed)
        self._fastForward = true
    end
end

function Controller:onReturn()
    self:requestRetreat()
end

function Controller:onTick(deltaTime)
    if self._inputDevice ~= InputPresentation.GetDevice() then
        self:refreshInputHints()
    end
    WindowBase.onTick(self.host, deltaTime)
    self:layoutAttributeDeltas()
end

function Controller:onHPChanged(side, delta)
    if delta == 0 or not self._running then return end
    local portrait = assert(self.ui.controls[side .. "Portrait"])
    ---@cast portrait Engine.CharacterView
    -- CharacterView bounds and the Content particle system share local coordinates.
    local bounds = portrait:getGlobalBounds()
    local point = sf.Vector2f.new(
        math.lerp(bounds.position.x, bounds.position.x + bounds.size.x, math.random()),
        math.lerp(bounds.position.y, bounds.position.y + bounds.size.y, math.random())
    )
    BattleTextParticle.Emit(self._particles, point, delta)
end

---@diagnostic disable-next-line: unused, Shared Controller action mutation.
function Controller:changeHP(state, delta)
    local before = state.HP
    state.HP = math.trunc(math.clamp(before + delta, 0, state.MAXHP))
    return state.HP - before
end

function Controller:applyExternalDamage(player, damage)
    if not self._running or player ~= self._playerActor then
        return nil
    end
    local state = assert(self._player)
    self:changeHP(state, -damage)
    return state.HP
end

---@param generation integer
---@param action     fun()
local function battleAction(generation, action)
    ---@param controller Source.Windows.WindowBattle.Controller
    return function (controller)
        if controller._running and controller._generation == generation then
            action()
        end
    end
end

function Controller:schedule(delay, action)
    self._scene:addTimer(delay, self:bindCallback(battleAction(self._generation, action)))
end

---@diagnostic disable-next-line: unused, Shared Controller action calculation.
function Controller:calculateDamage(attacker, defender, critical, attackSkill)
    local atk, _, _, def = Battle.GetRealAttrInfo(attacker, defender)
    local base = math.max(0, atk - def)
    ---@type number
    local damage = base
    if attackSkill and base > 0 then
        local skill = assert(attacker.attackSkill, "Attack skill is missing")
        damage = skill.apply(base, attacker, defender)
        assert(math.isFinite(damage) and damage >= 0, "Battle attack skill must return finite non-negative damage")
    elseif critical and base > 0 then
        damage = attacker.crit(base, attacker, defender)
        assert(math.isFinite(damage) and damage >= 0, "Battle crit must return finite non-negative damage")
    end
    if attacker.deathCurse and atk >= defender.DEF then
        damage = damage * 2
    end
    damage = math.max(0, math.round(damage * math.max(0, 1 - attacker.fatigue / 100)))
    if not defender.isPlayer and defender.auraField
        and (defender.breath <= 0 or defender.breath >= defender.breathLimit) then
        damage = 0
    end
    return damage, base
end

---@diagnostic disable-next-line: unused, Shared Controller action calculation.
function Controller:skillBreathCost(state, units)
    return math.floor(state.breathLimit / 6) * (units or 1)
end

---@diagnostic disable-next-line: unused, Shared Controller action calculation.
function Controller:canAffordSkill(state, cost)
    return cost > 0 and state.breath >= cost
end

function Controller:canCritical(attacker, defender)
    local cost = attacker.isPlayer and self:skillBreathCost(attacker) or attacker.breathLimit
    return self:canAffordSkill(attacker, cost) and self:calculateDamage(attacker, defender, true) > 0
end

function Controller:canAttackSkill(attacker, defender)
    return attacker.isPlayer and attacker.attackSkill ~= nil and attacker.fatigue < Battle.skillFatigueLimit
        and self:canAffordSkill(attacker, self:skillBreathCost(attacker, attacker.attackSkillBreathMinus))
        and self:calculateDamage(attacker, defender, false, true) > 0
end

function Controller:canDefenseSkill(state)
    return state.isPlayer and state.defenseSkill ~= nil and state.fatigue < Battle.skillFatigueLimit
        and self:canAffordSkill(state, self:skillBreathCost(state, state.defenseSkillBreathMinus))
end

function Controller:requestCritical()
    if self._running and not self._retreatRequested and not self._criticalSelected
        and self:canCritical(assert(self._player), assert(self._enemy)) then
        self._criticalSelected = true
        self._attackSkillSelected = false
        self._defenseSkillSelected = false
    end
end

function Controller:requestAttackSkill()
    if self._running and not self._retreatRequested and not self._attackSkillSelected
        and self:canAttackSkill(assert(self._player), assert(self._enemy)) then
        self._attackSkillSelected = true
        self._criticalSelected = false
        self._defenseSkillSelected = false
    end
end

function Controller:requestDefenseSkill()
    if self._running and not self._retreatRequested
        and not self._defenseSkillSelected and self:canDefenseSkill(assert(self._player)) then
        self._defenseSkillSelected = true
        self._criticalSelected = false
        self._attackSkillSelected = false
    end
end

function Controller:requestRetreat()
    if self._running then
        self._retreatRequested = true
        self._criticalSelected = false
        self._attackSkillSelected = false
        self._defenseSkillSelected = false
    end
end

function Controller:onKeyDown(_kwargs)
    if not self._running then return end
    if Input.getKeyPressed(sf.Keyboard.Key.Q, true)
        or Input.isAnyJoystickButtonTriggered(Engine.JoystickButton.getB(), true) then
        self:requestRetreat()
    elseif Input.getKeyPressed(sf.Keyboard.Key.Space, true)
        or Input.isAnyJoystickButtonTriggered(Engine.JoystickButton.getRB(), true) then
        self:toggleSpeed()
    elseif Input.getKeyPressed(sf.Keyboard.Key.C, true)
        or Input.isAnyJoystickButtonTriggered(Engine.JoystickButton.getA(), true) then
        self:requestCritical()
    elseif Input.getKeyPressed(sf.Keyboard.Key.Z, true) or Input.isActionTriggered(self._attackSkillKeys, true) then
        self:requestAttackSkill()
    elseif Input.getKeyPressed(sf.Keyboard.Key.X, true) or Input.isActionTriggered(self._defenseSkillKeys, true) then
        self:requestDefenseSkill()
    end
end

function Controller:beginTurn(playerTurn, remainingHits)
    if self._retreatRequested then
        self:finish("retreat")
        return
    end
    if self._player == nil or self._enemy == nil then
        return
    end
    local attacker = playerTurn and self._player or self._enemy
    if remainingHits == nil and attacker.frozenTurns > 0 then
        attacker.frozenTurns = attacker.frozenTurns - 1
        self:schedule(Battle.attackInterval + Battle.attackExtraDelay, function ()
            self:beginTurn(not playerTurn)
        end)
        return
    end
    local defender = playerTurn and self._enemy or self._player
    local hits = playerTurn and 1 or (remainingHits or attacker.hitCount)
    local attackSkill = false
    local critical = false
    if playerTurn then
        if self._attackSkillSelected and self:canAttackSkill(attacker, defender) then
            attackSkill = true
        elseif self._criticalSelected and self:canCritical(attacker, defender) then
            critical = true
        end
        self._attackSkillSelected = false
        self._criticalSelected = false
    else
        critical = self:canCritical(attacker, defender)
    end
    if attackSkill then
        self:performAttack(attacker, defender, false, hits, true)
    elseif critical then
        self:criticalAttack(attacker, defender, hits)
    else
        self:normalAttack(attacker, defender, hits)
    end
end

function Controller:normalAttack(attacker, defender, remainingHits)
    self:performAttack(attacker, defender, false, remainingHits)
end

function Controller:criticalAttack(attacker, defender, remainingHits)
    self:performAttack(attacker, defender, true, remainingHits)
end

---@param tags      Engine.AnimationTimeTag[]
---@param earliest? number
---@return number | nil
local function damageTime(tags, earliest)
    for _, tag in ipairs(tags) do
        if tag.tag == "dmg" and (earliest == nil or tag.time < earliest) then
            earliest = tag.time
        end
    end
    return earliest
end

function Controller:playAttackEffect(playerTarget, animationKey, particleKey)
    local duration = 0.0
    ---@type number | nil
    local hitTime
    if bool(animationKey) then
        local animation = Animation.new(GlobalData.GetAnimation(animationKey), false)
        local portrait = playerTarget and self.ui.controls.PlayerPortrait or self.ui.controls.EnemyPortrait
        animation:setPosition(portrait:getGlobalBounds():getCenter())
        self.ui.controls.Content:addAnim(animation)
        duration = animation:getVisualDuration()
        hitTime = damageTime(animation:getAllTimeTags())
    end
    if bool(particleKey) then
        local view = playerTarget and self.ui.controls.PlayerHitEffect or self.ui.controls.EnemyHitEffect
        if view:getParticle() ~= particleKey then
            view:setParticle(particleKey)
        end
        local emitter = assert(view:getEmitter(), "Missing battle particle emitter: " .. particleKey)
        emitter:restart()
        local configuration = emitter:getConfiguration()
        hitTime = damageTime(configuration.timeTags, hitTime)
        -- Match map one-shots. Fading sparks and ribbon tails do not delay the next attack.
        for _, track in ipairs(configuration.tracks) do
            if track.enabled and track.subEmitter == nil then
                duration = math.max(duration, track.delay + track.duration)
            end
        end
    end
    return hitTime or 0, duration
end

function Controller:performAttack(attacker, defender, critical, remainingHits, attackSkill)
    local damage, base = self:calculateDamage(attacker, defender, critical, attackSkill)
    local defenseSkill = false
    if not attacker.isPlayer and self._defenseSkillSelected and damage > 0 and self:canDefenseSkill(defender) then
        local skill = assert(defender.defenseSkill, "Defense skill is missing")
        local applied = skill.apply(damage, attacker, defender)
        assert(math.isFinite(applied) and applied >= 0, "Battle defense skill must return finite non-negative damage")
        damage = math.max(0, math.round(applied))
        defenseSkill = true
        self._defenseSkillSelected = false
    end
    local animationKey, particleKey = attacker.animationKey, attacker.particleKey
    if base == 0 then
        animationKey, particleKey = "", "SteelClash"
    elseif damage == 0 and not defenseSkill then
        animationKey, particleKey = "08_miss", ""
    elseif attackSkill and bool(attacker.attackSkillAnimationKey) then
        animationKey, particleKey = attacker.attackSkillAnimationKey, ""
    elseif defenseSkill and bool(defender.defenseSkillAnimationKey) then
        animationKey, particleKey = defender.defenseSkillAnimationKey, ""
    elseif critical and not defenseSkill then
        animationKey, particleKey = attacker.CritAnimationKey, attacker.CritParticleKey
    end
    local hitTime, duration = self:playAttackEffect(defender.isPlayer, animationKey, particleKey)
    local function hit()
        self:receiveAttack(attacker, defender, damage, critical, attackSkill, defenseSkill)
        if attacker.burn and remainingHits == 1 and defender.HP > 0 then
            attacker.ATK = BurnAbility.NextAttack(attacker.ATK)
        end
    end
    if hitTime <= 0 then
        hit()
    else
        self:schedule(hitTime, hit)
    end
    local visualWait = math.max(hitTime, duration)
    local chain = remainingHits - 1 > 0
    ---@type number
    local delay = visualWait
    if not chain then
        delay = delay + Battle.attackInterval + Battle.attackExtraDelay
    end
    self:schedule(delay, function ()
        if defender.HP <= 0 then
            self:finish(defender.isPlayer and "lose" or "win")
        elseif chain then
            self:beginTurn(false, remainingHits - 1)
        else
            self:beginTurn(not attacker.isPlayer)
        end
    end)
end

---@diagnostic disable-next-line: unused, Shared Controller action mutation.
function Controller:addBreath(state, amount)
    local maximum = math.max(0, state.breathLimit - (state.isPlayer and 1 or 0))
    state.breath = math.min(maximum, state.breath + amount)
end

function Controller:receiveAttack(attacker, defender, damage, critical, attackSkill, defenseSkill)
    if defenseSkill and defender.isPlayer then
        assert(defender.defenseSkill, "Defense skill is missing")
        defender.breath = defender.breath - self:skillBreathCost(defender, defender.defenseSkillBreathMinus)
        defender.fatigue = defender.fatigue + defender.defenseSkillFatiguePlus
    end
    if damage > 0 then
        if attackSkill then
            assert(attacker.attackSkill, "Attack skill is missing")
            attacker.breath = attacker.breath - self:skillBreathCost(attacker, attacker.attackSkillBreathMinus)
            attacker.fatigue = attacker.fatigue + attacker.attackSkillFatiguePlus
        elseif critical then
            attacker.breath = attacker.isPlayer and attacker.breath - self:skillBreathCost(attacker) or 0
            attacker.fatigue = attacker.fatigue + Battle.criticalFatigue
        else
            local player = assert(self._player)
            local _, _, _, defense = Battle.GetRealAttrInfo(attacker, defender)
            local gain = player.ATK > 0 and math.round(defense / player.ATK * 6) or 0
            self:addBreath(attacker, gain)
        end
        -- Defense skill remaining damage does not grant breath to the skill user.
        if not defenseSkill and not (attacker.thunder > 0 and defender.isPlayer) then
            self:addBreath(defender, math.round(damage / (defender.isPlayer and 10 or 3)))
        end
    end
    if damage <= 0 then return end
    local lostHP = -self:changeHP(defender, -damage)
    if defender.HP > 0 then
        self:changeHP(defender, -PoisonedAbility.CalculateDamage(damage, defender.poisoned))
    end
    self:changeHP(attacker, VampireAbility.CalculateHealing(lostHP, attacker.vampire))
    local guard = defenseSkill and defender.defenseSkill or nil
    if guard ~= nil and guard.immuneAttackEffects then
        if critical and guard.reflectCriticalEffects then
            self:applyAttackEffects(attacker, attacker, true)
        end
    else
        self:applyAttackEffects(attacker, defender, critical)
    end
    if attackSkill then
        local skill = assert(attacker.attackSkill)
        if skill.conversion ~= nil then
            local attackGain, defenseLoss = skill.conversion(attacker)
            attacker.ATK = attacker.ATK + attackGain
            attacker.DEF = math.max(0, attacker.DEF - defenseLoss)
        end
    end
    if critical and attacker.berserk then
        self:changeHP(attacker, -math.floor(attacker.HP / 2))
    end
end

function Controller:applyAttackEffects(attacker, target, critical)
    self:applyAttackStates(attacker, target)
    if not attacker.isPlayer then
        target.fatigue = target.fatigue + attacker.mucus
        if critical then
            if attacker.thunder > 0 then
                target.breath = math.max(0, target.breath - math.floor(target.breathLimit / 3))
                target.fatigue = target.fatigue + attacker.thunder
            end
            if attacker.frost then
                target.frozenTurns = 1
            end
        end
    end
end

function Controller:applyAttackStates(attacker, defender)
    defender.poisoned = defender.poisoned + attacker.poisoning
    defender.weak = defender.weak + attacker.weaken
    defender.addedStates.Poisoned = defender.addedStates.Poisoned + attacker.poisoning
    defender.addedStates.Weak = defender.addedStates.Weak + attacker.weaken
    -- The snapshot already includes pre-existing Weak modifiers.
    defender.ATK = math.max(0, defender.ATK - attacker.weaken)
    defender.DEF = math.max(0, defender.DEF - attacker.weaken)
    if attacker.poisoning > 0 or attacker.weaken > 0 then
        local animation = Animation.new(GlobalData.GetAnimation("special"), false)
        local portrait = defender.isPlayer and self.ui.controls.PlayerPortrait or self.ui.controls.EnemyPortrait
        animation:setPosition(portrait:getGlobalBounds():getCenter())
        self.ui.controls["Content"]:addAnim(animation)
    end
end

function Controller:refreshActionButton(name, selected, enabled)
    local button
    local selectedImage
    if name == "CriticalButton" then
        button = self.ui.controls.CriticalButton
        selectedImage = self.ui.controls.CriticalButtonSelected
    elseif name == "AttackSkillButton" then
        button = self.ui.controls.AttackSkillButton
        selectedImage = self.ui.controls.AttackSkillButtonSelected
    else
        button = self.ui.controls.DefenseSkillButton
        selectedImage = self.ui.controls.DefenseSkillButtonSelected
    end
    button:setVisible(not selected)
    button:setActive(enabled == true)
    button:setColour(enabled and self._actionButtonColours[name] or sf.Color.new(128, 128, 128, 255))
    selectedImage:setVisible(selected == true)
end

function Controller:refreshCritical()
    if not self._running or self._retreatRequested or self._player == nil or self._enemy == nil then
        self:refreshActionButton("CriticalButton", false, false)
        self:refreshActionButton("AttackSkillButton", false, false)
        self:refreshActionButton("DefenseSkillButton", false, false)
        self.ui.controls.SpeedButton:setActive(false)
        return
    end
    self:refreshActionButton(
        "CriticalButton", self._criticalSelected,
        not self._criticalSelected and self:canCritical(self._player, self._enemy)
    )
    self:refreshActionButton(
        "AttackSkillButton", self._attackSkillSelected,
        not self._attackSkillSelected and self:canAttackSkill(self._player, self._enemy)
    )
    self:refreshActionButton(
        "DefenseSkillButton", self._defenseSkillSelected,
        not self._defenseSkillSelected and self:canDefenseSkill(self._player)
    )
    self.ui.controls.SpeedButton:setActive(true)
end

function Controller:refreshBreath(side, state)
    local unit = math.floor(state.breathLimit / 6)
    local fraction = state.isPlayer and (unit > 0 and state.breath % unit / unit or 0)
        or (state.breathLimit > 0 and state.breath / state.breathLimit or 0)
    local bar = assert(self.ui.controls[side .. "BreathBar"])
    ---@cast bar Engine.ProgressBar
    bar:setProgress(fraction)
    if state.isPlayer then
        for _, kind in ipairs({ "Lit", "Dim" }) do
            for index = 1, self:getBreathBox(kind):getCount() do
                local lit = unit > 0 and state.breath >= unit * index
                local canvas = self:getBreathCanvas(kind, index)
                canvas:setVisible(true)
                canvas:setColour((lit == (kind == "Lit")) and self._breathColours[kind][index] or sf.Color.Transparent)
            end
        end
    end
end

function Controller:getBreathBox(kind)
    local box = assert(self.ui.controls["Breath" .. kind])
    assert(Class.isInstance(box, Engine.WrapBox), "Breath group must be an Engine.WrapBox")
    ---@cast box Engine.WrapBox
    return box
end

function Controller:getBreathCanvas(kind, index)
    local canvas = self:getBreathBox(kind):get(index)
    assert(Class.isInstance(canvas, Engine.Canvas), "Breath template must be an Engine.Canvas")
    ---@cast canvas Engine.Canvas
    return canvas
end

function Controller:playBreathAnimation()
    for _, kind in ipairs({ "Lit", "Dim" }) do
        local data = GlobalData.GetAnimation("BattleBreath" .. kind)
        for index = 1, self:getBreathBox(kind):getCount() do
            local canvas = self:getBreathCanvas(kind, index)
            canvas:clearAnims()
            local animation = Animation.new(data, false)
            local preview = canvas:getChildren()[1]
            ---@cast preview Engine.Image
            local previewBounds = preview:getTransform():transformRect(preview:getLocalBounds())
            animation:setPosition(sf.Vector2f.new(previewBounds:getCenter().x, canvas:getSize().y / 2))
            canvas:addAnim(animation)
            preview:setVisible(false)
        end
    end
    self:schedule(1.2, function () self:playBreathAnimation() end)
end

---@param controller Source.Windows.WindowBattle.Controller
---@param result     Source.Windows.WindowBattle.Result
---@param callback   Source.Windows.WindowBattle.Finished | nil
---@param player     Source.Windows.WindowBattle.BattlerState
local function finishBattle(controller, result, callback, player)
    local hp, breath, addedStates = player.HP, player.breath, player.addedStates
    if result == "retreat" then
        GlobalCore.AudioManager.playSound(GameSystem.GetCancelSE())
    end
    controller:cancel()
    if callback ~= nil then callback(result, hp, breath, addedStates) end
end

function Controller:finish(result)
    finishBattle(self, result, self._onFinished, assert(self._player))
end

function Controller:cancel()
    self:restoreSpeed()
    self._generation = self._generation + 1
    self._running = false
    self._criticalSelected = false
    self._attackSkillSelected = false
    self._defenseSkillSelected = false
    self._onFinished = nil
    for _, stop in ipairs(self._watchStops) do
        stop()
    end
    self._watchStops = {}
    self.ui.controls["Content"]:clearAnims()
    for _, view in ipairs({ self.ui.controls.PlayerHitEffect, self.ui.controls.EnemyHitEffect }) do
        if bool(view:getParticle()) then
            view:setParticle("")
        end
    end
    self._particles:clear()
    for _, kind in ipairs({ "Lit", "Dim" }) do
        for index = 1, self:getBreathBox(kind):getCount() do
            self:getBreathCanvas(kind, index):clearAnims()
        end
    end
    self.host:setActive(false)
    self.host:hideImmediate()
    self._playerActor, self._enemyActor = nil, nil
    self._player, self._enemy = nil, nil
end

function Controller:dispose()
    self:cancel()
    super(Controller, self).dispose()
end

return Ui.DefineWindow(View, Controller, WindowBase)
