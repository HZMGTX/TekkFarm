-- Agent 1 (Evolution Cycle 3) check runner for CombatPro:
-- gas guard, infinite stamina + dash helper, counter attack, acceleration
-- aware prediction, orbit direction control, finish target commit and
-- lifecycle hardening.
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
Ctx.Diagnostics = { error = function(_, msg)
	print("diag error: " .. tostring(msg))
end }

-- Remote stubs that record what CombatPro sends.
local refillCalls = 0
local hitboxCalls = {}
Ctx.Remotes.refill = function()
	refillCalls = refillCalls + 1
	return true
end
Ctx.Remotes.registerHitbox = function(part, damage, critical)
	table.insert(hitboxCalls, { part = part, damage = damage, critical = critical })
	return true
end
Ctx.Remotes.post = function(category, action, ...)
	return true
end
Ctx.Remotes.fireSpears = function(position)
	return true
end

local function newCombat()
	return load("../../src/Features/CombatPro")(Ctx)
end

local CombatPro = newCombat()
Ctx.CombatPro = CombatPro

check("module exposes predictNape", type(CombatPro.predictNape) == "function")
check("module keeps its existing exports", type(CombatPro.update) == "function" and type(CombatPro.selectTarget) == "function" and type(CombatPro.status) == "function")

-- Titan and local character fixtures.
local titansFolder = Instance.new("Folder", "Titans")
titansFolder.Parent = workspace
local model = Instance.new("Model", "Titan_1")
titansFolder:AddChild(model)
local trRoot = Instance.new("HumanoidRootPart", "HumanoidRootPart")
trRoot.Position = Vector3.new(0, 0, 0)
trRoot.CFrame = CFrame.new(0, 0, 0)
model:AddChild(trRoot)
local hitboxes = Instance.new("Folder", "Hitboxes")
model:AddChild(hitboxes)
local hit = Instance.new("Folder", "Hit")
hitboxes:AddChild(hit)
local nape = Instance.new("BasePart", "Nape")
nape.Position = Vector3.new(0, 10, 0)
nape.CFrame = CFrame.new(0, 10, 0)
nape.IsDescendantOf = function()
	return true
end
hit:AddChild(nape)
local hum = Instance.new("Humanoid", "Humanoid")
hum.Health = 100
hum.MaxHealth = 100
model:AddChild(hum)

local player = mock.services.Players.LocalPlayer
local character = player.Character
local croot = character:FindFirstChild("HumanoidRootPart")
if not croot then
	croot = Instance.new("HumanoidRootPart", "HumanoidRootPart")
	character:AddChild(croot)
end
croot.Position = Vector3.new(30, 10, 0)
croot.CFrame = CFrame.new(30, 10, 0)
local chum = Instance.new("Humanoid", "Humanoid")
chum.Health = 100
chum.MaxHealth = 100
character:AddChild(chum)

local settings = Ctx.Config.Get()
-- Defaults for the new keys (the lead adds them to Config.lua).
settings.GasGuard = false
settings.GasRefillPercent = 20
settings.InfiniteStamina = false
settings.DashAssist = false
settings.DashBoost = 200
settings.CounterAttack = false
settings.CounterWindow = 0.45
settings.CounterDamage = 600
settings.PredictionAccel = false
settings.PredictionMaxLead = 0.3
settings.OrbitDirection = "Auto"
settings.OrbitFlipInterval = 0
settings.FinishTargetHp = 0

local function baseSettings()
	settings.AutoFarm = true
	settings.CombatEngine = "Nape Orbit"
	settings.TargetPriority = "Closest"
	settings.AutoDodge = false
	settings.AutoCrit = false
	settings.LungeDodge = false
	settings.AutoParry = false
	settings.CombatCombo = false
	settings.LowHpRetreat = false
	settings.FallProtection = false
	settings.AntiRagdoll = false
	settings.AutoBladeSwap = false
	settings.PredictionEnabled = true
	settings.PredictionLead = 0.15
	settings.PredictionAccel = false
	settings.PredictionMaxLead = 0.3
	settings.GasGuard = false
	settings.InfiniteStamina = false
	settings.DashAssist = false
	settings.CounterAttack = false
	settings.OrbitDirection = "Auto"
	settings.OrbitFlipInterval = 0
	settings.FinishTargetHp = 0
	nape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
	croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
	chum.Health = 100
	chum.MaxHealth = 100
end

