-- Cycle 4 check runner for the combat and farm area:
-- Farm.clearTarget (a living titan is no longer marked dead), NapeExtendSize,
-- Combat.SpearBossOnly, Combat.registerBossLimbs (rate limit and damage
-- extender), Reload.perform force and the real swing counter, CombatPro
-- FinishTargetHp with the hysteresis off, CritDamage, AutoDodgeIgnoreTarget
-- and Targets.pick TargetMaxDistance.
-- Run: ./tools/luau/luau.exe tools/agent_checks/cycle4_combat.lua

local checks = 0
local failures = 0
local function check(name, ok, detail)
	checks = checks + 1
	if ok then
		print("  ok   " .. name)
	else
		failures = failures + 1
		print("  FAIL " .. name .. (detail ~= nil and (" -> " .. tostring(detail)) or ""))
	end
end

local mock = require("../robloxmock")()
game = mock.game
workspace = mock.Workspace
Instance = mock.Instance
Enum = mock.Enum
UDim = mock.UDim
UDim2 = mock.UDim2
Vector2 = mock.Vector2
Vector3 = mock.Vector3
CFrame = mock.CFrame
Color3 = mock.Color3
task = mock.task
gethui = function()
	return mock.CoreGui
end
getgenv = function()
	return {}
end
typeof = function(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end
warn = function() end

local function load(path)
	local factory = require(path)
	setfenv(factory, getfenv(0))
	return factory
end

local Ctx = { state = {} }
Ctx.Util = load("../../src/Util")(Ctx)
Ctx.Core = load("../../src/Core")(Ctx)
Ctx.Config = load("../../src/Config")(Ctx)
Ctx.Remotes = load("../../src/Remotes")(Ctx)
Ctx.Targets = load("../../src/Targets")(Ctx)
Ctx.Stealth = { shouldPause = function()
	return false
end }
Ctx.Diagnostics = { error = function() end }
Ctx.GameUI = { blades = function()
	return nil, nil
end }
Ctx.Stats = { session = { bladesReloaded = 0 } }

-- Remote stubs that record what the combat and reload modules send.
local refillCalls = 0
local hitboxCalls = {}
local spearCalls = {}
local postCalls = {}
Ctx.Remotes.refill = function()
	refillCalls = refillCalls + 1
	return true
end
Ctx.Remotes.registerHitbox = function(part, damage, critical)
	table.insert(hitboxCalls, { part = part, damage = damage, critical = critical })
	return true
end
Ctx.Remotes.fireSpears = function(position)
	table.insert(spearCalls, position)
	return true
end
Ctx.Remotes.post = function(category, action, ...)
	table.insert(postCalls, { category = category, action = action })
	return true
end

local Combat = load("../../src/Features/Combat")(Ctx)
Ctx.Combat = Combat
local Reload = load("../../src/Features/Reload")(Ctx)
Ctx.Reload = Reload
local Farm = load("../../src/Features/Farm")(Ctx)
Ctx.Farm = Farm
local function newCombatPro()
	return load("../../src/Features/CombatPro")(Ctx)
end
local CombatPro = newCombatPro()
Ctx.CombatPro = CombatPro

local function newCombat()
	return load("../../src/Features/Combat")(Ctx)
end

-- Character fixture: HumanoidRootPart at (30, 10, 0) and a healthy humanoid.
local player = mock.services.Players.LocalPlayer
local character = player.Character
local croot = character:FindFirstChild("HumanoidRootPart")
if not croot then
	croot = Instance.new("HumanoidRootPart", "HumanoidRootPart")
	character:AddChild(croot)
end
croot.Position = Vector3.new(30, 10, 0)
croot.CFrame = CFrame.new(30, 10, 0)
croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
local chum = Instance.new("Humanoid", "Humanoid")
chum.Health = 100
chum.MaxHealth = 100
character:AddChild(chum)

local titansFolder = Instance.new("Folder", "Titans")
titansFolder.Parent = workspace

-- Builds a titan model in the Titans folder. The nape sits in Hitboxes/Hit
-- like the real game so Targets.getTitans finds it.
local function makeTitan(name, opts)
	opts = opts or {}
	local model = Instance.new("Model", name)
	model.Parent = titansFolder
	local root = Instance.new("HumanoidRootPart", "HumanoidRootPart")
	root.Position = opts.rootPos or Vector3.new(0, 0, 0)
	model:AddChild(root)
	local hitboxes = Instance.new("Folder", "Hitboxes")
	model:AddChild(hitboxes)
	local hit = Instance.new("Folder", "Hit")
	hitboxes:AddChild(hit)
	local nape = Instance.new("BasePart", "Nape")
	nape.Position = opts.napePos or Vector3.new(0, 10, 0)
	nape.CFrame = CFrame.new(0, 10, 0)
	nape.Transparency = 0
	nape.Size = opts.napeSize or Vector3.new(2, 2, 2)
	hit:AddChild(nape)
	local hum = Instance.new("Humanoid", "Humanoid")
	hum.Health = opts.hp or 100
	hum.MaxHealth = 100
	model:AddChild(hum)
	return {
		model = model,
		nape = nape,
		humanoid = hum,
		name = name,
		dist = opts.dist or 30,
		hp = opts.hp or 100,
		isBoss = opts.isBoss == true,
	}
end

local settings = Ctx.Config.Get()

-------------------------------------------------------------------------------
-- Defaults
-------------------------------------------------------------------------------
check("the new combat keys have neutral defaults in Config.DEFAULTS",
	settings.SpearBossOnly == false and settings.NapeExtendSize == 12 and settings.CritDamage == 500
		and settings.AutoDodgeIgnoreTarget == false and settings.TargetMaxDistance == 0,
	tostring(settings.SpearBossOnly) .. "/" .. tostring(settings.NapeExtendSize) .. "/" .. tostring(settings.CritDamage)
		.. "/" .. tostring(settings.AutoDodgeIgnoreTarget) .. "/" .. tostring(settings.TargetMaxDistance))

-------------------------------------------------------------------------------
-- Farm.clearTarget keeps a living titan available
-------------------------------------------------------------------------------
local titanA = makeTitan("Titan_A", { dist = 30 })
settings.AutoFarm = true
settings.Kaitun = false
settings.CombatEngine = "Classic"
Ctx.state.target = nil
Farm.update(0.016)
local clearedEntry = Farm.currentTarget()
check("farm picks the titan and publishes it", clearedEntry ~= nil and clearedEntry.model == titanA.model and Ctx.state.target == clearedEntry, tostring(clearedEntry ~= nil))

settings.AutoFarm = false
Farm.update(0.016)
local stillAlive = Ctx.Targets.isAlive(clearedEntry)
local pickedAgain = Ctx.Targets.pick(Ctx.Targets.getTitans(), "Closest")
check("turning farm off clears the target without marking the living titan dead",
	Farm.currentTarget() == nil and stillAlive == true and pickedAgain ~= nil and pickedAgain.model == titanA.model,
	tostring(Farm.currentTarget()) .. "/" .. tostring(stillAlive) .. "/" .. tostring(pickedAgain and pickedAgain.model.Name))

settings.AutoFarm = true
Farm.update(0.016)
check("turning farm back on retargets the same titan", Farm.currentTarget() ~= nil and Farm.currentTarget().model == titanA.model, tostring(Farm.currentTarget() and Farm.currentTarget().model.Name))
settings.AutoFarm = false

-------------------------------------------------------------------------------
-- NapeExtendSize
-------------------------------------------------------------------------------
titanA.nape.Size = Vector3.new(4, 4, 4)
settings.NapeExtend = true
Farm.extendNapes()
check("nape extend uses the default size 12", titanA.nape.Size.X == 12 and titanA.nape.Size.Y == 12 and titanA.nape.Size.Z == 12, tostring(titanA.nape.Size.X))

titanA.nape.Size = Vector3.new(4, 4, 4)
settings.NapeExtendSize = 24
Farm.extendNapes()
check("nape extend grows to the configured size 24", titanA.nape.Size.X == 24 and titanA.nape.Size.Y == 24 and titanA.nape.Size.Z == 24, tostring(titanA.nape.Size.X))

titanA.nape.Size = Vector3.new(4, 4, 4)
settings.NapeExtendSize = 999
Farm.extendNapes()
check("nape extend size clamps to 32", titanA.nape.Size.X == 32, tostring(titanA.nape.Size.X))

titanA.nape.Size = Vector3.new(4, 4, 4)
settings.NapeExtendSize = 1
Farm.extendNapes()
check("nape extend size clamps to 8", titanA.nape.Size.X == 8, tostring(titanA.nape.Size.X))

settings.NapeExtendSize = 12
settings.NapeExtend = false
titanA.nape.Size = Vector3.new(2, 2, 2)

-------------------------------------------------------------------------------
-- Combat: SpearBossOnly and registerBossLimbs
-------------------------------------------------------------------------------
local function resetCombatState(combat)
	combat.state.lastSpear = 0
	combat.state.lastSlash = 0
	combat.state.slashCount = 0
end

local function baseCombatSettings()
	settings.AutoFarm = true
	settings.Kaitun = false
	settings.raidEnraged = nil
	Ctx.state.raidEnraged = nil
	settings.SpearBossOnly = false
	settings.InfiniteSpears = false
	settings.DamageExtender = false
	settings.DamageMultiplier = 3
	settings.MultiHit = 1
	settings.AutoUseSkills = false
end

baseCombatSettings()
local normalEntry = makeTitan("Normal_Titan", { dist = 30 })
local bossEntry = makeTitan("Colossal_Boss", { dist = 60, isBoss = true })

local cSpear = newCombat()
resetCombatState(cSpear)
Ctx.state.target = normalEntry
spearCalls = {}
hitboxCalls = {}
cSpear.update()
check("spears fire at a normal titan by default", #spearCalls >= 1 and #hitboxCalls >= 1, tostring(#spearCalls))

settings.SpearBossOnly = true
local cSpearOnly = newCombat()
resetCombatState(cSpearOnly)
Ctx.state.target = normalEntry
spearCalls = {}
cSpearOnly.update()
check("SpearBossOnly keeps the spears for bosses on a normal titan", #spearCalls == 0, tostring(#spearCalls))

local cSpearBoss = newCombat()
resetCombatState(cSpearBoss)
Ctx.state.target = bossEntry
spearCalls = {}
cSpearBoss.update()
check("SpearBossOnly still fires spears at a boss", #spearCalls >= 1, tostring(#spearCalls))
settings.SpearBossOnly = false
Ctx.state.target = nil

-- registerBossLimbs: rate limit per boss and Damage Extender arguments.
local limbModel = bossEntry.model
local limbNames = { "Leg_L", "Leg_R", "Knee_L", "Knee_R", "Ankle_L", "Ankle_R", "Arm_L", "Arm_R" }
for _, limbName in ipairs(limbNames) do
	local part = Instance.new("BasePart", limbName)
	limbModel:AddChild(part)
end
hitboxCalls = {}
local limbsOk = Combat.registerBossLimbs(bossEntry, settings)
check("registerBossLimbs registers the eight limbs with the base damage",
	limbsOk == true and #hitboxCalls == 8 and hitboxCalls[1].damage == 500 and hitboxCalls[1].critical == 100,
	tostring(limbsOk) .. "/" .. tostring(#hitboxCalls) .. "/" .. tostring(hitboxCalls[1] and hitboxCalls[1].damage))

local limbsAgain = Combat.registerBossLimbs(bossEntry, settings)
check("registerBossLimbs is rate limited per boss", limbsAgain == false and #hitboxCalls == 8, tostring(limbsAgain) .. "/" .. tostring(#hitboxCalls))

local bossTwo = makeTitan("Armored_Boss", { dist = 60, isBoss = true })
local legTwo = Instance.new("BasePart", "Leg_L")
bossTwo.model:AddChild(legTwo)
settings.DamageExtender = true
settings.DamageMultiplier = 3
hitboxCalls = {}
local extenderOk = Combat.registerBossLimbs(bossTwo, settings)
check("registerBossLimbs applies Damage Extender to the limb damage",
	extenderOk == true and #hitboxCalls == 1 and hitboxCalls[1].part == legTwo and hitboxCalls[1].damage == 1500 and hitboxCalls[1].critical == 300,
	tostring(hitboxCalls[1] and hitboxCalls[1].damage) .. "/" .. tostring(hitboxCalls[1] and hitboxCalls[1].critical))
settings.DamageExtender = false

local realNow = Ctx.Util.now
local later = realNow() + 1
Ctx.Util.now = function()
	return later
end
hitboxCalls = {}
local limbsLater = Combat.registerBossLimbs(bossEntry, settings)
Ctx.Util.now = realNow
check("registerBossLimbs registers again after the rate limit window",
	limbsLater == true and #hitboxCalls == 8 and hitboxCalls[1].damage == 500,
	tostring(limbsLater) .. "/" .. tostring(#hitboxCalls))
hitboxCalls = {}

-------------------------------------------------------------------------------
-- Reload: force argument and the real slash counter
-------------------------------------------------------------------------------
local savedPickStation = Reload.pickStation
Reload.pickStation = function()
	return nil
end
Ctx.Stats.session.bladesReloaded = 0
refillCalls = 0
Reload.state.lastReload = 0
local reloadFirst = Reload.perform()
local reloadSecond = Reload.perform()
local reloadForced = Reload.perform(true)
check("Reload.perform honours force inside the one second cooldown",
	reloadFirst == true and reloadSecond == false and reloadForced == true and refillCalls == 2 and Ctx.Stats.session.bladesReloaded == 2,
	tostring(reloadFirst) .. "/" .. tostring(reloadSecond) .. "/" .. tostring(reloadForced) .. "/" .. tostring(refillCalls))

local savedIsBroken = Reload.isBroken
Reload.isBroken = function()
	return false
end
settings.AutoReload = true
Reload.state.lastReload = 0
Reload.state.slashCounter = 0
Reload.state.slashBase = nil
local reloadsBefore = Ctx.Stats.session.bladesReloaded
local cReload = newCombat()
resetCombatState(cReload)
Ctx.Combat = cReload
cReload.state.slashCount = 5
refillCalls = 0
for _ = 1, 45 do
	Reload.update()
end
check("slow reload ticks no longer count as swings when the combat counter exists",
	Ctx.Stats.session.bladesReloaded == reloadsBefore and refillCalls == 0 and Reload.state.slashCounter == 0,
	tostring(Ctx.Stats.session.bladesReloaded - reloadsBefore) .. "/" .. tostring(Reload.state.slashCounter))

cReload.state.slashCount = 44
Reload.update()
check("39 real swings do not trigger the fallback reload", Ctx.Stats.session.bladesReloaded == reloadsBefore and Reload.state.slashCounter == 39, tostring(Reload.state.slashCounter))

cReload.state.slashCount = 45
Reload.update()
check("40 real swings trigger the fallback reload and reset the base",
	Ctx.Stats.session.bladesReloaded == reloadsBefore + 1 and refillCalls == 1 and Reload.state.slashCounter == 0 and Reload.state.slashBase == 45,
	tostring(Ctx.Stats.session.bladesReloaded - reloadsBefore) .. "/" .. tostring(Reload.state.slashCounter) .. "/" .. tostring(Reload.state.slashBase))

Reload.update()
check("the swing counter starts over after the reload", Ctx.Stats.session.bladesReloaded == reloadsBefore + 1 and Reload.state.slashCounter == 0, tostring(Ctx.Stats.session.bladesReloaded - reloadsBefore))
settings.AutoReload = false
Reload.isBroken = savedIsBroken
Reload.pickStation = savedPickStation
Ctx.Combat = Combat

-------------------------------------------------------------------------------
-- CombatPro
-------------------------------------------------------------------------------
local function baseProSettings()
	settings.AutoFarm = true
	settings.Kaitun = false
	settings.CombatEngine = "Nape Orbit"
	settings.TargetPriority = "Smart"
	settings.TargetHysteresis = 0
	settings.FinishTargetHp = 0
	settings.AutoDodge = false
	settings.AutoCrit = false
	settings.LungeDodge = false
	settings.AutoParry = false
	settings.CombatCombo = false
	settings.LowHpRetreat = false
	settings.FallProtection = false
	settings.AntiRagdoll = false
	settings.AutoBladeSwap = false
	settings.GasGuard = false
	settings.InfiniteStamina = false
	settings.DashAssist = false
	settings.CounterAttack = false
	settings.PredictionEnabled = true
	settings.PredictionLead = 0.15
	settings.PredictionAccel = false
	settings.OrbitDirection = "Auto"
	settings.OrbitFlipInterval = 0
	settings.CritDamage = 500
	settings.AutoDodgeIgnoreTarget = false
	settings.DodgeRange = 28
	Ctx.state.target = nil
	titanA.nape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
	croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
	croot.Position = Vector3.new(30, 10, 0)
	chum.Health = 100
	chum.MaxHealth = 100
end

local function withTitans(list, fn)
	local saved = Ctx.Targets.getTitans
	Ctx.Targets.getTitans = function()
		return list
	end
	local ok, err = pcall(fn)
	Ctx.Targets.getTitans = saved
	if not ok then
		error(err, 0)
	end
end

-- Finish target commit in Smart priority with TargetHysteresis at 0.
baseProSettings()
local nearDead = makeTitan("NearDead", { dist = 30, hp = 10 })
local fresh = makeTitan("Fresh", { dist = 5, hp = 100 })
local finishList = { nearDead, fresh }
settings.FinishTargetHp = 0
local cHoldOff = newCombatPro()
Ctx.state.target = nearDead
withTitans(finishList, function()
	cHoldOff.update(0.05)
end)
local expectedWithoutFinish = CombatPro.selectTarget(finishList, settings, nil)
check("finish target off picks the normal best target",
	cHoldOff.state.target == expectedWithoutFinish and cHoldOff.state.target ~= nil,
	tostring(cHoldOff.state.target and cHoldOff.state.target.name) .. " expected " .. tostring(expectedWithoutFinish and expectedWithoutFinish.name))

settings.FinishTargetHp = 20
local cHoldOn = newCombatPro()
Ctx.state.target = nearDead
withTitans(finishList, function()
	cHoldOn.update(0.05)
end)
check("finish target commit holds a nearly dead target in Smart mode with TargetHysteresis at 0",
	cHoldOn.state.target == nearDead and cHoldOn.state.active == true,
	tostring(cHoldOn.state.target and cHoldOn.state.target.name) .. " action=" .. tostring(cHoldOn.state.lastAction))
baseProSettings()

-- CritDamage on the Auto Crit hitbox.
local function critTest(damageSetting)
	baseProSettings()
	settings.AutoCrit = true
	settings.CritWindow = 0.5
	settings.CritDamage = damageSetting
	hitboxCalls = {}
	local cp = newCombatPro()
	local captured = 0
	withTitans({ titanA }, function()
		cp.update(0.05)
		if cp.state.lastCrit ~= nil then
			captured = 1
		end
	end)
	return captured, hitboxCalls
end

local critCount, critCalls = critTest(1234)
check("auto crit sends the configured CritDamage with the crit flag",
	critCount == 1 and #critCalls == 1 and critCalls[1].part == titanA.nape and critCalls[1].damage == 1234 and critCalls[1].critical == 100,
	tostring(critCount) .. "/" .. tostring(#critCalls) .. "/" .. tostring(critCalls[1] and critCalls[1].damage))
local _, critLow = critTest(1)
check("CritDamage clamps up to 100", #critLow == 1 and critLow[1].damage == 100, tostring(critLow[1] and critLow[1].damage))
local _, critHigh = critTest(999999)
check("CritDamage clamps down to 5000", #critHigh == 1 and critHigh[1].damage == 5000, tostring(critHigh[1] and critHigh[1].damage))
baseProSettings()

-- AutoDodgeIgnoreTarget: a single titan that is also the current target.
baseProSettings()
settings.AutoDodge = true
settings.DodgeRange = 60
titanA.model:FindFirstChild("HumanoidRootPart").Position = Vector3.new(0, 0, 0)
titanA.root = titanA.model:FindFirstChild("HumanoidRootPart")
settings.AutoDodgeIgnoreTarget = false
local cDodge = newCombatPro()
withTitans({ titanA }, function()
	cDodge.update(0.05)
end)
check("auto dodge still dodges the current target by default", cDodge.state.dodging == true and cDodge.state.dodges >= 1, tostring(cDodge.state.dodging) .. "/" .. tostring(cDodge.state.dodges))

settings.AutoDodgeIgnoreTarget = true
local cDodgeIgnore = newCombatPro()
withTitans({ titanA }, function()
	cDodgeIgnore.update(0.05)
end)
check("AutoDodgeIgnoreTarget stops auto dodge from pushing away from the current target",
	cDodgeIgnore.state.dodging == false and cDodgeIgnore.state.dodges == 0,
	tostring(cDodgeIgnore.state.dodging) .. "/" .. tostring(cDodgeIgnore.state.dodges))
baseProSettings()

-------------------------------------------------------------------------------
-- Targets.pick: TargetMaxDistance
-------------------------------------------------------------------------------
local nearT = makeTitan("NearPick", { dist = 100, hp = 100 })
local farT = makeTitan("FarPick", { dist = 900, hp = 10 })
local midT = makeTitan("MidPick", { dist = 40, hp = 50 })
settings.TargetMaxDistance = 0
local pickedFar = Ctx.Targets.pick({ nearT, farT }, "Lowest HP")
check("TargetMaxDistance 0 is off and the far low health titan is picked", pickedFar == farT, tostring(pickedFar and pickedFar.name))

settings.TargetMaxDistance = 500
local pickedNear = Ctx.Targets.pick({ nearT, farT }, "Lowest HP")
check("TargetMaxDistance 500 skips a titan at 900 studs", pickedNear == nearT, tostring(pickedNear and pickedNear.name))

settings.TargetMaxDistance = 500
local pickedNone = Ctx.Targets.pick({ farT }, "Closest")
check("TargetMaxDistance 500 returns nil when every titan is too far", pickedNone == nil, tostring(pickedNone and pickedNone.name))

settings.TargetMaxDistance = 10
local pickedClamped = Ctx.Targets.pick({ midT }, "Closest")
local pickedClampedFar = Ctx.Targets.pick({ farT }, "Closest")
check("TargetMaxDistance clamps small values up to 50 studs", pickedClamped == midT and pickedClampedFar == nil, tostring(pickedClamped and pickedClamped.name) .. "/" .. tostring(pickedClampedFar and pickedClampedFar.name))

local veryFar = makeTitan("VeryFarPick", { dist = 1500, hp = 100 })
settings.TargetMaxDistance = 99999
local pickedClampedMax = Ctx.Targets.pick({ veryFar }, "Closest")
check("TargetMaxDistance clamps large values down to 2000 studs", pickedClampedMax == veryFar, tostring(pickedClampedMax and pickedClampedMax.name))
settings.TargetMaxDistance = 0

-------------------------------------------------------------------------------
-- CombatPro: TargetMaxDistance on Smart mode, the cached target and combo
-------------------------------------------------------------------------------
baseProSettings()
settings.TargetPriority = "Smart"
local cpNear = makeTitan("CpNear", { dist = 100, hp = 100 })
local cpFar = makeTitan("CpFar", { dist = 900, hp = 5 })
settings.TargetMaxDistance = 0
local smartFar = CombatPro.selectTarget({ cpNear, cpFar }, settings, nil)
check("Smart target selection picks the far low health titan when TargetMaxDistance is 0", smartFar == cpFar, tostring(smartFar and smartFar.name))
settings.TargetMaxDistance = 500
local smartNear = CombatPro.selectTarget({ cpNear, cpFar }, settings, nil)
check("TargetMaxDistance 500 keeps Smart mode from picking a titan at 900 studs", smartNear == cpNear, tostring(smartNear and smartNear.name))
local smartNone = CombatPro.selectTarget({ cpFar }, settings, nil)
check("TargetMaxDistance 500 returns nil in Smart mode when every titan is too far", smartNone == nil, tostring(smartNone and smartNone.name))

settings.TargetPriority = "Closest"
local cRange = newCombatPro()
Ctx.state.target = cpFar
withTitans({ cpNear, cpFar }, function()
	cRange.update(0.05)
end)
check("a cached target beyond TargetMaxDistance is replaced by one inside the range", cRange.state.target == cpNear, tostring(cRange.state.target and cRange.state.target.name))
settings.TargetMaxDistance = 0
baseProSettings()

-- SpearBossOnly inside the CombatPro combo chain.
baseProSettings()
settings.CombatCombo = true
settings.ComboLength = 3
settings.ComboInterval = 0.15
settings.SpearBossOnly = true
spearCalls = {}
local comboNow = realNow() + 100
Ctx.Util.now = function()
	return comboNow
end
local cCombo = newCombatPro()
withTitans({ titanA }, function()
	for _ = 1, 6 do
		comboNow = comboNow + 1
		cCombo.update(0.05)
	end
end)
Ctx.Util.now = realNow
check("SpearBossOnly also blocks spears inside the CombatPro combo chain", #spearCalls == 0 and cCombo.state.combos >= 1, tostring(#spearCalls) .. "/" .. tostring(cCombo.state.combos))

settings.SpearBossOnly = false
spearCalls = {}
comboNow = realNow() + 200
Ctx.Util.now = function()
	return comboNow
end
local cComboPlain = newCombatPro()
withTitans({ titanA }, function()
	for _ = 1, 6 do
		comboNow = comboNow + 1
		cComboPlain.update(0.05)
	end
end)
Ctx.Util.now = realNow
check("the combo chain still fires spears at a normal titan by default", #spearCalls >= 1, tostring(#spearCalls))
baseProSettings()

-- Live Roblox returns "vector" from type() for Vector3 values. The mock
-- Vector3 is a table, so cover the live kind with a native Luau vector.
if vector and type(vector.create) == "function" then
	baseProSettings()
	local nativeTitan = makeTitan("NativeVec", { dist = 30 })
	nativeTitan.nape.Position = vector.create(40, 12, 0)
	nativeTitan.model:FindFirstChild("HumanoidRootPart").Position = vector.create(38, 0, 0)
	croot.Position = vector.create(30, 10, 0)
	local cNative = newCombatPro()
	withTitans({ nativeTitan }, function()
		cNative.update(0.05)
	end)
	check("CombatPro accepts native Luau vectors from live Roblox parts",
		cNative.state.lastAction ~= "no nape" and cNative.state.active == true,
		tostring(cNative.state.lastAction) .. "/" .. tostring(cNative.state.active))
	croot.Position = Vector3.new(30, 10, 0)
	baseProSettings()

	-- predictIntercept builds its vectors through Core.vec, which returns
	-- live Vector3 values, so its dot products must accept them too.
	local pt, pd, pp = CombatPro.predictIntercept(
		vector.create(10, 10, 0), vector.create(-20, 0, 0),
		vector.create(0, 10, 0), vector.create(0, 0, 0), 1)
	check("predictIntercept works with native Luau vectors (live Roblox Vector3)",
		pt ~= nil and pd ~= nil and pp ~= nil and pt > 0 and pt < 1 and pd < 0.01,
		tostring(pt) .. "/" .. tostring(pd))
	local awayT = CombatPro.predictIntercept(
		vector.create(10, 10, 0), vector.create(20, 0, 0),
		vector.create(0, 10, 0), vector.create(0, 0, 0), 1)
	check("predictIntercept still ignores a target moving away with native vectors", awayT == nil, tostring(awayT))
end

-------------------------------------------------------------------------------
-- Live titan liveness: the nape hitbox is invisible in a real mission
-------------------------------------------------------------------------------
-- A live mission titan carries its Nape part at Transparency 1 and welded
-- (Anchored false) until NapeExtend lowers it. That is not a dead titan,
-- and one bad reading must never poison the dead cache.
local hiddenEntry = makeTitan("Hidden_Nape_Titan", { dist = 5, napePos = Vector3.new(35, 10, 0) })
hiddenEntry.nape.Transparency = 1
hiddenEntry.nape.Anchored = false
check("an invisible welded nape hitbox is still a living titan", Ctx.Targets.isAlive(hiddenEntry) == true)
local repeatOk = true
for _ = 1, 3 do
	Ctx.Targets.scan(true)
	local found = false
	for _, entry in ipairs(Ctx.Targets.getTitans()) do
		if entry.model == hiddenEntry.model then
			found = Ctx.Targets.isAlive(entry) == true and Ctx.Targets.pick({ entry }, "Closest") == entry
		end
	end
	if not found then
		repeatOk = false
	end
end
check("repeated scans and picks still return the invisible-nape titan", repeatOk)
local deadNeighbour = makeTitan("Dead_Neighbour", { dist = 1 })
Ctx.Targets.markDead(deadNeighbour.model)
local hiddenPick = Ctx.Targets.pick({ deadNeighbour, hiddenEntry }, "Closest")
check("pick skips a marked-dead titan and returns the invisible-nape titan",
	hiddenPick == hiddenEntry and Ctx.Targets.pick({ deadNeighbour }, "Closest") == nil,
	tostring(hiddenPick and hiddenPick.model.Name))
-- NapeExtend lowers the nape transparency; the titan is still a target.
Ctx.Targets.scan(true)
settings.NapeExtend = true
settings.NapeExtendSize = 12
Farm.extendNapes()
settings.NapeExtend = false
check("NapeExtend shows the nape hitbox and the titan stays alive",
	hiddenEntry.nape.Transparency == 0.85 and Ctx.Targets.isAlive(hiddenEntry) == true and Ctx.Targets.pick({ hiddenEntry }, "Closest") == hiddenEntry,
	tostring(hiddenEntry.nape.Transparency))

-- A titan that fell through the map is alive, but the farm must not dive
-- after it: the character would follow it into the void and die.
local underground = makeTitan("Underground_Titan", { dist = 1 })
underground.nape.Position = Vector3.new(0, -300, 0)
check("pick skips a titan that fell through the map",
	Ctx.Targets.isAlive(underground) == true and Ctx.Targets.isUnderground(underground) == true
		and Ctx.Targets.pick({ underground }, "Closest") == nil
		and Ctx.Targets.pick({ underground, hiddenEntry }, "Closest") == hiddenEntry,
	tostring(underground.nape.Position.Y))

-- A humanoid that reads 0 HP for one frame at spawn must not be cached as
-- dead: once the game sets its health the same entry is a target again.
local spawnEntry = makeTitan("Spawn_Health_Titan", { dist = 2 })
spawnEntry.humanoid.Health = 0
check("a titan with 0 health is not alive", Ctx.Targets.isAlive(spawnEntry) == false and Ctx.Targets.pick({ spawnEntry }, "Closest") == nil)
spawnEntry.humanoid.Health = 100
check("the spawn titan is alive again once its health is set",
	Ctx.Targets.isAlive(spawnEntry) == true and Ctx.Targets.pick({ spawnEntry }, "Closest") == spawnEntry)

-- The Classic farm path (Targets.pick -> isAlive) picks a target while the
-- nape hitbox is invisible, as it is in a live mission.
local farmHidden = makeTitan("Farm_Hidden_Nape", { dist = 0.5, napePos = Vector3.new(30.1, 10, 0) })
farmHidden.nape.Transparency = 1
farmHidden.nape.Anchored = false
-- Retire every other fixture so the invisible-nape titan is the only choice.
Ctx.Targets.scan(true)
for _, other in ipairs(Ctx.Targets.getTitans()) do
	if other.model ~= farmHidden.model then
		Ctx.Targets.markDead(other.model)
	end
end
settings.TargetPriority = "Closest"
settings.TargetMaxDistance = 0
settings.AutoFarm = true
settings.Kaitun = false
settings.CombatEngine = "Classic"
Ctx.state.target = nil
Farm.clearTarget()
Farm.update(0.016)
local farmEntry = Farm.currentTarget()
check("classic farm picks a target while the nape hitbox is invisible",
	farmEntry ~= nil and farmEntry.model == farmHidden.model and Ctx.state.target == farmEntry and Ctx.Targets.isAlive(farmEntry) == true,
	tostring(farmEntry and farmEntry.model.Name) .. "/" .. tostring(Ctx.state.target ~= nil))
settings.AutoFarm = false
Farm.update(0.016)

-------------------------------------------------------------------------------
-- Menu stays clickable while Auto Farm attacks
-------------------------------------------------------------------------------
-- The Classic swing sends a synthetic left click to the game. That click is
-- skipped while the menu window is on screen or a mouse button is held, so a
-- swing can never cancel a real click on a menu button.
local vimClicks = 0
mock.services.VirtualInputManager.SendMouseButtonEvent = function()
	vimClicks = vimClicks + 1
end
local userInputService = mock.services.UserInputService
local menuOpen = false
Ctx.Util.menuVisibleCheck = function()
	return menuOpen
end
local clickOk = Ctx.Util.pressMouse()
check("the attack click is sent while the menu is closed and no button is held",
	clickOk == true and vimClicks == 2, tostring(clickOk) .. "/" .. tostring(vimClicks))
vimClicks = 0
menuOpen = true
local guardedClick = Ctx.Util.pressMouse()
check("no attack click is sent while the menu is open", guardedClick == false and vimClicks == 0, tostring(vimClicks))
menuOpen = false
userInputService.IsMouseButtonPressed = function(_, inputType)
	return inputType == Enum.UserInputType.MouseButton1
end
local heldClick = Ctx.Util.pressMouse()
userInputService.IsMouseButtonPressed = nil
check("no attack click is sent while the player holds a mouse button", heldClick == false and vimClicks == 0, tostring(vimClicks))

-- The whole Classic swing path goes through the same guard.
local slashTitan = makeTitan("Slash_Menu_Titan", { dist = 3 })
local openClicks, closedClicks = -1, -1
withTitans({ slashTitan }, function()
	settings.AutoFarm = true
	settings.Kaitun = false
	settings.MultiHit = 1
	settings.SpearBossOnly = false
	settings.AutoUseSkills = false
	Ctx.state.raidEnraged = nil
	Ctx.state.target = slashTitan
	Ctx.Util.now = function()
		return 1000000
	end
	menuOpen = true
	vimClicks = 0
	Combat.update()
	openClicks = vimClicks
	menuOpen = false
	vimClicks = 0
	Ctx.Util.now = function()
		return 1000001
	end
	Combat.update()
	closedClicks = vimClicks
	settings.AutoFarm = false
end)
Ctx.Util.now = realNow
check("a Classic swing with the menu open sends no synthetic mouse click", openClicks == 0, tostring(openClicks))
check("a Classic swing still sends the attack click after the menu closes", closedClicks == 2, tostring(closedClicks))

-------------------------------------------------------------------------------
-- Classic Auto Farm flight
-------------------------------------------------------------------------------
-- HoverSpeed is in studs per second and the hover cancels gravity, so the
-- Classic farm reaches the nape instead of drifting at 1/60 of the speed.
local farmMover = makeTitan("Farm_Mover", { dist = 0 })
farmMover.nape.Position = Vector3.new(3000, 10, 0)
farmMover.nape.CFrame = CFrame.new(3000, 10, 0)
Ctx.Targets.markDead(slashTitan.model)
Ctx.Targets.markDead(farmHidden.model)
Ctx.Targets.scan(true)
Ctx.state.target = nil
Farm.clearTarget()
croot.Position = Vector3.new(0, 10, 0)
croot.CFrame = CFrame.new(0, 10, 0)
croot.AssemblyLinearVelocity = Vector3.new(12, -90, 7)
settings.AutoFarm = true
settings.Kaitun = false
settings.CombatEngine = "Classic"
settings.FarmMethod = "Blade"
settings.BehindNapeDistance = 2
settings.HoverSpeed = 3000
settings.DisableHovering = false
settings.TeleportTitans = false
settings.TargetPriority = "Closest"
settings.TargetMaxDistance = 0
local beforePos = croot.CFrame.Position
Farm.update(1 / 60)
local flightEntry = Farm.currentTarget()
local movedStuds = (croot.CFrame.Position - beforePos).Magnitude
check("classic farm picks the far titan for the flight check",
	flightEntry ~= nil and flightEntry.model == farmMover.model, tostring(flightEntry and flightEntry.model.Name))
check("classic farm flight covers HoverSpeed studs per second",
	movedStuds > 49 and movedStuds < 51, string.format("%.2f studs", movedStuds))
local hoverVelocity = croot.AssemblyLinearVelocity
check("classic hover cancels the falling velocity",
	hoverVelocity.X == 0 and hoverVelocity.Y == 0 and hoverVelocity.Z == 0,
	tostring(hoverVelocity.X) .. "/" .. tostring(hoverVelocity.Y) .. "/" .. tostring(hoverVelocity.Z))
settings.DisableHovering = true
croot.AssemblyLinearVelocity = Vector3.new(3, -40, 0)
Farm.update(1 / 60)
local keptVelocity = croot.AssemblyLinearVelocity
check("DisableHovering keeps the character's own velocity",
	keptVelocity.X == 3 and keptVelocity.Y == -40, tostring(keptVelocity.X) .. "/" .. tostring(keptVelocity.Y))
settings.DisableHovering = false
-- 70 frames at 60 fps cover 3000 studs at HoverSpeed 3000: the character
-- arrives behind the nape and stays there. The mock keeps Position and
-- CFrame apart, so sync them like the real engine does.
for _ = 1, 70 do
	croot.Position = croot.CFrame.Position
	Farm.update(1 / 60)
end
local arriveDistance = (croot.CFrame.Position - Vector3.new(3000, 10, -2)).Magnitude
check("classic farm arrives behind the nape and stays there", arriveDistance < 0.5, string.format("%.2f studs", arriveDistance))
settings.AutoFarm = false
Farm.update(0.016)
Ctx.state.target = nil
Ctx.Util.menuVisibleCheck = nil

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then
	error("cycle4 combat checks failed")
end
print("all " .. tostring(checks) .. " cycle4 combat checks passed.")
