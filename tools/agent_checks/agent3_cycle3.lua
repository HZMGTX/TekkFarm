-- Agent 3 (Evolution Cycle 3) check runner for Shifter:
-- re-shift cycle, opener sequence, boss phase reserve, smart boss lock,
-- skill tree plans and budget, custom stat plans, mastery retry cap,
-- awakening / resonance combo and hardening around pause and parsing.
local function loadModule(relativePath)
	local factory = require((relativePath:gsub("%.lua$", "")))
	setfenv(factory, getfenv(0))
	return factory
end

local mock = loadModule("../robloxmock")()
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
typeof = function(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end
local genv = {}
getgenv = function()
	return genv
end
warn = function() end

local failures = 0
local checks = 0
local function check(name, condition, detail)
	checks = checks + 1
	if condition then
		print("  ok   " .. name)
	else
		failures = failures + 1
		print("  FAIL " .. name .. (detail ~= nil and (" -> " .. tostring(detail)) or ""))
	end
end

local Ctx = { state = {} }
Ctx.Util = loadModule("../../src/Util")(Ctx)
Ctx.Core = loadModule("../../src/Core")(Ctx)
Ctx.Config = loadModule("../../src/Config")(Ctx)
Ctx.Config.AutoLoad()
Ctx.GameUI = loadModule("../../src/GameUI")(Ctx)
Ctx.Targets = loadModule("../../src/Targets")(Ctx)
Ctx.Stats = loadModule("../../src/Stats")(Ctx)
Ctx.Safety = loadModule("../../src/Safety")(Ctx)

local function newShifter()
	local ctx = {
		state = Ctx.state,
		Util = Ctx.Util,
		Core = Ctx.Core,
		Config = Ctx.Config,
		GameUI = Ctx.GameUI,
		Targets = Ctx.Targets,
		Stats = Ctx.Stats,
		Safety = Ctx.Safety,
	}
	return loadModule("../../src/Features/Shifter")(ctx)
end

local S = Ctx.Config.Get()

local function resetSettings()
	S.ShifterAuto = false
	S.ShifterTransformAt = 65
	S.ShifterEjectAt = 25
	S.ShifterEjectHp = 0
	S.ShifterSkillQueue = {}
	S.ShifterOpener = {}
	S.ShifterAutoEject = false
	S.ShifterBossLock = true
	S.ShifterBossScore = false
	S.ShifterBossLockRange = 0
	S.ShifterCycle = false
	S.ShifterCycleDelay = 6
	S.ShifterSaveForBoss = false
	S.ShifterBossPhaseHp = 50
	S.ShifterGaugePredict = false
	S.ShifterGaugeAt = 100
	S.ShifterTransformLead = 1
	S.ShifterBurstOnAwaken = false
	S.AutoUseSkills = false
	S.AutoSkillTree = false
	S.ShifterTreePlan = "Path Priority"
	S.ShifterTreeMaxClicks = 4
	S.LeftPath = "Skill Cooldown"
	S.MiddlePath = "Damage"
	S.RightPath = "Damage Reduction"
	S.PathPriority = "Middle"
	S.AutoStatDistribute = false
	S.StatPreset = "Balanced"
	S.ShifterCustomStats = {}
	S.ShifterStatClicks = 3
	S.MasteryFarm = false
	S.ShifterMasteryRetryLimit = 0
	S.AutoAwakening = false
	S.AutoResonance = false
	S.ShifterComboTrigger = false
	S.ShifterComboWindow = 8
	Ctx.state.pausedByStealth = false
	Ctx.state.panic = false
	Ctx.state.shifterTarget = nil
	-- The mock stops after 40 task.wait calls; every click uses two. Reset the
	-- budget for each isolated scenario so long UI passes never hit the cap.
	mock.waits = 0
end

------------------------------------------------------------------
-- Shared interface, tools and characters
------------------------------------------------------------------

local player = mock.services.Players.LocalPlayer
local character = player.Character
local humanoid = Instance.new("Humanoid")
humanoid.MaxHealth = 100
humanoid.Health = 100
humanoid.Parent = character

local gui = Instance.new("PlayerGui")
gui.Name = "PlayerGui"
local interface = Instance.new("Folder")
interface.Name = "Interface"
interface.Parent = gui
gui.Parent = player

local holder = Instance.new("Frame")
holder.Name = "HUD"
holder.Parent = interface

local function makeButton(name, text, parent)
	local button = Instance.new("TextButton")
	button.Name = name
	button.Text = text
	button.Parent = parent or holder
	return button
end

local transformButton = makeButton("TransformButton", "Transform Into Titan")
local ejectButton = makeButton("EjectButton", "Detransform")
local awakenButton = makeButton("AwakenButton", "Awaken")
local resonanceButton = makeButton("ResonanceButton", "Resonate")

-- Rewards screen for the mastery checks.
local rewards = Instance.new("Frame")
rewards.Name = "Rewards"
rewards.Visible = true
rewards.Parent = interface
local main = Instance.new("Frame")
main.Name = "Main"
main.Parent = rewards
local info = Instance.new("Frame")
info.Name = "Info"
info.Parent = main
local main2 = Instance.new("Frame")
main2.Name = "Main"
main2.Parent = info
local buttons = Instance.new("Frame")
buttons.Name = "Buttons"
buttons.Parent = main2
local retry = Instance.new("TextButton")
retry.Name = "Retry"
retry.Text = "Retry"
retry.Parent = buttons
local title = Instance.new("TextLabel")
title.Name = "Title"
title.Text = "Retry Mission"
title.Parent = retry

-- Ability tools.
local backpack = Instance.new("Backpack")
backpack.Name = "Backpack"
backpack.Parent = player
local fired = { ["Rage Slash"] = 0, ["Power Shot"] = 0, ["Shield Wall"] = 0 }
local function makeTool(name)
	local tool = Instance.new("Tool")
	tool.Name = name
	local slot = Instance.new("Folder")
	slot.Name = "abilitySlot"
	slot.Parent = tool
	local event = Instance.new("BindableEvent")
	event.Name = "localEvent"
	event.Fire = function()
		fired[name] = fired[name] + 1
	end
	event.Parent = tool
	local cooldown = Instance.new("NumberValue")
	cooldown.Name = "Cooldown"
	cooldown.Value = 2
	cooldown.Parent = tool
	tool.Parent = backpack
	return tool
end
makeTool("Rage Slash")
makeTool("Power Shot")
makeTool("Shield Wall")

-- Skill tree panel with the three default paths.
local treePanel = Instance.new("Frame")
treePanel.Name = "SkillTreePanel"
treePanel.Visible = true
treePanel.Parent = interface
local leftNode = makeButton("LeftNode", "Upgrade Skill Cooldown", treePanel)
local middleNode = makeButton("MiddleNode", "Upgrade Damage", treePanel)
local rightNode = makeButton("RightNode", "Upgrade Damage Reduction", treePanel)

-- Stat panel with buttons for some of the stat names.
local statPanel = Instance.new("Frame")
statPanel.Name = "CharacterStats"
statPanel.Visible = true
statPanel.Parent = interface
local statButtons = {}
local function makeStatButton(statName, buttonName)
	local button = makeButton(buttonName, "Upgrade " .. statName, statPanel)
	statButtons[statName] = button
	return button
end
makeStatButton("Health", "StatHealth")
makeStatButton("Defense", "StatDefense")
makeStatButton("Speed", "StatSpeed")
makeStatButton("Agility", "StatAgility")
makeStatButton("Damage", "StatDamage")

local function makeBoss(name, hp, maxHp, dist)
	local model = Instance.new("Model")
	model.Name = name
	model.Parent = workspace
	local bossHumanoid = nil
	if hp ~= nil then
		bossHumanoid = Instance.new("Humanoid")
		bossHumanoid.MaxHealth = maxHp or 100
		bossHumanoid.Health = hp
	end
	return {
		name = name,
		isBoss = true,
		isImmune = false,
		model = model,
		humanoid = bossHumanoid,
		dist = dist or 0,
	}
end

------------------------------------------------------------------
-- 1. Re-shift cycle
------------------------------------------------------------------

resetSettings()
character:SetAttribute("TitanForm", true)
humanoid.Health = 100
local A = newShifter()
check("status snapshot runs with neutral defaults", type(A.status()) == "table" and A.status().cycles == 0)
A.update()
check("transformed state is tracked", A.state.transformed == true)

character:SetAttribute("TitanForm", nil)
S.ShifterAuto = true
S.ShifterCycle = true
S.ShifterCycleDelay = 5
S.ShifterTransformAt = 0
A.update()
local cycleDelta = (A.state.reshiftAt or 0) - Ctx.Util.now()
check(
	"eject schedules a re-shift after the configured delay",
	A.state.reshiftAt ~= nil and cycleDelta > 4.5 and cycleDelta <= 5.5,
	cycleDelta
)
A.state.reshiftAt = Ctx.Util.now() - 1
A.state.lastTransformAt = 0
A.update()
check(
	"the pending re-shift transforms again and counts the cycle",
	A.status().cycles == 1 and A.state.cycleAttempts == 1 and A.state.reshiftAt == nil,
	tostring(A.status().cycles) .. "/" .. tostring(A.state.cycleAttempts)
)

-- Delay is clamped, and disabling the cycle cancels the pending re-shift.
resetSettings()
character:SetAttribute("TitanForm", true)
humanoid.Health = 100
local A2 = newShifter()
S.ShifterAuto = true
S.ShifterCycle = true
S.ShifterCycleDelay = 500
S.ShifterTransformAt = 0
A2.update()
character:SetAttribute("TitanForm", nil)
A2.update()
local clampedDelta = (A2.state.reshiftAt or 0) - Ctx.Util.now()
check("the re-shift delay clamps to 60 seconds", clampedDelta > 59 and clampedDelta <= 60.5, clampedDelta)
S.ShifterCycle = false
A2.update()
check("disabling the cycle cancels a pending re-shift", A2.state.reshiftAt == nil)
check("a disabled cycle does not transform again", A2.status().cycles == 0)

-- Turning the main shifter toggle off also cancels a pending cycle.
resetSettings()
S.ShifterAuto = true
S.ShifterCycle = true
local A3 = newShifter()
A3.state.reshiftAt = Ctx.Util.now() + 10
S.ShifterAuto = false
A3.update()
check("turning ShifterAuto off cancels a pending re-shift", A3.state.reshiftAt == nil)
S.ShifterAuto = true
A3.state.reshiftAt = Ctx.Util.now() + 10
Ctx.state.pausedByStealth = true
A3.update()
Ctx.state.pausedByStealth = false
check("pause cancels a pending re-shift", A3.state.reshiftAt == nil)

------------------------------------------------------------------
-- 2. Opener sequence
------------------------------------------------------------------

resetSettings()
character:SetAttribute("TitanForm", nil)
humanoid.Health = 100
S.ShifterAuto = true
S.ShifterTransformAt = 0
S.ShifterOpener = { "Power Shot", "Shield Wall" }
local O = newShifter()
O.update()
local beforePower = fired["Power Shot"]
local beforeShield = fired["Shield Wall"]
character:SetAttribute("TitanForm", true)
O.update()
check(
	"the opener fires its skills in order on a fresh transform",
	type(O.state.lastOpenerSkills) == "table" and #O.state.lastOpenerSkills == 2
		and O.state.lastOpenerSkills[1] == "Power Shot" and O.state.lastOpenerSkills[2] == "Shield Wall",
	O.state.lastOpenerSkills and table.concat(O.state.lastOpenerSkills, ",")
)
check(
	"the opener fired each tool once",
	fired["Power Shot"] == beforePower + 1 and fired["Shield Wall"] == beforeShield + 1,
	tostring(fired["Power Shot"] - beforePower) .. "/" .. tostring(fired["Shield Wall"] - beforeShield)
)
check("opener bookkeeping is updated", O.state.openerCasts == 1 and O.status().openerCasts == 1)

S.ShifterSkillQueue = { "Rage Slash" }
O.state.lastCastAt = Ctx.Util.now()
local beforeRage = fired["Rage Slash"]
O.update()
check("the rotation waits when the opener just cast", fired["Rage Slash"] == beforeRage, fired["Rage Slash"] - beforeRage)

-- String form, trimming and duplicate removal.
resetSettings()
S.ShifterAuto = true
S.ShifterTransformAt = 0
S.ShifterOpener = " Power Shot , Power Shot ,, Shield Wall "
local O2 = newShifter()
local beforePower2 = fired["Power Shot"]
local beforeShield2 = fired["Shield Wall"]
local openerCast = O2.opener()
check(
	"the opener accepts a comma separated string and drops duplicates",
	#openerCast == 2 and openerCast[1] == "Power Shot" and openerCast[2] == "Shield Wall"
		and fired["Power Shot"] == beforePower2 + 1 and fired["Shield Wall"] == beforeShield2 + 1,
	table.concat(openerCast, ",")
)
S.ShifterSkillQueue = " Rage Slash , Rage Slash , Power Shot "
local listed = O2.availableSkills()
check(
	"the skill queue accepts a comma separated string and drops duplicates",
	#listed == 2 and listed[1].name == "Rage Slash" and listed[2].name == "Power Shot" and O2.skills["Shield Wall"] ~= nil,
	#listed
)
S.ShifterSkillQueue = { "Shield Wall" }
O2.availableSkills()
check(
	"queue pruning keeps opener skills and drops removed queue skills",
	O2.skills["Rage Slash"] == nil and O2.skills["Power Shot"] ~= nil and O2.skills["Shield Wall"] ~= nil
)
check("availableSkills reports the queue entries", #listed == 2 and listed[1].ready == true and listed[1].cooldown == 2)

-- Opener and burst stay quiet while paused.
resetSettings()
S.ShifterAuto = true
S.ShifterBurstOnAwaken = true
S.ShifterOpener = { "Rage Slash" }
local H = newShifter()
local beforeRage2 = fired["Rage Slash"]
Ctx.state.panic = true
local pausedOpener = H.opener()
local pausedBurst = H.burst("paused")
Ctx.state.panic = false
check(
	"the opener and the burst do nothing while paused",
	#pausedOpener == 0 and #pausedBurst == 0 and fired["Rage Slash"] == beforeRage2
)

------------------------------------------------------------------
-- 3. Pause clears transient state
------------------------------------------------------------------

resetSettings()
local H2 = newShifter()
H2.state.gaugeReady = true
H2.state.reshiftAt = 123
H2.state.bossSaveActive = true
H2.state.bossPhaseDone = true
H2.state.bossPhaseModel = {}
H2.state.bossHpPercent = 40
H2.state.comboArmed = true
H2.state.available.transform = true
Ctx.state.shifterTarget = {}
Ctx.state.pausedByStealth = true
H2.update()
Ctx.state.pausedByStealth = false
check(
	"pause clears transient shifter state and the published target",
	H2.state.gaugeReady == false and H2.state.reshiftAt == nil and H2.state.bossSaveActive == false
		and H2.state.bossPhaseDone == false and H2.state.bossPhaseModel == nil and H2.state.bossHpPercent == nil
		and H2.state.comboArmed == false and H2.state.available.transform == false and Ctx.state.shifterTarget == nil
)

------------------------------------------------------------------
-- 4. Boss phase skill reserve
------------------------------------------------------------------

resetSettings()
character:SetAttribute("TitanForm", true)
humanoid.Health = 30
S.ShifterAuto = true
S.ShifterTransformAt = 65
S.ShifterBossLock = true
S.ShifterSaveForBoss = true
S.ShifterBossPhaseHp = 50
S.ShifterSkillQueue = { "Rage Slash", "Power Shot" }
local P = newShifter()
local boss1 = makeBoss("Armored Boss", 80, 100, 50)
local boss2 = makeBoss("Colossal Boss", 90, 100, 60)
local titanList = { boss1 }
local originalGetTitans = Ctx.Targets.getTitans
Ctx.Targets.getTitans = function()
	return titanList
end
local beforeRage3 = fired["Rage Slash"]
local beforePower3 = fired["Power Shot"]
P.update()
check(
	"boss phase reserve holds skills while the boss is above the phase line",
	P.state.bossSaveActive == true and P.state.bossHpPercent == 80 and P.state.bossPhaseDone == false
		and fired["Rage Slash"] == beforeRage3 and fired["Power Shot"] == beforePower3,
	tostring(P.state.bossHpPercent) .. " saving=" .. tostring(P.state.bossSaveActive)
)
check("boss phase reserve locks the boss target", Ctx.state.shifterTarget == boss1 and P.status().lockedBossName == "Armored Boss")

boss1.humanoid.Health = 40
P.update()
check(
	"boss phase reserve releases every ready skill when the phase starts",
	P.state.bossPhaseDone == true and P.state.phaseBursts == 1 and P.state.bossSaveActive == false
		and fired["Rage Slash"] == beforeRage3 + 1 and fired["Power Shot"] == beforePower3 + 1
		and P.state.lastPhaseBurstSkills[1] == "Rage Slash" and P.state.lastPhaseBurstSkills[2] == "Power Shot",
	tostring(P.state.phaseBursts) .. " rage=" .. tostring(fired["Rage Slash"] - beforeRage3) .. " power=" .. tostring(fired["Power Shot"] - beforePower3)
)
check("phase burst status is exported", P.status().phaseBursts == 1 and P.status().savingForPhase == false)

P.state.lastCastAt = 0
P.skills["Rage Slash"].readyAt = 0
P.skills["Power Shot"].readyAt = 0
local beforeRage4 = fired["Rage Slash"]
P.update()
check(
	"after the phase burst the normal rotation continues once",
	P.state.phaseBursts == 1 and fired["Rage Slash"] == beforeRage4 + 1,
	tostring(P.state.phaseBursts) .. " rage=" .. tostring(fired["Rage Slash"] - beforeRage4)
)

titanList = { boss2 }
P.state.lastCastAt = 0
local beforeRage5 = fired["Rage Slash"]
P.update()
check(
	"a new boss arms the reserve again",
	P.state.bossPhaseDone == false and P.state.bossSaveActive == true and P.state.bossPhaseModel == boss2.model
		and P.state.bossHpPercent == 90 and fired["Rage Slash"] == beforeRage5,
	tostring(P.state.bossHpPercent) .. " saving=" .. tostring(P.state.bossSaveActive)
)

titanList = {}
P.state.lastCastAt = 0
P.update()
check(
	"losing the boss clears the phase reserve state",
	P.state.bossSaveActive == false and P.state.bossPhaseModel == nil and P.state.bossPhaseDone == false
		and P.state.bossHpPercent == nil and P.state.lockedBossName == nil and Ctx.state.shifterTarget == nil
)

titanList = { boss1 }
boss1.humanoid.Health = 90
S.ShifterSaveForBoss = false
P.state.lastCastAt = 0
P.skills["Rage Slash"].readyAt = 0
local beforeRage6 = fired["Rage Slash"]
P.update()
check(
	"boss phase reserve is off when disabled and the rotation casts normally",
	P.state.bossSaveActive == false and P.state.bossHpPercent == nil
		and fired["Rage Slash"] == beforeRage6 + 1
)
Ctx.Targets.getTitans = originalGetTitans

------------------------------------------------------------------
-- 5. Smart boss lock scoring
------------------------------------------------------------------

resetSettings()
local lockShifter = newShifter()
local lockA = makeBoss("Boss A", 80, 100, 100)
local lockB = makeBoss("Boss B", 30, 100, 200)
local lockC = makeBoss("Boss C", 30, 100, 50)
local lockD = makeBoss("Boss D", 10, 100, 300)
local lockImmune = makeBoss("Immune Boss", 5, 100, 10)
lockImmune.isImmune = true
local lockNoHpModel = makeBoss("Boss No HP Model", 50, 100, 120)
local lockNoHp = { name = "Boss No HP", isBoss = true, isImmune = false, model = lockNoHpModel.model, dist = 20 }

check("boss lock keeps the first match when scoring is off", lockShifter.preferredTarget({ lockA, lockB, lockC }) == lockA)
S.ShifterBossScore = true
local picked = lockShifter.preferredTarget({ lockNoHp, lockImmune, lockA, lockB, lockC })
check("smart boss lock picks the lowest health boss and breaks ties by distance", picked == lockC, lockShifter.state.lockedBossName)
check(
	"smart boss lock records the locked boss health",
	lockShifter.status().lockedBossName == "Boss C" and math.abs((lockShifter.status().lockedBossHp or 0) - 30) < 0.01,
	tostring(lockShifter.status().lockedBossHp)
)
S.ShifterBossLockRange = 100
check("boss lock range keeps far bosses out", lockShifter.preferredTarget({ lockD, lockA, lockC }) == lockC)
S.ShifterBossLockRange = 0
check("boss lock without a range considers every boss", lockShifter.preferredTarget({ lockA, lockD, lockC }) == lockD)
S.ShifterBossLockRange = 10
check(
	"boss lock range with no boss in range returns nil",
	lockShifter.preferredTarget({ lockA, lockD }) == nil and lockShifter.state.lockedBossName == nil
)
S.ShifterBossLockRange = 0
check("immune bosses are never locked", lockShifter.preferredTarget({ lockImmune }) == nil)
S.ShifterBossLock = false
check("boss lock toggle off returns nil", lockShifter.preferredTarget({ lockA }) == nil and lockShifter.state.lockedBossName == nil)

------------------------------------------------------------------
-- 6. Skill tree planner
------------------------------------------------------------------

resetSettings()
S.AutoSkillTree = true
S.ShifterTreePlan = "Path Priority"
S.ShifterTreeMaxClicks = 2
S.PathPriority = "Middle"
local T1 = newShifter()
T1.update()
check(
	"path priority plan spends the budget on the priority path",
	T1.state.skillTreeClicks == 2 and table.concat(T1.state.lastTreePlan, ",") == "Middle,Middle" and T1.status().treePlan == "Path Priority",
	table.concat(T1.state.lastTreePlan, ",")
)

resetSettings()
S.AutoSkillTree = true
S.ShifterTreePlan = "Round Robin"
S.ShifterTreeMaxClicks = 3
S.PathPriority = "Middle"
local T2 = newShifter()
T2.update()
check(
	"round robin plan visits every path in priority order",
	T2.state.skillTreeClicks == 3 and table.concat(T2.state.lastTreePlan, ",") == "Middle,Left,Right",
	table.concat(T2.state.lastTreePlan, ",")
)

resetSettings()
S.AutoSkillTree = true
S.ShifterTreePlan = "Even Split"
S.ShifterTreeMaxClicks = 4
S.PathPriority = "Middle"
local T3 = newShifter()
T3.update()
check(
	"even split plan spreads the budget over the three paths",
	T3.state.skillTreeClicks == 4 and table.concat(T3.state.lastTreePlan, ",") == "Middle,Middle,Left,Right",
	table.concat(T3.state.lastTreePlan, ",")
)

resetSettings()
S.AutoSkillTree = true
S.ShifterTreePlan = "Focus First"
S.ShifterTreeMaxClicks = 2
S.PathPriority = "Left"
local T4 = newShifter()
T4.update()
check(
	"focus first plan spends the budget on the first path",
	T4.state.skillTreeClicks == 2 and table.concat(T4.state.lastTreePlan, ",") == "Left,Left",
	table.concat(T4.state.lastTreePlan, ",")
)

resetSettings()
S.AutoSkillTree = true
S.ShifterTreePlan = "Focus First"
S.ShifterTreeMaxClicks = 2
S.PathPriority = "Left"
S.LeftPath = "Missing Node"
local T5 = newShifter()
T5.update()
check(
	"focus first plan falls back to the next path when the first has no node",
	T5.state.skillTreeClicks == 2 and table.concat(T5.state.lastTreePlan, ",") == "Middle,Middle"
		and #T5.state.lastTreePlan <= 2,
	table.concat(T5.state.lastTreePlan, ",")
)

-- A maxed node is skipped and the next path in the order is clicked.
resetSettings()
S.AutoSkillTree = true
S.ShifterTreePlan = "Path Priority"
S.ShifterTreeMaxClicks = 1
S.PathPriority = "Left"
leftNode.Text = "Upgrade Skill Cooldown (Max)"
local T6 = newShifter()
T6.update()
leftNode.Text = "Upgrade Skill Cooldown"
check(
	"maxed skill tree nodes are skipped for the next path",
	T6.state.skillTreeClicks == 1 and table.concat(T6.state.lastTreePlan, ",") == "Middle",
	table.concat(T6.state.lastTreePlan, ",")
)

resetSettings()
S.AutoSkillTree = true
S.ShifterTreePlan = "Round Robin"
S.ShifterTreeMaxClicks = 50
local T7 = newShifter()
T7.update()
check(
	"the skill tree budget clamps to 12 clicks per pass",
	T7.state.skillTreeClicks == 12 and #T7.state.lastTreePlan == 12,
	tostring(T7.state.skillTreeClicks)
)

------------------------------------------------------------------
-- 7. Custom stat plans
------------------------------------------------------------------

resetSettings()
S.AutoStatDistribute = true
S.ShifterCustomStats = { "Defense", "Agility" }
S.ShifterStatClicks = 2
local U1 = newShifter()
U1.update()
local planList, planName = U1.statPlan(S)
check(
	"a custom stat list wins over the preset",
	U1.state.statPlan == "Custom" and U1.state.presetStats[1] == "Defense" and U1.state.presetStats[2] == "Agility"
		and U1.state.statClicks == 2 and planName == "Custom" and planList[1] == "Defense",
	tostring(U1.state.statPlan) .. "/" .. tostring(U1.state.statClicks) .. " stats="
		.. tostring(U1.state.presetStats[1]) .. "," .. tostring(U1.state.presetStats[2])
		.. " plan=" .. tostring(planName) .. "/" .. tostring(planList[1])
)

resetSettings()
S.AutoStatDistribute = true
S.StatPreset = "Tank"
S.ShifterStatClicks = 3
local U2 = newShifter()
U2.update()
check(
	"the Tank preset is available and clicks the stats it has buttons for",
	U2.state.statPlan == "Tank" and U2.state.presetStats[1] == "Health" and U2.state.statClicks == 2,
	tostring(U2.state.statPlan) .. "/" .. tostring(U2.state.statClicks)
)

local tankList = U2.applyPreset("Tank")
local tankSelected = S.StatPreset == "Tank"
local speedList = U2.applyPreset("Speed")
check(
	"applyPreset accepts the Tank and Speed presets",
	type(tankList) == "table" and tankList[1] == "Health" and tankSelected
		and type(speedList) == "table" and speedList[1] == "Speed" and S.StatPreset == "Speed"
)
check("applyPreset still rejects unknown presets", U2.applyPreset("Nope") == nil)
S.StatPreset = "Balanced"

-- Maxed stat buttons are skipped: hide Defense and mark Health as maxed.
resetSettings()
S.AutoStatDistribute = true
S.StatPreset = "Tank"
S.ShifterStatClicks = 1
statButtons.Health.Text = "Upgrade Health (Max)"
statButtons.Defense.Parent = nil
local U3 = newShifter()
U3.update()
statButtons.Health.Text = "Upgrade Health"
statButtons.Defense.Parent = statPanel
check("maxed stat buttons are skipped", U3.state.statClicks == 0, U3.state.statClicks)

resetSettings()
S.AutoStatDistribute = true
S.ShifterCustomStats = "Speed, Speed, Agility"
S.ShifterStatClicks = 5
local U4 = newShifter()
U4.update()
check(
	"the custom stat list accepts a string with duplicates removed",
	U4.state.statPlan == "Custom" and #U4.state.presetStats == 2 and U4.state.presetStats[1] == "Speed"
		and U4.state.statClicks == 2,
	tostring(#U4.state.presetStats) .. "/" .. tostring(U4.state.statClicks)
)

------------------------------------------------------------------
-- 8. Mastery retry cap
------------------------------------------------------------------

resetSettings()
S.MasteryFarm = true
S.ShifterMasteryRetryLimit = 2
local M = newShifter()
M.state.lastMasteryAt = 0
M.update()
check("mastery farm counts the first retry", M.state.masteryRetries == 1 and M.state.masteryCapped == false, M.state.masteryRetries)
M.state.lastMasteryAt = 0
M.update()
check("mastery farm caps at the retry limit", M.state.masteryRetries == 2 and M.state.masteryCapped == true, M.state.masteryRetries)
M.state.lastMasteryAt = 0
M.update()
check(
	"mastery farm does not click after the cap",
	M.state.masteryRetries == 2 and M.state.masteryCapped == true and M.status().masteryCapped == true
)
S.MasteryFarm = false
M.update()
check("turning mastery farm off resets the retry cap", M.state.masteryRetries == 0 and M.state.masteryCapped == false)
S.MasteryFarm = true
S.ShifterMasteryRetryLimit = 0
M.state.lastMasteryAt = 0
M.update()
check("unlimited mastery farm keeps retrying", M.state.masteryRetries == 1 and M.state.masteryCapped == false)
M.resetMastery()
check("resetMastery clears the counter and the cap", M.state.masteryRetries == 0 and M.state.masteryCapped == false)

------------------------------------------------------------------
-- 9. Awakening / resonance combo
------------------------------------------------------------------

resetSettings()
character:SetAttribute("TitanForm", nil)
humanoid.Health = 100
S.ShifterAuto = true
S.ShifterTransformAt = 0
S.ShifterBurstOnAwaken = true
S.ShifterSkillQueue = { "Rage Slash" }
S.AutoAwakening = true
S.AutoResonance = true
S.ShifterComboTrigger = true
S.ShifterComboWindow = 8
local C = newShifter()
C.state.lastAwakenAt = -100
C.state.lastResonanceAt = -100
C.state.lastCastAt = Ctx.Util.now()
local beforeCombo = fired["Rage Slash"]
C.update()
check(
	"the combo trigger clicks awakening and resonance together and fires one burst",
	(C.state.awakenings or 0) == 1 and (C.state.resonances or 0) == 1 and C.state.combos == 1
		and C.state.bursts == 1 and fired["Rage Slash"] == beforeCombo + 1
		and C.state.lastBurstSkills[1] == "Rage Slash",
	tostring(C.state.combos) .. "/" .. tostring(C.state.bursts) .. " fired=" .. tostring(fired["Rage Slash"] - beforeCombo)
)
check("the combo snapshot is exported", C.status().combos == 1 and C.status().comboArmed == true)

-- Resonance is held while no recent awakening happened.
resetSettings()
S.ShifterAuto = true
S.ShifterTransformAt = 0
S.AutoAwakening = true
S.AutoResonance = true
S.ShifterComboTrigger = true
S.ShifterComboWindow = 5
local C2 = newShifter()
C2.state.lastAwakenClickAt = Ctx.Util.now() - 10
C2.state.lastAwakenAt = -100
C2.state.lastResonanceAt = -100
awakenButton.Text = "Nothing"
awakenButton.Name = "NothingButton"
C2.update()
check(
	"the combo trigger holds resonance without a recent awakening",
	(C2.state.resonances or 0) == 0 and (C2.state.combos or 0) == 0
		and C2.state.available.resonance == true and C2.state.comboArmed == false,
	tostring(C2.state.resonances) .. "/" .. tostring(C2.state.comboArmed)
)
awakenButton.Text = "Awaken"
awakenButton.Name = "AwakenButton"
C2.state.lastResonanceAt = -100
C2.update()
check(
	"the combo trigger releases resonance inside the window",
	(C2.state.resonances or 0) == 1 and C2.state.combos == 1 and C2.state.comboArmed == true,
	tostring(C2.state.resonances) .. "/" .. tostring(C2.state.combos)
)

-- Without the combo trigger both buttons fire on their own and no combo counts.
resetSettings()
S.AutoAwakening = true
S.AutoResonance = true
S.ShifterComboTrigger = false
local C3 = newShifter()
C3.state.lastAwakenAt = -100
C3.state.lastResonanceAt = -100
C3.update()
check(
	"without the combo trigger awakening and resonance fire separately",
	(C3.state.awakenings or 0) == 1 and (C3.state.resonances or 0) == 1
		and (C3.state.combos or 0) == 0 and C3.state.comboArmed == false
)

------------------------------------------------------------------
-- 10. Neutral defaults stay quiet
------------------------------------------------------------------

resetSettings()
character:SetAttribute("TitanForm", nil)
humanoid.Health = 100
local Q = newShifter()
local okFinal, errFinal = pcall(Q.update)
check("update runs quietly with all new features at neutral defaults", okFinal and Q.state.lastError == nil, errFinal or Q.state.lastError)
local quiet = Q.status()
check(
	"neutral defaults do not fire any new automation",
	quiet.cycles == 0 and quiet.openerCasts == 0 and quiet.phaseBursts == 0 and quiet.combos == 0
		and quiet.masteryRetries == 0 and quiet.savingForPhase == false and quiet.masteryCapped == false
)

print(("agent3_cycle3: %d checks, %d failed"):format(checks, failures))
if failures > 0 then
	error("agent3_cycle3 checks failed", 0)
end
