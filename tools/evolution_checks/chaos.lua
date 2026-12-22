--[[
	AOTR Suite :: Evolution chaos checks
	Boots the real bundle under the Roblox mock and pushes it through
	lifecycle, failure and persistence chaos.

	Run from the repo root:
		tools\luau\luau.exe tools\evolution_checks\chaos.lua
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

-- File and executor APIs inside getgenv() too, like real executors do.
genv.writefile = writefile
genv.readfile = readfile
genv.isfile = isfile
genv.delfile = delfile
genv.makefolder = makefolder
genv.isfolder = isfolder
genv.listfiles = listfiles
genv.setclipboard = setclipboard
genv.queue_on_teleport = queue_on_teleport

-- HttpService JSON, used by Config.Save and Webhook.
local httpService = game:GetService("HttpService")
httpService.JSONEncode = function(_, value)
	return jsonEncode(value)
end
httpService.JSONDecode = function(_, text)
	return jsonDecode(text)
end

-- TeleportService used by AutoStart / AfkLoop.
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
local userInput = mock.services.UserInputService
local localPlayer = mock.services.Players.LocalPlayer

local function fireHeartbeat(steps)
	for _ = 1, (steps or 1) do
		-- The mock throws __mock_stop__ after 40 task.wait() calls. Reset
		-- the counter so a heartbeat never sees the harness stop signal.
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

-- Remotes: a recorder that can be switched to throw on demand.
local assets = mock.Instance.new("Folder", "Assets")
local remotesFolder = mock.Instance.new("Folder", "Remotes")
local postCalls = {}
local remoteShouldFail = false
local postRemote = mock.Instance.new("RemoteEvent", "POST")
postRemote.Name = "POST"
postRemote.FireServer = function(_, ...)
	if remoteShouldFail then
		error("chaos remote failure", 0)
	end
	table.insert(postCalls, table.pack(...))
end
local getRemote = mock.Instance.new("RemoteFunction", "GET")
getRemote.Name = "GET"
getRemote.InvokeServer = function()
	return nil
end
postRemote.Parent = remotesFolder
getRemote.Parent = remotesFolder
remotesFolder.Parent = assets
assets.Parent = mock.ReplicatedStorage

-- Titans folder with one live titan.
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

-- Player character with humanoid and root part.
local character, charRoot = makeCharacter(mock.Vector3.new(0, 0, 0))
localPlayer.Character = character

section("Chaos: boot")
local bootOk, bootError = pcall(bundle.main, bundle)
check("the bundle boots without an error", bootOk == true, tostring(bootError))
local suite = genv.AOTRSuite
check("the suite handle is running", suite ~= nil and suite.Running == true)
check("the interface exists", mock.CoreGui:FindFirstChild("AOTRSuiteUI") ~= nil)
check("the boot report is clean", suite ~= nil and errorsIn(suite.Diagnostics.report()) == nil, suite and suite.Diagnostics.report() or "")
local spawnProblems = runSpawnedOnce()
check("the first loop pass has no errors", #spawnProblems == 0, table.concat(spawnProblems, " | "))
local S = function()
	return suite.Ctx.Config.Get()
end
S().AutoFarm = true
S().CombatEngine = "Classic"
S().TargetPriority = "Closest"
S().FarmMethod = "Blade"
S().AutoReload = false
S().AutoRefill = false
S().MultiHit = 1
S().BossDamage = 0
fireHeartbeat(2)
check("the baseline heartbeat is clean", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
check("AutoFarm picks the live titan", suite.Ctx.state.target ~= nil)

--------------------------------------------------------------------------------
section("Chaos: respawn lifecycle")
--------------------------------------------------------------------------------
suite.Diagnostics.clear(true)
local oldCharacter = localPlayer.Character
local newCharacter, newRoot = makeCharacter(mock.Vector3.new(0, 0, 4))
localPlayer.Character = newCharacter
pcall(function()
	localPlayer.CharacterAdded:Fire(newCharacter)
end)
fireHeartbeat(2)
check("a respawn mid-run records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
check("AutoFarm resumes after respawn", suite.Ctx.state.target ~= nil)
check("the new character root is different", oldCharacter ~= localPlayer.Character and newRoot.Position ~= nil)
local problemsAfterRespawn = runSpawnedOnce()
check("spawned loops survive a respawn", #problemsAfterRespawn == 0, table.concat(problemsAfterRespawn, " | "))
check("the respawn loop pass records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())

--------------------------------------------------------------------------------
section("Chaos: titan despawn")
--------------------------------------------------------------------------------
suite.Diagnostics.clear(true)
S().AutoFarm = true
S().CombatEngine = "Classic"
if titan then
	pcall(function()
		titan:Destroy()
	end)
end
fireHeartbeat(3)
check("a titan destroyed mid-fight records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
titan, titanNape = makeTitan("Titan", mock.Vector3.new(0, 5, 0))
pcall(function()
	suite.Ctx.Targets.scan(true)
end)
fireHeartbeat(3)
check("a new titan is picked up after the despawn", suite.Ctx.state.target ~= nil and errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
S().AutoFarm = false

--------------------------------------------------------------------------------
section("Chaos: teleport lifecycle")
--------------------------------------------------------------------------------
suite.Diagnostics.clear(true)
newRoot.Position = mock.Vector3.new(48000, 300, -48000)
newRoot.CFrame = mock.CFrame.new(48000, 300, -48000)
fireHeartbeat(2)
check("a long teleport records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
newRoot.Position = mock.Vector3.new(0, 0, 0)
newRoot.CFrame = mock.CFrame.new(0, 0, 0)
fireHeartbeat(2)
check("returning from the teleport records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())

--------------------------------------------------------------------------------
section("Chaos: rapid toggle storm")
--------------------------------------------------------------------------------
suite.Diagnostics.clear(true)
local engines = { "Classic", "Nape Orbit", "Behind-Neck Lock", "Bezier Strike", "Hit and Run", "Aerial Dive" }
local stormOk = true
local stormError = nil
for round = 1, 25 do
	local ok, err = pcall(function()
		local current = S()
		current.AutoFarm = (round % 2 == 1)
		current.TitanEsp = (round % 3 == 0)
		current.AutoReload = (round % 4 == 0)
		current.AutoRefill = (round % 5 == 0)
		current.AfkLoop = (round % 2 == 0)
		current.AutoStart = (round % 3 == 1)
		current.RaidSolver = (round % 2 == 1)
		current.AutoRoll = (round % 4 == 1)
		current.Humanizer = (round % 2 == 0)
		current.CombatEngine = engines[(round % #engines) + 1]
		local level = round % 4
		current.PotatoMode = level
		if suite.Ctx.Optimizer and type(suite.Ctx.Optimizer.setLevel) == "function" then
			suite.Ctx.Optimizer.setLevel(level)
		end
		if round % 5 == 0 then
			fireHeartbeat(1)
		end
	end)
	if not ok and stormError == nil then
		stormError = tostring(err)
	end
end
check("the toggle storm itself never threw", stormOk and stormError == nil, stormError)
pcall(function()
	if suite.Ctx.Optimizer and type(suite.Ctx.Optimizer.setLevel) == "function" then
		suite.Ctx.Optimizer.setLevel(0)
	end
end)
local stormSettings = S()
stormSettings.AutoFarm = false
stormSettings.TitanEsp = false
stormSettings.AutoReload = false
stormSettings.AutoRefill = false
stormSettings.AfkLoop = false
stormSettings.AutoStart = false
stormSettings.RaidSolver = false
stormSettings.AutoRoll = false
stormSettings.Humanizer = false
stormSettings.CombatEngine = "Classic"
stormSettings.PotatoMode = 0
fireHeartbeat(1)
check("the toggle storm records no errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
local stormProblems = runSpawnedOnce()
check("spawned loops survive the toggle storm", #stormProblems == 0, table.concat(stormProblems, " | "))
check("the post-storm loop pass is clean", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())

--------------------------------------------------------------------------------
section("Chaos: failing remote")
--------------------------------------------------------------------------------
suite.Diagnostics.clear(true)
S().AutoFarm = true
S().CombatEngine = "Classic"
remoteShouldFail = true
fireHeartbeat(3)
check("a failing POST remote does not crash the suite", suite.Running == true and mock.CoreGui:FindFirstChild("AOTRSuiteUI") ~= nil)
check("the suite still answers after the remote failure", pcall(function()
	return suite.Ctx.state.running
end))
remoteShouldFail = false
suite.Diagnostics.clear(true)
fireHeartbeat(2)
check("the suite recovers after the remote works again", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
S().AutoFarm = false

--------------------------------------------------------------------------------
section("Chaos: garbage settings")
--------------------------------------------------------------------------------
suite.Diagnostics.clear(true)
local config = suite.Ctx.Config
local saved = {
	HoverSpeed = S().HoverSpeed,
	HoverHeight = S().HoverHeight,
	OrbitRadius = S().OrbitRadius,
	ComboLength = S().ComboLength,
	MaxPing = S().MaxPing,
	DropMagnetRadius = S().DropMagnetRadius,
	MacroSpeed = S().MacroSpeed,
	TaskRetryLimit = S().TaskRetryLimit,
	RaidEnrageHp = S().RaidEnrageHp,
	UpgradePriority = S().UpgradePriority,
	SalvageKeepKeywords = S().SalvageKeepKeywords,
	WatchdogTimeout = S().WatchdogTimeout,
}
local garbageOk, garbageError = pcall(function()
	local current = S()
	current.AutoFarm = true
	current.CombatEngine = "Nape Orbit"
	current.HoverSpeed = "fast"
	current.HoverHeight = {}
	current.OrbitRadius = "wide"
	current.ComboLength = {}
	current.MaxPing = "high"
	current.DropMagnetRadius = "big"
	current.MacroSpeed = "quick"
	current.TaskRetryLimit = "many"
	current.RaidEnrageHp = "low"
	current.UpgradePriority = 123
	current.SalvageKeepKeywords = "not a table"
	current.WatchdogTimeout = "soon"
end)
fireHeartbeat(2)
local garbageProblems = runSpawnedOnce()
check("garbage settings are tolerated by the heartbeat", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
check("garbage settings are tolerated by spawned loops", #garbageProblems == 0, table.concat(garbageProblems, " | "))
check("the garbage settings pass itself never threw", garbageOk, garbageError)
for key, value in pairs(saved) do
	S()[key] = value
end
S().AutoFarm = false
S().CombatEngine = "Classic"
suite.Diagnostics.clear(true)
fireHeartbeat(1)
check("the suite recovers after the garbage settings", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())

--------------------------------------------------------------------------------
section("Chaos: config schema persistence")
--------------------------------------------------------------------------------
local configOk, configError = pcall(function()
	Config = suite.Ctx.Config
	Config.New("chaos_save")
	local current = Config.Get()
	current.AutoFarm = true
	current.OrbitRadius = 42
	current.CustomChaosKey = "keep me"
	Config.Set("NestedTest.Value", 7)
	local savedOk = Config.Save("chaos_save")
	check("a config profile saves to disk", savedOk == true)
	local raw = files[normalizePath(Config.profilePath("chaos_save"))]
	check("the saved profile is valid JSON text", type(raw) == "string" and #raw > 50)
	local decoded = jsonDecode(raw)
	check("saved config keeps typed values", type(decoded) == "table" and decoded.AutoFarm == true and decoded.OrbitRadius == 42 and decoded.CustomChaosKey == "keep me")
	check("saved config keeps nested values", type(decoded.NestedTest) == "table" and decoded.NestedTest.Value == 7)
	local defaultCount = 0
	for _ in pairs(Config.DEFAULTS) do
		defaultCount = defaultCount + 1
	end
	local savedCount = 0
	for _ in pairs(decoded) do
		savedCount = savedCount + 1
	end
	check("the saved profile carries the full schema", savedCount >= defaultCount and decoded.Keybinds ~= nil and decoded.CombatEngine ~= nil, tostring(savedCount) .. "/" .. tostring(defaultCount))

	-- A legacy profile that only has a couple of old keys must load with
	-- every default filled back in.
	local legacyPath = Config.profilePath("legacy_test")
	writefile(legacyPath, jsonEncode({ AutoFarm = true, HoverHeight = 321, Keybinds = { ToggleFarm = "F4" } }))
	local loaded = Config.loadProfile("legacy_test")
	local merged = Config.Get()
	check("a legacy profile loads", loaded == true)
	check("legacy values are kept", merged.AutoFarm == true and merged.HoverHeight == 321)
	check("legacy keybind override is kept", type(merged.Keybinds) == "table" and merged.Keybinds.ToggleFarm == "F4")
	check("missing keys are filled from defaults", merged.CombatEngine == Config.DEFAULTS.CombatEngine and merged.SafetyTime == Config.DEFAULTS.SafetyTime and merged.Keybinds.ToggleUI == Config.DEFAULTS.Keybinds.ToggleUI)
	check("the active profile file is written", type(files[normalizePath(Config.ACTIVE_FILE)]) == "string" and files[normalizePath(Config.ACTIVE_FILE)]:find("legacy_test", 1, true) ~= nil)
	check("switching profiles reloads the saved profile", Config.Select("chaos_save") == "chaos_save" and Config.Get().OrbitRadius == 42)

	-- Delete must remove the file and fall back to default when needed.
	local beforeDelete = files[normalizePath(Config.profilePath("legacy_test"))] ~= nil
	Config.Delete("legacy_test")
	check("deleting a profile removes its file", beforeDelete and files[normalizePath(Config.profilePath("legacy_test"))] == nil)
end)
check("the config chaos block ran without throwing", configOk, configError)
-- Back to a clean default profile for the rest of the run.
suite.Ctx.Config.New("default")
suite.Diagnostics.clear(true)

--------------------------------------------------------------------------------
section("Chaos: presets and restart")
--------------------------------------------------------------------------------
local hub = suite.Ctx.Hub
local presetOk, presetError = pcall(function()
	check("the default profile starts with AutoFarm off", S().AutoFarm == false and S().CombatEngine == "Classic")
	hub.applyPreset("Full-AFK")
	local full = S()
	check("Full-AFK preset applies", full.AutoFarm == true and full.AfkLoop == true and full.AutoStart == true and full.AutoNextStage == true)
	hub.applyPreset("Legit/Stealth")
	local legit = S()
	check("Legit/Stealth preset applies", legit.AutoFarm == true and legit.CombatEngine == "Nape Orbit" and legit.Humanizer == true and legit.ProximityDetect == true)
	hub.applyPreset("Raid-Carry")
	local raid = S()
	check("Raid-Carry preset applies", raid.AutoFarm == true and raid.RaidSolver == true and raid.TargetPriority == "Smart")
	hub.applyPreset("Speed-Farm")
	local speed = S()
	check("Speed-Farm preset applies", speed.CombatEngine == "Aerial Dive" and speed.MultiHit == 9 and speed.PredictionEnabled == true)
	hub.applyPreset("Potato-AFK")
	local potato = S()
	check("Potato-AFK preset applies", potato.PotatoMode == 3 and potato.AutoFarm == true and potato.HudVisible == false)
	fireHeartbeat(1)
	check("presets do not record errors", errorsIn(suite.Diagnostics.report()) == nil, suite.Diagnostics.report())
end)
check("the preset block ran without throwing", presetOk, presetError)
pcall(function()
	if suite.Ctx.Optimizer and type(suite.Ctx.Optimizer.setLevel) == "function" then
		suite.Ctx.Optimizer.setLevel(0)
	end
end)
S().PotatoMode = 0
S().AutoFarm = false

-- Stop and reboot: the second instance must come up just as clean.
local stopOk, stopError = pcall(function()
	suite.Stop()
end)
check("the suite stops cleanly", stopOk == true and suite.Running == false, tostring(stopError))
check("stopping removes the interface", mock.CoreGui:FindFirstChild("AOTRSuiteUI") == nil)
suite.Ctx.Config.New("default")
mock.spawned = {}
mock.waits = 0
local rebootOk, rebootError = pcall(bundle.main, bundle)
check("a second boot after Stop works", rebootOk == true, tostring(rebootError))
local suite2 = genv.AOTRSuite
check("the rebooted suite is a fresh running instance", suite2 ~= nil and suite2 ~= suite and suite2.Running == true)
check("the rebooted interface exists", mock.CoreGui:FindFirstChild("AOTRSuiteUI") ~= nil)
check("the rebooted boot report is clean", suite2 ~= nil and errorsIn(suite2.Diagnostics.report()) == nil, suite2 and suite2.Diagnostics.report() or "")
local rebootProblems = runSpawnedOnce()
check("the rebooted loops start cleanly", #rebootProblems == 0, table.concat(rebootProblems, " | "))

--------------------------------------------------------------------------------
section("Chaos: panic unload")
--------------------------------------------------------------------------------
suite2 = genv.AOTRSuite
local settings2 = suite2.Ctx.Config.Get()
settings2.AutoFarm = true
settings2.AutoStart = true
settings2.Kaitun = true
local panicRoot = localPlayer.Character and localPlayer.Character:FindFirstChild("HumanoidRootPart")
if panicRoot then
	panicRoot.CanCollide = false
end
local panicOk, panicError = pcall(function()
	suite2.Ctx.Panic.trigger()
end)
check("the panic key triggers without error", panicOk == true, tostring(panicError))
check("the panic key stops the suite", suite2.Running == false)
check("the panic key turns the farm toggles off", settings2.AutoFarm == false and settings2.AutoStart == false and settings2.Kaitun == false)
check("the panic key removes the interface", mock.CoreGui:FindFirstChild("AOTRSuiteUI") == nil)
check("the panic key disarms its listener", suite2.Ctx.Panic.isListening() == false)
check("the panic key restores character collision", panicRoot == nil or panicRoot.CanCollide == true)
local hotkeyOk = pcall(function()
	userInput.InputBegan:Fire({ KeyCode = { Name = "F2" } })
end)
check("the F2 hotkey after panic does not re-enable AutoFarm", hotkeyOk == true and settings2.AutoFarm == false)
local postPanicHeartbeat = pcall(function()
	heartbeat:Fire(0.016)
end)
check("a heartbeat after panic is harmless", postPanicHeartbeat == true and settings2.AutoFarm == false)
check("the suite has no recorded panic-run errors", errorsIn(suite2.Diagnostics.report()) == nil, suite2.Diagnostics.report())

--------------------------------------------------------------------------------
-- Result
--------------------------------------------------------------------------------

print("")
if failures > 0 then
	print(("%d of %d chaos checks failed."):format(failures, checks))
	error("chaos checks failed", 0)
end
print(("all %d chaos checks passed."):format(checks))
