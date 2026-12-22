-- Temporary self-check for RaidSolver (Agent 2). Not part of dist.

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
Ctx.Config = loadModule("../../src/Config")(Ctx)
Ctx.Remotes = loadModule("../../src/Remotes")(Ctx)
Ctx.GameUI = loadModule("../../src/GameUI")(Ctx)
Ctx.Targets = loadModule("../../src/Targets")(Ctx)
Ctx.Safety = loadModule("../../src/Safety")(Ctx)

-- The mock Vector3 has no arithmetic operators, so Targets.getTitans cannot
-- compute distances here. The list is rebuilt from the real Targets.scan and
-- the real nape/immunity helpers; everything else stays the real module.
local targetsModule = Ctx.Targets
Ctx.Targets.getTitans = function()
	local list = {}
	for _, model in ipairs(targetsModule.scan()) do
		local humanoid = model:FindFirstChildOfClass("Humanoid")
		-- The mock has no IsDescendantOf, so findNape cannot use its cache here.
		local hitboxes = model:FindFirstChild("Hitboxes")
		local hit = hitboxes and hitboxes:FindFirstChild("Hit")
		local nape = hit and hit:FindFirstChild("Nape")
		if humanoid and nape then
			local lowerName = string.lower(model.Name)
			local isBoss = string.find(lowerName, "boss", 1, true) ~= nil
				or string.find(lowerName, "colossal", 1, true) ~= nil
				or string.find(lowerName, "armored", 1, true) ~= nil
				or model:GetAttribute("Boss") == true
			table.insert(list, {
				model = model,
				name = model.Name,
				humanoid = humanoid,
				nape = nape,
				dist = 10,
				hp = humanoid.Health,
				isBoss = isBoss,
				isCrawler = false,
				isAbnormal = false,
				isArmored = string.find(lowerName, "armored", 1, true) ~= nil or model:GetAttribute("Armored") == true,
				isImmune = targetsModule.isImmune(model),
				isProtectingBoats = targetsModule.isProtectingBoats(model),
			})
		end
	end
	return list
end
Ctx.Combat = { slash = function() return false end, slashCount = 0 }
Ctx.Reload = { isBroken = function() return false end, perform = function() return false end }
Ctx.Diagnostics = { error = function() end }
Ctx.Stealth = { shouldPause = function() return false end }

local RaidSolver = loadModule("../../src/Features/RaidSolver")(Ctx)
Ctx.RaidSolver = RaidSolver

check("module exposes update", type(RaidSolver.update) == "function")
check("module exposes detectMode", type(RaidSolver.detectMode) == "function")
check("module exposes analyze", type(RaidSolver.analyze) == "function")

-- Default settings: update returns quietly.
local ok, err = pcall(RaidSolver.update, 0.016)
check("update is safe with default config", ok, err)

-- Mode detection in an empty world is Lobby.
check("detectMode in empty world", RaidSolver.detectMode(true) == "Lobby", RaidSolver.detectMode(true))

-- analyze returns a complete snapshot.
local snapshot = RaidSolver.analyze(true)
check("analyze returns a table", type(snapshot) == "table")
check("snapshot has mode", snapshot.mode == "Lobby", snapshot.mode)
check("snapshot has hazards list", type(snapshot.hazards) == "table")
check("snapshot has bosses list", type(snapshot.bosses) == "table")

-- pickTarget preferences.
local function fakeEntry(name, dist, opts)
	opts = opts or {}
	return {
		name = name,
		model = opts.model or { Name = name, Parent = true },
		dist = dist,
		nape = opts.nape or { Name = "Nape" },
		isBoss = opts.boss or false,
		isArmored = opts.armored or false,
		isProtectingBoats = opts.protecting or false,
		isImmune = opts.immune or false,
		humanoid = { Health = 100 },
	}
end
local settings = Ctx.Config.Get()
settings.RaidMinionClear = true
settings.RaidMinionThreshold = 2
settings.RaidMinionRadius = 120
settings.RaidWeakPointFirst = true

local minionA = fakeEntry("MinionA", 20)
local minionB = fakeEntry("MinionB", 40)
local bossE = fakeEntry("Boss", 60, { boss = true })
local picked, role = RaidSolver.pickTarget({ bossE, minionB, minionA }, settings)
check("pickTarget prefers minions in a wave", picked == minionA and role == "minion", tostring(role))

settings.RaidMinionClear = false
picked, role = RaidSolver.pickTarget({ bossE, minionB, minionA }, settings)
check("pickTarget returns boss when minions are off", picked == bossE and role == "boss", tostring(role))

