-- Agent 8 (Evolution Cycle 3) check runner for Visuals:
-- chams, health bars, off-screen threat arrows, tracer options, colour
-- overrides, waypoint path, camera tools and lifecycle hardening.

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
-- The real Roblox Enum has HighlightDepthMode, the mock does not by default.
if mock.Enum.HighlightDepthMode == nil then
	mock.Enum.HighlightDepthMode = { AlwaysOnTop = 1, Occluded = 2 }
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

local function reachClock(target)
	local guard = 0
	while os.clock() < target and guard < 80000000 do
		guard = guard + 1
	end
end

local function near(a, b, tolerance)
	return type(a) == "number" and type(b) == "number" and math.abs(a - b) <= (tolerance or 0.001)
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
	-- Cycle 3 keys
	EspChams = false,
	EspChamsMode = "AlwaysOnTop",
	EspChamFill = 30,
	EspHealthBars = false,
	EspThreatArrows = false,
	EspArrowRange = 400,
	EspTracerOrigin = "Bottom",
	EspTracerColor = "",
	EspColorTitans = "",
	EspColorBosses = "",
	EspColorNapes = "",
	EspColorDrops = "",
	WaypointPath = false,
	CameraFov = 0,
	CameraMaxZoom = 0,
	CameraOrbit = false,
	CameraOrbitRadius = 24,
	CameraOrbitSpeed = 30,
	CameraOrbitHeight = 8,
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

Ctx.Visuals = load("../../src/Visuals")(Ctx)
local V = Ctx.Visuals

local camera = mock.Workspace.CurrentCamera
local originalW2V = camera.WorldToViewportPoint

------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------

local function countClass(node, className)
	local total = 0
	if node == nil then
		return 0
	end
	for _, child in ipairs(node:GetDescendants()) do
		if child.ClassName == className then
			total = total + 1
		end
	end
	return total
end

local function labelTextOf(node)
	for _, child in ipairs(node:GetDescendants()) do
		if child.ClassName == "TextLabel" and child.Name == "Text" then
			return child.Text
		end
	end
	return nil
end

local function labelColourOf(node, wantedText)
	for _, child in ipairs(node:GetDescendants()) do
		if child.ClassName == "TextLabel" and child.Name == "Text" then
			if wantedText == nil or child.Text == wantedText then
				return child.TextColor3
			end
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

local function removeTitan(entry)
	for index = #titanList, 1, -1 do
		if titanList[index] == entry then
			table.remove(titanList, index)
		end
	end
	if entry and entry.model then
		entry.model:Destroy()
	end
end

------------------------------------------------------------------
-- Baseline and chams
------------------------------------------------------------------

local nearEntry, nearModel, nearNape = makeTitan("Titan_Near", Vector3.new(12, 5, 0))

settings.TitanEsp = true
V.update()
local baseHighlight = nearModel:FindFirstChild("AOTREsp")
check(
	"default highlight keeps the classic look",
	baseHighlight ~= nil and near(baseHighlight.FillTransparency, 0.7) and baseHighlight.DepthMode == 1,
	baseHighlight and tostring(baseHighlight.FillTransparency) .. "/" .. tostring(baseHighlight.DepthMode)
)
check("defaults draw no health bar, arrow or nape cham", nearNape:FindFirstChild("AOTREspHealth") == nil and nearNape:FindFirstChild("AOTREsp") == nil and countClass(nearNape, "BillboardGui") == 2 and V.state.healthBars == 0 and V.state.arrows == 0, countClass(nearNape, "BillboardGui"))
check("defaults leave the camera alone", V.state.camera == 0 and camera.FieldOfView == 70 and V.state.active == true, V.state.camera)

settings.EspChams = true
settings.EspChamFill = 60
settings.EspChamsMode = "Occluded"
V.update()
baseHighlight = nearModel:FindFirstChild("AOTREsp")
local napeCham = nearNape:FindFirstChild("AOTREsp")
check(
	"chams apply fill opacity and depth mode to the titan highlight",
	baseHighlight ~= nil and near(baseHighlight.FillTransparency, 0.4) and baseHighlight.DepthMode == 2 and near(baseHighlight.OutlineTransparency, 0),
	baseHighlight and tostring(baseHighlight.FillTransparency) .. "/" .. tostring(baseHighlight.DepthMode)
)
check("chams add a highlight on the nape", napeCham ~= nil and napeCham.Parent == nearNape and near(napeCham.FillTransparency, 0.4), napeCham and tostring(napeCham.FillTransparency))

