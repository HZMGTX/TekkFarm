-- Agent 8 temporary check runner for Stealth, Panic and Webhook alerts.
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

Ctx.Stats = load("../../src/Stats")(Ctx)
Ctx.GameUI = load("../../src/GameUI")(Ctx)
Ctx.Safety = {
	inMission = function() return false end,
	elapsed = function() return 0 end,
	lastDuration = function() return 0 end,
}
Ctx.Diagnostics = {
	toast = function() end,
	error = function(message) table.insert(Ctx.state.testErrors or {}, tostring(message)) end,
}
Ctx.state.testErrors = {}
Ctx.Webhook = load("../../src/Webhook")(Ctx)

------------------------------------------------------------------
-- Stealth
------------------------------------------------------------------
local Stealth = load("../../src/Features/Stealth")(Ctx)
Ctx.Stealth = Stealth
local settings = Ctx.Config.Get()

check("jitter is identity when humanizer is off", Stealth.jitter(1) == 1)
check("variance is identity when humanizer is off", Stealth.variance() == 1)
check("reaction delay is zero when humanizer is off", Stealth.reactionDelay() == 0)
check("shouldPause is false with nobody nearby", Stealth.shouldPause() == false)

settings.Humanizer = true
settings.HumanizeJitter = 25
settings.ReactionDelay = 0.12
settings.OrbitVariance = 0.2
local jitterOk = true
local varianceOk = true
local delayOk = true
for _ = 1, 200 do
	local j = Stealth.jitter(2)
	if j < 1.5 - 1e-9 or j > 2.5 + 1e-9 then jitterOk = false end
	local v = Stealth.variance()
	if v < 0.8 - 1e-9 or v > 1.2 + 1e-9 then varianceOk = false end
	local d = Stealth.reactionDelay()
	if d < 0 or d > 0.12 + 1e-9 then delayOk = false end
end
check("jitter stays inside the configured percent", jitterOk)
check("variance stays inside the configured band", varianceOk)
check("reaction delay stays inside the configured limit", delayOk)
settings.Humanizer = false

-- No camera in the mock: camera smoothing must be a safe no-op.
settings.CameraSmooth = true
local okCamera = pcall(Stealth.update, 0.016)
check("camera smoothing is safe without a camera", okCamera == true)

-- Another player near the local player.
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

settings.ProximityDetect = true
settings.ProximityRadius = 80
settings.ProximityAction = "Pause"
settings.AutoFarm = true
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("nearby player is detected", Stealth.state.count == 1, tostring(Stealth.state.count))
check("nearby list has the player", Stealth.nearbyPlayers()[1] and Stealth.nearbyPlayers()[1].name == "RandomPlayer")
check("shouldPause turns on", Stealth.shouldPause() == true)
check("farm is paused", settings.AutoFarm == false and Ctx.state.pausedByStealth == true)
check("saved AutoFarm is remembered", Stealth.state.savedAutoFarm == true)

-- Move the other player far away: pause must be released and AutoFarm restored.
otherRoot.Position = Vector3.new(9999, 0, 0)
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("far player is no longer nearby", Stealth.state.count == 0, tostring(Stealth.state.count))
check("AutoFarm is restored", settings.AutoFarm == true and Ctx.state.pausedByStealth == false)

-- Staff by name triggers regardless of distance, server hop action.
other.Name = "AdminBob"
other.DisplayName = "AdminBob"
settings.ProximityAction = "Server Hop"
Ctx.state.requestServerHop = false
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("staff is detected by keyword", Stealth.state.count == 1 and Stealth.nearbyPlayers()[1].staff == true)
check("server hop is requested", Ctx.state.requestServerHop == true)
check("server hop pauses the suite until the hop is done", Stealth.shouldPause() == true and Ctx.state.pausedByStealth == true)

settings.ProximityDetect = false
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("disabling the detector clears the list", Stealth.state.count == 0)
check("humanizer info is published", type(Ctx.state.humanizer) == "table" and Ctx.state.humanizer.enabled == false)

-- Remove the other player again.
Players.GetPlayers = function()
	return { localPlayer }
end
other.Parent = nil

------------------------------------------------------------------
-- Stealth cycle 2: whitelist and camera speed cap
------------------------------------------------------------------
local friend = Instance.new("Player")
friend.Name = "BestFriend"
friend.DisplayName = "Bestie"
friend.Team = nil
friend.Character = Instance.new("Model")
local friendRoot = Instance.new("BasePart")
friendRoot.Name = "HumanoidRootPart"
friendRoot.Position = Vector3.new(5, 0, 0)
friend.Character:AddChild(friendRoot)
Players:AddChild(friend)
Players.GetPlayers = function()
	return { localPlayer, friend }
