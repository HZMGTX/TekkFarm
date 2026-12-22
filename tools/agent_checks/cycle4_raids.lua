-- Cycle 4 check runner (Raids / Shifter / Waves):
-- target stick, weak point damage, stage alerts, cycle attempt counting and
-- cap, mastery delay, eject reason, wave label scan, TargetBoss priority
-- restore, wave announce, action interval and blessing roll cap.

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

local function loadModule(path)
	local factory = require(path)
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
warn = function() end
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

--------------------------------------------------------------------------------
-- Part 1: RaidSolver
--------------------------------------------------------------------------------

local raidSettings = {
	AutoFarm = true,
	RaidSolver = true,
	RaidDodge = true,
	RaidEvac = true,
	RaidWeakPointFirst = true,
	RaidMinionClear = true,
	RaidMinionThreshold = 3,
	RaidMinionRadius = 120,
	RaidDangerRadius = 45,
	RaidDodgeSpeed = 180,
	RaidEvacSpeed = 220,
	RaidAutoSupply = true,
	RaidEnrageGuard = false,
	RaidEnrageHp = 30,
	RaidEnrageDistance = 36,
	RaidPhaseAlerts = false,
	RaidPhaseAlertCooldown = 15,
	RaidSupplyMemory = false,
	RaidSupplyCooldown = 5,
	RaidSupplyRange = 10,
	RaidEvacHold = 0,
	RaidScanInterval = 0.2,
	RaidTargetStick = 0,
	RaidWeakPointDamage = 500,
	RaidStageAlerts = false,
	AutoReload = false,
	HitDistance = 300,
}

local raidInMission = true
local uiTexts = {}
local raidLogs = {}
local raidToasts = {}
local webhookAlerts = {}
local titans = {}