settings.EspChamsMode = "BogusMode"
V.update()
baseHighlight = nearModel:FindFirstChild("AOTREsp")
check("an unknown chams mode falls back to AlwaysOnTop", baseHighlight ~= nil and baseHighlight.DepthMode == 1, baseHighlight and tostring(baseHighlight.DepthMode))

settings.EspChamFill = 500
V.update()
baseHighlight = nearModel:FindFirstChild("AOTREsp")
check("chams fill above 100 is clamped", baseHighlight ~= nil and near(baseHighlight.FillTransparency, 0), baseHighlight and tostring(baseHighlight.FillTransparency))

settings.EspChamFill = -20
V.update()
baseHighlight = nearModel:FindFirstChild("AOTREsp")
check("chams fill below 0 is clamped", baseHighlight ~= nil and near(baseHighlight.FillTransparency, 1), baseHighlight and tostring(baseHighlight.FillTransparency))

settings.EspChams = false
V.update()
baseHighlight = nearModel:FindFirstChild("AOTREsp")
check(
	"turning chams off restores the default highlight and removes the nape highlight",
	baseHighlight ~= nil and near(baseHighlight.FillTransparency, 0.7) and baseHighlight.DepthMode == 1 and nearNape:FindFirstChild("AOTREsp") == nil,
	baseHighlight and tostring(baseHighlight.FillTransparency)
)
settings.EspChamsMode = "AlwaysOnTop"
settings.EspChamFill = 30

-- Chams reach drops, stations and players as well.
local stationPart = New("BasePart", "RefillStation")
stationPart.Position = Vector3.new(15, 0, 0)
local stationPrompt = New("ProximityPrompt", "Prompt")
stationPrompt.Parent = stationPart
stationPart.Parent = mock.Workspace
stations = { { prompt = stationPrompt } }
local dropPart = New("BasePart", "Drop_Orb")
dropPart.Position = Vector3.new(20, 0, 0)
dropPart.Parent = mock.Workspace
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
settings.EspStations = true
settings.EspDrops = true
settings.EspPlayers = true
settings.EspChams = true
reachClock(os.clock() + 3.2)
V.update()
check(
	"chams draw highlights on stations, drops and players",
	stationPart:FindFirstChild("AOTREsp") ~= nil and dropPart:FindFirstChild("AOTREsp") ~= nil and countClass(otherCharacter, "Highlight") >= 1 and near(stationPart:FindFirstChild("AOTREsp").FillTransparency, 0.7),
	stationPart:FindFirstChild("AOTREsp") ~= nil
)
settings.EspChams = false
V.update()
check(
	"turning chams off removes station and drop highlights",
	stationPart:FindFirstChild("AOTREsp") == nil and dropPart:FindFirstChild("AOTREsp") == nil and stationPart:FindFirstChild("AOTREspLabel") ~= nil
)
settings.EspStations = false
settings.EspDrops = false
settings.EspPlayers = false
Players.GetPlayers = defaultGetPlayers
V.update()

------------------------------------------------------------------
-- Colour overrides
------------------------------------------------------------------

settings.EspChams = true
settings.EspColorTitans = "#FF0000"
V.update()
baseHighlight = nearModel:FindFirstChild("AOTREsp")
check(
	"the titan colour override accepts a hex colour with a hash",
	baseHighlight ~= nil and near(baseHighlight.FillColor.R, 1) and near(baseHighlight.FillColor.G, 0) and near(baseHighlight.FillColor.B, 0),
	baseHighlight and tostring(baseHighlight.FillColor.R)
)
settings.EspColorTitans = "not-a-colour"
V.update()
baseHighlight = nearModel:FindFirstChild("AOTREsp")
check(
	"a malformed colour keeps the built in titan colour",
	baseHighlight ~= nil and near(baseHighlight.FillColor.R, 90 / 255) and near(baseHighlight.FillColor.G, 200 / 255) and near(baseHighlight.FillColor.B, 1),
	baseHighlight and tostring(baseHighlight.FillColor.R)
)
settings.EspColorTitans = "00ff00"
V.update()
baseHighlight = nearModel:FindFirstChild("AOTREsp")
check("the titan colour override accepts hex without a hash", baseHighlight ~= nil and near(baseHighlight.FillColor.G, 1) and near(baseHighlight.FillColor.R, 0), baseHighlight and tostring(baseHighlight.FillColor.G))
settings.EspColorTitans = ""
settings.EspColorNapes = "#00FF00"
V.update()
local napeColour = labelColourOf(nearNape, "NAPE")
local titanColour = labelColourOf(nearNape, "Titan_Near 80% 13m")
check(
	"the nape colour override recolours the nape label only",
	napeColour ~= nil and near(napeColour.G, 1) and near(napeColour.R, 0) and titanColour ~= nil and near(titanColour.R, 90 / 255) and near(titanColour.G, 200 / 255),
	napeColour and tostring(napeColour.G)
)
settings.EspColorNapes = ""

