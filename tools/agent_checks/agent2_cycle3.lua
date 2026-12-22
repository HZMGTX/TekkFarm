-- Agent 2 (Evolution Cycle 3) check runner for RaidSolver:
-- boss kind profiles, burst windows, telegraph dodge, aberrant chase,
-- smart evacuation, lead dodge, escort defense, wave tracker, stage
-- machine, mechanic timers, supply choice and hardening.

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

local mock = require("../../tools/robloxmock")()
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
getgenv = function()
	return {}
end
gethui = function()
	return mock.CoreGui
end
typeof = function(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end

local function loadModule(path)
	local factory = require(path)
	setfenv(factory, getfenv(0))
	return factory
end

local Ctx = { state = {} }
Ctx.Util = loadModule("../../src/Util")(Ctx)
Ctx.Core = loadModule("../../src/Core")(Ctx)
local vec = Ctx.Core.vec

local settings = {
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
	AutoReload = false,
	HitDistance = 300,
}
Ctx.Config = {
	Get = function()
		return settings
	end,
}

local inMission = true
local uiTexts = {}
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
		return inMission
	end,
}
Ctx.Stealth = {
	shouldPause = function()
		return false
	end,
}
local logs = {}
Ctx.Diagnostics = {
	log = function(level, message)
		table.insert(logs, tostring(level) .. ": " .. tostring(message))
	end,
	error = function(message)
		table.insert(logs, "error: " .. tostring(message))
	end,
	toast = function() end,
}
Ctx.Webhook = {
	alert = function() end,
}

