-- Evolution Cycle 4 check runner: Stealth, Webhook, Panic and the Telemetry HUD.
-- Covers StealthHeatDecay, StealthHeatHopAt, StealthAlertToast, the Alert
-- action releasing a stale pause, Stealth.destroy releasing a pause,
-- WebhookGlobalCooldown, WebhookKindCooldown, PanicHistoryLimit and the HUD
-- drag missed release handling.
-- Run: ./tools/luau/luau.exe tools/agent_checks/cycle4_safety.lua
local checks = 0
local failures = 0
local function check(name, ok, detail)
	checks = checks + 1
	if ok then
		print("ok   " .. name)
	else
		failures = failures + 1
		print("FAIL " .. name .. " -> " .. tostring(detail))
	end
end

local requested = {}
request = function(options)
	table.insert(requested, options)
	return { StatusCode = 200, Body = "{}" }
end

local mock = require("../robloxmock")()
-- The shared mock has no Touch user input type; add it here so touch drags
-- can be exercised without touching the shared mock file.
if mock.Enum.UserInputType.Touch == nil then
	mock.Enum.UserInputType.Touch = 4
end
mock.services.HttpService.JSONEncode = function(_, value)
	return "{}"
end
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
getgenv = function()
	return _G
end

local function load(path)
	local factory = require(path)
	setfenv(factory, getfenv(0))
	return factory
end

local Ctx = { state = {} }
Ctx.Util = load("../../src/Util")(Ctx)
Ctx.Core = load("../../src/Core")(Ctx)
Ctx.Config = load("../../src/Config")(Ctx)
local Players = game:GetService("Players")
local localPlayer = Players.LocalPlayer
local localCharacter = localPlayer.Character
local localRoot = localCharacter:FindFirstChild("HumanoidRootPart")
localRoot.Position = Vector3.new(0, 0, 0)

local stats = {
	gold = 1000,
	gems = 50,
	level = 1,
	CURRENCIES = {
		{ key = "Gold", label = "Gold" },
		{ key = "Gems", label = "Gems" },
		{ key = "Level", label = "Level" },
	},
}
stats.session = { titansKilled = 0, missions = 0, raids = 0, attacks = 0, startedAt = os.clock() }
stats.snapshot = function()
	return { Gold = stats.gold, Gems = stats.gems, Level = stats.level }
end
Ctx.Stats = stats
Ctx.GameUI = {
	rewardsVisible = function()
		return false
	end,
	rewards = function()
		return nil
	end,
	collectText = function()
		return {}
	end,
}
Ctx.Safety = {
	inMission = function()
		return false
	end,
	elapsed = function()
		return 0
	end,
	lastDuration = function()
		return 0
	end,
}
local toasts = {}
Ctx.Diagnostics = {
	toast = function(title, message)
		table.insert(toasts, tostring(message))
	end,
	error = function(message)
		table.insert(Ctx.state.testErrors or {}, tostring(message))
	end,
}
Ctx.state.testErrors = {}
Ctx.Webhook = load("../../src/Webhook")(Ctx)
local Webhook = Ctx.Webhook
local Stealth = load("../../src/Features/Stealth")(Ctx)
Ctx.Stealth = Stealth
local settings = Ctx.Config.Get()

------------------------------------------------------------------
-- Stealth: heat decay, heat hop, alert toast and pause release
------------------------------------------------------------------
local other = Instance.new("Player")
other.Name = "RandomPlayer"
other.DisplayName = "Random"
other.Team = nil
other.Character = Instance.new("Model")
local otherRoot = Instance.new("BasePart")
otherRoot.Name = "HumanoidRootPart"
otherRoot.Position = Vector3.new(10, 0, 0)
other.Character:AddChild(otherRoot)
Players:AddChild(other)
Players.GetPlayers = function()
	return { localPlayer, other }
end

local function scanNow()
	Stealth.state.lastProximityScan = -100
	Stealth.update(0.016)
end

settings.ProximityDetect = false
settings.ProximityAction = "Notify"
settings.ProximityStaffOnly = false
settings.ProximityWhitelist = {}
Stealth.resetStats()

-- Heat decay is configurable; 0 keeps the heat.
settings.StealthHeatDecay = 0
Stealth.state.heat = 50
Stealth.state.heatUpdatedAt = Ctx.Core.now() - 1
scanNow()
check("StealthHeatDecay 0 keeps the heat score", math.abs(Stealth.heat() - 50) < 0.01, Stealth.heat())

