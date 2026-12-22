-- Agent 5 smoke check: AfkLoop under the Roblox mock (no dist build).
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

local function loadModule(path)
	local factory = require(path)
	setfenv(factory, getfenv(0))
	return factory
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
Ctx.AutoStart = { startMission = function() return false end }

local AfkLoop = loadModule("../../src/Features/AfkLoop")(Ctx)
Ctx.AfkLoop = AfkLoop

local failures = 0
local function check(name, cond, detail)
	if cond then
		print("  ok   " .. name)
	else
		failures = failures + 1
		print("  FAIL " .. name .. (detail and (" -> " .. tostring(detail)) or ""))
	end
end

check("module returns a table", type(AfkLoop) == "table")
check("required api exists", type(AfkLoop.update) == "function"
	and type(AfkLoop.hop) == "function"
	and type(AfkLoop.collectDrops) == "function"
	and type(AfkLoop.antiStuck) == "function"
	and type(AfkLoop.handleStillPlaying) == "function")

local ok, err = pcall(function()
	for _ = 1, 5 do
		AfkLoop.update(0.25)
	end
end)
check("update is safe in the empty mock", ok, err)

check("handleStillPlaying is false without a prompt", AfkLoop.handleStillPlaying() == false)
check("antiStuck is false without a character target", AfkLoop.antiStuck() == false)
check("collectDrops is zero without drops", AfkLoop.collectDrops() == 0)
check("continueRewards is false without rewards", AfkLoop.continueRewards() == false)
check("handleRejoin is false without a prompt", AfkLoop.handleRejoin() == false)
local hopOk, hopResult = pcall(AfkLoop.hop, "test")
check("hop fails safely without a network or TeleportService", hopOk and hopResult == false, hopResult)

-- A stealth pause must make update return quietly.
Ctx.state.pausedByStealth = true
local pauseOk, pauseErr = pcall(AfkLoop.update, 0.25)
check("update is safe while paused", pauseOk and AfkLoop.state.paused == true, pauseErr)
Ctx.state.pausedByStealth = false

-- handleStillPlaying clicks the known Playing.Yes path when it is visible.
local playerGui = mock.Instance.new("PlayerGui", "PlayerGui")
playerGui.Parent = mock.services.Players.LocalPlayer
local interface = mock.Instance.new("Folder", "Interface")
interface.Parent = playerGui
local playing = mock.Instance.new("Frame", "Playing")
playing.Parent = interface
local yes = mock.Instance.new("TextButton", "Yes")
yes.Text = "Yes"
yes.Parent = playing
local clicked = false
mock.services.VirtualInputManager.SendMouseButtonEvent = function(_, x, y, button, down)
	if down then
		clicked = true
	end
end
local before = AfkLoop.state.stillPlaying
local handled = AfkLoop.handleStillPlaying()
check("still playing prompt is answered", handled == true and AfkLoop.state.stillPlaying == before + 1 and clicked == true, tostring(handled))

local function waitSeconds(seconds)
	local started = os.clock()
	while os.clock() - started < seconds do
	end
end

local settings = Ctx.Config.Get()

-- Ping helper: reads the Stats service when present, nil otherwise.
mock.services.Stats = {
	Network = { ServerStatsItem = { ["Data Ping"] = { GetValue = function() return 137 end } } },
}
local ping = AfkLoop.currentPing(true)
check("currentPing reads the server ping", ping == 137 and AfkLoop.state.lastPing == 137, tostring(ping))
mock.services.Stats = nil
local noPing = AfkLoop.currentPing(true)
check("currentPing is nil without the Stats service", noPing == nil)