local titans = {}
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
local registered = 0
Ctx.Remotes = {
	registerHitbox = function()
		registered = registered + 1
		return true
	end,
}
local slashes = 0
Ctx.Combat = {
	slash = function()
		slashes = slashes + 1
		return true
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

local playerCharacter = mock.services.Players.LocalPlayer.Character
local playerHumanoid = Instance.new("Humanoid")
playerHumanoid.Health = 100
playerHumanoid.Parent = playerCharacter
local root = playerCharacter:FindFirstChild("HumanoidRootPart")
root.Position = Vector3.new(0, 5, 0)

local function hasLog(fragment)
	for _, line in ipairs(logs) do
		if string.find(line, fragment, 1, true) then
			return true
		end
	end
	return false
end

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
	if opts.bossKind ~= nil then
		model:SetAttribute("BossKind", opts.bossKind)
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
	root.AssemblyLinearVelocity = nil
end

local function runUpdate()
	resetUpdate()
	local ok, err = pcall(RaidSolver.update, 0.016)
	return ok, err
end

local function disableSolver()
	settings.RaidSolver = false
	RaidSolver.state.lastScanAt = -1e9
	RaidSolver.update(0.016)
	settings.RaidSolver = true
end

--------------------------------------------------------------------------------
-- A. Baseline with only the old settings
--------------------------------------------------------------------------------

local okBase, errBase = pcall(RaidSolver.update, 0.016)
check("update is safe with the old settings only", okBase, errBase)
check("new stage machine stays off by default", RaidSolver.state.modeStage == "off", RaidSolver.state.modeStage)
local timersBase = RaidSolver.timers()
check("timers are zero while the timer feature is off", timersBase.engagedFor == 0 and timersBase.hardenedFor == 0 and timersBase.enragedFor == 0)
check("detectBossKind returns Unknown for nil", RaidSolver.detectBossKind(nil, nil) == "Unknown")
check("findEscortTarget returns nil in an empty world", RaidSolver.findEscortTarget(true) == nil)

--------------------------------------------------------------------------------
-- B. Boss kind detection and weak point ordering
--------------------------------------------------------------------------------

local kindModel = Instance.new("Model")
kindModel.Name = "Mystery Boss"
check("boss kind from a Colossal name", RaidSolver.detectBossKind({ name = "Colossal Titan", model = kindModel }) == "Colossal")
check("boss kind from an Armored name", RaidSolver.detectBossKind({ name = "Armored Titan", model = kindModel }) == "Armored")
check("boss kind from an Attack Titan name", RaidSolver.detectBossKind({ name = "Attack Titan", model = kindModel }) == "Attack Titan")
check("boss kind from an Aberrant name", RaidSolver.detectBossKind({ name = "Aberrant Titan", model = kindModel }) == "Aberrant")
kindModel:SetAttribute("BossKind", "Attack Titan")
check("boss kind from a model attribute", RaidSolver.detectBossKind({ name = "Boss", model = kindModel }) == "Attack Titan")
check("boss kind from interface text", RaidSolver.detectBossKind({ name = "Boss", model = Instance.new("Model") }, { "armored titan raid" }) == "Armored")
check("boss kind stays Unknown for plain text", RaidSolver.detectBossKind({ name = "Boss", model = Instance.new("Model") }, { "wave 2" }) == "Unknown")

local corePart = Instance.new("BasePart")
corePart.Name = "Core"
local limbPart = Instance.new("BasePart")
limbPart.Name = "Arm_L"
local genericPart = Instance.new("BasePart")
genericPart.Name = "Spine"
local coreFirst = RaidSolver.orderedWeakPoints({ limbPart, genericPart, corePart }, "Core First")
local limbsFirst = RaidSolver.orderedWeakPoints({ corePart, genericPart, limbPart }, "Limbs First")
local defaultOrder = RaidSolver.orderedWeakPoints({ limbPart, corePart }, "Default")
check("weak point order Core First puts the core ahead", coreFirst[1] == corePart and coreFirst[2] == limbPart and coreFirst[3] == genericPart)
check("weak point order Limbs First puts limbs ahead", limbsFirst[1] == limbPart and limbsFirst[2] == corePart and limbsFirst[3] == genericPart)
check("weak point order Default keeps discovery order", defaultOrder[1] == limbPart and defaultOrder[2] == corePart)

--------------------------------------------------------------------------------
-- C. Boss profiles: Colossal reach, burst window, Attack Titan, Aberrant
--------------------------------------------------------------------------------

root.Position = Vector3.new(0, 5, 0)
local farZone = Instance.new("BasePart")
farZone.Name = "DangerZone"
farZone.Position = Vector3.new(0, 5, 80)
farZone.Size = Vector3.new(4, 4, 4)
farZone.Parent = mock.Workspace
settings.RaidBossProfiles = false
RaidSolver.state.bossKind = "Colossal"
local hazardsOff = RaidSolver.findHazards()
local foundOff = false
for _, hazard in ipairs(hazardsOff) do
	if hazard.part == farZone then
		foundOff = true
	end
end
settings.RaidBossProfiles = true
settings.RaidColossalRadius = 1.3
local hazardsOn = RaidSolver.findHazards()
local foundOn = false
for _, hazard in ipairs(hazardsOn) do
	if hazard.part == farZone then
		foundOn = true
	end
end
check("Colossal profile widens the danger scan reach", foundOff == false and foundOn == true, tostring(foundOn))
farZone.Parent = nil
settings.RaidBossProfiles = false
RaidSolver.state.bossKind = "Unknown"

-- Burst window on a hardened boss.
setTitans()
settings.RaidBossProfiles = true
settings.RaidBurstWindow = 4
settings.RaidWeakPointFirst = true
settings.RaidMinionClear = false
settings.RaidEnrageGuard = false
local burstBoss = makeTitan({
	name = "Armored Titan",
	boss = true,
	immune = true,
	weakPoints = { "Core" },
	weakPosition = Vector3.new(0, 5, 30),
	napePosition = Vector3.new(0, 5, 30),
})
setTitans(burstBoss)
disableSolver()
RaidSolver.state.burstUntil = -1e9
RaidSolver.state.burstWindows = 0
RaidSolver.state.actions.weakPointHits = 0
RaidSolver.state.actions.burstSlashes = 0
RaidSolver.state.actions.bossSlashes = 0
registered = 0
slashes = 0
local okBurst1, errBurst1 = runUpdate()
check("hardened boss gets weak point hitboxes with profiles on", okBurst1 and registered >= 1, tostring(errBurst1 or registered))
check("weak point hit opens a burst window", RaidSolver.state.burstWindows == 1 and RaidSolver.state.burstUntil > Ctx.Core.now(), tostring(RaidSolver.state.burstWindows))
check("no slash during the weak point hit tick", slashes == 0 and RaidSolver.state.actions.burstSlashes == 0, tostring(slashes))
local okBurst2, errBurst2 = runUpdate()
check("burst window allows slashing the armored boss", okBurst2 and slashes >= 1 and RaidSolver.state.actions.burstSlashes >= 1, tostring(errBurst2 or slashes))
check("burst slash is counted as a boss slash", RaidSolver.state.actions.bossSlashes >= 1)
-- Profiles off: no burst window, weak points only.
settings.RaidBossProfiles = false
RaidSolver.state.burstUntil = -1e9
RaidSolver.state.burstWindows = 0
slashes = 0
local slashBeforeHardened = RaidSolver.state.actions.bossSlashes
local okBurstOff = runUpdate()
check(
	"profiles off keeps the hardened boss on weak points only",
	okBurstOff and slashes == 0 and RaidSolver.state.burstWindows == 0 and RaidSolver.state.actions.bossSlashes == slashBeforeHardened,
	tostring(slashes)
)
disableSolver()

-- Attack Titan grab / dash telegraph.
settings.RaidBossProfiles = true
settings.RaidMinionClear = false
local attackBoss = makeTitan({ name = "Attack Titan", boss = true, napePosition = Vector3.new(0, 5, 40) })
setTitans(attackBoss)
uiTexts = { { text = "Attack Titan Raid" }, { text = "Grab incoming" } }
inMission = true
RaidSolver.detectMode(true)
RaidSolver.state.actions.telegraphDodges = 0
root.Position = Vector3.new(0, 5, 0)
local snapGrab = RaidSolver.analyze(true)
check("Attack Titan kind is detected", snapGrab.bossKind == "Attack Titan", snapGrab.bossKind)
check("grab telegraph is detected", snapGrab.telegraph == "grab", tostring(snapGrab.telegraph))
local okGrab, errGrab = runUpdate()
local grabVelocity = root.AssemblyLinearVelocity
check("grab telegraph triggers a sidestep dodge", okGrab and RaidSolver.state.phase == "Dodge" and RaidSolver.state.stage == "telegraph grab", tostring(errGrab or RaidSolver.state.stage))
check("grab dodge speeds up by 1.4x", grabVelocity ~= nil and math.abs(math.abs(grabVelocity.X) - 252) < 0.5, grabVelocity and grabVelocity.X)
check("grab dodge is counted once", RaidSolver.state.actions.telegraphDodges == 1, RaidSolver.state.actions.telegraphDodges)
runUpdate()
check("staying in the telegraph does not double count", RaidSolver.state.actions.telegraphDodges == 1, RaidSolver.state.actions.telegraphDodges)
uiTexts = { { text = "Attack Titan Raid" }, { text = "Dash charge" } }
RaidSolver.detectMode(true)
local snapDash = RaidSolver.analyze(true)
check("dash telegraph is detected", snapDash.telegraph == "dash", tostring(snapDash.telegraph))
local okDash = runUpdate()
local dashVelocity = root.AssemblyLinearVelocity
check("dash telegraph dodge runs at 1.25x", okDash and RaidSolver.state.stage == "telegraph dash" and dashVelocity ~= nil and math.abs(math.abs(dashVelocity.X) - 225) < 0.5, dashVelocity and dashVelocity.X)
settings.RaidBossProfiles = false
uiTexts = { { text = "Attack Titan Raid" }, { text = "Grab incoming" } }
RaidSolver.detectMode(true)
local snapNoTelegraph = RaidSolver.analyze(true)
check("telegraph detection needs the boss profiles switch", snapNoTelegraph.telegraph == nil)
disableSolver()

-- Aberrant chase.
settings.RaidBossProfiles = true
settings.RaidAberrantRange = 25
settings.RaidMinionClear = false
local aberrantBoss = makeTitan({ name = "Aberrant Titan", boss = true, napePosition = Vector3.new(0, 5, 100) })
setTitans(aberrantBoss)
root.Position = Vector3.new(0, 5, 0)
RaidSolver.state.actions.aberrantChases = 0
local okAberrant, errAberrant = runUpdate()
local chaseVelocity = root.AssemblyLinearVelocity
check("Aberrant profile chases a distant boss", okAberrant and RaidSolver.state.phase == "Engage" and RaidSolver.state.stage == "aberrant chase", tostring(errAberrant or RaidSolver.state.stage))
check("aberrant chase moves toward the boss", chaseVelocity ~= nil and chaseVelocity.Z > 100, chaseVelocity and chaseVelocity.Z)
check("aberrant chase is counted once", RaidSolver.state.actions.aberrantChases == 1, RaidSolver.state.actions.aberrantChases)
runUpdate()
check("staying in the chase does not double count", RaidSolver.state.actions.aberrantChases == 1, RaidSolver.state.actions.aberrantChases)
disableSolver()

--------------------------------------------------------------------------------
-- D. Smart evacuation
--------------------------------------------------------------------------------

root.Position = Vector3.new(0, 5, 0)
local zoneA = { kind = "zone", position = Vector3.new(0, 5, -5), radius = 2, name = "ZoneA" }
local zoneB = { kind = "zone", position = Vector3.new(0, 5, 8), radius = 2, name = "ZoneB" }
local smartVelocity, smartDirection, smartClearance = RaidSolver.bestEvacDirection(root.Position, { zoneA, zoneB }, 220, settings)
check(
	"smart evac avoids the blocking second zone",
	smartDirection ~= nil and math.abs(smartDirection.X) > math.abs(smartDirection.Z) and smartClearance > 0,
	smartDirection and (tostring(smartDirection.X) .. "," .. tostring(smartDirection.Z) .. " c=" .. tostring(smartClearance))
)
check("smart evac returns a full speed velocity", smartVelocity ~= nil and math.abs(vec.magnitude(smartVelocity) - 220) < 0.5)
local singleVelocity, singleDirection = RaidSolver.bestEvacDirection(root.Position, { zoneA }, 220, settings)
check("smart evac with one zone runs straight away", singleDirection ~= nil and singleDirection.Z > 0.9 and singleVelocity ~= nil, singleDirection and singleDirection.Z)
local noneVelocity = RaidSolver.bestEvacDirection(root.Position, { { kind = "projectile", position = Vector3.new(0, 0, 0) } }, 220, settings)
check("smart evac without zones falls back to nil", noneVelocity == nil)

local worldZoneA = Instance.new("BasePart")
worldZoneA.Name = "DangerZone"
worldZoneA.Position = Vector3.new(0, 5, -5)
worldZoneA.Size = Vector3.new(4, 4, 4)
worldZoneA.Parent = mock.Workspace
local worldZoneB = Instance.new("BasePart")
worldZoneB.Name = "DangerZone"
worldZoneB.Position = Vector3.new(0, 5, 8)
worldZoneB.Size = Vector3.new(4, 4, 4)
worldZoneB.Parent = mock.Workspace
settings.RaidMinionClear = false
settings.RaidSmartEvac = true
RaidSolver.state.actions.smartEvades = 0
RaidSolver.state.lastScanAt = -1e9
RaidSolver.state.lastAnalysisAt = -1e9
local okSmartUpdate, errSmartUpdate = pcall(RaidSolver.update, 0.016)
local smartWorldVelocity = root.AssemblyLinearVelocity
check("smart evac runs inside the solver update", okSmartUpdate and RaidSolver.state.phase == "Evade", tostring(errSmartUpdate or RaidSolver.state.phase))
check(
	"smart evac velocity sidesteps both zones",
	smartWorldVelocity ~= nil and math.abs(smartWorldVelocity.X) > math.abs(smartWorldVelocity.Z),
	smartWorldVelocity and (tostring(smartWorldVelocity.X) .. "," .. tostring(smartWorldVelocity.Z))
)
check("smart evac is counted", RaidSolver.state.actions.smartEvades == 1 and RaidSolver.state.lastEvacClearance ~= nil, tostring(RaidSolver.state.actions.smartEvades))
worldZoneA.Parent = nil
worldZoneB.Parent = nil
settings.RaidSmartEvac = false
disableSolver()

--------------------------------------------------------------------------------
-- E. Lead dodge
--------------------------------------------------------------------------------

local leadRoot = Vector3.new(3, 5, 0)
local leadHazard = { kind = "projectile", position = Vector3.new(0, 5, 12), velocity = Vector3.new(0, 0, -20), name = "Boulder" }
local leadVelocity, leadDirection, leadInfo = RaidSolver.leadDodgeVector(leadRoot, Vector3.new(0, 0, 0), leadHazard, 180, 0.4)
check("lead dodge steps laterally away from the path", leadVelocity ~= nil and leadVelocity.X > 170 and math.abs(leadVelocity.Z) < 1, leadVelocity and (tostring(leadVelocity.X) .. "," .. tostring(leadVelocity.Z)))
check("lead dodge reports the clearance", leadInfo ~= nil and leadInfo.clearance > 0.5, leadInfo and leadInfo.clearance)
local awayHazard = { kind = "projectile", position = Vector3.new(0, 5, 12), velocity = Vector3.new(0, 0, 20), name = "Boulder" }
local _, _, awayInfo = RaidSolver.leadDodgeVector(Vector3.new(0, 5, 0), Vector3.new(0, 0, 0), awayHazard, 180, 0.4)
check("lead dodge clamps the closest approach time to the lead window", awayInfo ~= nil and math.abs(awayInfo.time - 0.4) < 0.001, awayInfo and awayInfo.time)
local _, _, movingInfo = RaidSolver.leadDodgeVector(Vector3.new(3, 5, 0), Vector3.new(6, 0, 0), leadHazard, 180, 0.4)
check("lead dodge accounts for player velocity", movingInfo ~= nil and movingInfo.time >= 0 and movingInfo.time <= 0.4, movingInfo and movingInfo.time)
check("lead dodge handles missing hazard fields", RaidSolver.leadDodgeVector(nil, nil, nil, 180, 0.4) == nil)

root.Position = Vector3.new(0, 5, 0)
root.AssemblyLinearVelocity = nil
local leadBoulder = Instance.new("BasePart")
leadBoulder.Name = "Boulder"
leadBoulder.Position = Vector3.new(0, 5, 12)
leadBoulder.AssemblyLinearVelocity = Vector3.new(0, 0, -20)
leadBoulder.Parent = mock.Workspace
settings.RaidLeadDodge = true
settings.RaidLeadTime = 0.4
settings.RaidBossProfiles = false
RaidSolver.state.actions.leadDodges = 0
RaidSolver.state.actions.dodges = 0
RaidSolver.state.lastDodge = nil
local okLeadUpdate, errLeadUpdate = runUpdate()
local leadWorldVelocity = root.AssemblyLinearVelocity
check("lead dodge runs inside the solver update", okLeadUpdate and RaidSolver.state.phase == "Dodge" and RaidSolver.state.stage == "lead dodging", tostring(errLeadUpdate or RaidSolver.state.stage))
check("lead dodge sets a sideways velocity", leadWorldVelocity ~= nil and math.abs(leadWorldVelocity.X) > 100, leadWorldVelocity and leadWorldVelocity.X)
check("lead dodge is counted and stored", RaidSolver.state.actions.leadDodges == 1 and RaidSolver.state.lastDodge ~= nil and RaidSolver.state.lastDodge.clearance > 0, tostring(RaidSolver.state.actions.leadDodges))
leadBoulder.Parent = nil
settings.RaidLeadDodge = false
disableSolver()

--------------------------------------------------------------------------------
-- F. Escort defense
--------------------------------------------------------------------------------

local boat = Instance.new("BasePart")
boat.Name = "Boat"
boat.Position = Vector3.new(0, 5, 30)
boat.Parent = mock.Workspace
local escortFound = RaidSolver.findEscortTarget(true)
check("escort objective is found by name", escortFound ~= nil and escortFound.part == boat and escortFound.name == "Boat")
root.Position = Vector3.new(0, 5, 0)
local threatTitan = makeTitan({ name = "Escort Threat", boss = false, napePosition = Vector3.new(0, 5, 50) })
setTitans(threatTitan)
settings.RaidEscortDefense = true
settings.RaidEscortRadius = 120
settings.RaidMinionClear = false
settings.RaidBossProfiles = false
RaidSolver.state.actions.escortIntercepts = 0
local okEscort, errEscort = runUpdate()
local escortVelocity = root.AssemblyLinearVelocity
check("escort defense moves to intercept the threat", okEscort and RaidSolver.state.phase == "Defend" and RaidSolver.state.stage == "escort intercept", tostring(errEscort or RaidSolver.state.stage))
check("escort defense stands between the boat and the titan", escortVelocity ~= nil and escortVelocity.Z > 100, escortVelocity and escortVelocity.Z)
check("escort target and threat are remembered", RaidSolver.state.escortTarget == "Boat" and RaidSolver.state.escortThreat == "Escort Threat" and RaidSolver.state.escortActive == true)
check("escort intercept is counted once", RaidSolver.state.actions.escortIntercepts == 1, RaidSolver.state.actions.escortIntercepts)
local threatFar = makeTitan({ name = "Far Threat", boss = false, napePosition = Vector3.new(0, 5, 300) })
setTitans(threatFar)
root.Position = Vector3.new(0, 5, 0)
local okEscortNone = runUpdate()
check("escort defense ignores threats outside the radius", okEscortNone and RaidSolver.state.phase ~= "Defend" and RaidSolver.state.escortActive == false, tostring(RaidSolver.state.phase))
settings.RaidEscortDefense = false
boat.Parent = nil
local escortAfterRemove = RaidSolver.findEscortTarget(false)
check("removed escort objective is dropped from the cache", escortAfterRemove == nil)
disableSolver()

--------------------------------------------------------------------------------
-- G. Wave tracker
--------------------------------------------------------------------------------

setTitans()
settings.RaidWaveTracker = true
settings.RaidStageMachine = false
settings.RaidBossProfiles = false
uiTexts = { { text = "Endless Survival" }, { text = "Wave 1" } }
RaidSolver.detectMode(true)
local snapWave1 = RaidSolver.analyze(true)
check("wave mode is detected", snapWave1.mode == "Wave", snapWave1.mode)
check("wave 1 is tracked", RaidSolver.state.wave == 1 and RaidSolver.state.bestWave == 1, tostring(RaidSolver.state.wave))
check("first wave does not count as a change", RaidSolver.state.actions.waveChanges == 0, RaidSolver.state.actions.waveChanges)
uiTexts = { { text = "Endless Survival" }, { text = "Wave 2" } }
RaidSolver.detectMode(true)
RaidSolver.analyze(true)
check("wave 2 is tracked", RaidSolver.state.wave == 2 and RaidSolver.state.bestWave == 2, tostring(RaidSolver.state.wave))
check("wave change is counted with history", RaidSolver.state.actions.waveChanges == 1 and #RaidSolver.state.waveHistory == 1 and RaidSolver.state.waveHistory[1].from == 1 and RaidSolver.state.waveHistory[1].to == 2)
check("wave change is logged", hasLog("wave 2 started"))
uiTexts = { { text = "Endless Survival" }, { text = "3/10 Waves" } }
RaidSolver.detectMode(true)
RaidSolver.analyze(true)
check("fraction wave text is parsed", RaidSolver.state.wave == 3 and RaidSolver.state.bestWave == 3, tostring(RaidSolver.state.wave))
check("wave changes keep growing", RaidSolver.state.actions.waveChanges == 2, RaidSolver.state.actions.waveChanges)
settings.RaidWaveTracker = false
uiTexts = {}
disableSolver()

--------------------------------------------------------------------------------
-- H. Stage machine per mode
--------------------------------------------------------------------------------

settings.RaidStageMachine = true
settings.RaidBossProfiles = false
settings.RaidMinionClear = true
settings.RaidMinionThreshold = 1
settings.RaidEnrageGuard = false
uiTexts = { { text = "Colossal Raid" } }
inMission = true
local stageBoss = makeTitan({ name = "Colossal Titan", boss = true, immune = false, napePosition = Vector3.new(0, 5, 30) })
setTitans(stageBoss)
root.Position = Vector3.new(0, 5, 0)
RaidSolver.detectMode(true)
logs = {}
RaidSolver.analyze(true)
local stage1, index1, label1 = RaidSolver.stage()
check("Raid mode starts at the exposed burst stage", RaidSolver.state.mode == "Raid" and stage1 == "burst" and index1 == 4 and label1 == "exposed", tostring(stage1) .. "/" .. tostring(index1) .. "/" .. tostring(label1))
local changesBefore = RaidSolver.state.actions.stageChanges
stageBoss.model:SetAttribute("Immune", true)
RaidSolver.analyze(true)
local stage2, index2 = RaidSolver.stage()
check("armored boss moves the stage to armor", stage2 == "armor" and index2 == 2, tostring(stage2))
check("stage transition is counted and logged", RaidSolver.state.actions.stageChanges == changesBefore + 1 and hasLog("stage burst -> armor"))
local history = RaidSolver.stageHistory()
check("stage history keeps the transition", #history >= 1 and history[#history].from == "burst" and history[#history].to == "armor" and history[#history].mode == "Raid")
stageBoss.model:SetAttribute("Immune", false)
local minion = makeTitan({ name = "Minion", boss = false, napePosition = Vector3.new(0, 5, 25) })
setTitans(stageBoss, minion)
RaidSolver.analyze(true)
local stage3, index3 = RaidSolver.stage()
check("minions move the stage to minions", stage3 == "minions" and index3 == 3, tostring(stage3))
setTitans(stageBoss)
settings.RaidEnrageGuard = true
stageBoss.humanoid.MaxHealth = 100
stageBoss.humanoid.Health = 10
settings.RaidEnrageHp = 30
RaidSolver.analyze(true)
local stage4, index4 = RaidSolver.stage()
check("enraged boss moves the stage to enrage", stage4 == "enrage" and index4 == 5, tostring(stage4))
check("enrage stage shares the enrage flag", Ctx.state.raidEnraged == true)
settings.RaidEnrageGuard = false
stageBoss.humanoid.MaxHealth = 1000
stageBoss.humanoid.Health = 1000
setTitans()
RaidSolver.analyze(true)
local stage5, index5 = RaidSolver.stage()
check("no boss or minions ends at the clear stage", stage5 == "clear" and index5 == 6, tostring(stage5))
check("stage history is capped at twenty entries", #RaidSolver.stageHistory() <= 20)
-- Story mode uses its own stage list.
uiTexts = { { text = "Story Mission" } }
RaidSolver.detectMode(true)
RaidSolver.analyze(true)
local storyStage, storyIndex = RaidSolver.stage()
check("Story mode tracks its own explore stage", storyStage == "explore" and storyIndex == 1, tostring(storyStage))
settings.RaidStageMachine = false
RaidSolver.analyze(true)
check("turning the stage machine off resets the stage", RaidSolver.state.modeStage == "off" and RaidSolver.state.modeStageIndex == 0)
uiTexts = {}
disableSolver()

--------------------------------------------------------------------------------
-- I. Mechanic timers
--------------------------------------------------------------------------------

settings.RaidMechanicTimers = true
settings.RaidHardenedWarn = 12
settings.RaidMinionClear = false
settings.RaidEnrageGuard = false
settings.RaidBurstWindow = 4
settings.RaidBossProfiles = false
local timerBoss = makeTitan({ name = "Colossal Titan", boss = true, immune = true, napePosition = Vector3.new(0, 5, 30) })
setTitans(timerBoss)
RaidSolver.state.timerAlerts = 0
RaidSolver.analyze(true)
local timers1 = RaidSolver.timers()
check("timers start tracking an engaged boss", timers1.engagedFor >= 0 and timers1.hardenedFor >= 0 and timers1.hardenedWarned == false)
RaidSolver.state.timers.hardenedAt = Ctx.Core.now() - 100
RaidSolver.state.timers.hardenedWarned = false
logs = {}
RaidSolver.analyze(true)
local timers2 = RaidSolver.timers()
check("long hardened phase triggers one warning", timers2.hardenedWarned == true and RaidSolver.state.timerAlerts == 1 and hasLog("armor still hardened"), tostring(RaidSolver.state.timerAlerts))
RaidSolver.analyze(true)
check("hardened warning is not repeated for the same phase", RaidSolver.state.timerAlerts == 1, tostring(RaidSolver.state.timerAlerts))
timerBoss.model:SetAttribute("Immune", false)
RaidSolver.analyze(true)
local timers3 = RaidSolver.timers()
check("hardened duration is recorded when the armor breaks", timers3.hardenedFor == 0 and timers3.lastHardenedDuration ~= nil and timers3.lastHardenedDuration >= 99, timers3.lastHardenedDuration)
settings.RaidEnrageGuard = true
timerBoss.humanoid.MaxHealth = 100
timerBoss.humanoid.Health = 10
RaidSolver.analyze(true)
local timers4 = RaidSolver.timers()
check("enraged duration is tracked", timers4.enragedFor >= 0, timers4.enragedFor)
settings.RaidEnrageGuard = false
timerBoss.humanoid.MaxHealth = 1000
timerBoss.humanoid.Health = 1000
RaidSolver.analyze(true)
local timers5 = RaidSolver.timers()
check("enrage duration is recorded when the enrage ends", timers5.enragedFor == 0 and timers5.lastEnrageDuration ~= nil, timers5.lastEnrageDuration)
settings.RaidMechanicTimers = false
RaidSolver.analyze(true)
local timersOff = RaidSolver.timers()
check("timers stop when the feature is switched off", timersOff.engagedFor == 0 and timersOff.hardenedFor == 0)
setTitans()
disableSolver()

--------------------------------------------------------------------------------
-- J. Supply choice: nearest or safest from the boss
--------------------------------------------------------------------------------

local nearStation = Instance.new("BasePart")
nearStation.Name = "Supply Station"
nearStation.Position = Vector3.new(0, 5, 10)
nearStation.Parent = mock.Workspace
local farStation = Instance.new("BasePart")
farStation.Name = "Supply Station"
farStation.Position = Vector3.new(0, 5, 60)
farStation.Parent = mock.Workspace
RaidSolver.findSupplyStations(true)
root.Position = Vector3.new(0, 5, 0)
local bossPos = Vector3.new(0, 5, 12)
local nearestPick = RaidSolver.nearestSupply(root.Position, "Nearest", bossPos)
local safestPick = RaidSolver.nearestSupply(root.Position, "Safest", bossPos)
check("supply choice Nearest picks the closest station", nearestPick ~= nil and nearestPick.part == nearStation)
check("supply choice Safest keeps away from the boss", safestPick ~= nil and safestPick.part == farStation, safestPick and safestPick.name)
local fallbackPick = RaidSolver.nearestSupply(root.Position, "Safest", nil)
check("Safest without a boss position falls back to nearest", fallbackPick ~= nil and fallbackPick.part == nearStation)
nearStation.Parent = nil
farStation.Parent = nil
local afterStations = RaidSolver.findSupplyStations(true)
check("removed supply stations are dropped from the cache", #afterStations == 0, #afterStations)

--------------------------------------------------------------------------------
-- K. Hardening: nil config, missing character, full disable cleanup
--------------------------------------------------------------------------------

local savedGet = Ctx.Config.Get
Ctx.Config.Get = function()
	return nil
end
local okNilHazards, errNilHazards = pcall(RaidSolver.findHazards)
local okNilAnalyze, errNilAnalyze = pcall(RaidSolver.analyze, true)
local okNilUpdate, errNilUpdate = pcall(RaidSolver.update, 0.016)
Ctx.Config.Get = savedGet
check("nil config never throws in findHazards", okNilHazards, errNilHazards)
check("nil config never throws in analyze", okNilAnalyze, errNilAnalyze)
check("nil config never throws in update", okNilUpdate, errNilUpdate)

settings.RaidSolver = true
settings.AutoFarm = true
setTitans(makeTitan({ name = "Aberrant Titan", boss = true, napePosition = Vector3.new(0, 5, 40) }))
uiTexts = { { text = "Aberrant Raid" } }
settings.RaidStageMachine = true
settings.RaidWaveTracker = true
settings.RaidBossProfiles = true
RaidSolver.detectMode(true)
RaidSolver.analyze(true)
check("state is populated before the disable test", RaidSolver.state.boss ~= nil and RaidSolver.state.modeStage ~= "off")
local savedCharacter = mock.services.Players.LocalPlayer.Character
mock.services.Players.LocalPlayer.Character = nil
RaidSolver.state.lastScanAt = -1e9
local okNoChar = pcall(RaidSolver.update, 0.016)
mock.services.Players.LocalPlayer.Character = savedCharacter
check("missing character goes idle safely", okNoChar and RaidSolver.state.phase == "Idle" and Ctx.state.raidState == "Idle", tostring(RaidSolver.state.phase))
disableSolver()
check(
	"disable clears boss, stage, wave, timers and caches",
	RaidSolver.state.boss == nil and RaidSolver.state.analysis == nil and RaidSolver.state.modeStage == "off"
		and RaidSolver.state.wave == nil and #RaidSolver.state.stageHistory == 0
		and RaidSolver.state.burstUntil == -1e9 and RaidSolver.state.telegraph == nil
		and RaidSolver.state.escortActive == false and RaidSolver.state.lastSupplyAt == -1e9
		and RaidSolver.state.modeStage == "off" and Ctx.state.raidEnraged == false
)
local timersEnd = RaidSolver.timers()
check("disable zeroes the running timers", timersEnd.engagedFor == 0 and timersEnd.hardenedFor == 0 and timersEnd.enragedFor == 0)
check("disable clears the supply and escort caches", #RaidSolver.findSupplyStations(true) == 0 and RaidSolver.findEscortTarget(true) == nil)

print(("agent2 cycle3 checks: %d run, %d failed"):format(checks, failures))
if failures > 0 then
	error("agent2 cycle3 checks failed", 0)
end
