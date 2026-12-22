-- Agent 9 (Evolution Cycle 3) check runner: Stealth, Webhook and Panic.
-- Covers humanizer bursts, rest schedule, reaction range, chat based staff
-- evidence, staff only scans, configurable proximity pacing and hop cooldown,
-- heat score, disconnect alerts, webhook queue with retries and summaries,
-- and the panic countdown, rejoin, restore toggles and audit history.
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
local requestStatus = 200
local failRequests = 0
request = function(options)
	table.insert(requested, options)
	if failRequests > 0 then
		failRequests = failRequests - 1
		return nil
	end
	return { StatusCode = requestStatus, Body = "{}" }
end

local files = {}
writefile = function(path, data)
	files[path] = tostring(data)
end
readfile = function(path)
	return files[path]
end
isfile = function(path)
	return files[path] ~= nil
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
local Stealth = load("../../src/Features/Stealth")(Ctx)
Ctx.Stealth = Stealth
local Webhook = Ctx.Webhook
local settings = Ctx.Config.Get()

------------------------------------------------------------------
-- Stealth cycle 3: granular humanizer timing
------------------------------------------------------------------
Stealth.resetSession()
settings.Humanizer = false
settings.ReactionDelay = 0.12
check("action delay is the base when the humanizer is off", Stealth.actionDelay(0.5) == 0.5, tostring(Stealth.actionDelay(0.5)))

settings.Humanizer = true
settings.ReactionDelay = 0.2
settings.ReactionDelayMin = 0.1
settings.HumanizeBurstChance = 0
settings.HumanizeBreakEvery = 0
Stealth.resetSession()
local rangeOk = true
for _ = 1, 200 do
	local delay = Stealth.reactionDelay()
	if delay < 0.1 - 1e-9 or delay > 0.2 + 1e-9 then
		rangeOk = false
	end
end
check("reaction delay honours the minimum and maximum range", rangeOk)
local actionDelay = Stealth.actionDelay(0.5)
check("action delay adds the reaction range to the base", actionDelay >= 0.6 - 1e-9 and actionDelay <= 0.7 + 1e-9, tostring(actionDelay))
settings.ReactionDelayMin = nil
local defaultRangeOk = true
for _ = 1, 200 do
	local delay = Stealth.reactionDelay()
	if delay < -1e-9 or delay > 0.2 + 1e-9 then
		defaultRangeOk = false
	end
end
check("reaction delay minimum defaults to zero", defaultRangeOk)
settings.ReactionDelay = 0

-- Pause bursts.
Ctx.state.pausedByStealth = false
Ctx.state.panic = false
Ctx.state.running = true
Stealth.state.paused = false
settings.HumanizeBurstChance = 100
settings.HumanizeBurstDuration = 2
Stealth.state.lastBurstRoll = -100
Stealth.update(0.05)
check("a pause burst starts when the chance allows it", Stealth.isBursting() == true and Stealth.state.bursts == 1, tostring(Stealth.state.bursts))
check("a burst pauses automation and adds delay", Stealth.shouldPause() == true and Stealth.actionDelay(0) > 0.5, tostring(Stealth.actionDelay(0)))
check("burst state is published in the humanizer info", type(Ctx.state.humanizer) == "table" and Ctx.state.humanizer.bursting == true)
Stealth.state.burstUntil = -1
Stealth.update(0.05)
check("a pause burst ends when its time is up", Stealth.isBursting() == false and Stealth.shouldPause() == false)

-- Session rest schedule.
settings.HumanizeBurstChance = 0
settings.HumanizeBreakEvery = 1
settings.HumanizeBreakLength = 5
Stealth.resetSession()
Stealth.state.sessionStartedAt = -10000
Stealth.update(0.05)
check("a session rest starts after the configured play time", Stealth.isResting() == true and Stealth.state.breaks == 1 and Stealth.shouldPause() == true)
check("rest state is counted in the stealth stats", Stealth.stats().resting == true and Stealth.stats().breaks == 1)
Stealth.state.restUntil = -1
Stealth.update(0.05)
check("a session rest ends after its length", Stealth.isResting() == false)