settings.StealthHeatDecay = 10
Stealth.state.heat = 50
Stealth.state.heatUpdatedAt = Ctx.Core.now() - 1
scanNow()
check("heat cools by StealthHeatDecay per second", Stealth.heat() >= 39.5 and Stealth.heat() <= 40.6, Stealth.heat())

settings.StealthHeatDecay = 500
Stealth.state.heat = 50
Stealth.state.heatUpdatedAt = Ctx.Core.now() - 1
scanNow()
check("StealthHeatDecay clamps at 20 per second", Stealth.heat() >= 29.4 and Stealth.heat() <= 30.6, Stealth.heat())

settings.StealthHeatDecay = nil
Stealth.state.heat = 50
Stealth.state.heatUpdatedAt = Ctx.Core.now() - 1
scanNow()
check("the default heat decay is 2 per second", Stealth.heat() >= 47.5 and Stealth.heat() <= 48.6, Stealth.heat())
settings.StealthHeatDecay = 2

-- Heat hop trigger.
settings.ProximityDetect = true
settings.ProximityAction = "Notify"
settings.ProximityAlertCooldown = 60
settings.ProximityHopCooldown = 5
settings.StealthHeatDecay = 0
settings.StealthHeatHopAt = 20
Ctx.state.requestServerHop = false
Stealth.resetStats()
Stealth.state.lastNotifyAt = Ctx.Core.now() - 100
Stealth.state.lastHopRequestAt = -math.huge
Stealth.state.heat = 18
Stealth.state.heatUpdatedAt = Ctx.Core.now()
scanNow()
check(
	"heat reaching StealthHeatHopAt requests one server hop and resets the heat",
	Ctx.state.requestServerHop == true and Stealth.stats().hopRequests == 1 and Stealth.heat() == 0,
	tostring(Ctx.state.requestServerHop) .. "/" .. tostring(Stealth.stats().hopRequests) .. "/" .. tostring(Stealth.heat())
)

-- Default 0 keeps the heat hop off.
Ctx.state.requestServerHop = false
settings.StealthHeatHopAt = 0
Stealth.resetStats()
Stealth.state.lastNotifyAt = Ctx.Core.now() - 100
Stealth.state.heat = 18
Stealth.state.heatUpdatedAt = Ctx.Core.now()
scanNow()
check(
	"StealthHeatHopAt 0 leaves the heat hop off",
	Ctx.state.requestServerHop == false and Stealth.stats().hopRequests == 0 and Stealth.heat() >= 24,
	tostring(Ctx.state.requestServerHop) .. "/" .. tostring(Stealth.stats().hopRequests) .. "/" .. tostring(Stealth.heat())
)

-- The hop cooldown blocks a second heat hop.
Ctx.state.requestServerHop = false
settings.StealthHeatHopAt = 20
Stealth.resetStats()
Stealth.state.lastNotifyAt = Ctx.Core.now() - 100
Stealth.state.lastHopRequestAt = Ctx.Core.now()
Stealth.state.heat = 18
Stealth.state.heatUpdatedAt = Ctx.Core.now()
scanNow()
check(
	"the hop cooldown blocks a second heat hop",
	Ctx.state.requestServerHop == false and Stealth.stats().hopRequests == 0 and Stealth.heat() >= 24,
	tostring(Ctx.state.requestServerHop) .. "/" .. tostring(Stealth.stats().hopRequests)
)
Ctx.state.requestServerHop = false
settings.StealthHeatHopAt = 0