-- ---------------------------------------------------------------------------
-- Gas guard
-- ---------------------------------------------------------------------------
baseSettings()
character:SetAttribute("Gas", 10)
character:SetAttribute("MaxGas", 100)
settings.GasGuard = true
settings.GasRefillPercent = 20
local cGas = newCombat()
refillCalls = 0
cGas.update(0.05)
check(
	"gas guard refills when the gas is at or below the threshold",
	refillCalls == 1 and cGas.state.gasRefills == 1 and tostring(cGas.state.lastAction):find("+gas", 1, true) ~= nil,
	tostring(refillCalls) .. " / " .. tostring(cGas.state.gasRefills) .. " / " .. tostring(cGas.state.lastAction)
)
cGas.update(0.05)
check("gas guard respects its refill cooldown", refillCalls == 1 and cGas.state.gasRefills == 1, tostring(refillCalls))

-- Threshold test with a fresh instance and a healthy gauge.
character:SetAttribute("Gas", 80)
character:SetAttribute("MaxGas", 100)
settings.GasGuard = true
local cGasHigh = newCombat()
refillCalls = 0
cGasHigh.update(0.05)
check("gas guard stays quiet above the threshold", refillCalls == 0 and cGasHigh.state.gasRefills == 0, tostring(refillCalls))

-- GasPercent attribute, percent attributes win over the raw gas attribute.
character:SetAttribute("Gas", 80)
character:SetAttribute("GasPercent", 0.12)
local cGasPercent = newCombat()
refillCalls = 0
cGasPercent.update(0.05)
check(
	"gas guard reads the GasPercent attribute",
	refillCalls == 1 and cGasPercent.state.gasRefills == 1 and tostring(cGasPercent.state.lastAction):find("+gas", 1, true) ~= nil,
	tostring(refillCalls)
)

-- Bad attribute types are ignored without an error.
character:SetAttribute("GasPercent", "low")
character:SetAttribute("Gas", 80)
local cGasBad = newCombat()
refillCalls = 0
local okBadGas, errBadGas = pcall(cGasBad.update, 0.05)
check("gas guard tolerates broken attribute types", okBadGas == true and refillCalls == 0, errBadGas)

-- Gas guard is off by default behavior when the setting is false.
character:SetAttribute("GasPercent", nil)
character:SetAttribute("Gas", 5)
settings.GasGuard = false
local cGasOff = newCombat()
refillCalls = 0
cGasOff.update(0.05)
check("gas guard does nothing while disabled", refillCalls == 0 and cGasOff.state.gasRefills == 0, tostring(refillCalls))
character:SetAttribute("Gas", nil)
character:SetAttribute("MaxGas", nil)

-- ---------------------------------------------------------------------------
-- Infinite stamina helper
-- ---------------------------------------------------------------------------
baseSettings()
chum:SetAttribute("Stamina", 10)
chum:SetAttribute("MaxStamina", 100)
chum:SetAttribute("DashCooldown", 5)
character:SetAttribute("Stamina", 5)
settings.InfiniteStamina = true
local cStam = newCombat()
cStam.update(0.05)
check(
	"infinite stamina tops up the stamina attribute on the humanoid and character",
	chum:GetAttribute("Stamina") == 100 and character:GetAttribute("Stamina") == 100,
	tostring(chum:GetAttribute("Stamina")) .. " / " .. tostring(character:GetAttribute("Stamina"))
)
check("infinite stamina clears dash cooldown attributes", chum:GetAttribute("DashCooldown") == 0, tostring(chum:GetAttribute("DashCooldown")))
check("infinite stamina counts its refills", cStam.state.staminaRefills == 1, tostring(cStam.state.staminaRefills))
chum:SetAttribute("Stamina", 20)
cStam.update(0.05)
check("infinite stamina respects its rate limiter", chum:GetAttribute("Stamina") == 20 and cStam.state.staminaRefills == 1, tostring(chum:GetAttribute("Stamina")))
settings.InfiniteStamina = false
local cStamOff = newCombat()
cStamOff.update(0.05)
check("stamina helper does nothing while disabled", chum:GetAttribute("Stamina") == 20 and cStamOff.state.staminaRefills == 0)
chum:SetAttribute("Stamina", nil)
chum:SetAttribute("MaxStamina", nil)
chum:SetAttribute("DashCooldown", nil)
character:SetAttribute("Stamina", nil)