settings.Humanizer = false
settings.HumanizeBreakEvery = 0
Stealth.update(0.05)
check("disabling the humanizer clears bursts and rests", Stealth.isBursting() == false and Stealth.isResting() == false and Stealth.shouldPause() == false)
check("humanizer info reports the new fields", Ctx.state.humanizer.enabled == false and Ctx.state.humanizer.burstChance == 0 and Ctx.state.humanizer.reactionMin == 0)
settings.HumanizeBreakEvery = nil
settings.HumanizeBreakLength = nil
settings.HumanizeBurstChance = nil
settings.HumanizeBurstDuration = nil

------------------------------------------------------------------
-- Stealth cycle 3: chat evidence, staff only and pacing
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
local chatSignal = mock.newSignal()
other.Chatted = chatSignal
Players.GetPlayers = function()
	return { localPlayer, other }
end

settings.ProximityDetect = true
settings.ProximityRadius = 80
settings.ProximityAction = "Notify"
settings.ProximityStaffOnly = true
settings.ProximityWhitelist = {}
Stealth.clearChatMemory()
Stealth.resetStats()
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("staff only mode ignores regular nearby players", Stealth.state.count == 0 and Stealth.stats().scans >= 1, tostring(Stealth.state.count))

chatSignal:Fire("hello everyone")
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("chat without a staff keyword does not flag the player", Stealth.hasChatFlag(other) == false and Stealth.state.count == 0)
chatSignal:Fire("an admin is watching")
check("a chat watch flags a staff keyword automatically", Stealth.hasChatFlag(other) == true)
Ctx.state.pausedByStealth = false
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
local nearby = Stealth.nearbyPlayers()
check("chat evidence marks the player as staff in staff only mode", Stealth.state.count == 1 and nearby[1] and nearby[1].staff == true and nearby[1].chat == true, tostring(Stealth.state.count))
check("staff contact raises the heat score and counters", Stealth.heat() >= 25 and Stealth.stats().staffSeen >= 1 and Stealth.stats().chatFlags >= 1, tostring(Stealth.heat()))

settings.ProximityChatMemory = 0
check("chat evidence expires when the memory is zero", Stealth.hasChatFlag(other) == false)
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("expired chat evidence no longer flags staff", Stealth.state.count == 0)
settings.ProximityChatMemory = 60
check("noteChat records staff keywords directly", Stealth.noteChat(other, "moderator joined") == true and Stealth.hasChatFlag(other) == true)
check("noteChat ignores other messages and nil input", Stealth.noteChat(other, "hi") == false and Stealth.noteChat(nil, "admin") == false)
Stealth.clearChatMemory()
settings.ProximityStaffOnly = false
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("staff only off treats a nearby player as nearby again", Stealth.state.count == 1 and Stealth.nearbyPlayers()[1].staff == false)

local scansBefore = Stealth.stats().scans
settings.ProximityScanInterval = 5
Stealth.state.lastProximityScan = Ctx.Core.now()
Stealth.update(0.01)
check("scan interval is configurable", Stealth.stats().scans == scansBefore, tostring(Stealth.stats().scans - scansBefore))
settings.ProximityScanInterval = 0.5

settings.ProximityAlertCooldown = 60
Stealth.resetStats()
Ctx.state.pausedByStealth = false
Stealth.state.paused = false
Stealth.state.lastNotifyAt = Ctx.Core.now() - 10
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("the proximity alert cooldown blocks early alerts", Stealth.stats().alerts == 0, tostring(Stealth.stats().alerts))
Stealth.state.lastNotifyAt = Ctx.Core.now() - 100
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("the proximity alert fires after the cooldown", Stealth.stats().alerts == 1, tostring(Stealth.stats().alerts))