local protectedBoss = fakeEntry("Armored", 10, { boss = true, armored = true, protecting = true })
picked, role = RaidSolver.pickTarget({ protectedBoss, minionB, minionA }, settings)
check("pickTarget skips the armored titan protecting boats", picked ~= protectedBoss)

-- Weak points discovery.
local model = Instance.new("Model")
local hitboxes = Instance.new("Folder")
hitboxes.Name = "Hitboxes"
local hit = Instance.new("Folder")
hit.Name = "Hit"
local nape = Instance.new("BasePart")
nape.Name = "Nape"
nape.Position = Vector3.new(0, 0, 0)
hit:AddChild(nape)
hitboxes:AddChild(hit)
model:AddChild(hitboxes)
local core = Instance.new("BasePart")
core.Name = "Core"
hitboxes:AddChild(core)
local leg = Instance.new("BasePart")
leg.Name = "Leg_L"
model:AddChild(leg)
local random = Instance.new("BasePart")
random.Name = "Scoreboard"
model:AddChild(random)
local weak = RaidSolver.findWeakPoints(model)
local foundCore, foundLeg, foundRandom = false, false, false
for _, part in ipairs(weak) do
	if part == core then foundCore = true end
	if part == leg then foundLeg = true end
	if part == random then foundRandom = true end
end
check("findWeakPoints finds Core", foundCore)
check("findWeakPoints finds Leg_L", foundLeg)
check("findWeakPoints ignores unrelated names", not foundRandom)

-- Hazard evacuation with a danger zone near the player.
local playerCharacter = mock.services.Players.LocalPlayer.Character
local playerHumanoid = Instance.new("Humanoid")
playerHumanoid.Health = 100
playerHumanoid.Parent = playerCharacter
local root = playerCharacter:FindFirstChild("HumanoidRootPart")
root.Position = Vector3.new(0, 5, 0)
local zone = Instance.new("BasePart")
zone.Name = "DangerZone"
zone.Position = Vector3.new(0, 0, 5)
zone.Size = Vector3.new(4, 4, 4)
zone.Parent = mock.Workspace
local titansFolder = Instance.new("Folder")
titansFolder.Name = "Titans"
titansFolder.Parent = mock.Workspace

settings.RaidSolver = true
settings.AutoFarm = true
settings.RaidEvac = true
settings.RaidEvacSpeed = 220
settings.RaidDodge = true
settings.RaidDodgeSpeed = 180
Ctx.state.pausedByStealth = false
Ctx.state.panic = false
RaidSolver.state.lastScanAt = -1e9

local okUpd, errUpd = pcall(RaidSolver.update, 0.016)
check("update runs with RaidSolver enabled", okUpd, errUpd)
check("danger zone triggers Evade", RaidSolver.state.phase == "Evade", RaidSolver.state.phase)
local velocity = root.AssemblyLinearVelocity
check("evac velocity is set", velocity ~= nil and velocity.Z ~= 0, velocity and (tostring(velocity.X) .. "," .. tostring(velocity.Z)))

-- Remove the zone, add an incoming boulder.
zone.Parent = nil
root.AssemblyLinearVelocity = nil
local boulder = Instance.new("BasePart")
boulder.Name = "Boulder"
boulder.Position = Vector3.new(0, 5, 12)
boulder.AssemblyLinearVelocity = Vector3.new(0, 0, -20)
boulder.Parent = mock.Workspace
RaidSolver.state.lastScanAt = -1e9
okUpd, errUpd = pcall(RaidSolver.update, 0.016)
check("update runs with boulder", okUpd, errUpd)
check("incoming boulder triggers Dodge", RaidSolver.state.phase == "Dodge", RaidSolver.state.phase)
local dodgeVelocity = root.AssemblyLinearVelocity
check("dodge velocity is set sideways", dodgeVelocity ~= nil and math.abs(dodgeVelocity.X) > 1, dodgeVelocity and tostring(dodgeVelocity.X))
boulder.Parent = nil
root.AssemblyLinearVelocity = nil