end

settings.ProximityDetect = true
settings.ProximityAction = "Pause"
settings.AutoFarm = true
Ctx.state.requestServerHop = false
settings.ProximityWhitelist = { "  bestfriend " }
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("whitelisted player is not treated as nearby", Stealth.state.count == 0, tostring(Stealth.state.count))
check("whitelisted player does not pause the farm", settings.AutoFarm == true and Ctx.state.pausedByStealth ~= true)

settings.ProximityWhitelist = { "BESTIE" }
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("whitelist matches the display name case-insensitively", Stealth.state.count == 0 and settings.AutoFarm == true, tostring(Stealth.state.count))

settings.ProximityWhitelist = {}
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("player is detected again without the whitelist", Stealth.state.count == 1, tostring(Stealth.state.count))

friend.Name = "AdminFriend"
friend.DisplayName = "AdminFriend"
settings.ProximityWhitelist = { "adminfriend" }
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("whitelisted staff player is ignored", Stealth.state.count == 0, tostring(Stealth.state.count))

settings.ProximityWhitelist = {}
settings.ProximityDetect = false
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("clearing the whitelist and detector releases the pause", Ctx.state.pausedByStealth ~= true and settings.AutoFarm == true)
Players.GetPlayers = function()
	return { localPlayer }
end
friend.Parent = nil

-- Camera speed cap through the humanizer.
local camera = mock.Workspace.CurrentCamera
check("the mock camera is available", camera ~= nil)
settings.ProximityDetect = false
settings.Humanizer = false
settings.CameraSmooth = false
settings.HumanizeMaxSpeed = 0
Stealth.update(0.1)
settings.Humanizer = true
settings.HumanizeMaxSpeed = 10
camera.CFrame = CFrame.new(0, 0, 0)
Stealth.update(0.1)
camera.CFrame = CFrame.new(100, 0, 0)
Stealth.update(0.1)
local capPos = camera.CFrame and camera.CFrame.Position
check("humanizer speed cap limits the camera step", capPos ~= nil and math.abs(capPos.X - 1) < 0.01, capPos and tostring(capPos.X))
check("speed cap state is published", Stealth.state.cameraSpeedCapActive == true)
camera.CFrame = CFrame.new(100, 0, 0)
Stealth.update(0.1)
local capPos2 = camera.CFrame and camera.CFrame.Position
check("humanizer speed cap keeps moving each frame", capPos2 ~= nil and math.abs(capPos2.X - 2) < 0.01, capPos2 and tostring(capPos2.X))

settings.Humanizer = false
settings.HumanizeMaxSpeed = 0
settings.CameraSmooth = false
Stealth.update(0.1)
check("camera speed cap turns off with the humanizer", Stealth.state.cameraSpeedCapActive == false)

settings.CameraSmooth = true
camera.CFrame = CFrame.new(0, 0, 0)
Stealth.update(0.1)
camera.CFrame = CFrame.new(10, 0, 0)
Stealth.update(0.1)
local smoothPos = camera.CFrame and camera.CFrame.Position
check("camera smoothing still lerps when the cap is off", smoothPos ~= nil and math.abs(smoothPos.X - 8) < 0.01, smoothPos and tostring(smoothPos.X))
settings.CameraSmooth = false
Stealth.update(0.1)
settings.HumanizeMaxSpeed = nil

------------------------------------------------------------------
-- Webhook alerts
------------------------------------------------------------------
check("webhook is disabled by default", Ctx.Webhook.enabled() == false)
check("alert is refused while disabled", Ctx.Webhook.alert("RareDrop", "Drop", { "Mythical Blade" }) == false)

local payload = Ctx.Webhook.buildAlertPayload("RareDrop", "Rare drop", { "Mythical Blade", "Legendary Core" }, { includeStats = true })
local embed = payload and payload.embeds and payload.embeds[1]
check("alert payload has an embed", embed ~= nil)
check("alert title is prefixed", embed and string.find(embed.title, "TekkFarm | ", 1, true) == 1, embed and embed.title)
check("rare drop color is gold", embed and embed.color == 16766720, embed and embed.color)
check("alert description lists the lines", embed and string.find(embed.description, "Mythical Blade", 1, true) ~= nil)