settings.ProximityAction = "Server Hop"
settings.ProximityHopCooldown = 10
Ctx.state.requestServerHop = false
Stealth.state.paused = false
Ctx.state.pausedByStealth = false
Stealth.state.lastHopRequestAt = -math.huge
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("server hop action requests a hop", Ctx.state.requestServerHop == true and Stealth.stats().hopRequests == 1, tostring(Stealth.stats().hopRequests))
Ctx.state.requestServerHop = false
Stealth.state.lastHopRequestAt = Ctx.Core.now()
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("server hop cooldown stops repeated requests", Ctx.state.requestServerHop == false and Stealth.stats().hopRequests == 1)
Stealth.state.lastHopRequestAt = Ctx.Core.now() - 100
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("server hop requests resume after the cooldown", Ctx.state.requestServerHop == true and Stealth.stats().hopRequests == 2)
Ctx.state.requestServerHop = false

settings.ProximityAction = "Pause"
settings.AutoFarm = true
Stealth.state.paused = false
Ctx.state.pausedByStealth = false
Stealth.state.savedAutoFarm = nil
Stealth.state.savedAutoFarmChanged = false
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("pause action still pauses the farm with nearby players", settings.AutoFarm == false and Ctx.state.pausedByStealth == true)
Players.GetPlayers = function()
	return { localPlayer }
end
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("pause is released when the area is clear", settings.AutoFarm == true and Ctx.state.pausedByStealth == false and Stealth.state.count == 0)

settings.ProximityDetect = false
Stealth.state.heat = 50
Stealth.state.heatUpdatedAt = Ctx.Core.now() - 10
Stealth.state.lastProximityScan = -100
Stealth.update(0.05)
check("heat decays over time without nearby players", Stealth.heat() < 50 and Stealth.heat() > 0, tostring(Stealth.heat()))
Stealth.resetStats()
check("resetStats clears counters and heat", Stealth.heat() == 0 and Stealth.stats().scans == 0 and Stealth.stats().nearbySeen == 0)

------------------------------------------------------------------
-- Stealth cycle 3: disconnect detection
------------------------------------------------------------------
settings.Webhook = true
settings.WebhookLink = "https://discord.com/api/webhooks/9/cycle3"
settings.WebhookAlerts = true
Webhook.resetAlertLimits()
Webhook.clearQueue()
mock.spawned = {}
Players.GetPlayers = function()
	return {}