-- Hardened boss: weak point registration instead of the nape.
local bossModel = Instance.new("Model")
bossModel.Name = "Colossal Titan"
bossModel:SetAttribute("Immune", true)
bossModel:SetAttribute("Boss", true)
local bHitboxes = Instance.new("Folder")
bHitboxes.Name = "Hitboxes"
local bHit = Instance.new("Folder")
bHit.Name = "Hit"
local bNape = Instance.new("BasePart")
bNape.Name = "Nape"
bNape.Position = Vector3.new(0, 5, 0)
bHit:AddChild(bNape)
bHitboxes:AddChild(bHit)
bossModel:AddChild(bHitboxes)
local bCore = Instance.new("BasePart")
bCore.Name = "Core"
bCore.Position = Vector3.new(0, 5, 5)
bHitboxes:AddChild(bCore)
local bHumanoid = Instance.new("Humanoid")
bHumanoid.Health = 1000
bossModel:AddChild(bHumanoid)
bossModel.Parent = titansFolder

local registered = 0
Ctx.Remotes.registerHitbox = function(part)
	registered = registered + 1
	return true
end
local slashed = 0
Ctx.Combat.slash = function()
	slashed = slashed + 1
	return true
end
settings.RaidMinionClear = false
Ctx.Targets.scan(true)
RaidSolver.state.lastScanAt = -1e9
RaidSolver.state.lastWeakPointHitAt = -1e9
RaidSolver.state.lastBossSlashAt = -1e9
local snapshotBoss = RaidSolver.analyze(true)
check("boss is detected", snapshotBoss.boss ~= nil, snapshotBoss.boss and snapshotBoss.boss.name)
check("boss is detected as hardened", snapshotBoss.hardened == true)
okUpd, errUpd = pcall(RaidSolver.update, 0.016)
check("update runs against hardened boss", okUpd, errUpd)
check("hardened boss gets weak point hitboxes", registered >= 1, registered)
check("hardened boss does not get nape slashes", slashed == 0, slashed)
check("phase is Engage against the boss", RaidSolver.state.phase == "Engage", RaidSolver.state.phase)

-- Non hardened boss gets slashed.
bossModel:SetAttribute("Immune", false)
Ctx.Targets.scan(true)
RaidSolver.state.lastScanAt = -1e9
RaidSolver.state.lastBossSlashAt = -1e9
okUpd, errUpd = pcall(RaidSolver.update, 0.016)
check("non hardened boss is slashed", okUpd and slashed >= 1, tostring(slashed))

-- Paused by stealth goes idle.
Ctx.state.pausedByStealth = true
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check("stealth pause stops the solver", RaidSolver.state.phase == "Idle" and Ctx.state.raidState == "Idle")
Ctx.state.pausedByStealth = false

-- Disabling RaidSolver goes idle.
settings.RaidSolver = false
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check("disabled solver is Idle", RaidSolver.state.phase == "Idle")

--------------------------------------------------------------------------------
-- Cycle 2: enrage guard, phase alerts, supply memory, evac hold
--------------------------------------------------------------------------------

local diagLines = {}
Ctx.Diagnostics.log = function(level, message)
	table.insert(diagLines, tostring(level) .. ": " .. tostring(message))
end
Ctx.Diagnostics.toast = function(title, message)
	table.insert(diagLines, "toast: " .. tostring(message))
end
local webhookAlerts = {}
Ctx.Webhook = {
	alert = function(kind, title, lines)
		table.insert(webhookAlerts, { kind = kind, title = title, lines = lines })
	end,
}

local bladesBroken = false
local reloadPerforms = 0
Ctx.Reload.isBroken = function()
	return bladesBroken
end
Ctx.Reload.perform = function()
	reloadPerforms = reloadPerforms + 1
	return true
end

