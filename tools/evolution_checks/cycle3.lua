--[[
	AOTR Suite :: Evolution chaos checks, cycle 3
	Boots the real bundle under the Roblox mock and checks the cycle 3
	modules across lifecycles: boot, presets, config migration, respawn,
	teleport, toggle stress, hub rebuilds, exported APIs and panic.

	Run from the repo root:
		tools\luau\luau.exe tools\evolution_checks\cycle3.lua
]]

--------------------------------------------------------------------------------
-- Tiny JSON codec (same behaviour as the test harness)
--------------------------------------------------------------------------------

local function jsonEncode(value)
	local kind = type(value)
	if kind == "number" or kind == "boolean" then
		return tostring(value)
	elseif kind == "string" then
		return (string.format("%q", value):gsub("\\\n", "\\n"))
	elseif kind == "table" then
		if #value > 0 then
			local parts = {}
			for _, item in ipairs(value) do
				table.insert(parts, jsonEncode(item))
			end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local parts = {}
		local keys = {}
		for key in pairs(value) do
			table.insert(keys, key)
		end
		table.sort(keys, function(a, b)
			return tostring(a) < tostring(b)
		end)
		for _, key in ipairs(keys) do
			table.insert(parts, string.format("%q:%s", tostring(key), jsonEncode(value[key])))
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return "null"
end

local function jsonDecode(text)
	local function skipWhitespace(position)
		while position <= #text and text:sub(position, position):match("%s") do
			position = position + 1
		end
		return position
	end
	local function parseValue(position)
		local char = text:sub(position, position)
		if char == "{" then
			local result = {}
			position = position + 1
			while true do
				position = skipWhitespace(position)
				if text:sub(position, position) == "}" then
					return result, position + 1
				end
				local startPos, endPos, key = text:find('"([^"]*)"', position)
				if not key or startPos ~= position then
					error("bad json key at " .. position)
				end
				position = skipWhitespace(endPos + 1)
				if text:sub(position, position) ~= ":" then
					error("bad json colon at " .. position)
				end
				position = skipWhitespace(position + 1)
				local value
				value, position = parseValue(position)
				result[key] = value
				position = skipWhitespace(position)
				local separator = text:sub(position, position)
				if separator == "," then
					position = position + 1
				elseif separator ~= "}" then
					error("bad json separator at " .. position)
				end
			end
		elseif char == "[" then
			local result = {}
			position = position + 1
			while true do
				position = skipWhitespace(position)
				if text:sub(position, position) == "]" then
					return result, position + 1
				end
				local value
				value, position = parseValue(position)
				table.insert(result, value)
				position = skipWhitespace(position)
				local separator = text:sub(position, position)
				if separator == "," then
					position = position + 1
				elseif separator ~= "]" then
					error("bad json separator at " .. position)
				end
			end
		elseif char == '"' then
			local startPos, endPos, value = text:find('"([^"]*)"', position)
			if not value or startPos ~= position then
				error("bad json string at " .. position)
			end
			return value, endPos + 1
		elseif text:sub(position, position + 3) == "true" then
			return true, position + 4
		elseif text:sub(position, position + 4) == "false" then
			return false, position + 5
		elseif text:sub(position, position + 3) == "null" then
			return nil, position + 4
		else
			local startPos, endPos = text:find("-?%d+%.?%d*[eE]?[-+]?%d*", position)
			if not startPos or startPos ~= position then
				error("bad json value at " .. position)
			end
			return tonumber(text:sub(startPos, endPos)), endPos + 1
		end
	end
	return parseValue(skipWhitespace(1))
end

--------------------------------------------------------------------------------
-- In-memory executor filesystem
--------------------------------------------------------------------------------

local files = {}
local folders = {}

local function normalizePath(path)
	return (tostring(path):gsub("\\", "/"))
end

writefile = function(path, content)
	files[normalizePath(path)] = content
end
readfile = function(path)
	local key = normalizePath(path)
	local content = files[key]
	if content == nil then
		error("file not found: " .. key)
	end
	return content
end
isfile = function(path)
	return files[normalizePath(path)] ~= nil
end
delfile = function(path)
	files[normalizePath(path)] = nil
end
makefolder = function(path)
	folders[normalizePath(path)] = true
end
isfolder = function(path)
	return folders[normalizePath(path)] == true
