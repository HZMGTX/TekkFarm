-- Agent 8 (Evolution Cycle 2) check runner for Visuals:
-- ESP pools, max distance, distance labels, current target marker, waypoint
-- beacon, tracers, stations, drops, dangers, players and lifecycle safety.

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

local warnings = {}
warn = function(...)
	local parts = {}
	for index = 1, select("#", ...) do
		table.insert(parts, tostring(select(index, ...)))
	end
	table.insert(warnings, table.concat(parts, " "))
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
getgenv = function()
	return _G
end

local function load(path)
	local factory = require(path)
	setfenv(factory, getfenv(0))
	return factory
end

local function New(className, name)
	local instance = Instance.new(className)
	if name then
		instance.Name = name
	end
	return instance
end

-- Busy wait until os.clock reaches the target, used to let the built-in
-- drop, danger and station scan throttles elapse without sleeping.
local function reachClock(target)
	local guard = 0
	while os.clock() < target and guard < 50000000 do
		guard = guard + 1
	end
end

------------------------------------------------------------------
-- Context
------------------------------------------------------------------

local settings = {
	TitanEsp = false,
	EspNapes = true,
	EspBosses = true,
	EspStations = false,
	EspDrops = false,
	EspPlayers = false,
	EspDangerZones = true,
	EspTracers = false,
	EspCurrentTarget = false,
	WaypointBeacon = false,
	EspMaxDistance = 0,
	EspDistanceLabels = false,
}

local Ctx = { state = { running = true } }
Ctx.Util = load("../../src/Util")(Ctx)
Ctx.Core = load("../../src/Core")(Ctx)
Ctx.Config = {
	Get = function()
		return settings
	end,
	Set = function(key, value)
		settings[key] = value
	end,
}

local Players = mock.services.Players
local localPlayer = Players.LocalPlayer
local localCharacter = localPlayer.Character
local localRoot = localCharacter:FindFirstChild("HumanoidRootPart")
localRoot.Position = Vector3.new(0, 0, 0)
local defaultGetPlayers = Players.GetPlayers

local titanList = {}
Ctx.Targets = {
	getTitans = function()
		return titanList
	end,
}
local stations = {}
Ctx.Reload = {
	stations = function()
		return stations
	end,
}
Ctx.MacroRecorder = nil
Ctx.TaskSequencer = nil

Ctx.Visuals = load("../../src/Visuals")(Ctx)
local V = Ctx.Visuals

------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------

local function countClass(node, className)
	local total = 0
	for _, child in ipairs(node:GetDescendants()) do
		if child.ClassName == className then
			total = total + 1
		end
	end
	return total
end

local function hasText(node, text)
	for _, child in ipairs(node:GetDescendants()) do
		if child.ClassName == "TextLabel" and child.Text == text then
			return true
		end
	end
	return false
end

local function labelOf(node)
	for _, child in ipairs(node:GetDescendants()) do
		if child.ClassName == "TextLabel" then
			return child.Text
		end
	end
	return nil
end

local function makeTitan(name, position, extra)
	local model = New("Model", name)
	local hitboxes = New("Folder", "Hitboxes")
	local hit = New("Folder", "Hit")
	local nape = New("BasePart", "Nape")
	nape.Position = position
	nape.Parent = hit
	hit.Parent = hitboxes
	hitboxes.Parent = model
	local humanoid = New("Humanoid", "Humanoid")
	humanoid.Health = 80
	humanoid.MaxHealth = 100
	humanoid.Parent = model
	local rootPart = New("BasePart", "HumanoidRootPart")
	rootPart.Position = position
	rootPart.Parent = model
	local folder = mock.Workspace:FindFirstChild("Titans")
	if not folder then
		folder = New("Folder", "Titans")
		folder.Parent = mock.Workspace
	end
	model.Parent = folder
	local entry = {
		model = model,
		name = name,
		nape = nape,
		humanoid = humanoid,
		dist = math.sqrt(position.X * position.X + position.Y * position.Y + position.Z * position.Z),
	}
	if type(extra) == "table" then
		for key, value in pairs(extra) do
			entry[key] = value
		end
	end
	table.insert(titanList, entry)
	return entry, model, nape
