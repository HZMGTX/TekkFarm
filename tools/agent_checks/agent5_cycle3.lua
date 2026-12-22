-- Agent 5 (Evolution Cycle 3) check runner: AfkLoop and AutoStart.
-- Covers smart hop scoring, visited server memory, rejoin teleport targets,
-- rewards policy, drop sweep, idle nudge, lobby presets and hardening.
local mock = require("../robloxmock")()

local genv = {}
getgenv = function()
	return genv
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
warn = function() end
typeof = function(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end

local files = {}
writefile = function(path, data)
	files[path] = tostring(data)
	return true
end
readfile = function(path)
	if files[path] == nil then
		error("file not found: " .. tostring(path))
	end
	return files[path]
end
isfile = function(path)
	return files[path] ~= nil
end
delfile = function(path)
	files[path] = nil
	return true
end
makefolder = function()
	return true
end

local checks = 0
local failures = 0
local function check(name, condition, detail)
	checks = checks + 1
	if condition then
		print("  ok   " .. name)
	else
		failures = failures + 1
		print("  FAIL " .. name .. (detail and (" -> " .. tostring(detail)) or ""))
	end
end

local function loadModule(path)
	local factory = require(path)
	setfenv(factory, getfenv(0))
	return factory
end

local function waitSeconds(seconds)
	local started = os.clock()
	while os.clock() - started < seconds do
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
Ctx.Stealth = { shouldPause = function() return false end }
Ctx.Webhook = { alert = function() end }

local AutoStart = loadModule("../../src/Features/AutoStart")(Ctx)
Ctx.AutoStart = AutoStart
local AfkLoop = loadModule("../../src/Features/AfkLoop")(Ctx)
Ctx.AfkLoop = AfkLoop

local settings = Ctx.Config.Get()
local Players = mock.services.Players
local localPlayer = Players.LocalPlayer
local teleportService = mock.services.TeleportService
local originalGetPlayers = Players.GetPlayers
local originalHttpGet = game.HttpGet
local originalDecode = Ctx.Util.jsonDecode
local originalClick = Ctx.Util.click
local originalRewardsVisible = Ctx.GameUI.rewardsVisible
local originalFind = Ctx.GameUI.find
local originalOpenMenu = Ctx.GameUI.openMenu
local originalClickFirst = Ctx.GameUI.clickFirst
local originalFindClickables = Ctx.GameUI.findClickables

-- API surface.
local missing = {}
for _, name in ipairs({
	"update", "hop", "collectDrops", "antiStuck", "handleStillPlaying", "continueRewards",
	"handleRejoin", "joinLobby", "currentPing", "rememberServer", "isVisited", "visitedCount",
	"history", "clearHopHistory", "hopSummary", "nudgeIdle", "scoreServer", "rankServers",
	"rejoinTarget", "teleportRejoin", "hopReason", "resetPrivateServerAttempts",
}) do
	if type(AfkLoop[name]) ~= "function" then
		table.insert(missing, name)
	end
end
check("AfkLoop exports the cycle 3 API", #missing == 0, table.concat(missing, ","))
local missingAuto = {}
for _, name in ipairs({ "presetNames", "presetInfo", "effectiveSettings", "startMission", "startRaid", "update", "difficulty" }) do
	if type(AutoStart[name]) ~= "function" then
		table.insert(missingAuto, name)
	end
end
check("AutoStart exports the cycle 3 API", #missingAuto == 0, table.concat(missingAuto, ","))

------------------------------------------------------------------
-- Teleport and server list stubs
------------------------------------------------------------------

local teleportCalls = {}
teleportService.TeleportToPlaceInstance = function(_, placeId, jobId, player)
	table.insert(teleportCalls, { kind = "instance", jobId = jobId, placeId = placeId })
end
teleportService.TeleportToPrivateServer = function(_, placeId, code, players)
	table.insert(teleportCalls, { kind = "private", code = code, placeId = placeId })
end
teleportService.Teleport = function(_, placeId, player)
	table.insert(teleportCalls, { kind = "place", placeId = placeId })
end
game.HttpGet = function()
	return "servers"
end
local serverList = {}
Ctx.Util.jsonDecode = function()
	return { data = serverList }
end

------------------------------------------------------------------
-- Smart hop scoring
------------------------------------------------------------------

local servers = {
	{ id = "srv-a", playing = 1, maxPlayers = 10, ping = 400 },
	{ id = "srv-b", playing = 3, maxPlayers = 10, ping = 50 },
	{ id = "srv-c", playing = 9, maxPlayers = 10, ping = 40 },
	{ id = "mock", playing = 0, maxPlayers = 10, ping = 5 },
}
settings.ServerHopMode = "Lowest Players"
settings.SmartHopScoring = true
settings.HopAvoidVisited = false
settings.HopPingCheck = false
settings.HopPingWeight = 4
AfkLoop.clearHopHistory()
local rankedWeighted = AfkLoop.rankServers(servers, settings)
check(
	"smart scoring ranks a balanced fast server first and skips the current job",
	rankedWeighted[1] ~= nil and rankedWeighted[1].server.id == "srv-b" and #rankedWeighted == 3,
	tostring(rankedWeighted[1] and rankedWeighted[1].server.id) .. " n=" .. tostring(#rankedWeighted)
)
settings.HopPingWeight = 0
local rankedQuiet = AfkLoop.rankServers(servers, settings)
check(
	"smart scoring with zero ping weight prefers the most quiet server",
	rankedQuiet[1] ~= nil and rankedQuiet[1].server.id == "srv-a",
	tostring(rankedQuiet[1] and rankedQuiet[1].server.id)
)
settings.HopPingWeight = 2
settings.ServerHopMode = "Active Event"
local rankedEvent = AfkLoop.rankServers(servers, settings)
check("active event scoring prefers the fullest server", rankedEvent[1] ~= nil and rankedEvent[1].server.id == "srv-c", tostring(rankedEvent[1] and rankedEvent[1].server.id))
settings.ServerHopMode = "Lowest Ping"
local rankedPing = AfkLoop.rankServers(servers, settings)
check("lowest ping scoring prefers the lowest ping server", rankedPing[1] ~= nil and rankedPing[1].server.id == "srv-b", tostring(rankedPing[1] and rankedPing[1].server.id))
settings.ServerHopMode = "Lowest Players"
settings.HopPingWeight = 4
local scoreA = AfkLoop.scoreServer(servers[1], "Lowest Players", settings)
local scoreB = AfkLoop.scoreServer(servers[2], "Lowest Players", settings)
check("scoreServer returns lower scores for better servers", type(scoreA) == "number" and type(scoreB) == "number" and scoreB < scoreA, tostring(scoreA) .. "/" .. tostring(scoreB))

teleportCalls = {}
serverList = servers
AfkLoop.state.lastHopAt = 0
AfkLoop.state.hopBlockedUntil = 0
settings.HopCooldown = 6
settings.ServerHopMaxPlayers = 20
settings.HopPingCheck = false
local hopSmartOk = AfkLoop.hop("smart")
check(
	"hop uses smart scoring when enabled",
	hopSmartOk == true and #teleportCalls == 1 and teleportCalls[1].jobId == "srv-b",
	tostring(hopSmartOk) .. "/" .. tostring(teleportCalls[1] and teleportCalls[1].jobId)
)
check(
	"a successful hop is remembered in the history",
	AfkLoop.state.lastHopServer ~= nil and AfkLoop.state.lastHopServer.id == "srv-b" and AfkLoop.state.hopVisits >= 1 and #AfkLoop.history() >= 1
)
check("a successful hop marks the server as visited", AfkLoop.isVisited("srv-b") == true)
local summary = AfkLoop.hopSummary()
check("hopSummary reports the hop counters", summary:find("Hops:", 1, true) ~= nil and summary:find("srv-b", 1, true) ~= nil, summary)

------------------------------------------------------------------
-- Visited server memory
------------------------------------------------------------------

teleportCalls = {}
AfkLoop.state.lastHopAt = 0
settings.HopAvoidVisited = true
settings.HopBlacklistMinutes = 15
local hopAvoidOk = AfkLoop.hop("avoid")
check(
	"hop skips recently visited servers",
	hopAvoidOk == true and #teleportCalls == 1 and teleportCalls[1].jobId == "srv-a",
	tostring(hopAvoidOk) .. "/" .. tostring(teleportCalls[1] and teleportCalls[1].jobId)
)
teleportCalls = {}
AfkLoop.state.lastHopAt = 0
local hopAvoidAgain = AfkLoop.hop("avoid again")
check(
	"the visited memory accumulates across hops",
	hopAvoidAgain == true and #teleportCalls == 1 and teleportCalls[1].jobId == "srv-c",
	tostring(teleportCalls[1] and teleportCalls[1].jobId)
)
teleportCalls = {}
AfkLoop.state.lastHopAt = 0
local hopAllVisited = AfkLoop.hop("all visited")
check(
	"hop ignores the visited memory when every server was visited",
	hopAllVisited == true and #teleportCalls == 1 and teleportCalls[1].jobId == "srv-b",
	tostring(hopAllVisited) .. "/" .. tostring(teleportCalls[1] and teleportCalls[1].jobId)
)
AfkLoop.state.visited["srv-b"] = os.time() - 3600
check(
	"a visit expires after HopBlacklistMinutes",
	AfkLoop.isVisited("srv-b", 15) == false and AfkLoop.state.visited["srv-b"] == nil
)
AfkLoop.clearHopHistory()
check(
	"clearHopHistory empties the memory and history",
	AfkLoop.visitedCount() == 0 and #AfkLoop.history() == 0 and AfkLoop.state.lastHopServer == nil and files["AOTRSuite/hop-history.txt"] == nil
)
files["AOTRSuite/hop-history.txt"] = "srv-x|" .. tostring(os.time())
AfkLoop.state.visitedLoaded = false
AfkLoop.state.visited = {}
check("server visits are loaded from disk", AfkLoop.isVisited("srv-x", 15) == true and AfkLoop.visitedCount() == 1)
AfkLoop.clearHopHistory()
settings.HopBlacklistSize = 2
AfkLoop.rememberServer("cap-1", { reason = "test" })
AfkLoop.rememberServer("cap-2", { reason = "test" })
AfkLoop.rememberServer("cap-3", { reason = "test" })
check("the visited list is capped by HopBlacklistSize", AfkLoop.visitedCount() == 2, tostring(AfkLoop.visitedCount()))
check(
	"the visited list is written to disk",
	type(files["AOTRSuite/hop-history.txt"]) == "string" and files["AOTRSuite/hop-history.txt"]:find("cap-", 1, true) ~= nil,
	tostring(files["AOTRSuite/hop-history.txt"])
)
settings.HopBlacklistSize = 12
AfkLoop.clearHopHistory()
settings.HopAvoidVisited = false

------------------------------------------------------------------
-- Hop reason
------------------------------------------------------------------

AfkLoop.state.leaveRequested = false
settings.ServerHopMaxPlayers = 3
settings.HopOnLowPlayers = true
settings.HopMinPlayers = 3
settings.HopPingCheck = false
check("hopReason reports low population when below HopMinPlayers", AfkLoop.hopReason(settings) == "lowpop", tostring(AfkLoop.hopReason(settings)))
settings.HopMinPlayers = 1
check("hopReason stays quiet when the population is enough", AfkLoop.hopReason(settings) == nil, tostring(AfkLoop.hopReason(settings)))
settings.HopOnLowPlayers = false
AfkLoop.state.leaveRequested = true
check("hopReason reports leave when a leave was requested", AfkLoop.hopReason(settings) == "leave")
AfkLoop.state.leaveRequested = false
Players.GetPlayers = function()
	return { localPlayer, { Name = "P2" }, { Name = "P3" }, { Name = "P4" }, { Name = "P5" } }
end
settings.HopMinPlayers = 0
check("hopReason reports population when too many other players are present", AfkLoop.hopReason(settings) == "population", tostring(AfkLoop.hopReason(settings)))
Players.GetPlayers = originalGetPlayers
mock.services.Stats = {
	Network = { ServerStatsItem = { ["Data Ping"] = { GetValueString = function() return "410" end } } },
}
AfkLoop.currentPing(true)
settings.HopPingCheck = true
settings.MaxPing = 250
check("hopReason reports ping when the server is above MaxPing", AfkLoop.hopReason(settings) == "ping", tostring(AfkLoop.hopReason(settings)))
mock.services.Stats = nil
AfkLoop.state.lastPing = nil
AfkLoop.state.lastPingAt = 0
settings.HopPingCheck = false

------------------------------------------------------------------
-- Rejoin teleport targets
------------------------------------------------------------------

local targetPrivate, codePrivate = AfkLoop.rejoinTarget({ RejoinTarget = "Private Server If Set", PrivateServerCode = " abc123 " })
check("rejoinTarget picks the private server when a code is set", targetPrivate == "private" and codePrivate == "abc123", tostring(targetPrivate) .. "/" .. tostring(codePrivate))
local targetDash = AfkLoop.rejoinTarget({ RejoinTarget = "Private Server If Set", PrivateServerCode = "-" })
check("rejoinTarget falls back to the public server for the dash code", targetDash == "public")
local targetBest = AfkLoop.rejoinTarget({ RejoinTarget = "Best Server" })
check("rejoinTarget picks the best server policy", targetBest == "best")
local targetPublic = AfkLoop.rejoinTarget({})
check("rejoinTarget defaults to the public server", targetPublic == "public")

teleportCalls = {}
settings.RejoinTarget = "Private Server If Set"
settings.PrivateServerCode = "priv-777"
AfkLoop.state.privateServerAttempts = 0
local privOk, privMessage = AfkLoop.teleportRejoin(localPlayer)
check(
	"teleportRejoin uses the private server when configured",
	privOk == true and privMessage == "Private server teleport started." and #teleportCalls == 1
		and teleportCalls[1].kind == "private" and teleportCalls[1].code == "priv-777" and AfkLoop.state.privateServerAttempts == 1,
	tostring(privOk) .. "/" .. tostring(privMessage)
)

teleportCalls = {}
serverList = servers
settings.RejoinTarget = "Best Server"
settings.HopAvoidVisited = false
settings.SmartHopScoring = true
settings.ServerHopMode = "Lowest Players"
settings.HopPingWeight = 4
settings.HopPingCheck = false
settings.ServerHopMaxPlayers = 20
local bestOk, bestMessage = AfkLoop.teleportRejoin(localPlayer)
check(
	"teleportRejoin picks the best listed server",
	bestOk == true and bestMessage == "Best server teleport started." and #teleportCalls == 1
		and teleportCalls[1].kind == "instance" and teleportCalls[1].jobId == "srv-b",
	tostring(bestOk) .. "/" .. tostring(bestMessage) .. "/" .. tostring(teleportCalls[1] and teleportCalls[1].jobId)
)

settings.RejoinTarget = "Public Server"
teleportCalls = {}
teleportService.Teleport = function()
	error("teleport blocked")
end
local failOk, failMessage = AfkLoop.teleportRejoin(localPlayer)
check("teleportRejoin reports failure when every teleport fails", failOk == false and failMessage == "teleport failed", tostring(failOk) .. "/" .. tostring(failMessage))
teleportService.Teleport = function(_, placeId, player)
	table.insert(teleportCalls, { kind = "place", placeId = placeId })
end
local publicOk, publicMessage = AfkLoop.teleportRejoin(localPlayer)
check(
	"teleportRejoin falls back to a fresh public server",
	publicOk == true and publicMessage == "Fallback teleport started." and teleportCalls[1] and teleportCalls[1].kind == "place",
	tostring(publicOk) .. "/" .. tostring(publicMessage)
)
settings.RejoinTarget = nil

------------------------------------------------------------------
-- Rewards policy
------------------------------------------------------------------

local playerGui = mock.Instance.new("PlayerGui", "PlayerGui")
playerGui.Parent = localPlayer
local interface = mock.Instance.new("Folder", "Interface")
interface.Parent = playerGui
local rewards = mock.Instance.new("Frame", "Rewards")
rewards.Visible = true
rewards.Parent = interface
local nextButton = mock.Instance.new("TextButton", "NextStageButton")
nextButton.Text = "Next Stage"
nextButton.Parent = rewards
local retryButton = mock.Instance.new("TextButton", "RetryButton")
retryButton.Text = "Retry"
retryButton.Parent = rewards

local clicks = {}
Ctx.Util.click = function(target)
	local name = "?"
	pcall(function()
		name = tostring(target.Name or target.Text or "?")
	end)
	table.insert(clicks, name)
	return true
end
local function clicked(name)
	for _, entry in ipairs(clicks) do
		if entry == name then
			return true
		end
	end
	return false
end

settings.NextStagePolicy = nil
clicks = {}
local defaultRewards = AfkLoop.continueRewards()
check("the default rewards policy clicks Next first", defaultRewards == true and AfkLoop.state.lastRewardsAction == "next" and clicked("NextStageButton") == true and clicked("RetryButton") == false, table.concat(clicks, ","))
settings.NextStagePolicy = "Always Retry"
clicks = {}
waitSeconds(2.1)
local retryRewards = AfkLoop.continueRewards()
check("Always Retry only clicks Retry", retryRewards == true and AfkLoop.state.lastRewardsAction == "retry" and clicked("RetryButton") == true and clicked("NextStageButton") == false, table.concat(clicks, ","))
settings.NextStagePolicy = "Always Next"
clicks = {}
waitSeconds(2.1)
local nextRewards = AfkLoop.continueRewards()
check("Always Next only clicks Next", nextRewards == true and AfkLoop.state.lastRewardsAction == "next" and clicked("NextStageButton") == true and clicked("RetryButton") == false, table.concat(clicks, ","))
nextButton.Visible = false
settings.NextStagePolicy = "Stop If No Next"
clicks = {}
waitSeconds(2.1)
local stopRewards = AfkLoop.continueRewards()
check("Stop If No Next does nothing when there is no Next button", stopRewards == false and #clicks == 0, table.concat(clicks, ","))
nextButton.Visible = true
nextButton.Visible = false
settings.NextStagePolicy = "Always Retry"
clicks = {}
waitSeconds(2.1)
local retryFallback = AfkLoop.continueRewards()
check("Always Retry still works without a Next button", retryFallback == true and clicked("RetryButton") == true, table.concat(clicks, ","))
nextButton.Visible = true
settings.NextStagePolicy = nil

------------------------------------------------------------------
-- Idle nudge
------------------------------------------------------------------

settings.IdleNudge = true
settings.IdleNudgeInterval = 60
AfkLoop.state.lastIdleNudge = 0
local idleBefore = AfkLoop.state.idleNudges
local nudgeOne = AfkLoop.nudgeIdle(false)
local nudgeTwo = AfkLoop.nudgeIdle(false)
local nudgeForced = AfkLoop.nudgeIdle(true)
check(
	"idle nudge taps a key and respects its interval",
	nudgeOne == true and nudgeTwo == false and nudgeForced == true and AfkLoop.state.idleNudges == idleBefore + 2,
	tostring(nudgeOne) .. "/" .. tostring(nudgeTwo) .. "/" .. tostring(nudgeForced)
)
settings.IdleNudge = false
check("idle nudge is off when disabled", AfkLoop.nudgeIdle(true) == false)
AfkLoop.state.lastIdleNudge = 0

------------------------------------------------------------------
-- Drop sweep
------------------------------------------------------------------

local character = localPlayer.Character
local root = character:FindFirstChild("HumanoidRootPart")
root.Position = Vector3.new(0, 0, 0)
root.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
Ctx.state.target = nil
local dropOne = mock.Instance.new("BasePart", "Drop")
dropOne.Position = Vector3.new(0, 0, 50)
dropOne.Parent = mock.Workspace
local dropTwo = mock.Instance.new("BasePart", "LootOrb")
dropTwo.Position = Vector3.new(40, 0, 0)
dropTwo.Parent = mock.Workspace
settings.AutoCollectDrops = true
settings.DropMagnetRadius = 200
settings.DropSweepCount = 2
settings.DropMagnetStrength = 150
waitSeconds(1.1)
local swept = AfkLoop.collectDrops()
local sweptVelocity = root.AssemblyLinearVelocity
check(
	"the drop sweep pulls several drops at once",
	swept == 2 and sweptVelocity.X > 0 and sweptVelocity.Z > 0,
	tostring(swept) .. " x=" .. tostring(sweptVelocity.X) .. " z=" .. tostring(sweptVelocity.Z)
)
dropTwo:Destroy()
root.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
settings.DropSweepCount = 1
settings.DropMagnetStrength = 120
waitSeconds(1.1)
local single = AfkLoop.collectDrops()
local singleVelocity = root.AssemblyLinearVelocity
check(
	"a single drop sweep uses DropMagnetStrength with distance falloff",
	single == 1 and singleVelocity.Z > 90 and singleVelocity.Z < 120,
	tostring(single) .. " z=" .. tostring(singleVelocity.Z)
)
local dropFolder = mock.Instance.new("Folder", "Drops")
dropFolder.Parent = mock.Workspace
local nestedDrop = mock.Instance.new("BasePart", "Part")
nestedDrop.Position = Vector3.new(0, 0, 60)
nestedDrop.Parent = dropFolder
waitSeconds(1.1)
local nestedCount = AfkLoop.collectDrops()
check("drops inside a Drops folder are collected", nestedCount == 1, tostring(nestedCount))
dropOne:Destroy()
dropFolder:Destroy()
settings.AutoCollectDrops = false
settings.DropSweepCount = nil
settings.DropMagnetStrength = nil
settings.DropMagnetRadius = nil

------------------------------------------------------------------
-- Lobby presets and AutoStart
------------------------------------------------------------------

local function node(parent, class, name, text)
	local item = mock.Instance.new(class, name)
	if text then
		item.Text = text
	end
	item.Parent = parent
	return item
end

-- The Gear Up lobby in the layout of the live game (see the header of
-- src/Features/AutoStart.lua): PLAY tile, Prompt, the mission and raid
-- screens with difficulty arrows and a gated CREATE button, then the Info
-- screen with its modifiers panel and START.
local LADDER = { "Easy", "Normal", "Hard", "Severe", "Aberrant", "Freedom" }
local gear = node(interface, "Frame", "Gear_Up")
local gearMission = node(gear, "Frame", "Mission")
local gearMissionMain = node(gearMission, "Frame", "Main")
local playTile = node(gearMissionMain, "TextButton", "Interact", "PLAY")

local missions = node(interface, "Folder", "Missions")
local prompt = node(missions, "Frame", "Prompt")
prompt.Visible = false
local selection = node(prompt, "Frame", "Selection")
local promptMission = node(selection, "Frame", "Missions")
local promptMissionButton = node(promptMission, "TextButton", "Interact")
local promptRaid = node(selection, "Frame", "Raids")
local promptRaidButton = node(promptRaid, "TextButton", "Interact")

local missionScreen = node(missions, "Frame", "Missions")
missionScreen.Visible = false
local screenMain = node(missionScreen, "Frame", "Main")
local maps = node(node(screenMain, "Frame", "Maps"), "Frame", "Maps")
local mapIcons = {}
for _, mapName in ipairs({ "Shiganshina", "Trost" }) do
	local tile = node(maps, "Frame", mapName .. "_Missions")
	mapIcons[mapName] = node(tile, "ImageButton", "Icon", mapName)
end
local screenInfoMain = node(node(screenMain, "Frame", "Info"), "Frame", "Main")
local mapDifficulty = node(screenInfoMain, "Frame", "Difficulty")
local mapLabels = node(mapDifficulty, "Frame", "Difficulties")
local mapDifficultyLabels = {}
for _, name in ipairs(LADDER) do
	local label = node(mapLabels, "TextLabel", name, name)
	label.Visible = name == "Easy"
	mapDifficultyLabels[name] = label
end
local forward = node(mapDifficulty, "TextButton", "Forward_Missions")
local backward = node(mapDifficulty, "TextButton", "Backward_Missions")
local createButton = node(node(screenInfoMain, "Frame", "Buttons"), "TextButton", "Creation_Missions", "CREATE")
createButton.Visible = false

local raidScreen = node(missions, "Frame", "Raids")
raidScreen.Visible = false
local raidMain = node(raidScreen, "Frame", "Main")
local raidMaps = node(node(raidMain, "Frame", "Maps"), "Frame", "Maps")
local raidTile = node(raidMaps, "Frame", "Shiganshina_Raids")
local raidIcon = node(raidTile, "ImageButton", "Icon", "Shiganshina")
local raidInfoMain = node(node(raidMain, "Frame", "Info"), "Frame", "Main")
local raidDifficulty = node(raidInfoMain, "Frame", "Difficulty")
local raidLabels = node(raidDifficulty, "Frame", "Difficulties")
for _, name in ipairs({ "Hard", "Severe", "Aberrant", "Freedom" }) do
	local label = node(raidLabels, "TextLabel", name, name)
	label.Visible = name == "Hard"
end
node(raidDifficulty, "TextButton", "Forward_Raids")
node(raidDifficulty, "TextButton", "Backward_Raids")
local raidCreation = node(node(raidInfoMain, "Frame", "Buttons"), "TextButton", "Creation_Raids", "CREATE")

local info = node(missions, "Frame", "Info")
info.Visible = false
local infoMain = node(info, "Frame", "Main")
local infoInfo = node(infoMain, "Frame", "Info")
local infoDifficulty = node(infoInfo, "Frame", "Difficulty")
for _, name in ipairs(LADDER) do
	local label = node(infoDifficulty, "TextLabel", name, name)
	label.Visible = name == "Easy"
end
node(infoInfo, "TextLabel", "Map", "SHIGANSHINA")
local infoInner = node(infoInfo, "Frame", "Main")
local infoButtons = node(infoInner, "Frame", "Info_Buttons")
local leaveButton = node(infoButtons, "TextButton", "Left", "LEAVE")
local modifyButton = node(infoButtons, "TextButton", "Modify", "MODIFIERS")
local beginButton = node(infoButtons, "TextButton", "Begin", "START")
beginButton.Visible = false
local modifiersPanel = node(infoInfo, "Frame", "Modifiers")
modifiersPanel.Visible = false
local options = node(modifiersPanel, "Frame", "Options")
local optionButtons = {}
for _, tag in ipairs({ "Fog", "Nightmare", "Glass Cannon", "Time Trial" }) do
	local option = node(options, "Frame", tag)
	optionButtons[tag] = node(option, "TextButton", "Interact", tag)
end
local modifiersReturn = node(node(modifiersPanel, "Frame", "Modifiers_Buttons"), "TextButton", "Modifiers_Return", "Return")

-- Profile of this check: Easy, Normal and Hard are unlocked.
local unlocked = { Easy = true, Normal = true, Hard = true }
local lobby = { clicks = {}, modifiers = {}, difficulty = nil, selectedMap = nil, raidMenu = false }
local function bestUnlocked()
	local best = LADDER[1]
	for _, name in ipairs(LADDER) do
		if unlocked[name] then
			best = name
		end
	end
	return best
end
local function refreshMission()
	local index = nil
	for position, name in ipairs(LADDER) do
		if name == lobby.difficulty then
			index = position
		end
		mapDifficultyLabels[name].Visible = name == lobby.difficulty
	end
	-- Freedom needs Prestige 3+: the forward arrow stops at Aberrant.
	forward.Visible = index ~= nil and LADDER[index + 1] ~= nil and LADDER[index + 1] ~= "Freedom"
	backward.Visible = index ~= nil and LADDER[index - 1] ~= nil
	createButton.Visible = lobby.selectedMap ~= nil and unlocked[lobby.difficulty] == true
end
Ctx.Util.click = function(target)
	table.insert(lobby.clicks, tostring(target.Name or "?"))
	if target == playTile then
		prompt.Visible = true
	elseif target == promptMissionButton then
		prompt.Visible = false
		missionScreen.Visible = true
	elseif target == promptRaidButton then
		prompt.Visible = false
		raidScreen.Visible = true
		lobby.raidMenu = true
	elseif target == mapIcons.Trost or target == mapIcons.Shiganshina then
		lobby.selectedMap = target.Parent.Name:gsub("_Missions$", "")
		lobby.difficulty = bestUnlocked()
		refreshMission()
	elseif target == forward and forward.Visible then
		for position, name in ipairs(LADDER) do
			if name == lobby.difficulty then
				lobby.difficulty = LADDER[position + 1]
				break
			end
		end
		refreshMission()
	elseif target == backward and backward.Visible then
		for position, name in ipairs(LADDER) do
			if name == lobby.difficulty then
				lobby.difficulty = LADDER[position - 1]
				break
			end
		end
		refreshMission()
	elseif target == createButton or target == raidCreation then
		missionScreen.Visible = false
		raidScreen.Visible = false
		info.Visible = true
		beginButton.Visible = true
	elseif target == leaveButton then
		info.Visible = false
		beginButton.Visible = false
	elseif target == modifyButton then
		modifiersPanel.Visible = true
	elseif target == modifiersReturn then
		modifiersPanel.Visible = false
	else
		for tag, button in pairs(optionButtons) do
			if target == button then
				lobby.modifiers[tag] = true
			end
		end
	end
	return true
end
local function lobbyClicked(name)
	for _, entry in ipairs(lobby.clicks) do
		if entry == name then
			return true
		end
	end
	return false
end

local names = AutoStart.presetNames()
check("presetNames lists the lobby presets", #names == 4 and names[1] == "Custom" and names[2] == "Speed Mission" and names[4] == "Chill Mission", table.concat(names, ","))
check("presetInfo returns nil for Custom and a table for a named preset", AutoStart.presetInfo("Custom") == nil and type(AutoStart.presetInfo("Chill Mission")) == "table")
local presetCopy = AutoStart.presetInfo("Hard Raid")
presetCopy.AutoStartModifiers[1] = "changed"
check("presetInfo returns a copy", AutoStart.presetInfo("Hard Raid").AutoStartModifiers[1] == "Nightmare")

local base = {
	LobbyPreset = "Chill Mission",
	AutoStartMap = "Shiganshina",
	AutoStartDifficulty = "Hardest (w/ Freedom)",
	AutoStartModifiers = { "Fog" },
}
local effective = AutoStart.effectiveSettings(base)
check(
	"effectiveSettings overlays the lobby preset without touching the config",
	effective.AutoStartMap == "Trost" and effective.AutoStartObjective == "Clear" and effective.AutoStartDifficulty == "Normal"
		and #effective.AutoStartModifiers == 0 and base.AutoStartMap == "Shiganshina" and #base.AutoStartModifiers == 1
)
local hardRaid = AutoStart.effectiveSettings({ LobbyPreset = "Hard Raid", AutoStartType = "Missions" })
check("the Hard Raid preset switches to a raid with hard modifiers", hardRaid.AutoStartType == "Raids" and hardRaid.AutoStartDifficulty == "Hardest (w/ Freedom)" and #hardRaid.AutoStartModifiers == 3)
local speedMission = AutoStart.effectiveSettings({ LobbyPreset = "Speed Mission" })
check("the Speed Mission preset selects a fast mission", speedMission.AutoStartType == "Missions" and speedMission.AutoStartMap == "Shiganshina" and speedMission.AutoStartDifficulty == "Hard" and #speedMission.AutoStartModifiers == 0)
local customCopy = AutoStart.effectiveSettings({ LobbyPreset = "Custom", AutoStartMap = "Utgard" })
check("the Custom preset keeps the configured values", customCopy.AutoStartMap == "Utgard")

settings.LobbyPreset = "Chill Mission"
settings.AutoStartMap = "Shiganshina"
settings.AutoStartObjective = "Breach"
settings.AutoStartDifficulty = "Hardest (w/ Freedom)"
settings.AutoStartModifiers = { "Fog" }
lobby.clicks = {}
lobby.modifiers = {}
local presetOk = AutoStart.startMission()
check(
	"the lobby preset starts its mission setup on the configured map and difficulty",
	presetOk == true and lobby.selectedMap == "Trost" and lobby.difficulty == "Normal"
		and lobbyClicked("Creation_Missions") == true and lobbyClicked("Begin") == true,
	table.concat(lobby.clicks, ",") .. " " .. tostring(AutoStart.state.lastError)
)
check(
	"the lobby preset does not touch the configured modifiers or map",
	lobby.modifiers.Fog == nil and lobbyClicked("Modifiers_Return") == false and lobbyClicked("Icon") == true,
	table.concat(lobby.clicks, ",")
)
settings.LobbyPreset = "Custom"
settings.AutoStartMap = "Shiganshina"
settings.AutoStartDifficulty = "Hard"
settings.AutoStartModifiers = { "Nightmare", "Fog" }
lobby.clicks = {}
lobby.modifiers = {}
local customOk = AutoStart.startMission()
check(
	"the custom lobby settings use the exact difficulty and modifiers",
	customOk == true and lobby.selectedMap == "Shiganshina" and lobby.difficulty == "Hard"
		and lobby.modifiers.Nightmare == true and lobby.modifiers.Fog == true,
	table.concat(lobby.clicks, ",") .. " " .. tostring(AutoStart.state.lastError)
)
settings.AutoStartModifiers = {}
settings.PlayBoostedMap = true
lobby.clicks = {}
lobby.modifiers = {}
local boostedOk = AutoStart.startMission()
check("PlayBoostedMap falls back to the configured map when no boost exists", boostedOk == true and lobby.selectedMap == "Shiganshina" and lobbyClicked("Icon") == true, table.concat(lobby.clicks, ","))
local boostChild = node(maps, "Frame", "BoostMap_Missions", nil)
node(boostChild, "Frame", "Boost")
lobby.clicks = {}
lobby.modifiers = {}
local boostedPick = AutoStart.startMission()
check("PlayBoostedMap picks a boosted map when one exists", boostedPick == true and lobbyClicked("BoostMap_Missions") == true, table.concat(lobby.clicks, ","))
boostChild:Destroy()
settings.PlayBoostedMap = false

Ctx.Safety.inMission = function()
	return false
end
settings.AutoStart = false
AutoStart.update()
check("AutoStart.update stays idle while AutoStart is off", AutoStart.state.running == false and AutoStart.state.lastRun == 0)
settings.AutoStart = true
settings.AutoStartType = "Missions"
settings.AutoStartMap = "Shiganshina"
settings.AutoStartDifficulty = "Hard"
settings.AutoStartModifiers = {}
settings.AutoSelectSlot = false
lobby.clicks = {}
lobby.modifiers = {}
local missionsBefore = Ctx.Stats.session.missions or 0
AutoStart.update()
check(
	"AutoStart.update starts a mission and counts the session",
	AutoStart.state.running == true and lobbyClicked("Begin") == true and (Ctx.Stats.session.missions or 0) == missionsBefore + 1,
	table.concat(lobby.clicks, ",") .. " running=" .. tostring(AutoStart.state.running)
)
settings.AutoStart = false
AutoStart.update()
check("AutoStart.update resets its timer when switched off", AutoStart.state.running == false and AutoStart.state.lastRun == 0)
lobby.clicks = {}
lobby.modifiers = {}
settings.AutoStartType = "Raids"
settings.AutoStartDifficulty = "Hard"
local raidOk = AutoStart.startRaid()
check("startRaid opens the raid screen on the map, sets the difficulty and begins", raidOk == true and lobby.raidMenu == true and lobbyClicked("Icon") == true and lobbyClicked("Begin") == true, table.concat(lobby.clicks, ",") .. " " .. tostring(AutoStart.state.lastError))

Ctx.GameUI.find = function()
	error("ui gone")
end
Ctx.GameUI.openMenu = function()
	error("ui gone")
end
Ctx.GameUI.findClickables = function()
	error("ui gone")
end
Ctx.GameUI.clickFirst = function()
	error("ui gone")
end
local brokenOk, brokenResult = pcall(AutoStart.startMission)
Ctx.GameUI.find = originalFind
Ctx.GameUI.openMenu = originalOpenMenu
Ctx.GameUI.findClickables = originalFindClickables
Ctx.GameUI.clickFirst = originalClickFirst
check(
	"startMission returns false and never throws when the interface errors",
	brokenOk == true and brokenResult == false and type(AutoStart.state.lastError) == "string",
	tostring(brokenOk) .. "/" .. tostring(brokenResult) .. "/" .. tostring(AutoStart.state.lastError)
)

------------------------------------------------------------------
-- Lobby join and update integration
------------------------------------------------------------------

settings.PrivateServerCode = "code-a"
AfkLoop.state.lastPrivateCode = "old"
AfkLoop.state.privateServerAttempts = 3
teleportCalls = {}
local joinOk = AfkLoop.joinLobby()
check(
	"a new private server code resets the attempt budget and joins",
	joinOk == true and teleportCalls[1] ~= nil and teleportCalls[1].kind == "private" and teleportCalls[1].code == "code-a" and AfkLoop.state.privateServerAttempts == 1,
	tostring(joinOk) .. "/" .. tostring(AfkLoop.state.privateServerAttempts)
)
check("resetPrivateServerAttempts clears the budget", AfkLoop.resetPrivateServerAttempts() == true and AfkLoop.state.privateServerAttempts == 0)
settings.PrivateServerCode = "-"

local hopReasons = {}
local savedHop = AfkLoop.hop
AfkLoop.hop = function(reason)
	table.insert(hopReasons, reason)
	return true
end
rewards.Visible = false
settings.AutoStillPlaying = false
settings.IdleNudge = false
settings.AntiStuck = false
settings.AutoNextStage = false
settings.AutoCollectDrops = false
settings.AutoRejoin = false
settings.AutoJoinLobby = false
settings.AutoServerHop = true
settings.AfkLoop = false
settings.HopOnLowPlayers = true
settings.HopMinPlayers = 3
settings.ServerHopMaxPlayers = 10
settings.HopPingCheck = false
settings.LeaveIfMorePlayers = false
Ctx.state.requestServerHop = nil
Ctx.state.pausedByStealth = false
settings.PrivateServerCode = "-"
AfkLoop.update(0.25)
AfkLoop.hop = savedHop
rewards.Visible = true
check("AfkLoop.update requests a low population hop", hopReasons[1] == "lowpop", tostring(hopReasons[1]))
settings.AutoServerHop = false
settings.HopOnLowPlayers = false
settings.HopMinPlayers = 0
settings.AutoStillPlaying = true
settings.AntiStuck = true
settings.AutoStart = false

Ctx.Util.click = originalClick
Ctx.Util.jsonDecode = originalDecode
Ctx.GameUI.rewardsVisible = originalRewardsVisible
game.HttpGet = originalHttpGet
Players.GetPlayers = originalGetPlayers

print("")
if failures > 0 then
	error(failures .. " check(s) failed", 0)
end
print(checks .. " checks, 0 failures")