-- Alert toast switch.
settings.StealthAlertToast = true
Stealth.resetStats()
toasts = {}
Stealth.state.lastNotifyAt = Ctx.Core.now() - 100
Stealth.state.heat = 0
Stealth.state.heatUpdatedAt = Ctx.Core.now()
scanNow()
check("the proximity alert shows a toast by default", #toasts == 1 and Stealth.stats().alerts == 1, tostring(#toasts) .. "/" .. tostring(Stealth.stats().alerts))

settings.StealthAlertToast = false
Stealth.resetStats()
toasts = {}
Stealth.state.lastNotifyAt = Ctx.Core.now() - 100
scanNow()
check(
	"StealthAlertToast false keeps the alert but sends no toast",
	#toasts == 0 and Stealth.stats().alerts == 1,
	tostring(#toasts) .. "/" .. tostring(Stealth.stats().alerts)
)
settings.StealthAlertToast = true

-- Switching from Pause to the Alert action releases the stale pause.
settings.AutoFarm = true
settings.ProximityAction = "Pause"
Stealth.state.paused = false
Stealth.state.savedAutoFarm = nil
Stealth.state.savedAutoFarmChanged = false
Ctx.state.pausedByStealth = false
Stealth.state.lastNotifyAt = Ctx.Core.now() - 100
Stealth.state.heat = 0
Stealth.state.heatUpdatedAt = Ctx.Core.now()
scanNow()
check(
	"the Pause action engages the stealth pause",
	Stealth.state.paused == true and Ctx.state.pausedByStealth == true and settings.AutoFarm == false and Stealth.shouldPause() == true,
	tostring(Stealth.state.paused) .. "/" .. tostring(Ctx.state.pausedByStealth) .. "/" .. tostring(settings.AutoFarm)
)
settings.ProximityAction = "Notify"
Stealth.state.lastNotifyAt = Ctx.Core.now() - 100
scanNow()
check(
	"switching to the Alert action releases the old pause and restores AutoFarm",
	Stealth.state.paused == false and Ctx.state.pausedByStealth == false and settings.AutoFarm == true and Stealth.shouldPause() == false,
	tostring(Stealth.state.paused) .. "/" .. tostring(Ctx.state.pausedByStealth) .. "/" .. tostring(settings.AutoFarm)
)

-- destroy releases an active pause.
settings.ProximityAction = "Pause"
settings.AutoFarm = true
Stealth.state.paused = false
Stealth.state.savedAutoFarm = nil
Stealth.state.savedAutoFarmChanged = false
Ctx.state.pausedByStealth = false
Stealth.state.heat = 0
Stealth.state.heatUpdatedAt = Ctx.Core.now()
scanNow()
check("the pause is active before destroy", settings.AutoFarm == false and Ctx.state.pausedByStealth == true, tostring(settings.AutoFarm))
Stealth.destroy()
check(
	"Stealth.destroy releases an active pause and restores AutoFarm",
	Stealth.state.paused == false and Ctx.state.pausedByStealth == false and settings.AutoFarm == true,
	tostring(Stealth.state.paused) .. "/" .. tostring(Ctx.state.pausedByStealth) .. "/" .. tostring(settings.AutoFarm)
)
settings.ProximityDetect = false
Stealth.destroy()
check("Stealth.destroy is safe when nothing is paused", settings.AutoFarm == true)
Players.GetPlayers = function()
	return { localPlayer }
end
other.Parent = nil
Stealth.resetStats()

------------------------------------------------------------------
-- Webhook: configurable alert cooldowns
------------------------------------------------------------------
print("== Webhook cooldowns ==")
settings.Webhook = true
settings.WebhookLink = "https://discord.com/api/webhooks/123/abc"
settings.WebhookAlerts = true
settings.WebhookGlobalCooldown = 2
settings.WebhookKindCooldown = 5
Webhook.resetAlertLimits()
Webhook.clearQueue()
mock.spawned = {}
local first = Webhook.alert("KindA", "First", { "line" })
local second = Webhook.alert("KindB", "Second", { "line" })
check("the default global cooldown still blocks an immediate second alert", first == true and second == false, tostring(first) .. "/" .. tostring(second))
mock.runSpawned()
mock.spawned = {}

settings.WebhookGlobalCooldown = 0
settings.WebhookKindCooldown = 0
Webhook.resetAlertLimits()
Webhook.clearQueue()
local a = Webhook.alert("KindA", "One", { "line" })
local b = Webhook.alert("KindA", "Two", { "line" })
local c = Webhook.alert("KindB", "Three", { "line" })
check("zero cooldowns accept every alert", a == true and b == true and c == true, tostring(a) .. "/" .. tostring(b) .. "/" .. tostring(c))
mock.runSpawned()
mock.spawned = {}

settings.WebhookGlobalCooldown = 0
settings.WebhookKindCooldown = 60
Webhook.resetAlertLimits()
Webhook.clearQueue()
local d = Webhook.alert("KindA", "One", { "line" })
local e = Webhook.alert("KindA", "Two", { "line" })
local f = Webhook.alert("KindB", "Three", { "line" })
check("WebhookKindCooldown blocks only the same kind", d == true and e == false and f == true, tostring(d) .. "/" .. tostring(e) .. "/" .. tostring(f))
mock.runSpawned()
mock.spawned = {}

settings.WebhookGlobalCooldown = 60
settings.WebhookKindCooldown = 0
Webhook.resetAlertLimits()
Webhook.clearQueue()
local g = Webhook.alert("KindA", "One", { "line" })
local h = Webhook.alert("KindB", "Two", { "line" })
check("WebhookGlobalCooldown blocks a different kind", g == true and h == false, tostring(g) .. "/" .. tostring(h))
mock.runSpawned()
mock.spawned = {}

settings.WebhookGlobalCooldown = -5
settings.WebhookKindCooldown = -5
Webhook.resetAlertLimits()
Webhook.clearQueue()
local i1 = Webhook.alert("KindA", "One", { "line" })
local i2 = Webhook.alert("KindA", "Two", { "line" })
check("negative cooldown values clamp to zero", i1 == true and i2 == true, tostring(i1) .. "/" .. tostring(i2))
mock.runSpawned()
mock.spawned = {}
Webhook.clearQueue()
Webhook.resetAlertLimits()
settings.Webhook = false
settings.WebhookAlerts = false
settings.WebhookLink = ""
settings.WebhookGlobalCooldown = 2
settings.WebhookKindCooldown = 5

------------------------------------------------------------------
-- Panic: configurable history limit
------------------------------------------------------------------
print("== Panic history limit ==")
local Panic = load("../../src/Features/Panic")(Ctx)
Ctx.Panic = Panic
local function triggerPanic(reason)
	Ctx.state.panic = false
	Ctx.state.pausedByStealth = false
	Ctx.state.running = true
	Panic.trigger(reason)
end
settings.PanicAuditLog = false
settings.PanicRejoin = false
settings.AutoFarm = true
settings.PanicHistoryLimit = 3
for index = 1, 6 do
	triggerPanic("limit" .. index)
end
local storedDefault = Panic.history(100)
check(
	"PanicHistoryLimit bounds the stored history",
	#storedDefault == 3 and Panic.state.historyLimit == 3 and storedDefault[3].reason == "limit6" and storedDefault[1].reason == "limit4",
	tostring(#storedDefault) .. "/" .. tostring(Panic.state.historyLimit)
)
local recent = Panic.history()
check(
	"Panic.history() without a limit returns the newest PanicHistoryLimit entries",
	#recent == 3 and recent[1].reason == "limit4" and recent[3].reason == "limit6",
	tostring(#recent) .. "/" .. tostring(recent[1] and recent[1].reason)
)
local newestTwo = Panic.history(2)
check("Panic.history(n) still returns the newest n entries", #newestTwo == 2 and newestTwo[2].reason == "limit6", tostring(#newestTwo))

settings.PanicHistoryLimit = 0
triggerPanic("low")
check("PanicHistoryLimit clamps to at least one entry", #Panic.history(100) == 1 and Panic.history(1)[1].reason == "low", tostring(#Panic.history(100)))

settings.PanicHistoryLimit = 500
for index = 1, 12 do
	triggerPanic("cap" .. index)
end
check(
	"PanicHistoryLimit above 100 clamps to 100 entries",
	#Panic.history(1000) == 13 and Panic.state.historyLimit == 100,
	tostring(#Panic.history(1000)) .. "/" .. tostring(Panic.state.historyLimit)
)

settings.PanicHistoryLimit = 10
for index = 1, 15 do
	triggerPanic("def" .. index)
end
check("the default PanicHistoryLimit keeps ten entries", #Panic.history(100) == 10 and Panic.state.historyLimit == 10, tostring(#Panic.history(100)))

------------------------------------------------------------------
-- Telemetry: HUD drag ends on a missed release and on a mid drag lock
------------------------------------------------------------------
print("== Telemetry HUD drag ==")
local Telemetry = load("../../src/Telemetry")(Ctx)
Ctx.Telemetry = Telemetry
settings.HudVisible = true
settings.HudLock = false
settings.HudRememberPosition = false
settings.HudPosition = "16,16"
Telemetry.destroy()
Telemetry.state.hudPosition = { x = 16, y = 16 }
Telemetry.state.positionLoaded = false
Telemetry.update()
local hudFrame = Telemetry.state.hudFrame
check("the telemetry HUD frame is created", hudFrame ~= nil)
local userInput = mock.services.UserInputService
local function dragConnections()
	return #Telemetry.state.dragConnections
end
local baseConnections = dragConnections()
check("the HUD has one base drag connection before any drag", baseConnections == 1, tostring(baseConnections))

local function beginDrag(inputType, x, y)
	hudFrame.InputBegan:Fire({ UserInputType = inputType, Position = Vector2.new(x, y) })
end

-- Held mouse drag moves the HUD.
beginDrag(Enum.UserInputType.MouseButton1, 100, 100)
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(140, 130) })
check("a held mouse drag moves the HUD", Telemetry.state.hudPosition.x == 56 and Telemetry.state.hudPosition.y == 46, tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y))
check("a drag in progress adds the move and end connections", dragConnections() == baseConnections + 2, tostring(dragConnections()))

-- Missed release: the mouse button is no longer held.
userInput.IsMouseButtonPressed = function()
	return false
end
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(400, 400) })
check(
	"a mouse move without a held button ends the drag instead of moving the HUD",
	Telemetry.state.hudPosition.x == 56 and Telemetry.state.hudPosition.y == 46,
	tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y)
)
check("the drag connections are cleaned up after a missed release", dragConnections() == baseConnections, tostring(dragConnections()))
userInput.IsMouseButtonPressed = nil
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(500, 500) })
check("later mouse moves no longer move the HUD", Telemetry.state.hudPosition.x == 56 and Telemetry.state.hudPosition.y == 46, tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y))