end

------------------------------------------------------------------
-- Defaults
------------------------------------------------------------------

local nearEntry, nearModel, nearNape = makeTitan("Titan_Near", Vector3.new(12, 5, 0))
V.update()
check("defaults draw nothing", V.state.objects == 0 and V.state.titans == 0 and V.state.napes == 0, tostring(V.state.objects))

------------------------------------------------------------------
-- Titan ESP, pooling and max distance
------------------------------------------------------------------

settings.TitanEsp = true
V.update()
check("titan ESP draws the titan and the nape", V.state.titans == 1 and V.state.napes == 1, V.state.titans .. "/" .. V.state.napes)
check("titan highlight was created", countClass(nearModel, "Highlight") >= 1, countClass(nearModel, "Highlight"))
check("titan label keeps the existing format", hasText(nearModel, "Titan_Near 80% 13m") or hasText(nearNape, "Titan_Near 80% 13m"), labelOf(nearNape))
check("nape label has no distance suffix by default", hasText(nearNape, "NAPE"), labelOf(nearNape))

settings.EspMaxDistance = 10
V.update()
check("max distance hides a far titan", V.state.titans == 0 and V.state.napes == 0, V.state.titans .. "/" .. V.state.napes)
check("hidden titan loses its highlight and label", countClass(nearModel, "Highlight") == 0 and countClass(nearNape, "BillboardGui") == 0, countClass(nearModel, "Highlight"))

settings.EspMaxDistance = 20
V.update()
check("raising max distance shows the titan again", V.state.titans == 1 and V.state.napes == 1, V.state.titans .. "/" .. V.state.napes)

settings.EspMaxDistance = nil
V.update()
check("nil max distance means unlimited", V.state.titans == 1, V.state.titans)
settings.EspMaxDistance = 0
V.update()
check("zero max distance means unlimited", V.state.titans == 1, V.state.titans)

-- Destroying the highlight behind the module's back must be recovered.
local highlight = nearModel:FindFirstChild("AOTREsp")
if highlight then
	highlight:Destroy()
end
V.update()
check("a destroyed highlight is recreated on the next update", countClass(nearModel, "Highlight") >= 1, countClass(nearModel, "Highlight"))

------------------------------------------------------------------
-- Distance labels
------------------------------------------------------------------

settings.EspDistanceLabels = true
V.update()
check("distance labels append studs to the nape label", hasText(nearNape, "NAPE [13m]"), labelOf(nearNape))
check("titan label keeps its distance and health", hasText(nearModel, "Titan_Near 80% 13m") or hasText(nearNape, "Titan_Near 80% 13m"), labelOf(nearNape))
settings.EspDistanceLabels = false
V.update()
check("distance suffix disappears when the toggle is off", hasText(nearNape, "NAPE"), labelOf(nearNape))

------------------------------------------------------------------
-- Current target marker
------------------------------------------------------------------

Ctx.state.target = nearEntry
settings.TitanEsp = false
settings.EspCurrentTarget = true
V.update()
check("target marker works while titan ESP is off", V.state.targetMarker == 1 and V.state.titans == 0 and V.state.napes == 0, V.state.targetMarker)
check("target marker label is drawn on the nape", hasText(nearNape, "TARGET"), labelOf(nearNape))
check("target marker highlight is drawn on the nape", countClass(nearNape, "Highlight") >= 1, countClass(nearNape, "Highlight"))

settings.EspDistanceLabels = true
V.update()
check("target marker shows the distance when labels are on", hasText(nearNape, "TARGET [13m]"), labelOf(nearNape))
settings.EspDistanceLabels = false

Ctx.state.target = nil
V.update()
check("target marker is removed when the target is cleared", V.state.targetMarker == 0 and countClass(nearNape, "Highlight") == 0 and countClass(nearNape, "BillboardGui") == 0, V.state.targetMarker)
settings.EspCurrentTarget = false
V.update()
check("turning every toggle off deactivates the module", V.state.active == false and V.state.objects == 0, tostring(V.state.active))