-- Enrage guard.
settings.RaidSolver = true
settings.AutoFarm = true
settings.RaidMinionClear = false
settings.RaidEnrageGuard = true
settings.RaidEnrageHp = 30
settings.RaidEnrageDistance = 36
settings.RaidEvacSpeed = 220
settings.RaidEvacHold = 0
settings.RaidSupplyMemory = false
settings.RaidPhaseAlerts = false
bossModel:SetAttribute("Immune", false)
bHumanoid.MaxHealth = 100
bHumanoid.Health = 20
root.Position = Vector3.new(20, 5, 0)
root.AssemblyLinearVelocity = nil
Ctx.Targets.scan(true)
RaidSolver.state.lastScanAt = -1e9
RaidSolver.state.lastBossSlashAt = -1e9
RaidSolver.state.lastEnrageLogAt = -1e9
local beforeSlashes = slashed
local snapEnrage = RaidSolver.analyze(true)
check("boss HP percent is computed", snapEnrage.bossHpPercent ~= nil and snapEnrage.bossHpPercent <= 30, tostring(snapEnrage.bossHpPercent))
check("boss under the threshold is marked enraged", snapEnrage.enraged == true)
local okEnr, errEnr = pcall(RaidSolver.update, 0.016)
check("enrage update runs", okEnr, errEnr)
check("enrage guard enters the Enrage phase", RaidSolver.state.phase == "Enrage" and Ctx.state.raidState == "Enrage", tostring(RaidSolver.state.phase))
check("enrage guard shares the flag with the context", Ctx.state.raidEnraged == true)
check("enrage guard does not slash the boss", slashed == beforeSlashes, tostring(slashed - beforeSlashes))
local enrageVelocity = root.AssemblyLinearVelocity
check("enrage guard pushes the character away", enrageVelocity ~= nil and enrageVelocity.X > 1, enrageVelocity and tostring(enrageVelocity.X))
check("enrage retreat is counted once", RaidSolver.state.actions.enrageRetreats == 1, tostring(RaidSolver.state.actions.enrageRetreats))
check("enrage guard logs once", #diagLines >= 1, #diagLines)
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check("staying enraged does not count a second retreat", RaidSolver.state.actions.enrageRetreats == 1, tostring(RaidSolver.state.actions.enrageRetreats))

-- Guard off clears the flag.
settings.RaidEnrageGuard = false
bHumanoid.MaxHealth = 1000
bHumanoid.Health = 1000
root.Position = Vector3.new(0, 5, 0)
root.AssemblyLinearVelocity = nil
RaidSolver.analyze(true)
check("enrage flag clears when the guard is off", RaidSolver.state.enraged == false and Ctx.state.raidEnraged == false)

-- Phase alerts: only real transitions, rate limited per kind.
diagLines = {}
settings.RaidPhaseAlerts = true
settings.RaidPhaseAlertCooldown = 60
RaidSolver.state.lastAlertAt = {}
bossModel:SetAttribute("Immune", true)
Ctx.Targets.scan(true)
local snapHarden = RaidSolver.analyze(true)
check("hardened boss is seen as hardened", snapHarden.hardened == true)
check(
	"hardening transition sends one webhook alert",
	#webhookAlerts == 1 and webhookAlerts[1].kind == "RaidPhase" and webhookAlerts[1].title == "Boss hardened",
	webhookAlerts[1] and tostring(webhookAlerts[1].title) or "none"
)
check("phase alert is logged", #diagLines >= 1, #diagLines)
RaidSolver.analyze(true)
check("repeat analyze sends no duplicate alert", #webhookAlerts == 1, #webhookAlerts)
bossModel:SetAttribute("Immune", false)
Ctx.Targets.scan(true)
RaidSolver.analyze(true)
check("same kind alert inside the cooldown is suppressed", #webhookAlerts == 1, #webhookAlerts)
-- An enrage transition is a different kind and passes the cooldown.
settings.RaidEnrageGuard = true
bHumanoid.MaxHealth = 100
bHumanoid.Health = 15
RaidSolver.analyze(true)
check(
	"enrage transition sends its own alert",
	#webhookAlerts == 2 and webhookAlerts[2].title == "Boss enraged",
	webhookAlerts[2] and tostring(webhookAlerts[2].title) or "none"
)
settings.RaidPhaseAlerts = false
settings.RaidEnrageGuard = false
bHumanoid.MaxHealth = 1000
bHumanoid.Health = 1000
RaidSolver.analyze(true)

-- Supply memory and cooldown.
settings.RaidAutoSupply = true
settings.AutoReload = true
settings.RaidSupplyMemory = true
settings.RaidSupplyCooldown = 60
settings.RaidSupplyRange = 10
bladesBroken = true
reloadPerforms = 0
local station = Instance.new("BasePart")
station.Name = "Supply Station"
station.Position = Vector3.new(0, 5, 30)
station.Parent = mock.Workspace
local stations = RaidSolver.findSupplyStations(true)
check("supply stations are discovered", #stations >= 1 and stations[1].part == station, #stations)
local nearest, nearestDistance = RaidSolver.nearestSupply(root.Position)
check(
	"nearest supply station is found",
	nearest ~= nil and nearest.part == station and nearestDistance ~= nil and nearestDistance > 25,
	nearestDistance and tostring(nearestDistance) or "nil"
)
RaidSolver.state.lastSupplyAt = -1e9
RaidSolver.state.lastScanAt = -1e9
root.AssemblyLinearVelocity = nil
local okSup, errSup = pcall(RaidSolver.update, 0.016)
check("supply routing update runs", okSup, errSup)
check(
	"broken blades route to the station",
	RaidSolver.state.phase == "Supply" and RaidSolver.state.stage == "routing to supply",
	tostring(RaidSolver.state.stage)
)
check("reload is not performed from far away", reloadPerforms == 0, reloadPerforms)
local supplyVelocity = root.AssemblyLinearVelocity
check("supply route velocity points at the station", supplyVelocity ~= nil and supplyVelocity.Z > 1, supplyVelocity and tostring(supplyVelocity.Z))
check("supply route is counted once", RaidSolver.state.actions.supplyRoutes == 1, tostring(RaidSolver.state.actions.supplyRoutes))
check("supply station name is remembered", RaidSolver.state.supplyStation == "Supply Station", tostring(RaidSolver.state.supplyStation))
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check("route count does not grow while still routing", RaidSolver.state.actions.supplyRoutes == 1, tostring(RaidSolver.state.actions.supplyRoutes))

root.Position = Vector3.new(0, 5, 29)
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check("reaching the station performs the reload", reloadPerforms == 1 and RaidSolver.state.stage == "supplying", tostring(reloadPerforms))
check("supply action is counted", RaidSolver.state.actions.supplies == 1, tostring(RaidSolver.state.actions.supplies))
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check("supply cooldown blocks a quick second reload", reloadPerforms == 1, reloadPerforms)
RaidSolver.state.lastSupplyAt = -1e9
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check("supply cooldown expiry allows another reload", reloadPerforms == 2, reloadPerforms)

station.Parent = nil
local afterRemove = RaidSolver.findSupplyStations(true)
check("destroyed supply stations are dropped from the cache", #afterRemove == 0, #afterRemove)
check("nearestSupply returns nil without stations", RaidSolver.nearestSupply(root.Position) == nil)
bladesBroken = false
reloadPerforms = 0
settings.RaidSupplyMemory = false
settings.RaidSupplyCooldown = nil
settings.AutoReload = false

-- Evac hold keeps the escape direction after the zone is gone.
root.Position = Vector3.new(0, 5, 0)
root.AssemblyLinearVelocity = nil
local zone2 = Instance.new("BasePart")
zone2.Name = "DangerZone"
zone2.Position = Vector3.new(0, 5, 6)
zone2.Size = Vector3.new(4, 4, 4)
zone2.Parent = mock.Workspace
settings.RaidEvacHold = 0.5
settings.RaidEvac = true
RaidSolver.state.lastScanAt = -1e9
RaidSolver.state.lastEvacAt = -1e9
RaidSolver.update(0.016)
check(
	"zone triggers evade and remembers the direction",
	RaidSolver.state.phase == "Evade" and RaidSolver.state.lastEvacDirection ~= nil,
	tostring(RaidSolver.state.stage)
)
zone2.Parent = nil
root.AssemblyLinearVelocity = nil
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check(
	"evac hold continues the escape after the zone is gone",
	RaidSolver.state.phase == "Evade" and RaidSolver.state.stage == "evac hold",
	tostring(RaidSolver.state.stage)
)
local holdVelocity = root.AssemblyLinearVelocity
check("evac hold keeps the escape direction", holdVelocity ~= nil and holdVelocity.Z < -1, holdVelocity and tostring(holdVelocity.Z))
RaidSolver.state.lastEvacAt = -1e9
settings.RaidEvacHold = 0
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
check("evac hold expires and returns to combat", RaidSolver.state.stage ~= "evac hold" and RaidSolver.state.phase == "Engage", tostring(RaidSolver.state.stage) .. "/" .. tostring(RaidSolver.state.phase))

-- Scan interval and stale state cleanup.
settings.RaidScanInterval = 0.5
RaidSolver.state.lastScanAt = Ctx.Core.now()
RaidSolver.update(0.016)
check("scan interval throttles the solver", RaidSolver.state.stage == "throttled", tostring(RaidSolver.state.stage))
settings.RaidScanInterval = 0.2
RaidSolver.state.lastScanAt = -1e9
RaidSolver.update(0.016)
settings.RaidSolver = false
RaidSolver.update(0.016)
check(
	"disabling clears the boss snapshot and flags",
	RaidSolver.state.boss == nil and RaidSolver.state.analysis == nil and RaidSolver.state.enraged == false and Ctx.state.raidEnraged == false,
	tostring(RaidSolver.state.boss) .. "/" .. tostring(RaidSolver.state.analysis)
)

print(("agent2 checks: %d run, %d failed"):format(checks, failures))
if failures > 0 then
	error("agent2 checks failed", 0)
end