-- Rewards Logger embed layout.
local function fieldNamed(target, name)
	for _, field in ipairs((target and target.fields) or {}) do
		if field.name == name then
			return field
		end
	end
	return nil
end
local reportPayload = Ctx.Webhook.buildPayload("Rewards Logger", 61, {
	{ name = "Gold", amount = 434912, text = "Gold: 434,912" },
	{ name = "Canes", amount = 408, text = "Canes: 408" },
	{ text = "Butcher (Epic)" },
	{ text = "+76,308 XP" },
})
local reportEmbed = reportPayload and reportPayload.embeds and reportPayload.embeds[1]
local userField = fieldNamed(reportEmbed, "User:")
local playerField = fieldNamed(reportEmbed, "Player Stats:")
local missionField = fieldNamed(reportEmbed, "Mission Stats:")
local dropsField = fieldNamed(reportEmbed, "Drops:")
local sessionField = fieldNamed(reportEmbed, "Session Stats:")
local safetyField = fieldNamed(reportEmbed, "Safety Status:")
check("rewards logger embed has the TekkFarm title and purple color", reportEmbed ~= nil and reportEmbed.title == "TekkFarm | Rewards Logger" and reportEmbed.color == 11141375, reportEmbed and reportEmbed.title)
check("rewards logger lists User, Player Stats, Mission Stats, Drops, Session Stats and Safety Status", userField ~= nil and playerField ~= nil and missionField ~= nil and dropsField ~= nil and sessionField ~= nil and safetyField ~= nil)
check("User field is a code block with the username", userField ~= nil and string.find(userField.value, "```", 1, true) == 1 and string.find(userField.value, "Tester", 1, true) ~= nil, userField and userField.value)
check("Player Stats and Mission Stats sit side by side", playerField ~= nil and missionField ~= nil and playerField.inline == true and missionField.inline == true and string.find(playerField.value, "```", 1, true) == 1 and string.find(missionField.value, "Time Taken: 00:01:01", 1, true) ~= nil and string.find(missionField.value, "Difficulty: ", 1, true) ~= nil, (playerField and playerField.value or "") .. " | " .. (missionField and missionField.value or ""))
check("Drops field lists formatted drops in a code block", dropsField ~= nil and dropsField.inline == false and string.find(dropsField.value, "Gold: 434,912", 1, true) ~= nil and string.find(dropsField.value, "Canes: 408", 1, true) ~= nil and string.find(dropsField.value, "Butcher (Epic)", 1, true) ~= nil and string.find(dropsField.value, "XP: 76,308", 1, true) ~= nil, dropsField and dropsField.value)
check("Safety Status field shows shadow ban and safety check", safetyField ~= nil and string.find(safetyField.value, "Shadow Ban: Safe", 1, true) ~= nil and string.find(safetyField.value, "Safety Check: Clean", 1, true) ~= nil, safetyField and safetyField.value)
check("the old Player field name is gone from alert embeds", fieldNamed(embed, "Player") == nil and fieldNamed(embed, "User:") ~= nil)

local emptyPayload = Ctx.Webhook.buildPayload("Rewards Logger", 5, {})
local emptyEmbed = emptyPayload and emptyPayload.embeds and emptyPayload.embeds[1]
local emptyDrops = fieldNamed(emptyEmbed, "Drops:")
check("empty drops show None inside a code block", emptyDrops ~= nil and emptyDrops.value == "```\nNone\n```", emptyDrops and emptyDrops.value)
local emptySession = fieldNamed(emptyEmbed, "Session Stats:")
check("session stats list all five counters", emptySession ~= nil and string.find(emptySession.value, "Missions: 0", 1, true) ~= nil and string.find(emptySession.value, "Reloads: 0", 1, true) ~= nil, emptySession and emptySession.value)

