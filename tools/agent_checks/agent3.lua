-- Agent 3 self check: Shifter module under the Roblox mock.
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
		print("  FAIL " .. name .. (detail and (" -> " .. tostring(detail)) or ""))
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
Ctx.Shifter = loadModule("../../src/Features/Shifter")(Ctx)
local Shifter = Ctx.Shifter

-- 1. Default update must run quietly.
local ok, err = pcall(Shifter.update)
check("update runs with defaults", ok, err)

-- 2. Presets.
local preset = Shifter.applyPreset("Crit/Speed")
check("applyPreset sets config", Ctx.Config.Get().StatPreset == "Crit/Speed")
check("applyPreset returns keywords", type(preset) == "table" and preset[1] == "Crit")
check("applyPreset rejects unknown", Shifter.applyPreset("Nope") == nil)
Shifter.applyPreset("Balanced")

-- 3. Boss lock.
local function livingEntry(isBoss, isImmune)
	local model = Instance.new("Model")
	model.Parent = workspace
	return { isBoss = isBoss, isImmune = isImmune, model = model }
end
local boss = livingEntry(true, false)
local immuneBoss = livingEntry(true, true)
local normal = livingEntry(false, false)
check("preferredTarget picks the boss", Shifter.preferredTarget({ normal, immuneBoss, boss }) == boss)
check("preferredTarget skips immune", Shifter.preferredTarget({ immuneBoss, normal }) == nil)
Ctx.Config.Get().ShifterBossLock = false
check("preferredTarget respects toggle", Shifter.preferredTarget({ boss }) == nil)
Ctx.Config.Get().ShifterBossLock = true

-- 4. Transform detection through a character attribute.
local player = mock.services.Players.LocalPlayer
local character = player.Character
character:SetAttribute("TitanForm", true)
check("detects transformed attribute", Shifter.isTransformed() == true)
character:SetAttribute("TitanForm", nil)
check("not transformed by default", Shifter.isTransformed() == false)

-- 5. Skill casting through a tool with abilitySlot and localEvent.
local fired = 0
local backpack = Instance.new("Backpack")
backpack.Name = "Backpack"
local tool = Instance.new("Tool")
tool.Name = "Rage Slash"
local slot = Instance.new("Folder")
slot.Name = "abilitySlot"
slot.Parent = tool
local event = Instance.new("BindableEvent")
event.Name = "localEvent"
event.Fire = function()
	fired = fired + 1
end
event.Parent = tool
tool.Parent = backpack
backpack.Parent = player

Ctx.Config.Get().ShifterAuto = true
Ctx.Config.Get().AutoUseSkills = false
Ctx.Config.Get().ShifterSkillQueue = { "Rage Slash" }
Shifter.update()
check("skill rotation fires the tool", fired == 1, fired)
check("skillsUsed counted", Shifter.state.skillsUsed == 1, Shifter.state.skillsUsed)
check("lastSkill recorded", Shifter.state.lastSkill == "Rage Slash")
Shifter.update()
check("cooldown blocks the second cast", fired == 1, fired)

-- 6. Auto transform clicks a visible button when health is low.
local gui = Instance.new("PlayerGui")
gui.Name = "PlayerGui"
local interface = Instance.new("Folder")
interface.Name = "Interface"
interface.Parent = gui
local holder = Instance.new("Frame")
holder.Name = "HUD"
holder.Parent = interface
local button = Instance.new("TextButton")
button.Name = "TransformButton"
button.Text = "Transform Into Titan"
button.Parent = holder
gui.Parent = player

local humanoid = Instance.new("Humanoid")
humanoid.MaxHealth = 100
humanoid.Health = 30
humanoid.Parent = character