------------------------------------------------------------------
-- Waypoint beacon
------------------------------------------------------------------

settings.WaypointBeacon = true
check("setBeacon accepts a table position", V.setBeacon({ x = 5, y = 6, z = 7 }) == true)
check("getBeacon returns the manual position", type(V.getBeacon()) == "table" and V.getBeacon().x == 5 and V.getBeacon().z == 7)
V.update()
local anchor = mock.Workspace:FindFirstChild("AOTRWaypointBeacon")
check("beacon creates its anchor part", anchor ~= nil and anchor.Position.X == 5 and anchor.Position.Y == 6 and anchor.Position.Z == 7, anchor and tostring(anchor.Position))
check("beacon draws its marker", V.state.beacon == 1 and anchor ~= nil and hasText(anchor, "WAYPOINT") and countClass(anchor, "Highlight") >= 1, V.state.beacon)
check("beacon is counted in the object total", V.state.objects == 1, V.state.objects)

check("setBeacon accepts a Vector3", V.setBeacon(Vector3.new(1, 2, 3)) == true)
V.update()
check("beacon anchor follows the new position", anchor ~= nil and anchor.Position.X == 1 and anchor.Position.Y == 2 and anchor.Position.Z == 3, anchor and tostring(anchor.Position))
-- Live Roblox returns "vector" from type() for Vector3 values. The mock
-- Vector3 is a table, so cover the live kind with a native Luau vector.
if vector and type(vector.create) == "function" then
	check("setBeacon accepts a native Luau vector (live Roblox Vector3)", V.setBeacon(vector.create(4, 5, 6)) == true)
	local got = V.getBeacon()
	check("getBeacon converts the native vector coordinates", type(got) == "table" and got.x == 4 and got.y == 5 and got.z == 6, got and tostring(got.x) .. "/" .. tostring(got.y) .. "/" .. tostring(got.z))
	V.setBeacon(Vector3.new(1, 2, 3))
end
check("setBeacon rejects text", V.setBeacon("nope") == false)
check("setBeacon rejects NaN coordinates", V.setBeacon({ x = 0 / 0, y = 0, z = 0 }) == false)
check("setBeacon rejects infinite coordinates", V.setBeacon({ x = math.huge, y = 0, z = 0 }) == false)

settings.EspDistanceLabels = true
V.update()
check("beacon shows the distance when labels are on", anchor ~= nil and hasText(anchor, "WAYPOINT [3m]"), anchor and labelOf(anchor))
settings.EspDistanceLabels = false

-- Automatic sources: Ctx.state, a module state table and a module function.
V.clearBeacon()
Ctx.state.waypoint = { x = 9, y = 0, z = 0 }
V.update()
anchor = mock.Workspace:FindFirstChild("AOTRWaypointBeacon")
check("beacon reads Ctx.state.waypoint", anchor ~= nil and anchor.Position.X == 9 and V.state.beacon == 1, anchor and tostring(anchor.Position))
Ctx.state.waypoint = nil

Ctx.TaskSequencer = { state = { currentWaypoint = { X = 4, Y = 5, Z = 6 } } }
V.update()
anchor = mock.Workspace:FindFirstChild("AOTRWaypointBeacon")
check("beacon reads a module state waypoint", anchor ~= nil and anchor.Position.X == 4 and anchor.Position.Y == 5, anchor and tostring(anchor.Position))

Ctx.TaskSequencer = {
	currentWaypoint = function()
		return Vector3.new(7, 8, 9)
	end,
}
V.update()
anchor = mock.Workspace:FindFirstChild("AOTRWaypointBeacon")
check("beacon reads a module waypoint function", anchor ~= nil and anchor.Position.X == 7 and anchor.Position.Z == 9, anchor and tostring(anchor.Position))
Ctx.TaskSequencer = nil