Ctx.ShadowBan = {
	isClean = function() return false end,
	state = { clean = false, flags = { "Carrying too much Gold" } },
	flags = function() return { "Carrying too much Gold" } end,
}
local flaggedPayload = Ctx.Webhook.buildPayload("Rewards Logger", 3700, { { text = "Evil```Name" } })
Ctx.ShadowBan = nil
local flaggedEmbed = flaggedPayload and flaggedPayload.embeds and flaggedPayload.embeds[1]
local flaggedSafety = fieldNamed(flaggedEmbed, "Safety Status:")
local flaggedDrops = fieldNamed(flaggedEmbed, "Drops:")
local flaggedMission = fieldNamed(flaggedEmbed, "Mission Stats:")
check("flagged shadow ban shows Flagged, Review and the flags", flaggedSafety ~= nil and string.find(flaggedSafety.value, "Shadow Ban: Flagged", 1, true) ~= nil and string.find(flaggedSafety.value, "Safety Check: Review", 1, true) ~= nil and string.find(flaggedSafety.value, "Flags: Carrying too much Gold", 1, true) ~= nil, flaggedSafety and flaggedSafety.value)
check("mission time shows hours as HH:MM:SS", flaggedMission ~= nil and string.find(flaggedMission.value, "Time Taken: 01:01:40", 1, true) ~= nil, flaggedMission and flaggedMission.value)
check("backticks in drop names cannot close the code block", flaggedDrops ~= nil and flaggedDrops.value == "```\nEvil'''Name\n```", flaggedDrops and flaggedDrops.value)
check("panic alert color is red", Ctx.Webhook.alertColor("Panic") == 15548997)
check("staff alert color is orange", Ctx.Webhook.alertColor("Staff") == 15105570)
check("unknown alert kind gets the default color", Ctx.Webhook.alertColor("Whatever") == 11141375)

settings.Webhook = true
settings.WebhookLink = "https://discord.com/api/webhooks/123/abc"
settings.WebhookAlerts = false
check("alert is refused while alerts are off", Ctx.Webhook.alert("RareDrop", "Drop", { "Mythical Blade" }) == false)