Ctx.Config.Get().ShifterAuto = true
Ctx.Config.Get().ShifterTransformAt = 65
Shifter.state.lastTransformAt = 0
local clicked = Shifter.transform()
check("transform clicks the UI button", clicked == true)
Ctx.Config.Get().ShifterTransformAt = 20
Shifter.state.lastTransformAt = 0
check("transform waits for the threshold", Shifter.transform() == false)

-- 7. Rewards retry for MasteryFarm.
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
Ctx.Config.Get().MasteryFarm = true
Shifter.state.lastMasteryAt = 0
Shifter.update()
check("mastery farm clicks retry", (Shifter.state.masteryRetries or 0) == 1, Shifter.state.masteryRetries)

-- 8. Gauge prediction, health eject and awakened burst.
local function newShifter()
	local ctx = {
		state = {},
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
S.MasteryFarm = false
S.AutoSkillTree = false
S.AutoStatDistribute = false
S.AutoAwakening = false
S.AutoResonance = false
S.AutoUseSkills = false
S.ShifterAutoEject = false
S.ShifterBurstOnAwaken = false
S.ShifterGaugePredict = false
S.ShifterTransformAt = 0
S.ShifterSkillQueue = {}
character:SetAttribute("TitanForm", nil)
humanoid.Health = 30

-- Extra controls and a second ability tool for the new checks.
local awakenButton = Instance.new("TextButton")
awakenButton.Name = "AwakenButton"
awakenButton.Text = "Awaken"
awakenButton.Parent = holder
local ejectButton = Instance.new("TextButton")
ejectButton.Name = "EjectButton"
ejectButton.Text = "Detransform"
ejectButton.Parent = holder

local fired2 = 0
local tool2 = Instance.new("Tool")
tool2.Name = "Power Shot"
local slot2 = Instance.new("Folder")
slot2.Name = "abilitySlot"
slot2.Parent = tool2
local event2 = Instance.new("BindableEvent")
event2.Name = "localEvent"
event2.Fire = function()
	fired2 = fired2 + 1
end
event2.Parent = tool2
tool2.Parent = backpack

local Shifter2 = newShifter()
S.ShifterAuto = true
S.ShifterGaugePredict = true
S.ShifterGaugeAt = 100
S.ShifterTransformLead = 0
character:SetAttribute("TitanGauge", 50)
check("readGauge reads the TitanGauge attribute", Shifter2.readGauge() == 50, Shifter2.readGauge())
Shifter2.update()
check("gauge sample stored", Shifter2.state.gauge == 50, Shifter2.state.gauge)
check("first gauge sample has no eta yet", Shifter2.state.gaugeEta == nil and Shifter2.state.gaugeReady == false)
check("no transform before the gauge is predicted ready", Shifter2.state.lastTransformAt == 0)

Shifter2.state.lastGaugeAt = Ctx.Util.now() - 2
character:SetAttribute("TitanGauge", 60)
Shifter2.update()
check(
	"gauge rate reflects the recent gain",
	(Shifter2.state.gaugeRate or 0) > 4 and (Shifter2.state.gaugeRate or 0) < 6,
	Shifter2.state.gaugeRate
)
check(
	"gauge eta counts down to the threshold",
	(Shifter2.state.gaugeEta or 0) > 7 and (Shifter2.state.gaugeEta or 0) < 9,
	Shifter2.state.gaugeEta
)
check("eta outside the lead window does not transform", Shifter2.state.gaugeReady == false and Shifter2.state.lastTransformAt == 0)

S.ShifterTransformLead = 10
Shifter2.update()
check("lead window marks the gauge ready", Shifter2.state.gaugeReady == true, tostring(Shifter2.state.gaugeEta))
check("gauge prediction clicks the transform button", Shifter2.state.lastTransformAt > 0)

-- Health based eject threshold, separate from the gauge threshold.
S.ShifterAuto = false
S.ShifterGaugePredict = false
S.ShifterAutoEject = true
S.ShifterEjectAt = 5
S.ShifterEjectHp = 25
character:SetAttribute("TitanForm", true)
humanoid.Health = 20
check("eject fires through the health limit", Shifter2.eject() == true)
check("health eject is counted separately", Shifter2.state.ejectsByHp == 1, Shifter2.state.ejectsByHp)

local Shifter2b = newShifter()
S.ShifterEjectHp = 0
check("health eject stays off when the limit is zero", Shifter2b.eject() == false)
character:SetAttribute("TitanForm", nil)
humanoid.Health = 30
S.ShifterAutoEject = false
S.ShifterEjectAt = 25

-- Awakened burst casts every ready skill and respects cooldowns.
local Shifter3 = newShifter()
S.ShifterAuto = true
S.AutoUseSkills = false
S.ShifterBurstOnAwaken = true
S.ShifterSkillQueue = { "Rage Slash", "Power Shot" }
local firedBefore = fired
local fired2Before = fired2
local cast = Shifter3.burst("test")
check("awakened burst fires every ready skill in order", #cast == 2 and cast[1] == "Rage Slash" and cast[2] == "Power Shot", table.concat(cast, ","))
check(
	"burst fired both tools",
	fired == firedBefore + 1 and fired2 == fired2Before + 1,
	tostring(fired - firedBefore) .. "/" .. tostring(fired2 - fired2Before)
)
check("burst bookkeeping updated", Shifter3.state.bursts == 1 and Shifter3.state.lastBurstSkills[2] == "Power Shot")
local castAgain = Shifter3.burst("test")
check(
	"cooldowns are respected inside the next burst",
	#castAgain == 0 and fired == firedBefore + 1 and fired2 == fired2Before + 1,
	#castAgain
)

-- An awakening click runs the burst in the same tick, and the queue is pruned.
S.AutoAwakening = true
S.ShifterSkillQueue = { "Power Shot" }
Shifter3.skills["Power Shot"].readyAt = 0
Shifter3.state.lastCastAt = Ctx.Util.now()
Shifter3.state.lastAwakenAt = -100
local burstsBefore = Shifter3.state.bursts
local fired2BeforeAwaken = fired2
Shifter3.update()
check("awakening click triggers the skill burst", fired2 == fired2BeforeAwaken + 1, fired2 - fired2BeforeAwaken)
check(
	"awakening counted and burst recorded",
	(Shifter3.state.awakenings or 0) >= 1 and Shifter3.state.bursts == burstsBefore + 1,
	tostring(Shifter3.state.bursts)
)
check("skill queue pruning drops removed skills", Shifter3.skills["Rage Slash"] == nil and Shifter3.skills["Power Shot"] ~= nil)

S.AutoAwakening = false
S.ShifterBurstOnAwaken = false
Shifter3.skills["Power Shot"].readyAt = 0
check("burst does nothing when the toggle is off", #Shifter3.burst("test") == 0)

-- Pausing the suite clears the published shifter target.
S.ShifterAuto = false
Ctx.state.pausedByStealth = true
Ctx.state.shifterTarget = boss
Shifter.update()
check("pausing clears the published shifter target", Ctx.state.shifterTarget == nil)
Ctx.state.pausedByStealth = false

-- Restore safe defaults before the final quiet update check.
character:SetAttribute("TitanGauge", nil)
character:SetAttribute("TitanForm", nil)
humanoid.Health = 100
S.ShifterAuto = false
S.ShifterAutoEject = false
S.ShifterGaugePredict = false
S.ShifterBurstOnAwaken = false
S.ShifterEjectHp = 0
S.ShifterTransformLead = 0
S.ShifterGaugeAt = 100
S.ShifterTransformAt = 65
S.ShifterSkillQueue = { "Rage Slash" }

-- 9. Mock stop errors do not leave the module broken.
check("update still safe at the end", pcall(Shifter.update))

print(("agent3: %d checks, %d failed"):format(checks, failures))
if failures > 0 then
	error("agent3 checks failed", 0)
end
