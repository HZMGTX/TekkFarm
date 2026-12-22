-- Agent 7 isolated check: Hub, FallbackUI, Visuals, Telemetry under the mock.
local failures = 0
local checks = 0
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

local mock = loadModule("../robloxmock")()

-- Make the mock Vector3 support the operators the game code uses.
local V3 = mock.Vector3
V3.__index = function(self, key)
	if key == "Magnitude" then
		local x, y, z = rawget(self, "X") or 0, rawget(self, "Y") or 0, rawget(self, "Z") or 0
		return math.sqrt(x * x + y * y + z * z)
	end
	if key == "Unit" then
		local x, y, z = rawget(self, "X") or 0, rawget(self, "Y") or 0, rawget(self, "Z") or 0
		local length = math.sqrt(x * x + y * y + z * z)
		if length < 1e-6 then
			return V3.new(0, 0, 0)
		end
		return V3.new(x / length, y / length, z / length)
	end
	return rawget(self, key)
end
V3.__add = function(a, b)
	return V3.new(a.X + b.X, a.Y + b.Y, a.Z + b.Z)
end
V3.__sub = function(a, b)
	return V3.new(a.X - b.X, a.Y - b.Y, a.Z - b.Z)
end
V3.__mul = function(a, b)
	if type(b) == "number" then
		return V3.new(a.X * b, a.Y * b, a.Z * b)
	end
	return V3.new(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
end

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
gethui = function()
	return mock.CoreGui
end
typeof = function(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end

local function stub(fields)
	local t = {}
	for k, v in pairs(fields or {}) do
		t[k] = v
	end
	return function()
		return t
	end
end

local Ctx = { state = { running = true } }
local function build(name, factory)
	Ctx[name] = factory(Ctx)
	return Ctx[name]
end

build("Util", loadModule("../../src/Util"))
build("Core", loadModule("../../src/Core"))
build("Config", loadModule("../../src/Config"))
build("Remotes", stub({ post = function() return true end, invoke = function() return nil end, resolve = function() return nil, nil end, registerHitbox = function() return true end, fireSpears = function() return true end, refill = function() end }))
build("GameUI", loadModule("../../src/GameUI"))
build("Targets", loadModule("../../src/Targets"))
build("Stats", loadModule("../../src/Stats"))
build("Safety", loadModule("../../src/Safety"))
build("Webhook", stub({ test = function() return false end, collectDrops = function() return {} end, markBaseline = function() end, reportMission = function() return false end, alert = function() return false end }))
build("ShadowBan", stub({ check = function() return true, {} end }))
build("MacroRecorder", stub({ state = {}, list = function() return { "route1" } end, startRecording = function() return true end, stopRecording = function() return true end, play = function() return true end, stop = function() end, delete = function() return true end }))
build("TaskSequencer", stub({ state = {}, getQueue = function() return { "Claim", "Raids:10" } end, addTask = function() return true end, removeTask = function() return true end, moveTask = function() return true end, setQueue = function() end, start = function() return true end, stop = function() end }))
build("Economy", stub({ state = { rolls = 3, lastRollResult = "Rare", stopReason = "-", actions = 5 }, runOnce = function() return 2 end }))
build("FallbackUI", loadModule("../../src/FallbackUI"))
build("Diagnostics", loadModule("../../src/Diagnostics"))
build("Visuals", loadModule("../../src/Visuals"))
build("Telemetry", loadModule("../../src/Telemetry"))
build("Hub", loadModule("../../src/Hub"))

Ctx.Diagnostics.set("executor", Ctx.Diagnostics.detectExecutor())
Ctx.Config.AutoLoad()
Ctx.Diagnostics.set("profile", Ctx.Config.ActiveProfile)

local okBoot, errBoot = pcall(Ctx.Hub.build)
check("hub builds under the mock", okBoot, errBoot)
local diagReport = Ctx.Diagnostics.report()
check("report has no errors after hub build", diagReport:find("errors:", 1, true) == nil, diagReport)

local gui = mock.CoreGui:FindFirstChild("AOTRSuiteUI")
check("AOTRSuiteUI screen exists", gui ~= nil)
local buttons, hasDiagnostics, hasCombat, hasPreset = 0, false, false, false
if gui then
	for _, child in ipairs(gui:GetDescendants()) do
		if child:IsA("TextButton") then
			buttons = buttons + 1
			if child.Text == "Diagnostics" then
				hasDiagnostics = true
			end
			if child.Text == "Preset: Full-AFK" then
				hasPreset = true
			end
		end
		if child:IsA("TextLabel") and child.Text == "Combat" and child.Parent and child.Parent.ClassName == "TextButton" then
			hasCombat = true
		end
	end
end
check("interface has many buttons", buttons > 40, buttons)
check("diagnostics tab exists", hasDiagnostics)
check("preset buttons exist", hasPreset)

local problems = mock.runSpawned()
check("task loops run without error", #problems == 0, table.concat(problems, " | "))

-- Theme switching recolours a live element.
local themeOk = Ctx.FallbackUI.SetTheme("Ocean") and Ctx.FallbackUI.GetTheme() == "Ocean"
check("theme switch works", themeOk)
check("unknown theme rejected", Ctx.FallbackUI.SetTheme("Nope") == false)
Ctx.FallbackUI.SetTheme("Dark")

-- Window visibility helpers.
local win = Ctx.Hub.window()
check("window exposes SetVisible", win ~= nil and type(win.SetVisible) == "function")
if win and win.SetVisible then
	win:SetVisible(false)
	local hidden = win.IsVisible == nil or win:IsVisible() == false
	win:SetVisible(true)
	check("window hide and show", hidden)
end

-- The menu predicate switches the Auto Farm attack click off while the
-- window is on screen, and the cursor guard keeps the pointer free on every
-- frame.
local runService = mock.services.RunService
local userInput = mock.services.UserInputService
local menuFlagOk = false
if win and win.SetVisible then
	win:SetVisible(true)
	local shownFlag = Ctx.Util.isMenuVisible() == true
	win:SetVisible(false)
	local hiddenFlag = Ctx.Util.isMenuVisible() == false
	win:SetVisible(true)
	menuFlagOk = shownFlag and hiddenFlag and Ctx.Util.isMenuVisible() == true
end
check("Util.isMenuVisible follows the hub window visibility", menuFlagOk, tostring(Ctx.Util.isMenuVisible()))

userInput.MouseIconEnabled = false
userInput.MouseBehavior = Enum.MouseBehavior.LockCenter
runService.Heartbeat:Fire(0.016)
check("the cursor guard frees a hidden, locked cursor on one frame",
	userInput.MouseIconEnabled == true and userInput.MouseBehavior == Enum.MouseBehavior.Default,
	tostring(userInput.MouseIconEnabled) .. "/" .. tostring(userInput.MouseBehavior))
if win and win.SetVisible then
	win:SetVisible(false)
	userInput.MouseIconEnabled = false
	userInput.MouseBehavior = Enum.MouseBehavior.LockCenter
	runService.Heartbeat:Fire(0.016)
	check("the cursor guard leaves the cursor alone while the window is hidden",
		userInput.MouseIconEnabled == false and userInput.MouseBehavior == Enum.MouseBehavior.LockCenter,
		tostring(userInput.MouseIconEnabled) .. "/" .. tostring(userInput.MouseBehavior))
	win:SetVisible(true)
end

-- Opacity and compact look.
local lookOk = false
if win and win.SetOpacity then
	local root = win.Root
	local mainFrame = root and root:GetChildren()[1]
	win:SetOpacity(50)
	local look = win.GetLook and win.GetLook() or {}
	local transparency = mainFrame and mainFrame.BackgroundTransparency
	lookOk = look.opacity == 50 and type(transparency) == "number" and math.abs(transparency - 0.5) < 0.01
	win:SetOpacity(100)
end
check("window opacity applies to the frame", lookOk)
local compactOk = false
local paragraphBody = nil
if gui then
	for _, child in ipairs(gui:GetDescendants()) do
		if child.ClassName == "TextLabel" and type(child.Text) == "string" and child.Text:find("The suite leaves a mission only", 1, true) then
			paragraphBody = child
			break
		end
	end
end
if win and win.SetCompact and paragraphBody then
	win:SetCompact(true)
	local compactLook = win:GetLook()
	local hiddenBody = paragraphBody.Visible == false
	win:SetCompact(false)
	compactOk = compactLook.compact == true and hiddenBody and paragraphBody.Visible == true and win:GetLook().compact == false
end
check("compact mode hides paragraph bodies and toggles back", compactOk, paragraphBody and tostring(paragraphBody.Visible) or "no paragraph")
Ctx.Config.Set("UiOpacity", 60)
local liveOpacity = win and win.GetLook and win:GetLook().opacity
Ctx.Config.Set("UiOpacity", 100)
check("config UiOpacity reaches the live window", liveOpacity == 60, liveOpacity)
Ctx.Config.Set("UiCompact", true)
local liveCompact = win and win.GetLook and win:GetLook().compact
Ctx.Config.Set("UiCompact", false)
check("config UiCompact reaches the live window", liveCompact == true and win:GetLook().compact == false, liveCompact)

-- Refreshing bindings and presets must not error.
local okRefresh, errRefresh = pcall(Ctx.Hub.refresh)
check("hub refresh works", okRefresh, errRefresh)
local okPreset, errPreset = pcall(Ctx.Hub.applyPreset, "Full-AFK")
check("preset apply works", okPreset, errPreset)
check("preset changes config", Ctx.Config.Get().AfkLoop == true and Ctx.Config.Get().Kaitun == true)
Ctx.Config.Set("AfkLoop", false)
Ctx.Config.Set("Kaitun", false)

-- Notify must not error.
local okNotify = pcall(function()
	Ctx.FallbackUI:Notify({ Title = "Test", Content = "Hello", Duration = 1 })
end)
check("notify works", okNotify)

-- ESP with a fake titan.
local w = mock.Workspace
local titansFolder = mock.Instance.new("Folder", "Titans")
titansFolder.Name = "Titans"
titansFolder.Parent = w
local titan = mock.Instance.new("Model", "Titan_Test")
titan.Parent = titansFolder
local hitboxes = mock.Instance.new("Folder", "Hitboxes")
hitboxes.Parent = titan
local hit = mock.Instance.new("Folder", "Hit")
hit.Parent = hitboxes
local nape = mock.Instance.new("BasePart", "Nape")
nape.Position = V3.new(12, 5, 0)
nape.Parent = hit
local humanoid = mock.Instance.new("Humanoid", "Humanoid")
humanoid.Health = 80
humanoid.MaxHealth = 100
humanoid.Parent = titan
local rootPart = mock.services.Players.LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
rootPart.Position = V3.new(0, 0, 0)

Ctx.Config.Set("TitanEsp", true)
Ctx.Config.Set("EspTracers", true)
Ctx.Config.Set("EspDangers", true)
local okEsp, errEsp = pcall(Ctx.Visuals.update)
check("visuals update runs", okEsp, errEsp)
check("visuals finds the titan", Ctx.Visuals.state.titans == 1, Ctx.Visuals.state.titans)
check("visuals marks the nape", Ctx.Visuals.state.napes == 1, Ctx.Visuals.state.napes)
local function countClass(node, className)
	local total = 0
	for _, child in ipairs(node:GetDescendants()) do
		if child.ClassName == className then
			total = total + 1
		end
	end
	return total
end
check("highlight was created", countClass(titan, "Highlight") + countClass(nape, "Highlight") >= 1, countClass(titan, "Highlight"))
check("billboard label was created", countClass(nape, "BillboardGui") >= 1, countClass(nape, "BillboardGui"))
Ctx.Config.Set("TitanEsp", false)
Ctx.Config.Set("EspTracers", false)
pcall(Ctx.Visuals.update)
check("visuals cleans up when off", countClass(titan, "Highlight") + countClass(nape, "Highlight") == 0 and countClass(nape, "BillboardGui") == 0)
pcall(Ctx.Visuals.destroy)
check("visuals destroy leaves no objects", Ctx.Visuals.state.objects == 0)

-- Telemetry with currencies.
local leaderstats = mock.Instance.new("Folder", "leaderstats")
leaderstats.Parent = mock.services.Players.LocalPlayer
local gold = mock.Instance.new("IntValue", "Gold")
gold.Value = 1000
gold.Parent = leaderstats
local pumpkins = mock.Instance.new("IntValue", "Pumpkins")
pumpkins.Value = 50
pumpkins.Parent = leaderstats
Ctx.Stats.session.titansKilled = 30
Ctx.Stats.session.missions = 4
Ctx.Stats.session.attacks = 120
Ctx.Telemetry.update()
gold.Value = 1600
pumpkins.Value = 90
Ctx.Stats.session.titansKilled = 42
Ctx.Telemetry.update()
local snap = Ctx.Telemetry.snapshot()
check("telemetry snapshot has lines", type(snap.lines) == "table" and #snap.lines >= 5, snap.lines and #snap.lines)
check("telemetry counts kills per minute", type(snap.killsPerMin) == "number" and snap.killsPerMin > 0, snap.killsPerMin)
check("telemetry HUD screen exists", mock.CoreGui:FindFirstChild("AOTRTelemetryHUD") ~= nil)
Ctx.Config.Set("HudVisible", false)
Ctx.Telemetry.update()
check("telemetry HUD hides when disabled", mock.CoreGui:FindFirstChild("AOTRTelemetryHUD") == nil)
-- New telemetry options and HUD reuse.
local function linesContain(lines, needle)
	for _, line in ipairs(lines or {}) do
		if type(line) == "string" and string.find(line, needle, 1, true) then
			return true
		end
	end
	return false
end

Ctx.Config.Set("HudVisible", true)
Ctx.Telemetry.update()
local firstHud = Ctx.Telemetry.state.hud
Ctx.Config.Set("HudShowRates", false)
Ctx.Config.Set("HudShowClearTime", false)
Ctx.Stats.session.missions = Ctx.Stats.session.missions + 1
Ctx.Telemetry.update()
local quietSnap = Ctx.Telemetry.snapshot()
check("telemetry rate toggle hides hourly lines", quietSnap.showRates == false and not linesContain(quietSnap.lines, "/hr:"), table.concat(quietSnap.lines, " | "))
check("telemetry clear toggle hides clear time lines", quietSnap.showClearTime == false and not linesContain(quietSnap.lines, "Avg clear:") and not linesContain(quietSnap.lines, "Missions/hr:"), table.concat(quietSnap.lines, " | "))
check("telemetry counts a clear from the mission counter", type(quietSnap.avgClearSeconds) == "number" and quietSnap.avgClearSeconds > 0 and Ctx.Telemetry.state.avgClearSeconds == quietSnap.avgClearSeconds, tostring(quietSnap.avgClearSeconds))
check("telemetry keeps the same HUD when the line count changes", firstHud ~= nil and Ctx.Telemetry.state.hud == firstHud)
Ctx.Config.Set("HudShowRates", true)
Ctx.Config.Set("HudShowClearTime", true)
Ctx.Telemetry.update()
local loudSnap = Ctx.Telemetry.snapshot()
check("telemetry rate lines return when enabled", loudSnap.showRates == true and linesContain(loudSnap.lines, "Drops/hr:") and linesContain(loudSnap.lines, "/hr:"), table.concat(loudSnap.lines, " | "))
check("telemetry average clear line returns when enabled", loudSnap.showClearTime == true and linesContain(loudSnap.lines, "Avg clear:") and linesContain(loudSnap.lines, "Missions/hr:"), table.concat(loudSnap.lines, " | "))
Ctx.Config.Set("HudLock", true)
Ctx.Telemetry.update()
check("telemetry locks the HUD when HudLock is on", Ctx.Telemetry.state.hudLocked == true)
Ctx.Config.Set("HudLock", false)
Ctx.Telemetry.update()
check("telemetry unlocks the HUD when HudLock is off", Ctx.Telemetry.state.hudLocked == false)
local lockedSnap = Ctx.Telemetry.snapshot()
check("telemetry snapshot exposes option flags", lockedSnap.showRates == true and lockedSnap.showClearTime == true)
Ctx.Telemetry.destroy()
check("telemetry destroy resets the clear time state", Ctx.Telemetry.state.avgClearSeconds == 0 and Ctx.Telemetry.state.hud == nil)

-- Menu action buttons added in the menu polish pass.
local function findButton(node, text)
	if not node then
		return nil
	end
	for _, child in ipairs(node:GetDescendants()) do
		if child.ClassName == "TextButton" and child.Text == text then
			return child
		end
	end
	return nil
end
local menuRoot = win and win.Root
local nextThemeButton = findButton(menuRoot, "Switch to next theme")
if nextThemeButton then
	nextThemeButton.MouseButton1Click:Fire()
end
check("next theme button switches the theme and saves it", nextThemeButton ~= nil and Ctx.FallbackUI.GetTheme() == "Midnight" and Ctx.Config.Get().ThemeName == "Midnight", tostring(Ctx.FallbackUI.GetTheme()))
Ctx.FallbackUI.SetTheme("Dark")
Ctx.Config.Set("ThemeName", "Dark")
Ctx.Config.Set("UiWindowGeometry", "100,100,700,400")
local resetLayoutButton = findButton(menuRoot, "Reset menu layout")
if resetLayoutButton then
	resetLayoutButton.MouseButton1Click:Fire()
end
local layoutGeo = win and win:GetGeometry() or {}
check("reset menu layout centers the window and clears the saved layout", resetLayoutButton ~= nil and layoutGeo.x == 0 and layoutGeo.y == 0 and Ctx.Config.Get().UiWindowGeometry == "", tostring(layoutGeo.x) .. "," .. tostring(layoutGeo.y))
Ctx.Config.Set("MultiHit", 3)
Ctx.Config.Set("AutoFarm", false)
local resetAllButton = findButton(menuRoot, "Reset all settings to defaults")
if resetAllButton then
	resetAllButton.MouseButton1Click:Fire()
end
local armedReset = resetAllButton ~= nil and resetAllButton.Text == "Click again to reset all settings" and Ctx.Config.Get().MultiHit == 3
if resetAllButton then
	resetAllButton.MouseButton1Click:Fire()
end
local resetDefaults = Ctx.Config.DEFAULTS
check(
	"reset all settings arms on the first click and restores defaults on the second",
	armedReset and resetAllButton ~= nil and resetAllButton.Text == "Reset all settings to defaults" and Ctx.Config.Get().MultiHit == resetDefaults.MultiHit and Ctx.Config.Get().AutoFarm == resetDefaults.AutoFarm and Ctx.Config.Get().Keybinds ~= nil and Ctx.Config.Get().Keybinds.ToggleUI == resetDefaults.Keybinds.ToggleUI,
	resetAllButton and resetAllButton.Text or "missing"
)
local deleteProfileButton = findButton(menuRoot, "Delete profile")
if deleteProfileButton then
	deleteProfileButton.MouseButton1Click:Fire()
end
check(
	"delete profile asks for a second click before deleting",
	deleteProfileButton ~= nil and deleteProfileButton.Text == "Click again to delete profile" and Ctx.Config.ActiveProfile ~= nil,
	deleteProfileButton and deleteProfileButton.Text or "missing"
)

print("")
if failures > 0 then
	print(string.format("%d of %d checks failed.", failures, checks))
	error("agent7 checks failed", 0)
end
print(string.format("all %d agent7 checks passed.", checks))