-- ---------------------------------------------------------------------------
-- Dash assist
-- ---------------------------------------------------------------------------
baseSettings()
settings.CombatEngine = "Nape Orbit"
settings.AutoDodge = true
settings.DodgeRange = 28
settings.DashAssist = true
settings.DashBoost = 200
nape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
croot.Position = Vector3.new(20, 10, 0)
local cDash = newCombat()
local dashBefore = cDash.state.dashes
cDash.update(0.05)
croot.Position = Vector3.new(30, 10, 0)
local dashVel = croot.AssemblyLinearVelocity
local dashSpeed = dashVel and math.sqrt(dashVel.X * dashVel.X + dashVel.Y * dashVel.Y + dashVel.Z * dashVel.Z) or 0
check(
	"dash assist adds a burst while dodging",
	cDash.state.dashes == dashBefore + 1 and tostring(cDash.state.lastAction):find("+dash", 1, true) ~= nil and dashSpeed > 0,
	tostring(cDash.state.dashes) .. " / " .. tostring(cDash.state.lastAction) .. " / " .. tostring(dashSpeed)
)
nape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
settings.AutoDodge = false
local cDashOff = newCombat()
cDashOff.update(0.05)
check("dash assist stays off when disabled", cDashOff.state.dashes == 0, tostring(cDashOff.state.dashes))
settings.DashAssist = false