local bossEntry, bossModel, bossNape = makeTitan("Boss_Titan", Vector3.new(14, 5, 0), { isBoss = true })
settings.EspColorBosses = "#0000FF"
V.update()
local bossHighlight = bossModel:FindFirstChild("AOTREsp")
check(
	"the boss colour override recolours bosses only",
	bossHighlight ~= nil and near(bossHighlight.FillColor.B, 1) and near(bossHighlight.FillColor.R, 0) and near(nearModel:FindFirstChild("AOTREsp").FillColor.R, 90 / 255),
	bossHighlight and tostring(bossHighlight.FillColor.B)
)
settings.EspColorBosses = ""
settings.EspChams = false
V.update()
removeTitan(bossEntry)
V.update()

------------------------------------------------------------------
-- Health bars
------------------------------------------------------------------

settings.EspHealthBars = true
V.update()
local healthBar = nearNape:FindFirstChild("AOTREspHealth")
local back = healthBar and healthBar:FindFirstChild("Back")
local fill = back and back:FindFirstChild("Fill")
local percentText = healthBar and healthBar:FindFirstChild("Percent")
check(
	"health bars draw over the titan with the current health",
	healthBar ~= nil and fill ~= nil and percentText ~= nil and near(fill.Size.X.Scale, 0.8) and percentText.Text == "80%" and V.state.healthBars == 1,
	healthBar and tostring(fill and fill.Size.X.Scale) .. " " .. tostring(percentText and percentText.Text)
)
check(
	"health bars count in the object total",
	V.state.objects == 3 and V.state.titans == 1 and V.state.napes == 1 and near(fill.BackgroundColor3.G, 220 / 255),
	tostring(V.state.objects) .. " " .. tostring(fill and fill.BackgroundColor3.G)
)

nearEntry.humanoid.Health = 20
V.update()
check(
	"health bars follow damage and switch to the low colour",
	near(fill.Size.X.Scale, 0.2) and percentText.Text == "20%" and near(fill.BackgroundColor3.R, 1) and near(fill.BackgroundColor3.G, 80 / 255),
	tostring(fill.Size.X.Scale) .. " " .. tostring(percentText.Text)
)

nearEntry.humanoid.Health = 50
V.update()
check(
	"health bars switch to the warning colour in the middle range",
	near(fill.Size.X.Scale, 0.5) and percentText.Text == "50%" and near(fill.BackgroundColor3.R, 1) and near(fill.BackgroundColor3.G, 200 / 255),
	tostring(fill.Size.X.Scale) .. " " .. tostring(percentText.Text)
)

nearEntry.humanoid.Health = 80
healthBar:Destroy()
V.update()
local recreatedBar = nearNape:FindFirstChild("AOTREspHealth")
check(
	"a destroyed health bar is recreated on the next update",
	recreatedBar ~= nil and recreatedBar ~= healthBar and near(recreatedBar:FindFirstChild("Back"):FindFirstChild("Fill").Size.X.Scale, 0.8),
	recreatedBar ~= nil
)

settings.EspHealthBars = false
V.update()
check("turning health bars off removes them", nearNape:FindFirstChild("AOTREspHealth") == nil and V.state.healthBars == 0, V.state.healthBars)

------------------------------------------------------------------
-- Threat arrows
------------------------------------------------------------------

local arrowGuiName = "AOTREspArrows"
camera.WorldToViewportPoint = function()
	return Vector3.new(960, 540, 10), true
end
settings.EspThreatArrows = true
V.update()
local arrowGui = mock.CoreGui:FindFirstChild(arrowGuiName)
check(
	"an on-screen titan draws no threat arrow",
	V.state.arrows == 0 and countClass(arrowGui, "TextLabel") == 0,
	tostring(V.state.arrows)
)