local Ctx = { state = {} }
Ctx.Util = loadModule("../../src/Util")(Ctx)
Ctx.Core = loadModule("../../src/Core")(Ctx)
Ctx.Config = {
	Get = function()
		return raidSettings
	end,
}
Ctx.GameUI = {
	rewardsVisible = function()
		return false
	end,
	titleScreen = function()
		return nil
	end,
	interface = function()
		return nil
	end,
	collectText = function()
		return uiTexts
	end,
}
Ctx.Safety = {
	inMission = function()
		return raidInMission
	end,
}
Ctx.Stealth = {
	shouldPause = function()
		return false
	end,
}
Ctx.Diagnostics = {
	log = function(level, message)
		table.insert(raidLogs, tostring(level) .. ": " .. tostring(message))
	end,
	error = function(message)
		table.insert(raidLogs, "error: " .. tostring(message))
	end,
	toast = function(title, text)
		table.insert(raidToasts, { title = title, text = text })
	end,
}
Ctx.Webhook = {
	alert = function(kind, title, lines)
		table.insert(webhookAlerts, { kind = kind, title = title, lines = lines })
	end,
}
Ctx.Targets = {
	getTitans = function()
		return titans
	end,
	isAlive = function(entry)
		return entry.alive ~= false
	end,
	isImmune = function(model)
		return model ~= nil and model:GetAttribute("Immune") == true
	end,
	isProtectingBoats = function()
		return false
	end,
}
local hitboxCalls = {}
Ctx.Remotes = {
	registerHitbox = function(part, damage, critical)
		hitboxCalls[#hitboxCalls + 1] = { part = part, damage = damage, critical = critical }
		return true
	end,
}
Ctx.Combat = {
	slash = function()
		return false
	end,
}
Ctx.Reload = {
	isBroken = function()
		return false
	end,
	perform = function()
		return false
	end,
}

local RaidSolver = loadModule("../../src/Features/RaidSolver")(Ctx)
Ctx.RaidSolver = RaidSolver

local fakeNow = 1000
Ctx.Core.now = function()
	return fakeNow
end

local playerCharacter = mock.services.Players.LocalPlayer.Character
local playerHumanoid = Instance.new("Humanoid")
playerHumanoid.Health = 100
playerHumanoid.Parent = playerCharacter
local root = playerCharacter:FindFirstChild("HumanoidRootPart")
root.Position = Vector3.new(0, 5, 0)

local function setTitans(...)
	for index = #titans, 1, -1 do
		titans[index] = nil
	end
	for _, entry in ipairs({ ... }) do
		titans[#titans + 1] = entry
	end
end

local function makeTitan(opts)
	opts = opts or {}
	local model = Instance.new("Model")
	model.Name = opts.name or "Titan"
	if opts.immune ~= nil then
		model:SetAttribute("Immune", opts.immune)
	end
	local hitboxes = Instance.new("Folder")
	hitboxes.Name = "Hitboxes"
	local hit = Instance.new("Folder")
	hit.Name = "Hit"
	local nape = Instance.new("BasePart")
	nape.Name = "Nape"
	nape.Position = opts.napePosition or Vector3.new(0, 5, 30)
	hit:AddChild(nape)
	hitboxes:AddChild(hit)
	for _, weakName in ipairs(opts.weakPoints or {}) do
		local part = Instance.new("BasePart")
		part.Name = weakName
		part.Position = opts.weakPosition or Vector3.new(0, 5, 30)
		hitboxes:AddChild(part)
	end
	model:AddChild(hitboxes)
	local humanoid = Instance.new("Humanoid")
	humanoid.MaxHealth = opts.maxHealth or 1000
	humanoid.Health = opts.health or 1000
	model:AddChild(humanoid)
	model.Parent = mock.Workspace
	return {
		model = model,
		name = opts.name or "Titan",
		humanoid = humanoid,
		nape = nape,
		dist = opts.dist or 10,
		hp = humanoid.Health,
		isBoss = opts.boss == true,
		isCrawler = false,
		isAbnormal = false,
		isArmored = opts.armored == true,
		isImmune = opts.immune == true,
		isProtectingBoats = false,
	}
end

local function resetUpdate()
	RaidSolver.state.lastScanAt = -1e9
	RaidSolver.state.lastAnalysisAt = -1e9
	RaidSolver.state.lastWeakPointHitAt = -1e9
	RaidSolver.state.lastBossSlashAt = -1e9
	RaidSolver.state.lastMinionSlashAt = -1e9
	RaidSolver.state.lastSupplyAt = -1e9
	RaidSolver.state.burstUntil = -1e9
	root.AssemblyLinearVelocity = nil
end

-- RaidTargetStick
raidSettings.RaidMinionClear = true
raidSettings.RaidMinionThreshold = 1
raidSettings.RaidMinionRadius = 200
raidSettings.RaidTargetStick = 5
local stickA = { name = "Stick A", isBoss = false, model = Instance.new("Model"), dist = 50, alive = true }
local stickB = { name = "Stick B", isBoss = false, model = Instance.new("Model"), dist = 20, alive = true }
fakeNow = 5000
local picked, role = RaidSolver.pickTarget({ stickA, stickB }, raidSettings)
check("stick: the closest minion is picked first", picked == stickB and role == "minion", tostring(picked and picked.name) .. "/" .. tostring(role))
stickA.dist = 5
stickB.dist = 80
fakeNow = 5002
picked, role = RaidSolver.pickTarget({ stickA, stickB }, raidSettings)
check("stick: the first pick is kept inside the stick window even when another target gets closer", picked == stickB and role == "minion", tostring(picked and picked.name) .. "/" .. tostring(role))
stickB.alive = false
picked, role = RaidSolver.pickTarget({ stickA, stickB }, raidSettings)
check("stick: a dead pick is replaced before the window ends", picked == stickA and role == "minion", tostring(picked and picked.name))
stickB.alive = true
stickB.dist = 10
stickA.dist = 50
fakeNow = 5004
picked, role = RaidSolver.pickTarget({ stickA, stickB }, raidSettings)
check("stick: the replacement becomes the new sticky pick", picked == stickA, tostring(picked and picked.name))
fakeNow = 5008
picked, role = RaidSolver.pickTarget({ stickA, stickB }, raidSettings)
check("stick: after the window the best target is picked again", picked == stickB, tostring(picked and picked.name))
raidSettings.RaidTargetStick = 0
stickA.dist = 1
stickB.dist = 90
fakeNow = 5009
picked, role = RaidSolver.pickTarget({ stickA, stickB }, raidSettings)
check("stick: 0 turns the stick time off and clears the stored pick", picked == stickA and RaidSolver.state.stickyPick == nil, tostring(picked and picked.name) .. "/" .. tostring(RaidSolver.state.stickyPick))
raidSettings.RaidTargetStick = 5
fakeNow = 5010
RaidSolver.pickTarget({ stickA, stickB }, raidSettings)
RaidSolver.state.boss = stickA
raidSettings.RaidSolver = false
RaidSolver.update(0.016)
raidSettings.RaidSolver = true
check("stick: disabling the solver clears the sticky pick", RaidSolver.state.stickyPick == nil, tostring(RaidSolver.state.stickyPick))
raidSettings.RaidTargetStick = 0

-- RaidWeakPointDamage
raidSettings.RaidBossProfiles = true
raidSettings.RaidBurstWindow = 4
raidSettings.RaidWeakPointFirst = true
raidSettings.RaidMinionClear = false
raidSettings.RaidEnrageGuard = false
raidSettings.RaidWeakPointDamage = 900
uiTexts = { { text = "Colossal Raid" } }
raidInMission = true
fakeNow = 6000
local wpBoss = makeTitan({
	name = "Armored Titan",
	boss = true,
	immune = true,
	weakPoints = { "Core" },
	weakPosition = Vector3.new(0, 5, 30),
	napePosition = Vector3.new(0, 5, 30),
})
setTitans(wpBoss)
root.Position = Vector3.new(0, 5, 0)
RaidSolver.detectMode(true)
RaidSolver.state.lastAlertAt = {}
resetUpdate()
hitboxCalls = {}
local okWP, errWP = pcall(RaidSolver.update, 0.016)
check(
	"weak point hits use the configured damage and keep the 100 crit value",
	okWP and #hitboxCalls >= 1 and hitboxCalls[1].damage == 900 and hitboxCalls[1].critical == 100,
	tostring(errWP) .. "/" .. tostring(hitboxCalls[1] and hitboxCalls[1].damage) .. "/" .. tostring(hitboxCalls[1] and hitboxCalls[1].critical)
)
raidSettings.RaidWeakPointDamage = 99999
resetUpdate()
hitboxCalls = {}
RaidSolver.update(0.016)
check("weak point damage is clamped to 5000", #hitboxCalls >= 1 and hitboxCalls[1].damage == 5000, tostring(hitboxCalls[1] and hitboxCalls[1].damage))
raidSettings.RaidWeakPointDamage = 1
resetUpdate()
hitboxCalls = {}
RaidSolver.update(0.016)
check("weak point damage is clamped to 50", #hitboxCalls >= 1 and hitboxCalls[1].damage == 50, tostring(hitboxCalls[1] and hitboxCalls[1].damage))
raidSettings.RaidWeakPointDamage = 500
resetUpdate()

-- RaidStageAlerts
raidSettings.RaidStageMachine = true
raidSettings.RaidBossProfiles = false
raidSettings.RaidMinionClear = true
raidSettings.RaidMinionThreshold = 1
raidSettings.RaidEnrageGuard = false
raidSettings.RaidStageAlerts = false
raidSettings.RaidPhaseAlerts = false
raidSettings.RaidPhaseAlertCooldown = 15
uiTexts = { { text = "Colossal Raid" } }
raidInMission = true
fakeNow = 7000
local stageBoss = makeTitan({ name = "Colossal Titan", boss = true, immune = false, napePosition = Vector3.new(0, 5, 30) })
setTitans(stageBoss)
root.Position = Vector3.new(0, 5, 0)
RaidSolver.detectMode(true)
RaidSolver.state.lastAlertAt = {}
RaidSolver.state.phaseAlerts = 0
RaidSolver.state.lastAlert = nil
RaidSolver.analyze(true)
stageBoss.model:SetAttribute("Immune", true)
RaidSolver.analyze(true)
check(
	"stage changes do not alert while RaidStageAlerts is off",
	RaidSolver.state.modeStage == "armor" and RaidSolver.state.phaseAlerts == 0,
	tostring(RaidSolver.state.modeStage) .. "/" .. tostring(RaidSolver.state.phaseAlerts)
)
raidSettings.RaidStageAlerts = true
local alertsBefore = RaidSolver.state.phaseAlerts
local toastsBefore = #raidToasts
local hooksBefore = #webhookAlerts
stageBoss.model:SetAttribute("Immune", false)
RaidSolver.analyze(true)
check(
	"a stage change alerts when RaidStageAlerts is on",
	RaidSolver.state.modeStage == "burst" and RaidSolver.state.phaseAlerts == alertsBefore + 1
		and RaidSolver.state.lastAlert ~= nil and RaidSolver.state.lastAlert.kind == "stage",
	tostring(RaidSolver.state.modeStage) .. "/" .. tostring(RaidSolver.state.phaseAlerts) .. "/" .. tostring(RaidSolver.state.lastAlert and RaidSolver.state.lastAlert.kind)
)
local stageAlert = webhookAlerts[#webhookAlerts]
local stageLines = type(stageAlert and stageAlert.lines) == "table" and stageAlert.lines or {}
check(
	"the stage alert sends a toast and a webhook alert with the stage and mode",
	#raidToasts == toastsBefore + 1 and #webhookAlerts == hooksBefore + 1
		and raidToasts[#raidToasts].title == "AOTR Raid"
		and string.find(tostring(raidToasts[#raidToasts].text), "Stage: exposed", 1, true) ~= nil
		and stageAlert.kind == "RaidPhase" and stageAlert.title == "Raid stage changed"
		and stageLines[1] == "Stage: exposed" and stageLines[2] == "Mode: Raid",
	tostring(#raidToasts) .. "/" .. tostring(#webhookAlerts) .. "/" .. tostring(raidToasts[#raidToasts] and raidToasts[#raidToasts].text) .. "/" .. tostring(stageLines[1]) .. "/" .. tostring(stageLines[2])
)
fakeNow = 7002
stageBoss.model:SetAttribute("Immune", true)
RaidSolver.analyze(true)
check(
	"the stage alert respects the alert cooldown",
	RaidSolver.state.modeStage == "armor" and RaidSolver.state.phaseAlerts == alertsBefore + 1,
	tostring(RaidSolver.state.modeStage) .. "/" .. tostring(RaidSolver.state.phaseAlerts)
)
fakeNow = 7020
stageBoss.model:SetAttribute("Immune", false)
RaidSolver.analyze(true)
check("the stage alert fires again after the cooldown", RaidSolver.state.phaseAlerts == alertsBefore + 2, tostring(RaidSolver.state.phaseAlerts))
raidSettings.RaidStageMachine = false
RaidSolver.analyze(true)

--------------------------------------------------------------------------------
-- Part 2: Waves
--------------------------------------------------------------------------------

local waveSettings = {
	TargetBoss = false,
	TargetPriority = "Lowest HP",
	WavesAutoSkip = false,
	WavesRollBlessing = false,
	WavesAutoUpgrade = false,
	WavesBuyUpgrades = false,
	WavesGetCrates = false,
	WaveToDieAt = 0,
	AutoWaveDie = false,
	WavesUpgradesToBuy = {},
	WavesBlessingMaxRolls = 0,
	WavesActionInterval = 0.6,
	WavesAnnounceWave = false,
}
local waveInMission = true
local waveToasts = {}
local waveAlerts = {}
local waveClicks = {}
local waveHud = Instance.new("Frame")
waveHud.Name = "HUD"
local wavesHeader = Instance.new("TextLabel")
wavesHeader.Name = "Header"
wavesHeader.Text = "Waves"
wavesHeader.Parent = waveHud
local waveShop = Instance.new("TextButton")
waveShop.Name = "Shop"
waveShop.Text = "Wave Shop"
waveShop.Parent = waveHud
local waveBox = Instance.new("Frame")
waveBox.Name = "Counter"
waveBox.Parent = waveHud
local waveLabel = Instance.new("TextLabel")
waveLabel.Name = "WaveLabel"
waveLabel.Text = "Wave 1"
waveLabel.Parent = waveBox
local waveInterface = Instance.new("Frame")
waveInterface.Name = "Interface"
local rerollButton = Instance.new("TextButton")
rerollButton.Name = "Reroll"
rerollButton.Text = "Reroll"
rerollButton.Active = true
rerollButton.Parent = waveInterface
local waveButtons = { { button = rerollButton, label = "Reroll" } }

local CtxW = { state = {} }
CtxW.Util = setmetatable({
	click = function(button)
		waveClicks[button] = (waveClicks[button] or 0) + 1
		return true
	end,
}, { __index = Ctx.Util })
CtxW.Config = {
	Get = function()
		return waveSettings
	end,
}
CtxW.Safety = {
	inMission = function()
		return waveInMission
	end,
}
CtxW.Diagnostics = {
	toast = function(title, text)
		table.insert(waveToasts, { title = title, text = text })
	end,
}
CtxW.Webhook = {
	alert = function(kind, title, lines)
		table.insert(waveAlerts, { kind = kind, title = title })
	end,
}
CtxW.Targets = {
	getTitans = function()
		return {}
	end,
}
CtxW.GameUI = {
	hud = function()
		return waveHud
	end,
	interface = function()
		return waveInterface
	end,
	findClickables = function(rootNode, keywords, requireVisible)
		local out = {}
		for _, entry in ipairs(waveButtons) do
			for _, keyword in ipairs(keywords) do
				if string.find(string.lower(entry.label), string.lower(tostring(keyword)), 1, true) ~= nil then
					out[#out + 1] = entry.button
					break
				end
			end
		end
		return out
	end,
}
local Waves = loadModule("../../src/Features/Waves")(CtxW)

-- Wave label scan: headers without a number must not hide the counter.
check("wave label scan skips wave headers without a number", Waves.currentWave() == 1, tostring(Waves.state.currentWave))
waveLabel.Text = "Wave 2"
check("wave label changes are read behind a wave shop button", Waves.currentWave() == 2, tostring(Waves.state.currentWave))
waveLabel.Text = "3/10 Waves"
check("fraction wave text is read", Waves.currentWave() == 3, tostring(Waves.state.currentWave))
waveLabel.Text = "Wave 4"

-- TargetBoss priority restore.
waveSettings.TargetPriority = "Lowest HP"
waveSettings.TargetBoss = true
check("TargetBoss on switches the priority to Bosses First", Waves.applyTargetBoss() == true and waveSettings.TargetPriority == "Bosses First", tostring(waveSettings.TargetPriority))
Waves.applyTargetBoss()
waveSettings.TargetBoss = false
check("turning TargetBoss off restores the previous priority", Waves.applyTargetBoss() == false and waveSettings.TargetPriority == "Lowest HP", tostring(waveSettings.TargetPriority))
waveSettings.TargetBoss = true
Waves.applyTargetBoss()
waveSettings.TargetPriority = "Smart"
waveSettings.TargetBoss = false
Waves.applyTargetBoss()
check("a priority chosen while TargetBoss is on is kept", waveSettings.TargetPriority == "Smart", tostring(waveSettings.TargetPriority))
waveSettings.TargetPriority = "Lowest HP"
waveSettings.TargetBoss = true
Waves.applyTargetBoss()
waveInMission = false
waveSettings.TargetBoss = false
Waves.update()
check("the update restores the priority outside a mission too", waveSettings.TargetPriority == "Lowest HP", tostring(waveSettings.TargetPriority))
waveInMission = true
Waves.state.currentWave = 0
Waves.state.lastWave = 0
Waves.state.blessingRolls = 0
Waves.state.died = false

-- Action interval and blessing roll cap.
waveLabel.Text = "Wave 1"
waveSettings.WavesRollBlessing = true
waveSettings.WavesBlessingMaxRolls = 0
waveSettings.WavesActionInterval = 0.6
Waves.state.lastAction = -1e9
waveClicks = {}
Waves.update()
check("the blessing reroll runs on an action tick", (waveClicks[rerollButton] or 0) == 1 and Waves.state.blessingRolls == 1, tostring(waveClicks[rerollButton]) .. "/" .. tostring(Waves.state.blessingRolls))
Waves.update()
check("a second update inside the action interval does not reroll again", (waveClicks[rerollButton] or 0) == 1 and Waves.state.blessingRolls == 1, tostring(waveClicks[rerollButton]))
Waves.state.lastAction = Ctx.Util.now() - 1
Waves.update()
check("the reroll runs again after the action interval", (waveClicks[rerollButton] or 0) == 2 and Waves.state.blessingRolls == 2, tostring(waveClicks[rerollButton]))
waveSettings.WavesBlessingMaxRolls = 2
Waves.state.lastAction = Ctx.Util.now() - 5
Waves.update()
check("the blessing roll cap stops further rerolls", (waveClicks[rerollButton] or 0) == 2 and Waves.state.blessingRolls == 2, tostring(waveClicks[rerollButton]) .. "/" .. tostring(Waves.state.blessingRolls))
waveSettings.WavesRollBlessing = false
Waves.state.lastAction = Ctx.Util.now() - 5
Waves.update()
check("turning the blessing reroll off resets its counter", Waves.state.blessingRolls == 0, tostring(Waves.state.blessingRolls))
waveSettings.WavesRollBlessing = true
Waves.state.lastAction = Ctx.Util.now() - 5
Waves.update()
check("after the reset the reroll runs again", (waveClicks[rerollButton] or 0) == 3 and Waves.state.blessingRolls == 1, tostring(waveClicks[rerollButton]) .. "/" .. tostring(Waves.state.blessingRolls))
waveSettings.WavesRollBlessing = false

-- Wave announcements.
waveSettings.WavesAnnounceWave = true
waveSettings.WavesActionInterval = 0.6
waveLabel.Text = "Wave 2"
Waves.state.currentWave = 0
Waves.state.lastWave = 0
waveToasts = {}
waveAlerts = {}
Waves.update()
check("the first wave of a session is announced too", #waveToasts == 1 and waveToasts[1].text == "Wave 2 started" and #waveAlerts == 1 and Waves.state.lastWave == 2, tostring(#waveToasts) .. "/" .. tostring(Waves.state.lastWave))
waveLabel.Text = "Wave 3"
Waves.update()
check(
	"a new wave is announced once with a toast and a webhook alert",
	#waveToasts == 2 and waveToasts[2].title == "TekkFarm Wave" and waveToasts[2].text == "Wave 3 started"
		and #waveAlerts == 2 and waveAlerts[2].kind == "Wave",
	tostring(#waveToasts) .. "/" .. tostring(#waveAlerts) .. "/" .. tostring(waveToasts[2] and waveToasts[2].text)
)
Waves.update()
check("the same wave is not announced twice", #waveToasts == 2, tostring(#waveToasts))
waveSettings.WavesAnnounceWave = false
waveLabel.Text = "Wave 4"
Waves.update()
check("wave announcements are off without the toggle", #waveToasts == 2 and Waves.state.lastWave == 4, tostring(#waveToasts) .. "/" .. tostring(Waves.state.lastWave))
Waves.state.blessingRolls = 3
waveInMission = false
Waves.update()
check(
	"leaving the mission resets the wave counters and the blessing counter",
	Waves.state.currentWave == 0 and Waves.state.lastWave == 0 and Waves.state.blessingRolls == 0,
	tostring(Waves.state.currentWave) .. "/" .. tostring(Waves.state.lastWave) .. "/" .. tostring(Waves.state.blessingRolls)
)
waveInMission = true

--------------------------------------------------------------------------------
-- Part 3: Shifter
--------------------------------------------------------------------------------

local CtxS = { state = {} }
CtxS.Util = loadModule("../../src/Util")(CtxS)
CtxS.Core = loadModule("../../src/Core")(CtxS)
CtxS.Config = loadModule("../../src/Config")(CtxS)
CtxS.Config.AutoLoad()
CtxS.GameUI = loadModule("../../src/GameUI")(CtxS)
CtxS.Targets = loadModule("../../src/Targets")(CtxS)
CtxS.Stats = loadModule("../../src/Stats")(CtxS)
CtxS.Safety = loadModule("../../src/Safety")(CtxS)

local S = CtxS.Config.Get()
check("the new shifter defaults exist in the config schema", S.ShifterMasteryDelay == 3 and S.ShifterCycleMaxAttempts == 0, tostring(S.ShifterMasteryDelay) .. "/" .. tostring(S.ShifterCycleMaxAttempts))

local shifterLogs = {}
local realShifterLog = CtxS.Util.log
CtxS.Util.log = function(...)
	local parts = {}
	for index = 1, select("#", ...) do
		parts[index] = tostring(select(index, ...))
	end
	table.insert(shifterLogs, table.concat(parts, " "))
end

local function shifterLogHas(fragment)
	for _, line in ipairs(shifterLogs) do
		if string.find(line, fragment, 1, true) ~= nil then
			return true
		end
	end
	return false
end

local function resetShifter()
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
	S.ShifterCycleMaxAttempts = 0
	S.ShifterSaveForBoss = false
	S.ShifterBossPhaseHp = 50
	S.ShifterGaugePredict = false
	S.ShifterGaugeAt = 100
	S.ShifterTransformLead = 1
	S.ShifterBurstOnAwaken = false
	S.AutoUseSkills = false
	S.AutoSkillTree = false
	S.AutoStatDistribute = false
	S.AutoAwakening = false
	S.AutoResonance = false
	S.ShifterComboTrigger = false
	S.MasteryFarm = false
	S.ShifterMasteryRetryLimit = 0
	S.ShifterMasteryDelay = 3
	CtxS.state.pausedByStealth = false
	CtxS.state.panic = false
	CtxS.state.shifterTarget = nil
	mock.waits = 0
end

local sPlayer = mock.services.Players.LocalPlayer
local sCharacter = sPlayer.Character
-- Reuse the character Humanoid from the RaidSolver part so health reads are
-- unambiguous.
local sHumanoid = playerHumanoid
sHumanoid.MaxHealth = 100
sHumanoid.Health = 100

local sGui = Instance.new("PlayerGui")
sGui.Name = "PlayerGui"
local sInterface = Instance.new("Folder")
sInterface.Name = "Interface"
sInterface.Parent = sGui
sGui.Parent = sPlayer

local sHolder = Instance.new("Frame")
sHolder.Name = "HUD"
sHolder.Parent = sInterface

local function makeShifterButton(name, text, parent)
	local button = Instance.new("TextButton")
	button.Name = name
	button.Text = text
	button.Parent = parent or sHolder
	return button
end

local transformButton = makeShifterButton("TransformButton", "Transform Into Titan")
local ejectButton = makeShifterButton("EjectButton", "Detransform")

local sRewards = Instance.new("Frame")
sRewards.Name = "Rewards"
sRewards.Visible = true
sRewards.Parent = sInterface
local sMain = Instance.new("Frame")
sMain.Name = "Main"
sMain.Parent = sRewards
local sInfo = Instance.new("Frame")
sInfo.Name = "Info"
sInfo.Parent = sMain
local sMain2 = Instance.new("Frame")
sMain2.Name = "Main"
sMain2.Parent = sInfo
local sButtons = Instance.new("Frame")
sButtons.Name = "Buttons"
sButtons.Parent = sMain2
local sRetry = Instance.new("TextButton")
sRetry.Name = "Retry"
sRetry.Text = "Retry"
sRetry.Parent = sButtons
local sTitle = Instance.new("TextLabel")
sTitle.Name = "Title"
sTitle.Text = "Retry Mission"
sTitle.Parent = sRetry

-- Cycle attempts and the attempt cap.
resetShifter()
shifterLogs = {}
sCharacter:SetAttribute("TitanForm", true)
sHumanoid.Health = 100
local SA = loadModule("../../src/Features/Shifter")(CtxS)
SA.update()
check("shifter cycle: starts transformed", SA.state.transformed == true)
sCharacter:SetAttribute("TitanForm", nil)
S.ShifterAuto = true
S.ShifterCycle = true
S.ShifterCycleDelay = 5
S.ShifterTransformAt = 0
S.ShifterCycleMaxAttempts = 2
SA.update()
check(
	"falling edge schedules the re-shift and resets the attempts",
	SA.state.reshiftAt ~= nil and SA.state.cycleAttempts == 0 and SA.state.cycleCapped == false,
	tostring(SA.state.reshiftAt) .. "/" .. tostring(SA.state.cycleAttempts)
)
-- Disable both buttons that carry a transform keyword (the button name
-- also matches) so no click can happen on this tick.
transformButton.Active = false
ejectButton.Active = false
SA.state.reshiftAt = CtxS.Util.now() - 1
SA.update()
check(
	"an update tick without a transform click is not counted as an attempt",
	SA.state.cycleAttempts == 0 and SA.state.reshiftAt ~= nil and SA.state.cycles == 0,
	tostring(SA.state.cycleAttempts) .. "/" .. tostring(SA.state.reshiftAt) .. "/" .. tostring(SA.state.cycles)
)
transformButton.Active = true
ejectButton.Active = true
check(
	"a failed transform attempt keeps the re-shift pending for the next tick",
	SA.state.reshiftAt ~= nil and SA.state.cycles == 0 and SA.state.cycleAttempts == 0,
	tostring(SA.state.reshiftAt) .. "/" .. tostring(SA.state.cycles) .. "/" .. tostring(SA.state.cycleAttempts)
)

resetShifter()
sCharacter:SetAttribute("TitanForm", true)
sHumanoid.Health = 100
local SB = loadModule("../../src/Features/Shifter")(CtxS)
SB.update()
sCharacter:SetAttribute("TitanForm", nil)
S.ShifterAuto = true
S.ShifterCycle = true
S.ShifterCycleDelay = 5
S.ShifterTransformAt = 0
S.ShifterCycleMaxAttempts = 1
SB.update()
SB.state.reshiftAt = CtxS.Util.now() - 1
SB.state.lastTransformAt = 0
SB.update()
check(
	"the cycle attempt cap stops the cycle after the first transform click",
	SB.state.cycles == 1 and SB.state.cycleAttempts == 1 and SB.state.cycleCapped == true and SB.state.reshiftAt == nil and SB.status().cycleCapped == true,
	tostring(SB.state.cycles) .. "/" .. tostring(SB.state.cycleAttempts) .. "/" .. tostring(SB.state.cycleCapped) .. "/" .. tostring(SB.state.reshiftAt)
)
SB.state.reshiftAt = CtxS.Util.now() - 1
SB.update()
check(
	"a capped cycle does not transform again",
	SB.state.cycles == 1 and SB.state.cycleAttempts == 1,
	tostring(SB.state.cycles) .. "/" .. tostring(SB.state.cycleAttempts)
)
sCharacter:SetAttribute("TitanForm", true)
SB.update()
sCharacter:SetAttribute("TitanForm", nil)
SB.update()
check(
	"a new cycle re-arms the attempts after the cap",
	SB.state.reshiftAt ~= nil and SB.state.cycleAttempts == 0 and SB.state.cycleCapped == false,
	tostring(SB.state.reshiftAt) .. "/" .. tostring(SB.state.cycleAttempts) .. "/" .. tostring(SB.state.cycleCapped)
)

-- Mastery pass delay.
resetShifter()
local SC = loadModule("../../src/Features/Shifter")(CtxS)
S.MasteryFarm = true
S.ShifterMasteryDelay = 10
SC.state.lastMasteryAt = CtxS.Util.now() - 5
SC.update()
check("the mastery pass waits for the configured delay", SC.state.masteryRetries == nil or SC.state.masteryRetries == 0, tostring(SC.state.masteryRetries))
SC.state.lastMasteryAt = CtxS.Util.now() - 11
SC.update()
check("the mastery pass clicks retry after the configured delay", (SC.state.masteryRetries or 0) == 1, tostring(SC.state.masteryRetries))

-- Eject reason on broken blades and on the health threshold.
resetShifter()
shifterLogs = {}
sCharacter:SetAttribute("TitanForm", true)
sHumanoid.Health = 100
S.ShifterAutoEject = true
S.ShifterEjectAt = 10
S.ShifterEjectHp = 0
local realBladeState = CtxS.Core.bladeState
CtxS.Core.bladeState = function()
	return true, 0, nil
end
local SD = loadModule("../../src/Features/Shifter")(CtxS)
local ejected = SD.eject()
check("a blade break ejects above the health threshold", ejected == true and SD.state.lastEjectAt > 0, tostring(ejected))
check("a blade break eject is logged as blades broken", shifterLogHas("blades broken") and not shifterLogHas("gauge limit"), table.concat(shifterLogs, " | "))
check("a blade break eject is not counted as a health eject", (SD.state.ejectsByHp or 0) == 0, tostring(SD.state.ejectsByHp))
CtxS.Core.bladeState = realBladeState
shifterLogs = {}
sHumanoid.Health = 80
S.ShifterEjectAt = 10
S.ShifterEjectHp = 90
local SE = loadModule("../../src/Features/Shifter")(CtxS)
local okEject, ejectResult = pcall(SE.eject)
check("a health threshold eject still works", okEject and ejectResult == true and SE.state.ejectsByHp == 1, tostring(ejectResult) .. "/" .. tostring(SE.state.ejectsByHp))
check("a health threshold eject is logged as health limit", shifterLogHas("health limit"), table.concat(shifterLogs, " | "))
shifterLogs = {}
sHumanoid.Health = 30
S.ShifterEjectAt = 25
S.ShifterEjectHp = 40
local SF = loadModule("../../src/Features/Shifter")(CtxS)
local okEjectBoth, ejectBoth = pcall(SF.eject)
check("when both eject thresholds fire the health reason and counter agree",
	okEjectBoth and ejectBoth == true and SF.state.ejectsByHp == 1 and shifterLogHas("health limit"),
	tostring(ejectBoth) .. "/" .. tostring(SF.state.ejectsByHp) .. " " .. table.concat(shifterLogs, " | "))
CtxS.Util.log = realShifterLog

print(("cycle4 raids checks: %d run, %d failed"):format(checks, failures))
if failures > 0 then
	error("cycle4 raids checks failed", 0)
end