-- Drop magnet radius.
local character = mock.services.Players.LocalPlayer.Character
local root = character:FindFirstChild("HumanoidRootPart")
root.Position = Vector3.new(0, 0, 0)
root.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
Ctx.state.target = nil
local drop = mock.Instance.new("BasePart", "Drop")
drop.Position = Vector3.new(0, 0, 50)
drop.Parent = mock.Workspace
settings.AutoCollectDrops = true
settings.DropMagnetRadius = 20
waitSeconds(1.1)
local smallRadius = AfkLoop.collectDrops()
check("the drop magnet respects a small DropMagnetRadius", smallRadius == 0, tostring(smallRadius))
settings.DropMagnetRadius = 120
waitSeconds(1.1)
local bigRadius = AfkLoop.collectDrops()
local velocity = root.AssemblyLinearVelocity
check(
	"the drop magnet pulls with a large DropMagnetRadius",
	bigRadius == 1 and velocity ~= nil and velocity.Z > 0,
	tostring(bigRadius) .. " z=" .. tostring(velocity and velocity.Z)
)
drop:Destroy()
settings.DropMagnetRadius = nil
settings.AutoCollectDrops = false

-- Server hop: ping filter, full server filter and cooldown.
local teleportService = mock.services.TeleportService
local teleportCalls = {}
teleportService.TeleportToPlaceInstance = function(_, placeId, jobId, player)
	table.insert(teleportCalls, { kind = "instance", jobId = jobId })
end
teleportService.Teleport = function(_, placeId, player)
	table.insert(teleportCalls, { kind = "place" })
end
local originalHttpGet = game.HttpGet
local originalDecode = Ctx.Util.jsonDecode
game.HttpGet = function()
	return "servers"
end
Ctx.Util.jsonDecode = function()
	return {
		data = {
			{ id = "job-laggy", playing = 1, maxPlayers = 10, ping = 420 },
			{ id = "job-fast", playing = 2, maxPlayers = 10, ping = 70 },
			{ id = "job-full", playing = 10, maxPlayers = 10, ping = 30 },
		},
	}
end
settings.ServerHopMode = "Lowest Ping"
settings.ServerHopMaxPlayers = 3
settings.HopPingCheck = true
settings.MaxPing = 150
settings.HopCooldown = 6
AfkLoop.state.lastHopAt = 0
AfkLoop.state.hopBlockedUntil = 0
local beforeHops = AfkLoop.state.hops
local hopOne = AfkLoop.hop("ping")
check(
	"hop skips laggy and full servers when HopPingCheck is on",
	hopOne == true and #teleportCalls == 1 and teleportCalls[1].jobId == "job-fast" and AfkLoop.state.lastHopPing == 70 and AfkLoop.state.hops == beforeHops + 1,
	tostring(teleportCalls[1] and teleportCalls[1].jobId)
)
local skipsBefore = AfkLoop.state.hopCooldownSkips
local hopTwo = AfkLoop.hop("again")
check(
	"HopCooldown blocks a quick second hop",
	hopTwo == false and #teleportCalls == 1 and AfkLoop.state.hopCooldownSkips == skipsBefore + 1
)
game.HttpGet = originalHttpGet
Ctx.Util.jsonDecode = originalDecode
settings.HopPingCheck = false
settings.MaxPing = 250
settings.ServerHopMode = "Lowest Players"

-- Rejoin backoff: exponential delay, cap and reset on success.
local disconnectFrame = mock.Instance.new("Frame", "DisconnectPrompt")
disconnectFrame.Parent = interface
local disconnectLabel = mock.Instance.new("TextLabel", "DisconnectLabel")
disconnectLabel.Text = "You have been disconnected"
disconnectLabel.Parent = disconnectFrame
teleportService.Teleport = function()
	error("teleport blocked")