camera.WorldToViewportPoint = function()
	return Vector3.new(-300, 100, 5), true
end
V.update()
arrowGui = mock.CoreGui:FindFirstChild(arrowGuiName)
local arrowLabel = arrowGui and arrowGui:FindFirstChild("AOTRThreatArrow")
local expectedDx, expectedDy = -300 - 960, 100 - 540
local expectedLength = math.sqrt(expectedDx * expectedDx + expectedDy * expectedDy)
local unitX, unitY = expectedDx / expectedLength, expectedDy / expectedLength
local expectedReach = math.min((960 - 28) / math.abs(unitX), (540 - 28) / math.abs(unitY))
local expectedX, expectedY = 960 + unitX * expectedReach, 540 + unitY * expectedReach
local expectedRotation = math.deg(math.atan2(unitY, unitX))
check(
	"an off-screen titan draws a clamped edge arrow pointing at it",
	V.state.arrows == 1 and arrowLabel ~= nil and arrowLabel.Text == ">" and near(arrowLabel.Position.X.Offset, expectedX, 0.1) and near(arrowLabel.Position.Y.Offset, expectedY, 0.1) and near(arrowLabel.Rotation, expectedRotation, 0.1),
	arrowLabel and string.format("%s,%s rot %s", tostring(arrowLabel.Position.X.Offset), tostring(arrowLabel.Position.Y.Offset), tostring(arrowLabel.Rotation))
)
check("the arrow is counted in the object total", V.state.objects == 3 and V.state.titans == 1 and V.state.napes == 1, V.state.objects)

camera.WorldToViewportPoint = function()
	return Vector3.new(100, 100, -5), false
end
V.update()
arrowLabel = arrowGui and arrowGui:FindFirstChild("AOTRThreatArrow")
check(
	"a titan behind the camera gets an arrow on the opposite side",
	V.state.arrows == 1 and arrowLabel ~= nil and arrowLabel.Position.X.Offset > 960 and arrowLabel.Position.Y.Offset > 540,
	arrowLabel and string.format("%s,%s", tostring(arrowLabel.Position.X.Offset), tostring(arrowLabel.Position.Y.Offset))
)

local savedArrowRange = settings.EspArrowRange
settings.EspArrowRange = 10
V.update()
check("the arrow range hides far titans", V.state.arrows == 0, V.state.arrows)
settings.EspArrowRange = savedArrowRange
V.update()
check("raising the arrow range brings the arrow back", V.state.arrows == 1, V.state.arrows)

-- Boss arrows use the boss colour override.
local bossEntry2, bossModel2, bossNape2 = makeTitan("Boss_Arrow", Vector3.new(14, 5, 0), { isBoss = true })
settings.EspColorBosses = "#00FF00"
V.update()
arrowGui = mock.CoreGui:FindFirstChild(arrowGuiName)
local greenArrows, blueArrows = 0, 0
if arrowGui then
	for _, child in ipairs(arrowGui:GetChildren()) do
		if child.ClassName == "TextLabel" and child.Name == "AOTRThreatArrow" then
			if near(child.TextColor3.G, 1) and near(child.TextColor3.R, 0) then
				greenArrows = greenArrows + 1
			elseif near(child.TextColor3.B, 1) then
				blueArrows = blueArrows + 1
			end
		end
	end
end
check(
	"boss arrows use the boss colour and normal arrows keep the tracer colour",
	V.state.arrows == 2 and greenArrows == 1 and blueArrows >= 1,
	V.state.arrows .. " green=" .. greenArrows .. " blue=" .. blueArrows
)
settings.EspColorBosses = ""
removeTitan(bossEntry2)

camera.WorldToViewportPoint = function()
	return Vector3.new(1000, 500, 10), true
end
V.update()
arrowGui = mock.CoreGui:FindFirstChild(arrowGuiName)
check("returning on-screen removes the arrows", V.state.arrows == 0 and countClass(arrowGui, "TextLabel") == 0, tostring(V.state.arrows))
settings.EspThreatArrows = false
camera.WorldToViewportPoint = originalW2V
V.update()
check("turning the threat arrows off removes the arrow gui", mock.CoreGui:FindFirstChild(arrowGuiName) == nil and V.state.arrows == 0, tostring(mock.CoreGui:FindFirstChild(arrowGuiName)))