settings.WebhookAlerts = true
Ctx.Webhook.resetAlertLimits()
local queued = Ctx.Webhook.alert("RareDrop", "Rare drop", { "Mythical Blade" })
check("alert is queued when enabled", queued == true)
local rateLimited = Ctx.Webhook.alert("LevelUp", "Level up", { "Level 5" })
check("second alert inside the global window is rate limited", rateLimited == false)
local problems = mock.runSpawned()
check("queued alert runs without an error", #problems == 0, table.concat(problems, " | "))
check("alert was sent once", Ctx.Webhook.alerts.sent == 1, tostring(Ctx.Webhook.alerts.sent))
check("http request went to the webhook url", #requested == 1 and requested[1].Url == settings.WebhookLink)
check("alert history records the alert", #Ctx.Webhook.alertHistory(5) == 1)
local history = Ctx.Webhook.alertHistory(5)
check("history entry has the kind and success", history[1] and history[1].kind == "RareDrop" and history[1].ok == true)
settings.Webhook = false
settings.WebhookAlerts = false

------------------------------------------------------------------
-- Webhook cycle 2: mention option and bounded queue
------------------------------------------------------------------
settings.WebhookMention = "123456789"
settings.WebhookMentionOnRare = true
local mentionPayload = Ctx.Webhook.buildAlertPayload("RareDrop", "Drop", { "Mythical Blade" })
check("mention option adds a Discord user mention", mentionPayload.content == "<@123456789>", tostring(mentionPayload.content))
local raidMention = Ctx.Webhook.buildAlertPayload("RaidClear", "Mission", { "Done" })
check("raid clear alerts include the mention", raidMention.content == "<@123456789>", tostring(raidMention.content))
local levelMention = Ctx.Webhook.buildAlertPayload("LevelUp", "Level", { "Level 9" })
check("mention is only added for rare drops and raid clears", levelMention.content == nil, tostring(levelMention.content))
settings.WebhookMention = "<@&42>"
local roleMention = Ctx.Webhook.buildAlertPayload("RareDrop", "Drop", { "Artifact" })
check("non-numeric mention text is kept as written", roleMention.content == "<@&42>", tostring(roleMention.content))
settings.WebhookMentionOnRare = false
local quietMention = Ctx.Webhook.buildAlertPayload("RareDrop", "Drop", { "Artifact" })
check("mention is off unless MentionOnRare is on", quietMention.content == nil)

settings.WebhookMentionOnRare = true
settings.Webhook = true
settings.WebhookAlerts = true
Ctx.Webhook.resetAlertLimits()
mock.spawned = {}
local queuedCount = 0
for index = 1, 8 do
	Ctx.Webhook.resetAlertLimits()
	if Ctx.Webhook.alert("RareDrop", "Drop " .. index, { "Mythical " .. index }) then
		queuedCount = queuedCount + 1
	end
end
check("bounded alert queue accepts up to its limit", queuedCount == 8 and Ctx.Webhook.alerts.pending == 8, tostring(Ctx.Webhook.alerts.pending))
Ctx.Webhook.resetAlertLimits()
local overflow = Ctx.Webhook.alert("RareDrop", "Too many", { "Mythical overflow" })
check("bounded alert queue refuses overflow", overflow == false and Ctx.Webhook.alerts.pending == 8 and Ctx.Webhook.alerts.dropped >= 1, tostring(Ctx.Webhook.alerts.pending))
local drainProblems = mock.runSpawned()
check("queued alerts drain without errors", #drainProblems == 0, table.concat(drainProblems, " | "))
check("alert queue is empty after draining", Ctx.Webhook.alerts.pending == 0, tostring(Ctx.Webhook.alerts.pending))
check("alert history stays bounded", #Ctx.Webhook.alertHistory(100) <= 20, tostring(#Ctx.Webhook.alertHistory(100)))
settings.WebhookMention = ""
settings.WebhookMentionOnRare = false
settings.Webhook = false
settings.WebhookAlerts = false

------------------------------------------------------------------
-- Panic
------------------------------------------------------------------
local Panic = load("../../src/Features/Panic")(Ctx)
Ctx.Panic = Panic
settings.AutoFarm = true
settings.AutoStart = true
settings.Kaitun = true
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
local stopCalls = 0
local handle = {
	Running = true,
	Stop = function()
		stopCalls = stopCalls + 1
		handle.Running = false
	end,
}
check("arm succeeds with the mock input service", Panic.arm(handle) == true)
check("panic reports armed", Panic.isListening() == true)
local triggered = Panic.trigger()
check("trigger returns true", triggered == true)
check("panic sets the shared panic flag", Ctx.state.panic == true and Ctx.state.pausedByStealth == true)
check("panic disables the farm toggles", settings.AutoFarm == false and settings.AutoStart == false and settings.Kaitun == false)
check("panic calls the suite stop handle", stopCalls == 1)
check("panic disarms the listener", Panic.isListening() == false)
check("panic records the trigger time", Panic.state.triggered == true and Panic.state.lastTriggeredAt > 0)
local okAgain = pcall(Panic.trigger)
check("second trigger is safe", okAgain == true)

------------------------------------------------------------------
-- Panic cycle 2: camera restore and failing config
------------------------------------------------------------------
settings.PanicRestoreCamera = false
camera.CFrame = CFrame.new(7, 8, 9)
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
Panic.arm(handle)
check("panic camera snapshot is taken at arm time", Panic.state.savedCamera ~= nil and Panic.state.savedCamera.cframe ~= nil)
camera.CFrame = CFrame.new(50, 60, 70)
Panic.trigger()
local offPos = camera.CFrame and camera.CFrame.Position
check("camera is untouched when PanicRestoreCamera is off", offPos ~= nil and math.abs(offPos.X - 50) < 0.01, offPos and tostring(offPos.X))

settings.PanicRestoreCamera = true
camera.CFrame = CFrame.new(1, 2, 3)
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
Panic.arm(handle)
camera.CFrame = CFrame.new(99, 98, 97)
Panic.trigger()
local restoredPos = camera.CFrame and camera.CFrame.Position
check(
	"panic restores the saved camera CFrame",
	restoredPos ~= nil and math.abs(restoredPos.X - 1) < 0.01 and math.abs(restoredPos.Y - 2) < 0.01 and math.abs(restoredPos.Z - 3) < 0.01,
	restoredPos and (tostring(restoredPos.X) .. "," .. tostring(restoredPos.Y) .. "," .. tostring(restoredPos.Z))
)
check("panic camera restore reports success", Panic.state.cameraRestored == true and Panic.state.cameraRestores >= 1, tostring(Panic.state.cameraRestores))
settings.PanicRestoreCamera = false

-- Failing config lookups must never crash a tick.
local originalGet = Ctx.Config.Get
Ctx.Config.Get = function()
	error("config failure")
end
local okStealthUpdate = pcall(Stealth.update, 0.016)
check("stealth tolerates a failing config lookup", okStealthUpdate == true)
check("webhook tolerates a failing config lookup", Ctx.Webhook.enabled() == false)
check("webhook payload tolerates a failing config lookup", type(Ctx.Webhook.buildAlertPayload("RareDrop", "Drop", { "X" })) == "table")
Ctx.Config.Get = originalGet

check("no errors were recorded", #Ctx.state.testErrors == 0, table.concat(Ctx.state.testErrors or {}, " | "))

print("")
print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then
	error("agent 8 checks failed", 0)
end