end
listfiles = function(path)
	local prefix = normalizePath(path) .. "/"
	local result = {}
	for key in pairs(files) do
		if key:sub(1, #prefix) == prefix then
			table.insert(result, key)
		end
	end
	table.sort(result)
	return result
end

local clipboard = ""
setclipboard = function(text)
	clipboard = tostring(text or "")
end
getclipboard = function()
	return clipboard
end

local teleports = {}
queue_on_teleport = function(script)
	table.insert(teleports, script)
end

--------------------------------------------------------------------------------
-- Check helpers
--------------------------------------------------------------------------------

local failures = 0
local checks = 0

local function check(name, condition, detail)
	checks = checks + 1
	if condition then
		print(("  ok   %s"):format(name))
	else
		failures = failures + 1
		print(("  FAIL %s%s"):format(name, detail and (" -> " .. tostring(detail)) or ""))
	end
end

local function section(title)
	print("")
	print("== " .. title .. " ==")
end

local function errorsIn(report)
	if type(report) ~= "string" then
		return "no report"
	end
	local startPos = report:find("errors:", 1, true)
	if not startPos then
		return nil
	end
	return report:sub(startPos):gsub("\r", "")
end

--------------------------------------------------------------------------------
-- Roblox mock and bundle boot
--------------------------------------------------------------------------------

local mock = require("../robloxmock")()
local genv = {}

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
TweenInfo = mock.TweenInfo
gethui = function()
	return mock.CoreGui
end
getgenv = function()
	return genv
end
getrenv = function()
	return genv
end
typeof = function(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end
warn = function() end

genv.writefile = writefile
genv.readfile = readfile
genv.isfile = isfile
genv.delfile = delfile
genv.makefolder = makefolder
genv.isfolder = isfolder
genv.listfiles = listfiles
genv.setclipboard = setclipboard
genv.queue_on_teleport = queue_on_teleport

local httpService = game:GetService("HttpService")
httpService.JSONEncode = function(_, value)
	return jsonEncode(value)
end
httpService.JSONDecode = function(_, text)
	return jsonDecode(text)
end

local teleportService = game:GetService("TeleportService")
teleportService.Teleport = function(_, ...)
	table.insert(teleports, { ... })
end
teleportService.TeleportToPlaceInstance = function(_, ...)
	table.insert(teleports, { ... })
end
teleportService.GetCurrentServerId = function()
	return "mock-server"
end

local bundle = require("../../dist/AOTR.mod")
for _, factory in pairs(bundle) do
	if type(factory) == "function" then
		setfenv(factory, getfenv(0))
	end
end

local heartbeat = mock.services.RunService.Heartbeat
local localPlayer = mock.services.Players.LocalPlayer

local function fireHeartbeat(steps)
	for _ = 1, (steps or 1) do
		mock.waits = 0
		pcall(function()
			heartbeat:Fire(0.016)
		end)
	end
end

local function runSpawnedOnce()
	mock.waits = 0
	return mock.runSpawned()
end

local function makePart(name, position)
	local part = mock.Instance.new("BasePart", name)
	part.Name = name
	part.Position = position
	part.CFrame = mock.CFrame.new(position)
	part.AssemblyLinearVelocity = mock.Vector3.new(0, 0, 0)
	part.Velocity = mock.Vector3.new(0, 0, 0)
	part.CanCollide = true
	part.Transparency = 0
	part.Anchored = false
	return part
end

local function makeHumanoid(parent)
	local humanoid = mock.Instance.new("Humanoid", "Humanoid")
	humanoid.Name = "Humanoid"
	humanoid.Health = 100
	humanoid.MaxHealth = 100
	humanoid.PlatformStand = false
	humanoid.Parent = parent
	return humanoid
end

local function makeCharacter(position)
	local character = mock.Instance.new("Model", "Character")
	character.Name = "Character"
	local root = makePart("HumanoidRootPart", position)
	root.Parent = character
	makeHumanoid(character)
	return character, root
end

--------------------------------------------------------------------------------
-- World setup
--------------------------------------------------------------------------------

local assets = mock.Instance.new("Folder", "Assets")
local remotesFolder = mock.Instance.new("Folder", "Remotes")
local postRemote = mock.Instance.new("RemoteEvent", "POST")
postRemote.Name = "POST"
postRemote.FireServer = function() end
local getRemote = mock.Instance.new("RemoteFunction", "GET")
getRemote.Name = "GET"
getRemote.InvokeServer = function()
	return nil
end
postRemote.Parent = remotesFolder
getRemote.Parent = remotesFolder
remotesFolder.Parent = assets
assets.Parent = mock.ReplicatedStorage

local titansFolder = mock.Instance.new("Folder", "Titans")
titansFolder.Name = "Titans"
titansFolder.Parent = mock.Workspace

local function makeTitan(name, position)
	local model = mock.Instance.new("Model", name)
	local hitboxes = mock.Instance.new("Folder", "Hitboxes")
	local hit = mock.Instance.new("Folder", "Hit")
	local nape = makePart("Nape", position)
	nape.Parent = hit
	hit.Parent = hitboxes
	hitboxes.Parent = model
	makeHumanoid(model)
	local rootPart = makePart("HumanoidRootPart", position)
	rootPart.Parent = model
	model.Parent = titansFolder
	return model, nape
end

local titan, titanNape = makeTitan("Titan", mock.Vector3.new(0, 5, 0))

local character, charRoot = makeCharacter(mock.Vector3.new(0, 0, 0))
localPlayer.Character = character

--------------------------------------------------------------------------------
section("Cycle 3: boot and module wiring")
--------------------------------------------------------------------------------
local bootOk, bootError = pcall(bundle.main, bundle)
check("the bundle boots without an error", bootOk == true, tostring(bootError))
local suite = genv.AOTRSuite
check("the suite handle is running", suite ~= nil and suite.Running == true)
local S = function()
	return suite.Ctx.Config.Get()
end

local expectedModules = {
	"Util", "Core", "Config", "Remotes", "RemoteSpy", "GameUI", "Targets", "Stats", "Safety", "Webhook",
	"Farm", "Combat", "Reload", "Claim", "Boosts", "AutoStart", "Waves", "ShadowBan",
	"CombatPro", "RaidSolver", "Shifter", "Economy", "AfkLoop", "MacroRecorder", "TaskSequencer",
	"Stealth", "Panic", "Optimizer", "Admin", "Watchdog", "Visuals", "Telemetry",
	"FallbackUI", "Diagnostics", "Hub",
}
local missingModules = {}
for _, name in ipairs(expectedModules) do
	if suite and (type(suite.Ctx[name]) ~= "table" or next(suite.Ctx[name]) == nil) then
		table.insert(missingModules, name)
	end
end
check("all expected modules are built in the context", #missingModules == 0, table.concat(missingModules, ","))
local factoryCount = 0
for _, factory in pairs(bundle) do
	if type(factory) == "function" then
		factoryCount = factoryCount + 1
	end
end
check("the bundle carries every module factory", factoryCount >= 36, tostring(factoryCount))
check("the interface exists", mock.CoreGui:FindFirstChild("AOTRSuiteUI") ~= nil)
check("the boot report has no errors", suite ~= nil and errorsIn(suite.Diagnostics.report()) == nil, suite and suite.Diagnostics.report() or "")
local bootSpawn = runSpawnedOnce()
check("the first loop pass has no errors", #bootSpawn == 0, table.concat(bootSpawn, " | "))
check("the boot diagnostics health is clean", suite.Ctx.Diagnostics.health().healthy == true)

--------------------------------------------------------------------------------
section("Cycle 3: preset switching and isolation")
--------------------------------------------------------------------------------
local hub = suite.Ctx.Hub
local presetOk, presetError = pcall(function()
	hub.applyPreset("Raid-Carry")
	local raid = S()
	check(
		"Raid-Carry sets its cycle 3 keys",
		raid.LobbyPreset == "Hard Raid"
			and raid.RaidStageMachine == true
			and raid.RaidBossProfiles == true
			and raid.RaidLeadDodge == true
			and raid.ShifterCycle == true
			and raid.ShifterSaveForBoss == true
			and raid.ShifterBossLockRange == 300
			and raid.CounterAttack == true
			and raid.GasGuard == true
	)
	hub.applyPreset("Speed-Farm")
	local speed = S()
	check(
		"Speed-Farm sets its keys and clears Raid-Carry keys",
		speed.LobbyPreset == "Speed Mission"
			and speed.EquipSmartScore == true
			and speed.UpgradeStopLevel == 20
			and speed.DashAssist == true
			and speed.SalvageDupesOnly == true
			and speed.RaidBossProfiles == false
			and speed.RaidStageMachine == false
			and speed.ShifterCycle == false
			and speed.ShifterBossLockRange == 0
			and speed.CounterAttack == false
			and speed.GasGuard == true
	)
	hub.applyPreset("Full-AFK")
	local full = S()
	check(
		"Full-AFK sets its cycle 3 keys and clears Speed-Farm keys",
		full.SmartHopScoring == true
			and full.HopAvoidVisited == true
			and full.IdleNudge == true
			and full.AdaptiveQuality == true
			and full.WatchdogBackoff == true
			and full.WatchdogAutoRecover == true
			and full.TaskPersistProgress == true
			and full.WebhookSummary == true
			and full.RollSessionStats == true
			and full.BattlePassAutoSweep == true
			and full.ShifterCycle == true
			and full.EquipSmartScore == false
			and full.UpgradeStopLevel == 0
			and full.LobbyPreset == "Custom"
			and full.RaidBossProfiles == false
	)
	hub.applyPreset("Potato-AFK")
	local potato = S()
	check(
		"Potato-AFK sets its cycle 3 keys and clears Full-AFK keys",
		potato.RamGuard == true
			and potato.RamLimitMb == 2500
			and potato.AdaptiveQuality == true
			and potato.LodOptimize == true
			and potato.TerrainOptimize == true
			and potato.LightingOptimize == true
			and potato.AdaptiveQualityFps == 45
			and potato.AdaptiveQualityHold == 2
			and potato.SmartHopScoring == true
			and potato.ShifterCycle == false
			and potato.WebhookSummary == false
			and potato.TaskPersistProgress == false
			and potato.CounterAttack == false
	)
	hub.applyPreset("Legit/Stealth")
	local legit = S()
	check(
		"Legit/Stealth sets its cycle 3 keys and clears Potato-AFK keys",
		legit.HumanizeBurstChance == 10
			and legit.HumanizeBreakEvery == 20
			and legit.HumanizeBreakLength == 20
			and legit.ProximityStaffOnly == true
			and legit.RamGuard == false
			and legit.RamLimitMb == 2000
			and legit.TerrainOptimize == false
			and legit.LightingOptimize == false
			and legit.AdaptiveQualityFps == 45
			and legit.SmartHopScoring == false
			and legit.IdleNudge == false
			and legit.GasGuard == false
	)
	hub.applyPreset("Speed-Farm")
	check("switching back re-applies Speed-Farm without leaks", S().LobbyPreset == "Speed Mission" and S().HumanizeBurstChance == 0 and S().ProximityStaffOnly == false)
	fireHeartbeat(1)
	check("preset switching records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
end)
check("the preset isolation block ran without throwing", presetOk, presetError)
pcall(function()
	if suite.Ctx.Optimizer and type(suite.Ctx.Optimizer.setLevel) == "function" then
		suite.Ctx.Optimizer.setLevel(0)
	end
end)
suite.Ctx.Config.New("default")
suite.Diagnostics.clear(true)

--------------------------------------------------------------------------------
section("Cycle 3: config migration, backup and load")
--------------------------------------------------------------------------------
local configOk, configError = pcall(function()
	local Config = suite.Ctx.Config
	local legacyPath = Config.profilePath("legacy_cycle3")
	writefile(legacyPath, jsonEncode({
		AutoFarm = true,
		HoverHeight = 321,
		CombatEngine = "Nape Orbit",
		Keybinds = { ToggleFarm = "F4" },
	}))
	local loaded = Config.loadProfile("legacy_cycle3")
	local merged = Config.Get()
	check("a legacy cycle 2 profile loads", loaded == true and Config.ActiveProfile == "legacy_cycle3")
	check("legacy values survive the migration", merged.AutoFarm == true and merged.HoverHeight == 321 and merged.CombatEngine == "Nape Orbit")
	check("legacy keybind overrides survive", type(merged.Keybinds) == "table" and merged.Keybinds.ToggleFarm == "F4" and merged.Keybinds.ToggleUI == Config.DEFAULTS.Keybinds.ToggleUI)
	check(
		"new cycle 3 keys are filled with defaults",
		merged.GasGuard == false
			and merged.InfiniteStamina == false
			and merged.RaidStageMachine == false
			and merged.ShifterCycle == false
			and merged.ShifterOpener ~= nil
			and merged.ChestStopKeywords ~= nil
			and merged.LobbyPreset == "Custom"
			and merged.MacroPlaybackMode == "Forward"
			and merged.HudPosition == "16,16"
			and merged.EspChamsMode == "AlwaysOnTop"
			and merged.PanicRestoreCharacter == true
			and merged.RamLimitMb == 2000
			and merged.InspectMaxLines == 80
	)
	check("the migrated schema version is current", merged.ConfigSchema == Config.SCHEMA_VERSION)
	local backupPath = Config.CONFIG_FOLDER .. "/backups/legacy_cycle3-v1.json"
	check("a migration backup is written", type(files[normalizePath(backupPath)]) == "string" and files[normalizePath(backupPath)]:find("HoverHeight", 1, true) ~= nil)
	check("the migration record points at the backup", type(Config.lastMigration) == "table" and Config.lastMigration.profile == "legacy_cycle3" and Config.lastMigration.backup == backupPath)
	merged.AfkLoop = true
	merged.ShifterCycle = true
	merged.SmartHopScoring = true
	local savedOk = Config.Save("cycle3_save")
	check("the full cycle 3 schema saves", savedOk == true)
	local raw = files[normalizePath(Config.profilePath("cycle3_save"))]
	local decoded = jsonDecode(raw)
	check("saved cycle 3 values keep their types", type(decoded) == "table" and decoded.ShifterCycle == true and decoded.SmartHopScoring == true and decoded.AfkLoop == true and decoded.HudPosition == "16,16" and type(decoded.ShifterOpener) == "table")
	check("the saved profile carries every default key", decoded.RaidBossProfiles ~= nil and decoded.CameraOrbitRadius == 24 and decoded.DiagnosticsAutoExportAfter == 3 and decoded.AdaptiveQualityFps == 45)
	check("selecting the saved profile reloads cycle 3 values", Config.Select("cycle3_save") == "cycle3_save" and Config.Get().ShifterCycle == true and Config.Get().SmartHopScoring == true)
	Config.Delete("legacy_cycle3")
end)
check("the config migration block ran without throwing", configOk, configError)
suite.Ctx.Config.New("default")
suite.Diagnostics.clear(true)

--------------------------------------------------------------------------------
section("Cycle 3: respawn and teleport lifecycle")
--------------------------------------------------------------------------------
local S_ = S()
S_.AutoFarm = true
S_.CombatEngine = "Nape Orbit"
S_.TargetPriority = "Closest"
S_.GasGuard = true
S_.InfiniteStamina = true
S_.DashAssist = true
S_.CounterAttack = true
S_.PredictionAccel = true
S_.FinishTargetHp = 25
S_.OrbitDirection = "Auto"
S_.RaidSolver = true
S_.RaidStageMachine = true
S_.RaidBossProfiles = true
S_.RaidLeadDodge = true
S_.RaidSmartEvac = true
S_.RaidWaveTracker = true
S_.RaidMechanicTimers = true

S_.Humanizer = true
S_.HumanizeBurstChance = 50
S_.ProximityDetect = true
S_.ProximityStaffOnly = false
S_.ShifterAuto = true
S_.ShifterCycle = true
S_.AutoStart = false
S_.AutoReload = false
S_.AutoRefill = false
suite.Diagnostics.clear(true)
fireHeartbeat(3)
check("the cycle 3 baseline heartbeat is clean", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())

local oldCharacter = localPlayer.Character
localPlayer.Character = nil
fireHeartbeat(2)
check("a missing character during respawn records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
local respawnedCharacter, respawnedRoot = makeCharacter(mock.Vector3.new(4, 0, 4))
localPlayer.Character = respawnedCharacter
pcall(function()
	localPlayer.CharacterAdded:Fire(respawnedCharacter)
end)
fireHeartbeat(3)
check("a respawn records no errors from the cycle 3 modules", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
check("the new character is attached", localPlayer.Character == respawnedCharacter and oldCharacter ~= localPlayer.Character and respawnedRoot.Position ~= nil)
local respawnProblems = runSpawnedOnce()
check("spawned loops survive the respawn", #respawnProblems == 0, table.concat(respawnProblems, " | "))
check("the respawn loop pass records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())

suite.Diagnostics.clear(true)
respawnedRoot.Position = mock.Vector3.new(48000, 300, -48000)
respawnedRoot.CFrame = mock.CFrame.new(48000, 300, -48000)
fireHeartbeat(3)
check("a long teleport records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
local teleportProblems = runSpawnedOnce()
check("spawned loops survive the teleport", #teleportProblems == 0, table.concat(teleportProblems, " | "))
respawnedRoot.Position = mock.Vector3.new(0, 0, 0)
respawnedRoot.CFrame = mock.CFrame.new(0, 0, 0)
fireHeartbeat(2)
check("returning from the teleport records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())

S_.AutoFarm = false
S_.RaidSolver = false
S_.ShifterAuto = false
S_.ShifterCycle = false
S_.Humanizer = false
S_.ProximityDetect = false
S_.GasGuard = false
S_.InfiniteStamina = false
S_.CounterAttack = false
S_.RaidStageMachine = false
S_.RaidBossProfiles = false
S_.RaidLeadDodge = false
S_.RaidSmartEvac = false
S_.RaidWaveTracker = false
S_.RaidMechanicTimers = false
suite.Diagnostics.clear(true)
fireHeartbeat(2)

--------------------------------------------------------------------------------
section("Cycle 3: rapid toggle storm and hub rebuilds")
--------------------------------------------------------------------------------
local stormOk, stormError = pcall(function()
	for round = 1, 24 do
		local current = S()
		current.AutoFarm = (round % 2 == 1)
		current.RaidSolver = (round % 3 == 0)
		current.RaidStageMachine = (round % 2 == 0)
		current.RaidBossProfiles = (round % 4 == 0)
		current.ShifterCycle = (round % 3 == 1)
		current.ShifterSaveForBoss = (round % 5 == 0)
		current.GasGuard = (round % 2 == 0)
		current.DashAssist = (round % 4 == 1)
		current.CounterAttack = (round % 3 == 2)
		current.PredictionAccel = (round % 2 == 1)
		current.RollSessionStats = (round % 4 == 2)
		current.SalvageDupesOnly = (round % 3 == 0)
		current.EquipSmartScore = (round % 2 == 0)
		current.SmartHopScoring = (round % 4 == 1)
		current.HopAvoidVisited = (round % 2 == 0)
		current.IdleNudge = (round % 3 == 1)
		current.LobbyPreset = ({ "Custom", "Speed Mission", "Hard Raid", "Chill Mission" })[(round % 4) + 1]
		current.MacroPlaybackMode = ({ "Forward", "Reverse", "Ping-Pong" })[(round % 3) + 1]
		current.HumanizeBurstChance = (round % 5) * 10
		current.HumanizeBreakEvery = round % 3 == 0 and 20 or 0
		current.ProximityStaffOnly = (round % 2 == 1)
		current.ProximityScanInterval = 0.1 + (round % 5) * 0.1
		current.WebhookQueueSize = 4 + (round % 8)
		current.WebhookSummary = (round % 4 == 0)
		current.RamGuard = (round % 3 == 0)
		current.RamLimitMb = 1000 + (round % 5) * 250
		current.AdaptiveQuality = (round % 2 == 0)
		current.LodOptimize = (round % 4 == 1)
		current.TerrainOptimize = (round % 5 == 0)
		current.LightingOptimize = (round % 3 == 1)
		current.WatchdogBackoff = (round % 2 == 0)
		current.WatchdogAutoRecover = (round % 4 == 0)
		current.TaskPersistProgress = (round % 3 == 0)
		current.EspChams = (round % 2 == 1)
		current.EspHealthBars = (round % 4 == 0)
		current.EspThreatArrows = (round % 3 == 1)
		current.CameraOrbit = (round % 2 == 0)
		current.HudScale = 80 + (round % 5) * 10
		current.HudOpacity = 50 + (round % 5) * 10
		if round % 4 == 0 then
			fireHeartbeat(1)
		end
	end
end)
check("the rapid toggle storm itself never threw", stormOk, stormError)
fireHeartbeat(2)
check("the rapid toggle storm records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
local stormProblems = runSpawnedOnce()
check("spawned loops survive the rapid toggle storm", #stormProblems == 0, table.concat(stormProblems, " | "))
check("the post-storm loop pass is clean", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())

suite.Ctx.Config.New("default")
suite.Diagnostics.clear(true)
local rebuildOk, rebuildError = pcall(function()
	for round = 1, 5 do
		suite.Ctx.Hub.destroy()
		suite.Ctx.Hub.build()
		check("hub rebuild " .. tostring(round) .. " keeps a window", suite.Ctx.Hub.window() ~= nil and suite.Ctx.Hub.providerName() ~= "none")
		local passProblems = runSpawnedOnce()
		if #passProblems > 0 then
			error("hub rebuild loop pass failed: " .. table.concat(passProblems, " | "))
		end
		fireHeartbeat(1)
	end
end)
check("five rapid hub destroy/build cycles succeed", rebuildOk, rebuildError)
check("the hub rebuild cycles record no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
local finalRebuildPass = runSpawnedOnce()
check("the hub is healthy after five rebuilds", #finalRebuildPass == 0, table.concat(finalRebuildPass, " | "))

--------------------------------------------------------------------------------
section("Cycle 3: exported API smoke checks")
--------------------------------------------------------------------------------
local ctx = suite.Ctx
local apiOk, apiError = pcall(function()
	local okCall, predicted = pcall(ctx.CombatPro.predictNape, titanNape, S())
	check("CombatPro.predictNape returns a position", okCall and (type(predicted) == "table" or predicted == nil), okCall and type(predicted) or predicted)

	local okStage, stageName, stageIndex, stageLabel = pcall(ctx.RaidSolver.stage)
	check("RaidSolver.stage returns stage info", okStage and (stageName == nil or type(stageName) == "string" or type(stageName) == "number"), okStage and tostring(stageName) or stageName)
	local okHistory, history = pcall(ctx.RaidSolver.stageHistory)
	check("RaidSolver.stageHistory returns a table", okHistory and type(history) == "table")
	local okTimers, timers = pcall(ctx.RaidSolver.timers)
	check("RaidSolver.timers returns timer fields", okTimers and type(timers) == "table" and type(timers.engagedFor) == "number" and type(timers.hardenedFor) == "number")

	local okStatus, status = pcall(ctx.Shifter.status)
	check("Shifter.status returns a status table", okStatus and type(status) == "table" and type(status.cycles) == "number")
	check("Shifter.resetMastery resets and returns true", ctx.Shifter.resetMastery() == true and ctx.Shifter.status().masteryRetries == 0)
	local okPlan, statsPlan, planName = pcall(ctx.Shifter.statPlan, S())
	check("Shifter.statPlan returns a stat list and name", okPlan and type(statsPlan) == "table" and type(planName) == "string")

	local summary = ctx.Economy.rollSummary()
	check("Economy.rollSummary returns text", type(summary) == "string" and summary:find("spins", 1, true) ~= nil)
	check("Economy.resetRollStats returns true", ctx.Economy.resetRollStats() == true)
	local okExport, exported, exportDetail = pcall(ctx.Economy.exportRollStats)
	check("Economy.exportRollStats returns a result", okExport and type(exported) == "boolean", okExport and tostring(exportDetail) or exported)

	local order = ctx.Claim.claimOrder(S())
	check("Claim.claimOrder returns a non-empty step list", type(order) == "table" and #order > 0)
	local orderedCustom = ctx.Claim.claimOrder({ ClaimOrder = "Battle Pass First", ClaimBattlePass = true })
	check("Claim.claimOrder follows the configured order", type(orderedCustom) == "table" and orderedCustom[1] == "daily" and orderedCustom[2] == "battlePass")

	local ranked = ctx.AfkLoop.rankServers({
		{ id = "server-a", players = 3, ping = 80 },
		{ id = "server-b", players = 2, ping = 20 },
		{ id = "server-c", players = 6, ping = 40 },
	}, S())
	check("AfkLoop.rankServers ranks a server list", type(ranked) == "table" and #ranked >= 2 and type(ranked[1].score) == "number")
	local hopText = ctx.AfkLoop.hopSummary()
	check("AfkLoop.hopSummary returns text", type(hopText) == "string" and #hopText > 0)
	check("AfkLoop.clearHopHistory returns true", ctx.AfkLoop.clearHopHistory() == true)

	local macro = ctx.MacroRecorder
	local missingExport, missingMessage = macro.exportString("cycle3_missing_macro")
	check("MacroRecorder.exportString reports a missing macro", missingExport == nil and type(missingMessage) == "string")
	local macroText = jsonEncode({
		name = "cycle3_import_src",
		version = 1,
		actions = {
			{ t = 0, kind = "key", key = "E", duration = 0.05 },
			{ t = 0.1, kind = "wait", seconds = 0.05 },
		},
	})
	local importOk, importResult = macro.importString(macroText, "cycle3_import")
	check("MacroRecorder.importString imports valid JSON", importOk == true, tostring(importResult))
	local exportedMacro, exportMacroError = macro.exportString("cycle3_import")
	check("MacroRecorder.exportString returns JSON for an imported macro", type(exportedMacro) == "string" and exportedMacro:find("cycle3_import", 1, true) ~= nil, tostring(exportMacroError))
	check("MacroRecorder.statistics returns a stats table", type(macro.statistics()) == "table")
	pcall(function()
		if type(macro.delete) == "function" then
			macro.delete("cycle3_import")
		end
	end)

	local templates = ctx.TaskSequencer.templates()
	check("TaskSequencer.templates returns templates", type(templates) == "table" and #templates > 0 and type(templates[1].name) == "string")
	local validProblems, validCount = ctx.TaskSequencer.validate({ "Claim", "Repeat:2:Reload" })
	check("TaskSequencer.validate accepts valid tokens", type(validProblems) == "table" and #validProblems == 0 and validCount == 2)
	local badProblems = ctx.TaskSequencer.validate({ "" })
	check("TaskSequencer.validate rejects an empty queue", type(badProblems) == "table" and #badProblems > 0)
	ctx.TaskSequencer.clearCheckpoint()
	local noCheckpoint = ctx.TaskSequencer.checkpoint()
	check("TaskSequencer.checkpoint is nil after clear", noCheckpoint == nil)
	local resumeOk, resumeResult = ctx.TaskSequencer.resumeCheckpoint()
	check("TaskSequencer.resumeCheckpoint reports no checkpoint", resumeOk == false and tostring(resumeResult):find("checkpoint", 1, true) ~= nil)

	local win = hub.window()
	check("FallbackUI search accessors exist on the window", win ~= nil and type(win.GetSearch) == "function" and type(win.SearchStats) == "function")
	local searchQuery = win:GetSearch()
	local searchStats = win:SearchStats()
	check("FallbackUI search state is readable", type(searchQuery) == "string" and type(searchStats) == "table" and type(searchStats.total) == "number")
	local okNextTheme, nextTheme = pcall(ctx.FallbackUI.NextTheme)
	check("FallbackUI.NextTheme returns a theme name", okNextTheme and type(nextTheme) == "string" and #nextTheme > 0)
	pcall(function()
		if type(ctx.FallbackUI.SetTheme) == "function" then
			ctx.FallbackUI.SetTheme("Dark")
		end
	end)

	local history = ctx.Telemetry.history(5)
	check("Telemetry.history returns a table", type(history) == "table")
	check("Telemetry.clearHistory returns true", ctx.Telemetry.clearHistory() == true)

	check("Visuals.state is a table", type(ctx.Visuals.state) == "table")
	check("Stealth.heat returns a number", type(ctx.Stealth.heat()) == "number")
	local stealthStats = ctx.Stealth.stats()
	check("Stealth.stats returns a stats table", type(stealthStats) == "table" and type(stealthStats.scans) == "number" and type(stealthStats.heat) == "number")
	local queueState = ctx.Webhook.queueState()
	check("Webhook.queueState returns queue fields", type(queueState) == "table" and type(queueState.pending) == "number" and type(queueState.capacity) == "number")
	pcall(ctx.Webhook.clearQueue)

	local pendingPanic = ctx.Panic.pending()
	check("Panic.pending is idle before a panic", pendingPanic == nil or type(pendingPanic) == "number")
	check("Panic.history returns a table", type(ctx.Panic.history(5)) == "table")

	check("Optimizer.statusText returns text", type(ctx.Optimizer.statusText()) == "string" and #ctx.Optimizer.statusText() > 0)

	local watchdogHealth = ctx.Watchdog.health()
	check("Watchdog.health returns health fields", type(watchdogHealth) == "table" and type(watchdogHealth.loops) == "table")
	check("Watchdog.summary returns text", type(ctx.Watchdog.summary()) == "string")
	check("Watchdog.history returns a table", type(ctx.Watchdog.history("slow", 5)) == "table")
	local okRecover, recoverCount, recoverNames = pcall(ctx.Watchdog.recover)
	check("Watchdog.recover returns a count and name list", okRecover and type(recoverCount) == "number" and type(recoverNames) == "table")

	local diagnosticsHealth = ctx.Diagnostics.health()
	check("Diagnostics.health returns health fields", type(diagnosticsHealth) == "table" and type(diagnosticsHealth.errors) == "number" and type(diagnosticsHealth.uniqueErrors) == "number")
	check("Diagnostics.summary returns text", type(ctx.Diagnostics.summary()) == "string" and #ctx.Diagnostics.summary() > 0)
	S().DebugConsole = false
	local offOk, offText = ctx.Diagnostics.command("help")
	check("Diagnostics.command refuses when the console is off", offOk == false and type(offText) == "string")
	S().DebugConsole = true
	local onOk, onText = ctx.Diagnostics.command("help")
	check("Diagnostics.command returns help when enabled", onOk == true and type(onText) == "string" and onText:find("debug console", 1, true) ~= nil, tostring(onText))
	local badOk, badText = ctx.Diagnostics.command("unknown_command")
	check("Diagnostics.command rejects unknown commands", badOk == false and type(badText) == "string")
	S().DebugConsole = false
end)
check("the exported API smoke block ran without throwing", apiOk, apiError)

--------------------------------------------------------------------------------
section("Cycle 3: Stealth cleanup and panic unload")
--------------------------------------------------------------------------------
suite.Diagnostics.clear(true)
fireHeartbeat(1)
check("the API smoke block records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
local destroyOk, destroyResult = pcall(ctx.Stealth.destroy)
check("Stealth.destroy cleans up and returns true", destroyOk and destroyResult == true, tostring(destroyResult))

local panicSettings = S()
panicSettings.AutoFarm = true
panicSettings.RaidSolver = true
panicSettings.ShifterAuto = true
panicSettings.ShifterCycle = true
panicSettings.SmartHopScoring = true
panicSettings.PanicDisableAll = true
panicSettings.AutoStart = true
panicSettings.Kaitun = true
local panicRoot = localPlayer.Character and localPlayer.Character:FindFirstChild("HumanoidRootPart")
if panicRoot then
	panicRoot.CanCollide = false
end
local panicOk, panicError = pcall(ctx.Panic.trigger)
check("Panic.trigger runs without throwing", panicOk == true, tostring(panicError))
check("panic stops the suite", suite.Running == false)
check("panic removes the interface", mock.CoreGui:FindFirstChild("AOTRSuiteUI") == nil)
check("panic turns the automation toggles off", panicSettings.AutoFarm == false and panicSettings.RaidSolver == false and panicSettings.ShifterAuto == false and panicSettings.AutoStart == false and panicSettings.Kaitun == false)
check("panic disarms its listener", ctx.Panic.isListening() == false)
check("panic restores character collision", panicRoot == nil or panicRoot.CanCollide == true)
local panicHistory = ctx.Panic.history(10)
check("panic records a history entry", type(panicHistory) == "table" and #panicHistory >= 1)
check("panic leaves no pending countdown", ctx.Panic.pending() == nil)
local postHeartbeatOk = pcall(fireHeartbeat, 1)
check("a heartbeat after panic is harmless", postHeartbeatOk == true)
local stopAgainOk = pcall(function()
	suite.Stop()
end)
check("Stop is safe to call after panic", stopAgainOk == true)

--------------------------------------------------------------------------------
print("")
if failures > 0 then
	print(("cycle3 chaos checks: %d run, %d failed"):format(checks, failures))
	error("cycle3 chaos checks failed", 0)
end
print(("all %d cycle3 chaos checks passed."):format(checks))