------------------------------------------------------------------
-- Tracer origin and colour
------------------------------------------------------------------

local function tracerFrame()
	local gui = mock.CoreGui:FindFirstChild("AOTREspTracers")
	if not gui then
		return nil
	end
	for _, child in ipairs(gui:GetDescendants()) do
		if child.ClassName == "Frame" and child.Name == "AOTRTracer" then
			return child
		end
	end
	return nil
end

settings.EspTracers = true
V.update()
local frame = tracerFrame()
check(
	"default tracers start at the bottom of the screen",
	frame ~= nil and near(frame.Position.X.Offset, 960) and near(frame.Position.Y.Offset, 1080) and V.state.tracers == 1,
	frame and string.format("%s,%s", tostring(frame.Position.X.Offset), tostring(frame.Position.Y.Offset))
)

local origins = {
	Center = { 960, 540 },
	Top = { 960, 0 },
	Left = { 0, 540 },
	Right = { 1920, 540 },
}
for originName, expected in pairs(origins) do
	settings.EspTracerOrigin = originName
	V.update()
	frame = tracerFrame()
	check(
		"tracer origin " .. originName .. " moves the tracer start",
		frame ~= nil and near(frame.Position.X.Offset, expected[1]) and near(frame.Position.Y.Offset, expected[2]),
		frame and string.format("%s,%s", tostring(frame.Position.X.Offset), tostring(frame.Position.Y.Offset))
	)
end
settings.EspTracerOrigin = "Sideways"
V.update()
frame = tracerFrame()
check("an unknown tracer origin falls back to the bottom", frame ~= nil and near(frame.Position.X.Offset, 960) and near(frame.Position.Y.Offset, 1080))
settings.EspTracerOrigin = "Bottom"

settings.EspTracerColor = "#112233"
V.update()
frame = tracerFrame()
check(
	"the tracer colour override recolours the tracer",
	frame ~= nil and near(frame.BackgroundColor3.R, 17 / 255) and near(frame.BackgroundColor3.G, 34 / 255) and near(frame.BackgroundColor3.B, 51 / 255),
	frame and tostring(frame.BackgroundColor3.R)
)
settings.EspTracerColor = "nope"
V.update()
frame = tracerFrame()
check(
	"a malformed tracer colour keeps the built in tracer colour",
	frame ~= nil and near(frame.BackgroundColor3.R, 120 / 255) and near(frame.BackgroundColor3.G, 170 / 255) and near(frame.BackgroundColor3.B, 1),
	frame and tostring(frame.BackgroundColor3.R)
)
settings.EspTracerColor = ""

