-- Agent 1 temporary check runner for CombatPro.
local check = function(name, ok, detail)
	if ok then
		print("ok   " .. name)
	else
		print("FAIL " .. name .. " -> " .. tostring(detail))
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
do
	local V = mock.Vector3
	V.__add = function(a, b) return V.new(a.X + b.X, a.Y + b.Y, a.Z + b.Z) end
	V.__sub = function(a, b) return V.new(a.X - b.X, a.Y - b.Y, a.Z - b.Z) end
	V.__mul = function(a, b)
		if type(a) == "number" then return V.new(a * b.X, a * b.Y, a * b.Z) end
		if type(b) == "number" then return V.new(a.X * b, a.Y * b, a.Z * b) end
		return V.new(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
	end
	V.__unm = function(a) return V.new(-a.X, -a.Y, -a.Z) end
	V.__index = function(self, key)
		if key == "Magnitude" then return math.sqrt(self.X * self.X + self.Y * self.Y + self.Z * self.Z) end
		if key == "Unit" then
			local m = math.sqrt(self.X * self.X + self.Y * self.Y + self.Z * self.Z)
			if m == 0 then return V.new(0, 0, 0) end
			return V.new(self.X / m, self.Y / m, self.Z / m)
		end
		return rawget(self, key)
	end
end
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
Ctx.Stealth = { shouldPause = function() return false end }
Ctx.Diagnostics = { error = function(_, msg) print("diag error: " .. tostring(msg)) end }

local CombatPro = load("../../src/Features/CombatPro")(Ctx)
Ctx.CombatPro = CombatPro

check("module returns table", type(CombatPro) == "table")
check("modes list has 6", #CombatPro.modes == 6)
check("currentMode default", CombatPro.currentMode() == "Classic")

-- Build a fake titan model in Workspace.Titans.
local titansFolder = Instance.new("Folder", "Titans")
titansFolder.Parent = workspace
local model = Instance.new("Model", "Titan_1")
titansFolder:AddChild(model)
local root = Instance.new("HumanoidRootPart", "HumanoidRootPart")
root.Position = Vector3.new(0, 0, 0)
model:AddChild(root)
local hitboxes = Instance.new("Folder", "Hitboxes")
model:AddChild(hitboxes)
local hit = Instance.new("Folder", "Hit")
hitboxes:AddChild(hit)
local nape = Instance.new("BasePart", "Nape")
nape.Position = Vector3.new(0, 10, 0)
nape.CFrame = CFrame.new(0, 10, 0)
nape.IsDescendantOf = function() return true end
hit:AddChild(nape)
local hum = Instance.new("Humanoid", "Humanoid")
hum.Health = 100
hum.MaxHealth = 100
model:AddChild(hum)

-- Local character.
local player = mock.services.Players.LocalPlayer
local char = player.Character
local croot = char:FindFirstChild("HumanoidRootPart")
if not croot then
	croot = Instance.new("HumanoidRootPart", "HumanoidRootPart")
	char:AddChild(croot)
end
croot.Position = Vector3.new(30, 10, 0)
local chum = Instance.new("Humanoid", "Humanoid")
chum.Health = 100
char:AddChild(chum)

local list = Ctx.Targets.getTitans()
check("target discovered", #list == 1, tostring(#list))

local settings = Ctx.Config.Get()
local scoreNormal = CombatPro.score(list[1], settings)
check("score finite", scoreNormal == scoreNormal and scoreNormal > -1e18, tostring(scoreNormal))

-- Smart priority prefers boss over closer normal.
local function fakeEntry(name, opts)
	opts = opts or {}
	local m = Instance.new("Model", name)
	m.Parent = workspace
	local r = Instance.new("HumanoidRootPart", "HumanoidRootPart")
	r.Position = Vector3.new(0, 0, 0)
	m:AddChild(r)
	local n = Instance.new("BasePart", "Nape")
	n.Position = Vector3.new(0, 10, 0)
	m:AddChild(n)
	opts.model = m
	opts.nape = n
	opts.name = name
	return opts
end
local normalClose = fakeEntry("Normal", { hp = 100, dist = 10, isBoss = false })
local bossFar = fakeEntry("Boss", { hp = 100, dist = 400, isBoss = true })
local abnormal = fakeEntry("Abnormal", { hp = 100, dist = 100, isAbnormal = true })
local crawler = fakeEntry("Crawler", { hp = 100, dist = 50, isCrawler = true })
local lowHp = fakeEntry("LowHp", { hp = 20, dist = 300 })
local smartSettings = { TargetPriority = "Smart" }
local picked = CombatPro.selectTarget({ normalClose, abnormal, bossFar, crawler, lowHp }, smartSettings)
check("smart picks boss first", picked == bossFar, picked and picked.name)
local picked2 = CombatPro.selectTarget({ normalClose, abnormal, crawler, lowHp }, smartSettings)
check("smart picks abnormal second", picked2 == abnormal, picked2 and picked2.name)
local picked3 = CombatPro.selectTarget({ normalClose, crawler, lowHp }, smartSettings)
check("smart picks crawler third", picked3 == crawler, picked3 and picked3.name)
local picked4 = CombatPro.selectTarget({ normalClose, lowHp }, smartSettings)
check("smart picks lowest hp fourth", picked4 == lowHp, picked4 and picked4.name)

-- Immune target is never picked.
local immune = fakeEntry("ImmuneBoss", { hp = 100, dist = 5, isBoss = true, isImmune = true })
check("immune skipped", CombatPro.selectTarget({ immune, normalClose }, smartSettings) == normalClose)

-- Classic mode is a no-op for movement.
settings.AutoFarm = true
settings.CombatEngine = "Classic"
croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
CombatPro.update(0.016)
check("classic sets inactive", CombatPro.state.active == false)

-- Every advanced mode runs without error and writes a velocity.
for _, mode in ipairs({ "Nape Orbit", "Behind-Neck Lock", "Bezier Strike", "Hit and Run", "Aerial Dive" }) do
	settings.CombatEngine = mode
	settings.AutoFarm = true
	settings.AutoDodge = false
	settings.AutoCrit = false
	local ok, err = pcall(CombatPro.update, 0.05)
	local velocity = croot.AssemblyLinearVelocity
	local finite = velocity ~= nil and velocity.X == velocity.X and velocity.Y == velocity.Y and velocity.Z == velocity.Z
	local moving = finite and (math.abs(velocity.X) + math.abs(velocity.Y) + math.abs(velocity.Z) > 0)
	check(mode .. " runs", ok and finite and moving, tostring(err) .. " vel=" .. tostring(velocity and (velocity.X .. "," .. velocity.Y .. "," .. velocity.Z)) .. " action=" .. tostring(CombatPro.state.lastAction) .. " err=" .. tostring(err) .. " h=" .. tostring(CombatPro.state.targetName))
	check(mode .. " active + target", CombatPro.state.active == true and CombatPro.state.target ~= nil)
end

-- AutoDodge and AutoCrit are safe to run.
settings.CombatEngine = "Nape Orbit"
settings.AutoDodge = true
settings.AutoCrit = true
settings.FallProtection = true
settings.AntiRagdoll = true
local okDodge, errDodge = pcall(CombatPro.update, 0.05)
check("autododge + autocrit run", okDodge == true, errDodge)

-- Pause flags stop the engine.
Ctx.state.pausedByStealth = true
CombatPro.update(0.05)
check("stealth pause stops engine", CombatPro.state.active == false)
Ctx.state.pausedByStealth = nil

-- AutoFarm off stops the engine.
settings.AutoFarm = false
CombatPro.update(0.05)
check("autofarm off stops engine", CombatPro.state.active == false)

-- ---------------------------------------------------------------------------
-- Cycle 2 checks: combo rhythm, predictive lunge dodge, parry, hysteresis,
-- low health retreat, stale state reset and nil settings tolerance.
-- ---------------------------------------------------------------------------

local remotePosts = {}
local hitboxCalls = {}
Ctx.Remotes.post = function(category, action, ...)
	table.insert(remotePosts, { category = category, action = action, extra = ... })
	return true
end
Ctx.Remotes.fireSpears = function(position)
	table.insert(remotePosts, { category = "S_Equipment", action = "Spears", extra = position })
	return true
end
Ctx.Remotes.registerHitbox = function(part, damage, critical)
	table.insert(hitboxCalls, { part = part, damage = damage, critical = critical })
	return true
end

local function countPosts(category, action, extra)
	local total = 0
	for _, entry in ipairs(remotePosts) do
		if entry.category == category and entry.action == action and (extra == nil or entry.extra == extra) then
			total = total + 1
		end
	end
	return total
end

local tHit, dHit = CombatPro.predictIntercept(Vector3.new(0, 10, 0), Vector3.new(100, 0, 0), Vector3.new(30, 10, 0), Vector3.new(0, 0, 0), 0.6)
check("predictIntercept finds the closing time", tHit ~= nil and math.abs(tHit - 0.3) < 0.01, tostring(tHit))
check("predictIntercept finds the impact distance", dHit ~= nil and dHit < 0.01, tostring(dHit))
check(
	"predictIntercept ignores a target moving away",
	CombatPro.predictIntercept(Vector3.new(0, 10, 0), Vector3.new(-100, 0, 0), Vector3.new(30, 10, 0), Vector3.new(0, 0, 0), 0.6) == nil
)
check(
	"predictIntercept ignores a hit past the horizon",
	CombatPro.predictIntercept(Vector3.new(0, 10, 0), Vector3.new(10, 0, 0), Vector3.new(30, 10, 0), Vector3.new(0, 0, 0), 0.6) == nil
)

-- Target hysteresis
local nearEntry = fakeEntry("Near", { hp = 100, dist = 5 })
local farEntry = fakeEntry("Far", { hp = 100, dist = 20 })
local hySettings = { TargetPriority = "Closest", TargetHysteresis = 0 }
local noHold = CombatPro.selectTarget({ nearEntry, farEntry }, hySettings, farEntry)
check("hysteresis off switches to the closer target", noHold == nearEntry, noHold and noHold.name)
hySettings.TargetHysteresis = 60
local hold = CombatPro.selectTarget({ nearEntry, farEntry }, hySettings, farEntry)
check("hysteresis keeps the current target inside the margin", hold == farEntry, hold and hold.name)
local bossEntry = fakeEntry("Boss", { hp = 100, dist = 400, isBoss = true })
hySettings.TargetPriority = "Smart"
local bossPick = CombatPro.selectTarget({ nearEntry, farEntry, bossEntry }, hySettings, farEntry)
check("hysteresis never blocks a higher tier target", bossPick == bossEntry, bossPick and bossPick.name)

-- Baseline for the new features
settings.AutoFarm = true
settings.CombatEngine = "Nape Orbit"
settings.AutoDodge = false
settings.AutoCrit = false
settings.LungeDodge = false
settings.AutoParry = false
settings.CombatCombo = false
settings.LowHpRetreat = false
settings.FallProtection = false
nape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
chum.MaxHealth = 100
chum.Health = 100

-- Combo rhythm
settings.CombatCombo = true
settings.ComboLength = 3
settings.ComboInterval = 0.15
CombatPro.state.comboStep = 0
CombatPro.state.combos = 0
CombatPro.state.comboTarget = nil
CombatPro.state.lastComboAt = nil
remotePosts = {}
hitboxCalls = {}
CombatPro.update(0.05)
check(
	"combo step 1 sends a slash",
	CombatPro.state.comboStep == 1 and countPosts("Attacks", "Slash", true) >= 1,
	tostring(CombatPro.state.comboStep) .. " posts=" .. tostring(#remotePosts)
)
CombatPro.state.lastComboAt = nil
CombatPro.update(0.05)
check("combo step 2 sends a spear", CombatPro.state.comboStep == 2 and countPosts("S_Equipment", "Spears") >= 1, tostring(CombatPro.state.comboStep))
CombatPro.state.lastComboAt = nil
CombatPro.update(0.05)
check(
	"combo step 3 sends a power slash and crit hitbox",
	CombatPro.state.comboStep == 0 and CombatPro.state.combos == 1 and #hitboxCalls >= 1,
	tostring(CombatPro.state.combos) .. " hitboxes=" .. tostring(#hitboxCalls)
)
check("combo slashes are released", countPosts("Attacks", "Slash", false) >= 1)
CombatPro.state.lastComboAt = nil
CombatPro.update(0.05)
local stepAfterWrap = CombatPro.state.comboStep
CombatPro.update(0.05)
check(
	"combo interval blocks a second step in the same window",
	stepAfterWrap == 1 and CombatPro.state.comboStep == stepAfterWrap,
	tostring(stepAfterWrap) .. " -> " .. tostring(CombatPro.state.comboStep)
)
settings.CombatCombo = false
CombatPro.state.comboStep = 0
CombatPro.state.comboTarget = nil

-- Predictive lunge dodge and parry
settings.LungeDodge = true
settings.ThreatHorizon = 0.6
settings.DodgeRange = 28
settings.AutoParry = false
nape.AssemblyLinearVelocity = Vector3.new(100, 0, 0)
croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
CombatPro.state.dodging = false
local dodgesBefore = CombatPro.state.dodges
CombatPro.update(0.05)
check(
	"lunge dodge predicts an incoming lunge",
	CombatPro.state.threat ~= nil and CombatPro.state.threat > 0 and CombatPro.state.threat <= 0.6,
	tostring(CombatPro.state.threat)
)
check(
	"lunge dodge marks the engine as dodging",
	CombatPro.state.dodging == true and CombatPro.state.dodges > dodgesBefore,
	tostring(CombatPro.state.dodges)
)
local lungeVel = croot.AssemblyLinearVelocity
check("lunge dodge writes a finite velocity", lungeVel ~= nil and lungeVel.X == lungeVel.X and lungeVel.Z == lungeVel.Z, tostring(lungeVel))

settings.AutoParry = true
settings.ParryWindow = 0.4
nape.AssemblyLinearVelocity = Vector3.new(100, 0, 0)
croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
hitboxCalls = {}
local parriesBefore = CombatPro.state.parries
CombatPro.update(0.05)
check(
	"auto parry registers a crit hitbox inside the parry window",
	CombatPro.state.parries == parriesBefore + 1 and #hitboxCalls >= 1 and CombatPro.state.lastAction:find("+parry", 1, true) ~= nil,
	tostring(CombatPro.state.parries) .. " hitboxes=" .. tostring(#hitboxCalls) .. " action=" .. tostring(CombatPro.state.lastAction)
)
nape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
settings.LungeDodge = false
settings.AutoParry = false
CombatPro.update(0.05)
check("threat clears when nothing is incoming", CombatPro.state.threat == nil, tostring(CombatPro.state.threat))

-- Low health retreat
settings.AutoFarm = true
settings.CombatEngine = "Nape Orbit"
settings.LowHpRetreat = true
settings.RetreatHpPercent = 30
settings.RetreatRecoverPercent = 55
chum.Health = 20
chum.MaxHealth = 100
croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
local retreatsBefore = CombatPro.state.retreats
CombatPro.update(0.05)
local retreatVel = croot.AssemblyLinearVelocity
check(
	"low health retreat triggers under the threshold",
	CombatPro.state.retreating == true and CombatPro.state.retreats == retreatsBefore + 1,
	tostring(CombatPro.state.lastAction)
)
check(
	"low health retreat moves away from the titan",
	CombatPro.state.lastAction:find("retreat", 1, true) ~= nil and retreatVel ~= nil and retreatVel.X > 0,
	tostring(retreatVel and retreatVel.X)
)
chum.Health = 80
CombatPro.update(0.05)
check("retreat ends after health recovers", CombatPro.state.retreating == false, tostring(CombatPro.state.lastAction))
settings.LowHpRetreat = false

-- Stale state and settings tolerance
settings.AutoFarm = false
CombatPro.update(0.05)
check(
	"stopping the farm clears target, dodge, retreat and combo state",
	CombatPro.state.target == nil
		and CombatPro.state.dodging == false
		and CombatPro.state.retreating == false
		and CombatPro.state.comboStep == 0
		and CombatPro.state.threat == nil,
	tostring(CombatPro.state.targetName)
)
local status = CombatPro.status()
check("status snapshot exposes the new counters", type(status) == "table" and type(status.combos) == "number" and type(status.parries) == "number")

local okBad, errBad = pcall(CombatPro.selectTarget, { normalClose, farEntry }, "not a table")
check("selectTarget tolerates a bad settings value", okBad == true, errBad)

local originalGet = Ctx.Config.Get
Ctx.Config.Get = function()
	return {}
end
local okEmpty, errEmpty = pcall(CombatPro.update, 0.016)
check("empty settings table is tolerated", okEmpty == true, errEmpty)
Ctx.Config.Get = function()
	return nil
end
local okNil, errNil = pcall(CombatPro.update, 0.016)
check("nil settings table is tolerated", okNil == true, errNil)
Ctx.Config.Get = originalGet

print("done")