end
Ctx.state.running = true
Ctx.state.panic = false
Stealth.update(0.016)
check("disconnect detector starts from the local player state", Stealth.state.localWasPresent == true and Stealth.stats().disconnectAlerts == 0)
Players.LocalPlayer = nil
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("losing the local player raises a disconnect alert", Stealth.stats().disconnectAlerts == 1 and Webhook.alerts.pending == 1, tostring(Webhook.alerts.pending))
local dcProblems = mock.runSpawned()
mock.spawned = {}
check("disconnect alert sends without errors", #dcProblems == 0 and Webhook.alerts.lastKind == "Disconnect", table.concat(dcProblems, " | ") .. " " .. tostring(Webhook.alerts.lastKind))
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("disconnect alert is sent only once per loss", Stealth.stats().disconnectAlerts == 1)
Players.LocalPlayer = localPlayer
Ctx.Util.refreshLocalPlayer()
Players.GetPlayers = function()
	return { localPlayer }
end
Stealth.state.lastProximityScan = -100
Stealth.update(0.016)
check("local player presence is restored after reconnect", Stealth.state.localWasPresent == true)
check("stealth destroy disconnects chat watches", Stealth.destroy() == true and next(Stealth.state.chatConnections) == nil)

------------------------------------------------------------------
-- Webhook cycle 3: bounded queue, retries and HTTP errors
------------------------------------------------------------------
Webhook.resetAlertLimits()
Webhook.clearQueue()
mock.spawned = {}
settings.WebhookRetries = nil
settings.WebhookRetryDelay = nil
settings.WebhookQueueSize = nil
settings.WebhookSummary = nil
check("queue defaults to capacity eight", Webhook.queueState().capacity == 8, tostring(Webhook.queueState().capacity))
settings.WebhookQueueSize = 1000
check("queue capacity clamps to 64", Webhook.queueState().capacity == 64, tostring(Webhook.queueState().capacity))
settings.WebhookQueueSize = 0
check("queue capacity clamps to 1", Webhook.queueState().capacity == 1, tostring(Webhook.queueState().capacity))
settings.WebhookQueueSize = 3
check("queue capacity follows WebhookQueueSize", Webhook.queueState().capacity == 3)

local sentBefore = Webhook.alerts.sent
for index = 1, 3 do
	Webhook.resetAlertLimits()
	local queued = Webhook.alert("RareDrop", "Drop " .. index, { "Mythical " .. index })
	check("queue accepts alert " .. index .. " below capacity", queued == true)
end
check("queue reports three pending alerts", Webhook.alerts.pending == 3 and Webhook.queueState().queued == 3, tostring(Webhook.alerts.pending))
Webhook.resetAlertLimits()
local droppedBefore = Webhook.alerts.dropped
local overflow = Webhook.alert("RareDrop", "Overflow", { "Mythical overflow" })
check("queue refuses an alert above capacity", overflow == false and Webhook.alerts.dropped == droppedBefore + 1)
local drainErrors = mock.runSpawned()
mock.spawned = {}
check("queued alerts drain after overflow", #drainErrors == 0 and Webhook.alerts.pending == 0 and Webhook.alerts.sent == sentBefore + 3, table.concat(drainErrors, " | "))
local afterDrain = Webhook.alert("RareDrop", "After overflow", { "Mythical after" })
check("a dropped alert does not consume the rate limit window", afterDrain == true and Webhook.alerts.pending == 1, tostring(afterDrain))
local cleared = Webhook.clearQueue()
check("clearQueue drops queued alerts and updates pending", cleared == 1 and Webhook.alerts.pending == 0 and Webhook.queueState().queued == 0)
local clearErrors = mock.runSpawned()
mock.spawned = {}
check("workers finish cleanly after clearQueue", #clearErrors == 0)

settings.WebhookQueueSize = 8
settings.WebhookRetries = 2
settings.WebhookRetryDelay = 0.05
Webhook.resetAlertLimits()
mock.spawned = {}
local requestsBefore = #requested
local sentBeforeRetry = Webhook.alerts.sent
local retriedBefore = Webhook.alerts.retried
local failedBeforeRetry = Webhook.alerts.failed
failRequests = 1
local queuedRetry = Webhook.alert("LevelUp", "Level 10", { "Level 9 -> 10" })
local retryErrors = mock.runSpawned()
mock.spawned = {}
local lastHistory = Webhook.alertHistory(1)[1]
check(
	"a failed send is retried and succeeds",
	queuedRetry == true and #retryErrors == 0 and Webhook.alerts.sent == sentBeforeRetry + 1
		and Webhook.alerts.retried == retriedBefore + 1 and Webhook.alerts.failed == failedBeforeRetry
		and #requested == requestsBefore + 2 and Webhook.alerts.pending == 0,
	table.concat(retryErrors, " | ") .. " sent=" .. tostring(Webhook.alerts.sent)
)
check("retry history records the attempt count", lastHistory ~= nil and lastHistory.kind == "LevelUp" and lastHistory.ok == true and lastHistory.attempts == 2, lastHistory and tostring(lastHistory.attempts))

settings.WebhookRetries = 0
Webhook.resetAlertLimits()
mock.spawned = {}
requestStatus = 500
local failedBefore = Webhook.alerts.failed
local queuedError = Webhook.alert("RollStop", "Roll stopped", { "Result: Mythical" })
local errorProblems = mock.runSpawned()
mock.spawned = {}
requestStatus = 200
check(
	"an HTTP error status counts as a failed alert",
	queuedError == true and #errorProblems == 0 and Webhook.alerts.failed == failedBefore + 1
		and Webhook.alerts.lastError == "HTTP 500" and Webhook.alerts.pending == 0,
	tostring(Webhook.alerts.lastError)
)

local failedBeforeSend = Webhook.alerts.failed
requestStatus = 503
local sendBad = Webhook.send("Bad", 1, {})
requestStatus = 200
local sendGood = Webhook.send("Good", 1, {})
check("Webhook.send rejects HTTP errors and accepts success", sendBad == false and sendGood == true and Webhook.alerts.failed == failedBeforeSend + 1, tostring(sendBad) .. "/" .. tostring(sendGood))

check(
	"new alert kinds have colors",
	Webhook.alertColor("ChestRare") == 16766720 and Webhook.alertColor("RaidPhase") == 10181046
		and Webhook.alertColor("SessionSummary") == 3447003 and Webhook.alertColor("Watchdog") == 15105570
)

------------------------------------------------------------------
-- Webhook cycle 3: periodic session summary
------------------------------------------------------------------
settings.WebhookSummaryInterval = 5
check("summary interval is clamped to 30 seconds", Webhook.summaryInfo().interval == 30, tostring(Webhook.summaryInfo().interval))
settings.WebhookSummaryInterval = 300
settings.WebhookSummary = false
Webhook.tick(1000)
settings.WebhookSummary = true
Webhook.resetAlertLimits()
mock.spawned = {}
local summaryText = Webhook.summaryText()
check("summary text includes session and alert counters", summaryText:find("Missions:", 1, true) ~= nil and summaryText:find("Alerts:", 1, true) ~= nil, summaryText)
local countBeforeSummary = Webhook.summaryInfo().count
check("summary tick waits for the interval", Webhook.tick(1200) == false and Webhook.tick(1299) == false and Webhook.summaryInfo().count == countBeforeSummary)
Webhook.resetAlertLimits()
local summaryTick = Webhook.tick(1301)
local summaryErrors = mock.runSpawned()
mock.spawned = {}
check(
	"summary tick sends the summary after the interval",
	summaryTick == true and Webhook.summaryInfo().count == countBeforeSummary + 1
		and Webhook.alerts.lastKind == "SessionSummary" and #summaryErrors == 0,
	table.concat(summaryErrors, " | ") .. " " .. tostring(Webhook.alerts.lastKind)
)
check("summary is rate limited by the interval", Webhook.tick(1400) == false and Webhook.summaryInfo().count == countBeforeSummary + 1)
settings.WebhookSummary = false
check("summary tick does nothing while the summary is off", Webhook.tick(9999) == false)
Webhook.resetAlertLimits()
check("emitSummary needs the toggle unless forced", Webhook.emitSummary(false) == false and Webhook.emitSummary(true) == true)
mock.runSpawned()
mock.spawned = {}
Webhook.resetAlertLimits()
Webhook.clearQueue()
settings.WebhookQueueSize = nil
settings.WebhookRetries = nil
settings.WebhookRetryDelay = nil
settings.WebhookSummaryInterval = nil

------------------------------------------------------------------
-- Panic cycle 3: countdown, confirm, restore toggles and audit
------------------------------------------------------------------
local Panic = load("../../src/Features/Panic")(Ctx)
Ctx.Panic = Panic
settings.Webhook = true
settings.WebhookLink = "https://discord.com/api/webhooks/9/cycle3"
settings.WebhookAlerts = true
settings.PanicHoldTime = 1
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
Ctx.state.requestServerHop = false
settings.AutoFarm = true
settings.AutoStart = true
settings.Kaitun = true
local stopCalls = 0
local handle = {
	Running = true,
	Stop = function()
		stopCalls = stopCalls + 1
		handle.Running = false
	end,
}
local inputService = game:GetService("UserInputService")
-- The shared mock signal keeps disconnected listeners, so this runner uses a
-- signal with a working Disconnect to test arm, disarm and re-arm.
local function trackedSignal()
	local listeners = {}
	local signal = {}
	function signal:Connect(callback)
		local entry = { callback = callback, disconnected = false }
		table.insert(listeners, entry)
		return {
			Disconnect = function()
				entry.disconnected = true
			end,
		}
	end
	function signal:Fire(...)
		for _, entry in ipairs(listeners) do
			if not entry.disconnected then
				pcall(entry.callback, ...)
			end
		end
	end
	return signal
end
inputService.InputBegan = trackedSignal()
local function pressPanic()
	inputService.InputBegan:Fire({ KeyCode = { Name = "End" } }, false)
end
check("panic arm works with the input service", Panic.arm(handle) == true and Panic.isListening() == true)
local stopBefore = stopCalls
pressPanic()
check("first panic press starts a countdown", Ctx.state.panic ~= true and Panic.pending() ~= nil and Panic.state.countdowns == 1 and stopCalls == stopBefore, tostring(Panic.pending()))
check("countdown press does not stop the suite yet", Panic.state.triggered ~= true)
check("cancel clears a pending countdown", Panic.cancel() == true and Panic.pending() == nil and Panic.cancel() == false)
pressPanic()
check("pending countdown is armed again", Panic.pending() ~= nil)
local pendingDeadline = Panic.state.pendingUntil
local ticked = Panic.tick(pendingDeadline + 0.01)
check("panic tick fires the countdown at its deadline", ticked == true and Ctx.state.panic == true and stopCalls == stopBefore + 1 and Panic.state.lastReason == "countdown", tostring(Panic.state.lastReason))
check("panic tick clears the pending countdown and disarms", Panic.pending() == nil and Panic.isListening() == false)

Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
settings.AutoFarm = true
settings.PanicHoldTime = 2
Panic.arm(handle)
pressPanic()
check("the first press arms the longer countdown", Panic.pending() ~= nil and Ctx.state.panic ~= true)
local stopBeforeConfirm = stopCalls
pressPanic()
check("a second panic press confirms immediately", Ctx.state.panic == true and stopCalls == stopBeforeConfirm + 1 and Panic.pending() == nil and Panic.state.lastReason == "key")

Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
settings.AutoFarm = true
settings.PanicHoldTime = 0
Panic.arm(handle)
local stopBeforeDirect = stopCalls
pressPanic()
check("with hold time zero a single press triggers panic", Ctx.state.panic == true and stopCalls == stopBeforeDirect + 1 and Panic.pending() == nil)

Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
local charRoot = localPlayer.Character:FindFirstChild("HumanoidRootPart")
charRoot.CanCollide = false
settings.PanicRestoreCharacter = false
settings.AutoFarm = true
Panic.trigger("test")
check("PanicRestoreCharacter false skips the character restore", charRoot.CanCollide == false and Panic.state.characterRestored == false and settings.AutoFarm == false)
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
settings.PanicRestoreCharacter = true
charRoot.CanCollide = false
settings.AutoFarm = true
Panic.trigger("test")
check("the character restore runs by default", charRoot.CanCollide == true and Panic.state.characterRestored == true and settings.AutoFarm == false)

Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
settings.AutoFarm = true
settings.AutoStart = true
settings.Kaitun = true
settings.AutoRoll = true
settings.AfkLoop = true
settings.RaidSolver = true
settings.AutoRejoin = true
settings.Humanizer = true
settings.PanicDisableAll = true
Panic.trigger("test")
local lastEntry = Panic.history(1)[1]
check("PanicDisableAll turns off extra automation toggles", settings.AutoRoll == false and settings.AfkLoop == false and settings.RaidSolver == false and settings.AutoRejoin == false and settings.Humanizer == true)
check("panic audit counts the disabled toggles", lastEntry ~= nil and lastEntry.disabled ~= nil and lastEntry.disabled >= 30, lastEntry and tostring(lastEntry.disabled))
settings.PanicDisableAll = false
settings.Humanizer = false

for _ = 1, 12 do
	Ctx.state.panic = false
	Ctx.state.pausedByStealth = false
	Ctx.state.running = true
	Panic.trigger("burst")
end
check("panic history is bounded to ten events", #Panic.history(100) == 10, tostring(#Panic.history(100)))
check("panic history can return the latest event", #Panic.history(1) == 1 and Panic.history(1)[1].reason == "burst")
check("panic history reports the trigger count", Panic.state.triggers >= 15, tostring(Panic.state.triggers))

files = {}
settings.PanicAuditLog = true
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
local writesBefore = Panic.state.auditWrites or 0
Panic.trigger("audit")
local logText = files[Panic.auditPath] or ""
check("panic audit log appends a line per panic", Panic.state.auditWrites == writesBefore + 1 and logText:find("panic player=Tester", 1, true) ~= nil and logText:find("reason=audit", 1, true) ~= nil, logText)
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
Panic.trigger("audit")
local secondLog = files[Panic.auditPath] or ""
local _, linesCount = secondLog:gsub("\n", "")
check("panic audit log keeps earlier lines", linesCount >= 2 and Panic.state.auditWrites == writesBefore + 2, tostring(linesCount))
settings.PanicAuditLog = false
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
Panic.trigger("quiet")
check("panic audit log is not written while the setting is off", Panic.state.auditWrites == writesBefore + 2)

local teleportService = game:GetService("TeleportService")
local rejoinCalls = 0
local rejoinArgs = nil
teleportService.TeleportToPlaceInstance = function(self, placeId, jobId, player)
	rejoinCalls = rejoinCalls + 1
	rejoinArgs = { placeId = placeId, jobId = jobId, player = player }
end
settings.PanicRejoin = true
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
local attemptsBefore = Panic.state.rejoinAttempts or 0
Panic.trigger("test")
local rejoinEntry = Panic.history(1)[1]
check(
	"emergency rejoin calls TeleportService when enabled",
	rejoinCalls == 1 and Panic.state.rejoinAttempts == attemptsBefore + 1 and Panic.state.lastRejoinOk == true
		and rejoinArgs ~= nil and rejoinArgs.placeId == game.PlaceId and rejoinArgs.jobId == game.JobId,
	tostring(Panic.state.lastRejoinError)
)
check("panic history records the rejoin result", rejoinEntry ~= nil and rejoinEntry.rejoin == true)
teleportService.TeleportToPlaceInstance = nil
Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
Panic.trigger("test")
local failEntry = Panic.history(1)[1]
check("emergency rejoin failure is reported cleanly", Panic.state.lastRejoinOk == false and Panic.state.lastRejoinError ~= nil and failEntry.rejoin == false and failEntry.rejoinError ~= nil)
settings.PanicRejoin = false

Ctx.state.panic = false
Ctx.state.pausedByStealth = false
Ctx.state.running = true
Webhook.resetAlertLimits()
Webhook.clearQueue()
mock.spawned = {}
Panic.trigger("alert")
local panicProblems = mock.runSpawned()
mock.spawned = {}
check(
	"panic sends its alert through the webhook queue",
	#panicProblems == 0 and Webhook.alerts.lastKind == "Panic" and Webhook.alerts.pending == 0,
	table.concat(panicProblems, " | ") .. " " .. tostring(Webhook.alerts.lastKind)
)

check("no errors were recorded", #(Ctx.state.testErrors or {}) == 0, table.concat(Ctx.state.testErrors or {}, " | "))

print("")
print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then
	error("agent 9 cycle 3 checks failed", 0)
end