-- A titan whose nape has no readable position must not break the loop.
local brokenModel = New("Model", "BrokenTitan")
brokenModel.Parent = mock.Workspace
local brokenNape = New("BasePart", "Nape")
brokenNape.Parent = brokenModel
local warningsBefore = #warnings
table.insert(titanList, { model = brokenModel, nape = brokenNape, dist = 5 })
V.update()
check(
	"a titan with an unreadable nape position is skipped safely",
	V.state.tracers == 1 and #warnings == warningsBefore and V.state.titans == 2,
	tostring(V.state.tracers) .. " titans=" .. tostring(V.state.titans) .. " warnings=" .. tostring(#warnings - warningsBefore)
)
table.remove(titanList)
brokenModel:Destroy()

settings.EspTracers = false
V.update()
check("turning tracers off removes the tracer gui", V.state.tracers == 0 and mock.CoreGui:FindFirstChild("AOTREspTracers") == nil, V.state.tracers)

------------------------------------------------------------------
-- Waypoint path
------------------------------------------------------------------

settings.TitanEsp = false
V.update()
check("turning the titan master off deactivates the module", V.state.active == false and V.state.objects == 0, tostring(V.state.active))

settings.WaypointPath = true
check("the waypoint path needs a beacon", V.setBeacon({ x = 30, y = 0, z = 0 }) == true)
V.update()
local pathPart = mock.Workspace:FindFirstChild("AOTRWaypointPath")
check(
	"the waypoint path draws a line from the player to the beacon",
	pathPart ~= nil and near(pathPart.Size.Z, 30) and near(pathPart.CFrame.Position.X, 15) and near(pathPart.CFrame.Position.Y, 0) and V.state.path == 1 and V.state.objects == 1,
	pathPart and string.format("len %s mid %s", tostring(pathPart.Size.Z), tostring(pathPart.CFrame.Position.X))
)
check("the path is drawn without the beacon marker", mock.Workspace:FindFirstChild("AOTRWaypointBeacon") == nil and V.state.beacon == 0, V.state.beacon)

V.setBeacon({ x = 0, y = 0, z = 0 })
V.update()
check("a waypoint on top of the player removes the path", V.state.path == 0 and mock.Workspace:FindFirstChild("AOTRWaypointPath") == nil, V.state.path)

V.setBeacon({ x = 30, y = 0, z = 0 })
V.update()
local savedCorePlayer = Ctx.Core.player
Ctx.Core.player = function()
	return nil, nil, nil, nil
end
V.update()
check(
	"the path disappears when the local character is missing",
	V.state.path == 0 and mock.Workspace:FindFirstChild("AOTRWaypointPath") == nil and V.state.objects == 0,
	V.state.path
)
Ctx.Core.player = savedCorePlayer
V.update()
pathPart = mock.Workspace:FindFirstChild("AOTRWaypointPath")
check("the path returns when the character is back", pathPart ~= nil and V.state.path == 1, V.state.path)
if pathPart then
	pathPart:Destroy()
end
V.update()
check("a destroyed path part is recreated on the next update", mock.Workspace:FindFirstChild("AOTRWaypointPath") ~= nil and V.state.path == 1, V.state.path)

settings.WaypointPath = false
V.update()
V.clearBeacon()
check("turning the waypoint path off removes it and deactivates the module", mock.Workspace:FindFirstChild("AOTRWaypointPath") == nil and V.state.path == 0 and V.state.active == false, tostring(V.state.active))

------------------------------------------------------------------
-- Camera tools: FOV and zoom limit
------------------------------------------------------------------

camera.FieldOfView = 70
camera.CFrame = CFrame.new(1, 2, 3)
localPlayer.CameraMaxZoomDistance = 128
localPlayer.CameraMinZoomDistance = 12

settings.CameraFov = 95
V.update()
check("the camera FOV override applies", camera.FieldOfView == 95 and V.state.camera == 1 and V.state.active == true, tostring(camera.FieldOfView))
settings.CameraFov = 110
V.update()
check("changing the camera FOV override keeps the saved base", camera.FieldOfView == 110, tostring(camera.FieldOfView))
settings.CameraFov = 500
V.update()
check("the camera FOV override is clamped", camera.FieldOfView == 120, tostring(camera.FieldOfView))
settings.CameraFov = 0
V.update()
check(
	"turning the camera FOV off restores the game FOV and deactivates the module",
	camera.FieldOfView == 70 and V.state.camera == 0 and V.state.active == false,
	tostring(camera.FieldOfView) .. " active=" .. tostring(V.state.active)
)

settings.CameraMaxZoom = 300
V.update()
check(
	"the camera zoom limit applies to the player",
	localPlayer.CameraMaxZoomDistance == 300 and localPlayer.CameraMinZoomDistance == 12 and V.state.camera == 1,
	tostring(localPlayer.CameraMaxZoomDistance) .. "/" .. tostring(localPlayer.CameraMinZoomDistance)
)
settings.CameraMaxZoom = 250
V.update()
check("changing the zoom limit keeps the saved base", localPlayer.CameraMaxZoomDistance == 250, tostring(localPlayer.CameraMaxZoomDistance))
settings.CameraMaxZoom = 0
V.update()
check(
	"turning the zoom limit off restores both zoom distances",
	localPlayer.CameraMaxZoomDistance == 128 and localPlayer.CameraMinZoomDistance == 12 and V.state.camera == 0 and V.state.active == false,
	tostring(localPlayer.CameraMaxZoomDistance) .. "/" .. tostring(localPlayer.CameraMinZoomDistance)
)

------------------------------------------------------------------
-- Camera tools: cinematic orbit, panic and destroy restore
------------------------------------------------------------------

camera.CFrame = CFrame.new(1, 2, 3)
settings.CameraOrbit = true
settings.CameraOrbitRadius = 30
settings.CameraOrbitHeight = 10
settings.CameraOrbitSpeed = 60
V.update()
local orbitPos = camera.CFrame.Position
check(
	"the orbit camera places the camera at the configured radius and height",
	V.state.camera == 1 and near(orbitPos.X, 30, 0.05) and near(orbitPos.Y, 10, 0.05) and near(orbitPos.Z, 0, 0.05),
	string.format("%s,%s,%s", tostring(orbitPos.X), tostring(orbitPos.Y), tostring(orbitPos.Z))
)

reachClock(os.clock() + 0.05)
local runService = mock.services.RunService
runService.RenderStepped:Fire(0.05)
orbitPos = camera.CFrame.Position
local orbitRadius = math.sqrt(orbitPos.X * orbitPos.X + orbitPos.Z * orbitPos.Z)
check(
	"the orbit camera advances smoothly on RenderStepped",
	orbitPos.Z > 0.05 and near(orbitRadius, 30, 0.05) and near(orbitPos.Y, 10, 0.05),
	string.format("%s,%s,%s r=%s", tostring(orbitPos.X), tostring(orbitPos.Y), tostring(orbitPos.Z), tostring(orbitRadius))
)

settings.CameraOrbit = false
V.update()
orbitPos = camera.CFrame.Position
check(
	"turning the orbit camera off restores the saved camera frame",
	near(orbitPos.X, 1) and near(orbitPos.Y, 2) and near(orbitPos.Z, 3) and V.state.camera == 0 and V.state.active == false,
	string.format("%s,%s,%s", tostring(orbitPos.X), tostring(orbitPos.Y), tostring(orbitPos.Z))
)
runService.RenderStepped:Fire(0.016)
orbitPos = camera.CFrame.Position
check("a disconnected orbit tick does not move the camera", near(orbitPos.X, 1) and near(orbitPos.Z, 3), string.format("%s,%s", tostring(orbitPos.X), tostring(orbitPos.Z)))

-- Panic restores the camera tools.
settings.CameraFov = 100
settings.CameraOrbit = true
V.update()
check("FOV and orbit apply together", camera.FieldOfView == 100 and V.state.camera == 1, tostring(camera.FieldOfView))
Ctx.state.panic = true
V.update()
check(
	"panic restores the FOV and the camera frame",
	camera.FieldOfView == 70 and near(camera.CFrame.Position.X, 1) and V.state.camera == 0,
	tostring(camera.FieldOfView)
)
Ctx.state.panic = false
V.update()
check("camera tools apply again after panic clears", camera.FieldOfView == 100 and V.state.camera == 1, tostring(camera.FieldOfView))

-- Destroy restores everything and removes every pooled object.
V.destroy()
check(
	"destroy restores the FOV, the camera frame and the zoom distances",
	camera.FieldOfView == 70 and near(camera.CFrame.Position.X, 1) and localPlayer.CameraMaxZoomDistance == 128 and localPlayer.CameraMinZoomDistance == 12,
	tostring(camera.FieldOfView) .. " " .. tostring(localPlayer.CameraMaxZoomDistance)
)
check(
	"destroy leaves no pools, arrows, paths or camera state",
	V.state.objects == 0 and V.state.active == false and V.state.camera == 0 and mock.CoreGui:FindFirstChild("AOTREspArrows") == nil and mock.Workspace:FindFirstChild("AOTRWaypointPath") == nil,
	tostring(V.state.objects)
)
runService.RenderStepped:Fire(0.016)
check("orbit ticks after destroy do not move the camera", near(camera.CFrame.Position.X, 1) and camera.FieldOfView == 70)

settings.CameraOrbit = false
settings.CameraFov = 0

-- Stopping the suite restores the camera too.
settings.CameraFov = 90
V.update()
Ctx.state.running = false
V.update()
check("stopping the suite restores the camera beauty and clears state", camera.FieldOfView == 70 and V.state.active == false and V.state.objects == 0, tostring(camera.FieldOfView))
Ctx.state.running = true
settings.CameraFov = 0
V.update()

------------------------------------------------------------------
-- Final safety
------------------------------------------------------------------

V.destroy()
check("no update raised an internal error", #warnings == 0, table.concat(warnings, " | "))
check("all highlights and billboards are gone after destroy", countClass(mock.Workspace, "Highlight") == 0 and countClass(mock.Workspace, "BillboardGui") == 0, countClass(mock.Workspace, "Highlight") .. "/" .. countClass(mock.Workspace, "BillboardGui"))

print("")
print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then
	error("agent 8 cycle 3 checks failed", 0)
end
print(string.format("all %d agent 8 cycle 3 checks passed.", checks))