end
settings.RejoinBackoff = true
settings.RejoinMaxAttempts = 5
AfkLoop.state.rejoinFailures = 0
AfkLoop.state.rejoinBlockedUntil = 0
AfkLoop.state.rejoinCapHit = false
waitSeconds(1.6)
local firstTry = AfkLoop.handleRejoin()
check(
	"a failed rejoin starts the backoff streak",
	firstTry == false and AfkLoop.state.rejoinFailures == 1 and AfkLoop.state.lastRejoinDelay == 2 and AfkLoop.state.rejoinBlockedUntil > 0,
	tostring(AfkLoop.state.rejoinFailures) .. "/" .. tostring(AfkLoop.state.lastRejoinDelay)
)
local blockedTry = AfkLoop.handleRejoin()
check("the backoff blocks an immediate retry", blockedTry == false and AfkLoop.state.rejoinFailures == 1)
waitSeconds(2.1)
local secondTry = AfkLoop.handleRejoin()
check(
	"a second failure doubles the rejoin delay",
	secondTry == false and AfkLoop.state.rejoinFailures == 2 and AfkLoop.state.lastRejoinDelay == 4,
	tostring(AfkLoop.state.rejoinFailures) .. "/" .. tostring(AfkLoop.state.lastRejoinDelay)
)
settings.RejoinMaxAttempts = 2
local cappedTry = AfkLoop.handleRejoin()
check(
	"RejoinMaxAttempts stops further rejoin attempts",
	cappedTry == false and AfkLoop.state.rejoinCapHit == true and AfkLoop.state.lastError == "rejoin attempt cap reached",
	tostring(cappedTry) .. "/" .. tostring(AfkLoop.state.rejoinCapHit)
)
settings.RejoinMaxAttempts = 5
AfkLoop.resetRejoinBackoff()
check(
	"resetRejoinBackoff clears the streak",
	AfkLoop.state.rejoinFailures == 0 and AfkLoop.state.rejoinCapHit == false and AfkLoop.state.lastRejoinDelay == 0
)
local reconnectButton = mock.Instance.new("TextButton", "RejoinButton")
reconnectButton.Text = "Reconnect"
reconnectButton.Parent = disconnectFrame
teleportService.Teleport = function(_, placeId, player)
	table.insert(teleportCalls, { kind = "place" })
end
waitSeconds(1.6)
local rejoinedBefore = AfkLoop.state.rejoined
local successTry = AfkLoop.handleRejoin()
check(
	"a successful rejoin resets the backoff state",
	successTry == true and AfkLoop.state.rejoined == rejoinedBefore + 1 and AfkLoop.state.rejoinFailures == 0 and AfkLoop.state.lastRejoinDelay == 0 and AfkLoop.state.rejoinCapHit == false,
	tostring(successTry) .. " failures=" .. tostring(AfkLoop.state.rejoinFailures)
)
disconnectFrame:Destroy()
settings.RejoinBackoff = nil
settings.RejoinMaxAttempts = nil
AfkLoop.resetRejoinBackoff()

-- Anti-stuck: a replaced character (respawn) is treated as a fresh start.
root.Position = Vector3.new(0, 0, 0)
local farPart = mock.Instance.new("BasePart", "Nape")
farPart.Position = Vector3.new(0, 0, 200)
Ctx.state.target = { nape = farPart }
settings.AutoFarm = true
settings.AntiStuck = true
settings.AntiStuckTimeout = 1
AfkLoop.antiStuck()
waitSeconds(1.1)
local beforeStuck = AfkLoop.state.stuckEvents
local newRoot = mock.Instance.new("BasePart", "HumanoidRootPart")
newRoot.Position = Vector3.new(0, 0, 190)
root.Name = "OldRoot"
newRoot.Parent = character
local respawnOk, respawnResult = pcall(AfkLoop.antiStuck)
check(
	"antiStuck treats a respawned character as a fresh start",
	respawnOk == true and respawnResult == false and AfkLoop.state.stuckEvents == beforeStuck,
	tostring(respawnResult) .. "/" .. tostring(AfkLoop.state.stuckEvents)
)
newRoot:Destroy()
root.Name = "HumanoidRootPart"
farPart:Destroy()
Ctx.state.target = nil
settings.AutoFarm = false
settings.AntiStuck = nil

print("")
if failures > 0 then
	error(failures .. " check(s) failed", 0)
end
print("agent 5 checks passed")