V.clearBeacon()
V.update()
check("clearing the beacon removes the marker and the anchor", V.state.beacon == 0 and mock.Workspace:FindFirstChild("AOTRWaypointBeacon") == nil, V.state.beacon)

settings.WaypointBeacon = false
V.update()
check("turning the beacon off deactivates the module", V.state.active == false and V.state.objects == 0, tostring(V.state.active))

------------------------------------------------------------------
-- Stations, drops and danger zones
------------------------------------------------------------------

local stationPart = New("BasePart", "RefillStation")
stationPart.Position = Vector3.new(15, 0, 0)
local stationPrompt = New("ProximityPrompt", "Prompt")
stationPrompt.Parent = stationPart
stationPart.Parent = mock.Workspace
stations = { { prompt = stationPrompt } }

local dropPart = New("BasePart", "Drop_Orb")
dropPart.Position = Vector3.new(20, 0, 0)
dropPart.Parent = mock.Workspace

local dangerPart = New("BasePart", "DangerZone")
dangerPart.Position = Vector3.new(25, 0, 0)
dangerPart.Parent = mock.Workspace

settings.TitanEsp = true
settings.EspStations = true
settings.EspDrops = true
settings.EspDangerZones = true
-- Let the station, drop and danger scan throttles elapse.
reachClock(3.2)
reachClock(os.clock() + 1.2)
V.update()
check("station ESP finds the station", V.state.stations == 1 and hasText(stationPart, "STATION"), V.state.stations)
check("drop ESP finds the drop", V.state.drops == 1 and hasText(dropPart, "DROP"), V.state.drops)
check("danger ESP finds the danger zone", V.state.dangers == 1 and countClass(dangerPart, "Highlight") >= 1, V.state.dangers)

settings.EspDistanceLabels = true
V.update()
check("station label gets the distance suffix", hasText(stationPart, "STATION [15m]"), labelOf(stationPart))
check("drop label gets the distance suffix", hasText(dropPart, "DROP [20m]"), labelOf(dropPart))
settings.EspDistanceLabels = false

settings.EspMaxDistance = 10
reachClock(os.clock() + 1.1)
V.update()
check("max distance hides stations, drops, dangers and titans", V.state.stations == 0 and V.state.drops == 0 and V.state.dangers == 0 and V.state.titans == 0, V.state.stations .. "/" .. V.state.drops .. "/" .. V.state.dangers .. "/" .. V.state.titans)

settings.EspMaxDistance = 0
reachClock(os.clock() + 1.1)
V.update()
check("dropping the limit brings stations, drops, dangers and titans back", V.state.stations == 1 and V.state.drops == 1 and V.state.dangers == 1 and V.state.titans == 1, V.state.stations .. "/" .. V.state.drops .. "/" .. V.state.dangers .. "/" .. V.state.titans)

settings.EspStations = false
settings.EspDrops = false
settings.EspDangerZones = false
V.update()
check("turning station, drop and danger ESP off cleans their objects", V.state.stations == 0 and V.state.drops == 0 and V.state.dangers == 0 and countClass(stationPart, "BillboardGui") == 0 and countClass(dropPart, "BillboardGui") == 0 and countClass(dangerPart, "Highlight") == 0)

------------------------------------------------------------------
-- Tracers
------------------------------------------------------------------

settings.EspTracers = true
V.update()
local tracerGui = mock.CoreGui:FindFirstChild("AOTREspTracers")
check("tracers draw a line for the titan", V.state.tracers == 1 and tracerGui ~= nil and countClass(tracerGui, "Frame") >= 1, V.state.tracers)

-- An entry without a model must not crash the tracer loop.
table.insert(titanList, { nape = nearNape, dist = 5 })
V.update()
check("a titan entry without a model is skipped safely", V.state.tracers == 1, V.state.tracers)
table.remove(titanList)

settings.EspTracers = false
V.update()
check("tracers are removed when the toggle is off", V.state.tracers == 0 and mock.CoreGui:FindFirstChild("AOTREspTracers") == nil, V.state.tracers)