-- Touch drags keep dragging while no mouse button is held.
userInput.IsMouseButtonPressed = function()
	return false
end
beginDrag(Enum.UserInputType.Touch, 200, 200)
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.Touch, Position = Vector2.new(210, 205) })
check("a touch drag keeps working while no mouse button is held", Telemetry.state.hudPosition.x == 66 and Telemetry.state.hudPosition.y == 51, tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y))
userInput.InputEnded:Fire({ UserInputType = Enum.UserInputType.Touch })
check("the touch release ends the drag", dragConnections() == baseConnections, tostring(dragConnections()))
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.Touch, Position = Vector2.new(300, 300) })
check("touch moves after release do not move the HUD", Telemetry.state.hudPosition.x == 66 and Telemetry.state.hudPosition.y == 51, tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y))
userInput.IsMouseButtonPressed = nil

-- Locking the HUD mid drag stops the drag instead of leaking the connection.
beginDrag(Enum.UserInputType.MouseButton1, 300, 300)
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(320, 310) })
check("the drag moves the HUD before the lock", Telemetry.state.hudPosition.x == 86 and Telemetry.state.hudPosition.y == 61, tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y))
settings.HudLock = true
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(330, 320) })
check(
	"locking the HUD mid drag stops the drag and cleans the connections",
	Telemetry.state.hudPosition.x == 86 and Telemetry.state.hudPosition.y == 61 and dragConnections() == baseConnections,
	tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y) .. "/" .. tostring(dragConnections())
)
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(380, 380) })
check("moves after the lock do not drag the HUD", Telemetry.state.hudPosition.x == 86 and Telemetry.state.hudPosition.y == 61, tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y))
settings.HudLock = false

-- A missed release persists the last position when remembering is on.
settings.HudRememberPosition = true
settings.HudPosition = "86,61"
Telemetry.state.lastPersistedPosition = "86,61"
beginDrag(Enum.UserInputType.MouseButton1, 100, 100)
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(110, 105) })
userInput.IsMouseButtonPressed = function()
	return false
end
userInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(150, 150) })
check("a missed release persists the last HUD position", settings.HudPosition == "96,66", tostring(settings.HudPosition))
userInput.IsMouseButtonPressed = nil
settings.HudRememberPosition = false
settings.HudPosition = "16,16"
Telemetry.destroy()
check("Telemetry.destroy clears the drag connections", dragConnections() == 0, tostring(dragConnections()))

check("no errors were recorded", #(Ctx.state.testErrors or {}) == 0, table.concat(Ctx.state.testErrors or {}, " | "))

print("")
print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then
	error("cycle4 safety checks failed", 0)
end