-- ---------------------------------------------------------------------------
-- Counter attack after a parry
-- ---------------------------------------------------------------------------
baseSettings()
settings.LungeDodge = true
settings.ThreatHorizon = 0.6
settings.DodgeRange = 28
settings.AutoParry = true
settings.ParryWindow = 0.4
settings.CounterAttack = true
settings.CounterWindow = 1.0
settings.CounterDamage = 750
nape.AssemblyLinearVelocity = Vector3.new(100, 0, 0)
croot.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
local cCounter = newCombat()
hitboxCalls = {}
cCounter.update(0.05)
local parryHitbox = hitboxCalls[1]
local counterHitbox = hitboxCalls[2]
check(
	"a parry arms the counter attack window",
	cCounter.state.parries == 1 and cCounter.state.counters == 1 and #hitboxCalls == 2,
	tostring(cCounter.state.parries) .. " / " .. tostring(cCounter.state.counters) .. " / " .. tostring(#hitboxCalls)
)
check(
	"the counter attack sends its configured damage as a critical hitbox",
	parryHitbox ~= nil and parryHitbox.part == nape and counterHitbox ~= nil and counterHitbox.damage == 750 and counterHitbox.critical == 100 and counterHitbox.part == nape,
	tostring(counterHitbox and counterHitbox.damage)
)
check(
	"the counter attack marks the action and clears the armed window",
	tostring(cCounter.state.lastAction):find("+parry", 1, true) ~= nil and tostring(cCounter.state.lastAction):find("+counter", 1, true) ~= nil
		and cCounter.state.counterUntil == nil and cCounter.state.counterTarget == nil,
	tostring(cCounter.state.lastAction)
)
nape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
hitboxCalls = {}
cCounter.update(0.05)
check("a parry only fires one counter attack", cCounter.state.counters == 1 and #hitboxCalls == 0, tostring(cCounter.state.counters))

-- Expired counter window: no hitbox, state cleared.
cCounter.state.counterUntil = Ctx.Util.now() - 1
cCounter.state.counterTarget = model
cCounter.state.lastAction = "test"
hitboxCalls = {}
cCounter.update(0.05)
check(
	"an expired counter window is dropped",
	cCounter.state.counters == 1 and #hitboxCalls == 0 and cCounter.state.counterUntil == nil and cCounter.state.counterTarget == nil,
	tostring(cCounter.state.counterUntil)
)

-- Counter attack disabled: an armed window is cleared without a hit.
cCounter.state.counterUntil = Ctx.Util.now() + 10
cCounter.state.counterTarget = model
settings.CounterAttack = false
hitboxCalls = {}
cCounter.update(0.05)
check(
	"the counter attack stays off when disabled",
	cCounter.state.counters == 1 and #hitboxCalls == 0 and cCounter.state.counterUntil == nil,
	tostring(cCounter.state.counters)
)
settings.CounterAttack = true
settings.LungeDodge = false
settings.AutoParry = false

-- ---------------------------------------------------------------------------
-- Acceleration aware prediction
-- ---------------------------------------------------------------------------
baseSettings()
local pNape = Instance.new("BasePart", "NapePredict")
pNape.Position = Vector3.new(0, 10, 0)
pNape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
local pSettings = {
	PredictionEnabled = true,
	PredictionLead = 0.1,
	PredictionAccel = false,
	PredictionMaxLead = 0.3,
}
local pBase = CombatPro.predictNape(pNape, pSettings)
check("prediction without velocity returns the nape position", pBase ~= nil and math.abs(pBase.X) < 0.001 and math.abs(pBase.Y - 10) < 0.001, tostring(pBase and pBase.X))
local pAccelNape = Instance.new("BasePart", "NapeAccel")
pAccelNape.Position = Vector3.new(0, 10, 0)
pAccelNape.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
local pAccelSettings = {
	PredictionEnabled = true,
	PredictionLead = 0.1,
	PredictionAccel = true,
	PredictionMaxLead = 0.3,
}
local pAccelWarm = CombatPro.predictNape(pAccelNape, pAccelSettings)
pAccelNape.AssemblyLinearVelocity = Vector3.new(100, 0, 0)
pNape.AssemblyLinearVelocity = Vector3.new(100, 0, 0)
local constantPrediction = CombatPro.predictNape(pNape, pSettings)
check(
	"constant velocity prediction uses velocity times lead",
	pAccelWarm ~= nil and constantPrediction ~= nil and math.abs(constantPrediction.X - 10) < 0.01,
	tostring(constantPrediction and constantPrediction.X)
)
local accelPrediction = CombatPro.predictNape(pAccelNape, pAccelSettings)
check(
	"acceleration prediction adds the acceleration term",
	accelPrediction ~= nil and accelPrediction.X > 10.5 and accelPrediction.X <= 60,
	tostring(accelPrediction and accelPrediction.X)
)
pAccelNape.AssemblyLinearVelocity = Vector3.new(100000, 0, 0)
local clampedPrediction = CombatPro.predictNape(pAccelNape, pAccelSettings)
check(
	"prediction offset is clamped to 60 studs",
	clampedPrediction ~= nil and math.abs(clampedPrediction.X - 60) < 0.01,
	tostring(clampedPrediction and clampedPrediction.X)
)
local offSettings = { PredictionEnabled = false, PredictionLead = 0.1, PredictionAccel = true }
local offPrediction = CombatPro.predictNape(pNape, offSettings)
check("prediction disabled returns the raw nape position", offPrediction ~= nil and math.abs(offPrediction.X) < 0.001, tostring(offPrediction and offPrediction.X))
check("predictNape tolerates a nil nape", CombatPro.predictNape(nil, pSettings) == nil)

-- ---------------------------------------------------------------------------
-- Orbit direction control
-- ---------------------------------------------------------------------------
baseSettings()
settings.CombatEngine = "Nape Orbit"
settings.OrbitDirection = "Clockwise"
local cOrbit = newCombat()
cOrbit.update(0.05)
check("orbit direction Clockwise forces a positive orbit direction", cOrbit.state.orbitDir == 1, tostring(cOrbit.state.orbitDir))
settings.OrbitDirection = "Counter-Clockwise"
cOrbit.update(0.05)
check("orbit direction Counter-Clockwise forces a negative orbit direction", cOrbit.state.orbitDir == -1, tostring(cOrbit.state.orbitDir))
settings.OrbitDirection = "Auto"
settings.OrbitFlipInterval = 1
cOrbit.state.orbitDir = 1
cOrbit.state.orbitFlips = 0
cOrbit.state.lastOrbitFlipAt = Ctx.Util.now() - 5
cOrbit.update(0.05)
check(
	"Auto orbit flips after the flip interval",
	cOrbit.state.orbitDir == -1 and cOrbit.state.orbitFlips == 1,
	tostring(cOrbit.state.orbitDir) .. " / " .. tostring(cOrbit.state.orbitFlips)
)
cOrbit.update(0.05)
check("Auto orbit does not flip twice in a row", cOrbit.state.orbitDir == -1 and cOrbit.state.orbitFlips == 1, tostring(cOrbit.state.orbitFlips))
settings.OrbitFlipInterval = 0
cOrbit.update(0.05)
check("a zero flip interval keeps the direction and clears the timer", cOrbit.state.orbitDir == -1 and cOrbit.state.lastOrbitFlipAt == nil)
settings.OrbitDirection = "Auto"

-- ---------------------------------------------------------------------------
-- Finish target commit
-- ---------------------------------------------------------------------------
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
local nearDead = fakeEntry("NearDead", { hp = 10, dist = 30 })
local fresh = fakeEntry("Fresh", { hp = 100, dist = 5 })
local finishSettings = { TargetPriority = "Closest", FinishTargetHp = 0 }
check("finish target commit is off by default", CombatPro.selectTarget({ nearDead, fresh }, finishSettings, nearDead) == fresh)
finishSettings.FinishTargetHp = 20
check("finish target commit keeps a target under the health threshold", CombatPro.selectTarget({ nearDead, fresh }, finishSettings, nearDead) == nearDead)
local healthy = fakeEntry("Healthy", { hp = 30, dist = 30 })
check("finish target commit leaves when the target is above the threshold", CombatPro.selectTarget({ healthy, fresh }, finishSettings, healthy) == fresh)
finishSettings.TargetPriority = "Smart"
local boss = fakeEntry("Boss", { hp = 100, dist = 400, isBoss = true })
check("finish target commit also holds against a higher tier target", CombatPro.selectTarget({ nearDead, fresh, boss }, finishSettings, nearDead) == nearDead)
finishSettings.FinishTargetHp = 0

-- ---------------------------------------------------------------------------
-- Lifecycle hardening
-- ---------------------------------------------------------------------------
baseSettings()
local cHard = newCombat()
local savedTargets = Ctx.Targets
Ctx.Targets = nil
local okNoTargets, errNoTargets = pcall(cHard.update, 0.05)
local okNoTargetsPick = pcall(CombatPro.selectTarget, { nearDead, fresh }, { TargetPriority = "Closest" })
Ctx.Targets = savedTargets
check("a missing Targets module does not crash the engine", okNoTargets == true and okNoTargetsPick == true, tostring(errNoTargets))

local savedState = Ctx.state
Ctx.state = nil
local okNoState, errNoState = pcall(cHard.update, 0.05)
Ctx.state = savedState
check("a missing shared state table is tolerated", okNoState == true, tostring(errNoState))

local savedCharacter = player.Character
player.Character = nil
local okNoCharacter, errNoCharacter = pcall(cHard.update, 0.05)
player.Character = savedCharacter
check("a missing character stands the engine down", okNoCharacter == true and cHard.state.active == false, tostring(errNoCharacter))

-- A nape that lost its parent makes the engine idle without an error.
local savedParent = nape.Parent
nape.Parent = nil
local okNoNape, errNoNape = pcall(cHard.update, 0.05)
nape.Parent = savedParent
check("a destroyed nape clears the target state", okNoNape == true and cHard.state.active == false and cHard.state.target == nil, tostring(errNoNape))

-- A nape with a broken Position is tolerated.
nape.Position = "broken"
local okBadPos, errBadPos = pcall(cHard.update, 0.05)
nape.Position = Vector3.new(0 / 0, 10, 0)
local okNanPos, errNanPos = pcall(cHard.update, 0.05)
nape.Position = Vector3.new(0, 10, 0)
check(
	"a broken or non finite nape position is rejected cleanly",
	okBadPos == true and okNanPos == true and cHard.state.active == false,
	tostring(errBadPos) .. " / " .. tostring(errNanPos)
)

-- Arm a counter, then disable the farm: the state must be cleared.
cHard.state.counterUntil = Ctx.Util.now() + 10
cHard.state.counterTarget = model
settings.AutoFarm = false
cHard.update(0.05)
local idleStatus = cHard.status()
check(
	"stopping the farm clears the counter and orbit transient state",
	cHard.state.counterUntil == nil and cHard.state.counterTarget == nil and idleStatus.active == false,
	tostring(cHard.state.counterUntil)
)
check(
	"status exposes the cycle 3 counters",
	type(idleStatus.gasRefills) == "number" and type(idleStatus.staminaRefills) == "number" and type(idleStatus.dashes) == "number"
		and type(idleStatus.counters) == "number" and type(idleStatus.orbitFlips) == "number" and type(idleStatus.orbitDir) == "number"
)

-- Empty and nil settings stay tolerated with the new features present.
local originalGet = Ctx.Config.Get
Ctx.Config.Get = function()
	return {}
end
local okEmpty, errEmpty = pcall(CombatPro.update, 0.016)
Ctx.Config.Get = function()
	return nil
end
local okNil, errNil = pcall(CombatPro.update, 0.016)
Ctx.Config.Get = originalGet
check("empty and nil settings are tolerated with the new features", okEmpty == true and okNil == true, tostring(errEmpty) .. " / " .. tostring(errNil))

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then
	error("agent1 cycle 3 checks failed")
end
print("all " .. tostring(checks) .. " agent1 cycle 3 checks passed.")