------------------------------------------------------------------
-- Players and respawn
------------------------------------------------------------------

local otherPlayer = New("Player", "Mate")
otherPlayer.DisplayName = "Mate"
local otherCharacter = New("Model", "Character")
local otherRoot = New("BasePart", "HumanoidRootPart")
otherRoot.Position = Vector3.new(30, 0, 0)
otherRoot.Parent = otherCharacter
otherPlayer.Character = otherCharacter
Players.GetPlayers = function()
	return { localPlayer, otherPlayer }
end

settings.EspPlayers = true
V.update()
check("player ESP draws another player", V.state.players == 1 and hasText(otherRoot, "Mate 30m") and countClass(otherCharacter, "Highlight") >= 1, V.state.players)

settings.EspMaxDistance = 10
V.update()
check("max distance hides a far player", V.state.players == 0 and countClass(otherCharacter, "Highlight") == 0, V.state.players)

settings.EspMaxDistance = 0
V.update()
check("removing the limit shows the player again", V.state.players == 1, V.state.players)

-- Respawn: a brand-new character and root on the same player.
local newCharacter = New("Model", "Character")
local newRoot = New("BasePart", "HumanoidRootPart")
newRoot.Position = Vector3.new(40, 0, 0)
newRoot.Parent = newCharacter
otherPlayer.Character = newCharacter
V.update()
check("player ESP follows a respawned character", V.state.players == 1 and hasText(newRoot, "Mate 40m") and countClass(newCharacter, "Highlight") >= 1, V.state.players)
check("the old character loses its highlight after respawn", countClass(otherCharacter, "Highlight") == 0, countClass(otherCharacter, "Highlight"))

settings.EspPlayers = false
V.update()
check("player ESP cleans up when toggled off", V.state.players == 0 and countClass(newCharacter, "Highlight") == 0, V.state.players)
Players.GetPlayers = defaultGetPlayers

------------------------------------------------------------------
-- Stale references, missing modules and nil config
------------------------------------------------------------------

local warningsBefore = #warnings
table.remove(titanList)
nearModel:Destroy()
V.update()
check("a destroyed titan and its nape are cleaned up", V.state.titans == 0 and V.state.napes == 0 and countClass(nearNape, "BillboardGui") == 0, V.state.titans .. "/" .. V.state.napes)

settings.EspStations = true
local savedReload = Ctx.Reload
Ctx.Reload = nil
V.update()
check("station ESP survives a missing Reload module", #warnings == warningsBefore, warnings[#warnings])
Ctx.Reload = savedReload
settings.EspStations = false

local savedTargets = Ctx.Targets
Ctx.Targets = nil
V.update()
check("ESP survives a missing Targets module", #warnings == warningsBefore and V.state.titans == 0, warnings[#warnings])
Ctx.Targets = savedTargets

local savedGet = Ctx.Config.Get
Ctx.Config.Get = function()
	return nil
end
V.update()
check("a nil config is treated as all features off", #warnings == warningsBefore and V.state.active == false and V.state.objects == 0, warnings[#warnings])
Ctx.Config.Get = savedGet

settings.TitanEsp = false
V.update()
V.destroy()
check("destroy leaves no ESP objects or pools", V.state.objects == 0 and V.state.active == false and countClass(mock.Workspace, "Highlight") == 0 and countClass(mock.Workspace, "BillboardGui") == 0)
check("the beacon anchor is gone after destroy", mock.Workspace:FindFirstChild("AOTRWaypointBeacon") == nil)

Ctx.state.running = false
settings.TitanEsp = true
V.update()
check("ESP destroys itself when the suite stopped", V.state.objects == 0 and countClass(mock.Workspace, "Highlight") == 0)
Ctx.state.running = true
settings.TitanEsp = false

check("no update raised an internal error", #warnings == 0, table.concat(warnings, " | "))

print("")
print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then
	error("agent 8 visuals checks failed", 0)
end
print(string.format("all %d agent 8 visuals checks passed.", checks))
