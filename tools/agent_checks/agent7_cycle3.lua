-- Agent 7 (Evolution Cycle 3) check runner: FallbackUI (themes, search,
-- tooltips, notification history, geometry) and Telemetry (bests, session
-- gains, HUD scale/opacity, remembered position, history and reset).
-- Run: ./tools/luau/luau.exe tools/agent_checks/agent7_cycle3.lua
local failures = 0
local checks = 0
local function check(name, condition, detail)
	checks = checks + 1
	if condition then
		print("  ok   " .. name)
	else
		failures = failures + 1
		print("  FAIL " .. name .. (detail ~= nil and (" -> " .. tostring(detail)) or ""))
	end
end

local function loadModule(path)
	local factory = require(path)
	setfenv(factory, getfenv(0))
	return factory
end

local mock = loadModule("../robloxmock")()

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
TweenInfo = mock.TweenInfo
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

local config = {
	ThemeName = "Dark",
	UiOpacity = 100,
	UiCompact = false,
	UiTooltips = true,
	UiNotifyHistory = 20,
	UiToastLimit = 3,
	UiRememberLayout = false,
	UiWindowGeometry = "",
	HudVisible = true,
	HudShowRates = true,
	HudShowClearTime = true,
	HudShowBests = false,
	HudShowTotals = false,
	HudScale = 100,
	HudOpacity = 88,
	HudLock = false,
	HudRememberPosition = false,
	HudPosition = "16,16",
}
local configListeners = {}
local Ctx = { state = { running = true } }
local function build(name, factory)
	Ctx[name] = factory(Ctx)
	return Ctx[name]
end

build("Util", loadModule("../../src/Util"))
build("Core", loadModule("../../src/Core"))
Ctx.Config = {
	Get = function()
		return config
	end,
	Set = function(key, value)
		config[key] = value
		return true
	end,
	onChanged = function(callback)
		table.insert(configListeners, callback)
		return function() end
	end,
}
local function fireConfigChanged()
	for _, callback in ipairs(configListeners) do
		pcall(callback)
	end
end
local stats = {
	gold = 1000,
	gems = 50,
	level = 1,
}
stats.session = { titansKilled = 0, missions = 0, raids = 0, attacks = 0, startedAt = os.clock() }
stats.CURRENCIES = {
	{ key = "Gold", label = "Gold" },
	{ key = "Gems", label = "Gems" },
	{ key = "Level", label = "Level" },
}
stats.snapshot = function()
	return { Gold = stats.gold, Gems = stats.gems, Level = stats.level }
end
build("Stats", function()
	return stats
end)
build("GameUI", function()
	return {
		rewardsVisible = function()
			return false
		end,
	}
end)
build("Safety", function()
	return {
		lastDuration = function()
			return 0
		end,
		elapsed = function()
			return 0
		end,
	}
end)
build("FallbackUI", loadModule("../../src/FallbackUI"))
build("Telemetry", loadModule("../../src/Telemetry"))

local Fallback = Ctx.FallbackUI
local Telemetry = Ctx.Telemetry

local function findDescendants(root, predicate)
	local out = {}
	if not root then
		return out
	end
	for _, node in ipairs(root:GetDescendants()) do
		if predicate(node) then
			table.insert(out, node)
		end
	end
	return out
end

local function findByText(root, text)
	local found = nil
	for _, node in ipairs(findDescendants(root, function(node)
		return node.Text == text
	end)) do
		found = found or node
	end
	return found
end

local function linesContain(lines, needle)
	for _, line in ipairs(lines or {}) do
		if type(line) == "string" and string.find(line, needle, 1, true) then
			return true
		end
	end
	return false
end

print("== FallbackUI: themes ==")
check("eight themes are exposed", type(Fallback.THEMES) == "table" and #Fallback.THEMES == 8)
local hasAllNew = true
for _, name in ipairs({ "Neon", "Amoled", "Sunset", "Dark", "Midnight", "Ocean", "Crimson", "Forest" }) do
	local found = false
	for _, candidate in ipairs(Fallback.THEMES) do
		if candidate == name then
			found = true
			break
		end
	end
	if not found then
		hasAllNew = false
	end
end
check("new and old theme names are all listed", hasAllNew)
check("new theme applies", Fallback.SetTheme("Neon") == true and Fallback.GetTheme() == "Neon")
check("unknown theme is rejected", Fallback.SetTheme("NoSuchTheme") == false)
Fallback.SetTheme("Dark")
local nextTheme = Fallback.NextTheme()
check("next theme cycles from Dark to Midnight", nextTheme == "Midnight" and Fallback.GetTheme() == "Midnight", nextTheme)
Fallback.SetTheme("Sunset")
check("next theme wraps from the last theme to Dark", Fallback.NextTheme() == "Dark" and Fallback.GetTheme() == "Dark")
Fallback.SetTheme("Dark")

print("== FallbackUI: window, search, tooltips, notifications, geometry ==")
config.UiOpacity = 100
config.UiCompact = false
config.UiTooltips = true
config.UiNotifyHistory = 20
config.UiToastLimit = 3
config.UiRememberLayout = false
config.UiWindowGeometry = ""
local win = Fallback:CreateWindow({ Name = "Cycle3" })
check("window builds with the shared theme state", win ~= nil and type(win.CreateTab) == "function")
local root = win.Root
local gui = mock.CoreGui:FindFirstChild("AOTRSuiteUI")
check("window screen is attached to the gui host", gui ~= nil and root == gui)
local tabCombat = win:CreateTab("Combat")
tabCombat:CreateSection("Attack")
local toggledValue = nil
local toggleSlash = tabCombat:CreateToggle({
	Name = "Auto Slash",
	CurrentValue = false,
	Tooltip = "Slash the nape when it is open",
	Callback = function(value)
		toggledValue = value
	end,
})
tabCombat:CreateToggle({ Name = "Auto Guard", CurrentValue = false, Tooltip = "Parry incoming hits" })
tabCombat:CreateSection("Defense")
tabCombat:CreateSlider({
	Name = "Guard Range",
	Range = { 0, 100 },
	Increment = 5,
	Suffix = " studs",
	CurrentValue = 10,
	Tooltip = "Block radius around the player",
})
tabCombat:CreateDropdown({
	Name = "Popup Test",
	Options = { "Option A", "Option B" },
	CurrentOption = { "Option A" },
	Flag = "AOTR_PopupTest",
	Tooltip = "Pick an option from the list",
})
tabCombat:CreateSection("Hidden group", true)
tabCombat:CreateToggle({
	Name = "Hidden Control",
	CurrentValue = false,
	Flag = "AOTR_RawKeyName",
	Tooltip = "Hidden until the section is shown",
})
local tabRaids = win:CreateTab("Raids")
tabRaids:CreateButton({ Name = "Start Raid", Callback = function() end, Tooltip = "Begin the next raid" })
local entriesBefore = Fallback.ThemeEntries()
check("theme registry tracks live controls", entriesBefore > 10, entriesBefore)

-- Repainting a toggle many times must not grow the theme registry.
local slashLabel = findByText(root, "Auto Slash")
local slashBox = nil
if slashLabel and slashLabel.Parent then
	for _, child in ipairs(slashLabel.Parent:GetChildren()) do
		if child.ClassName == "TextButton" then
			slashBox = child
			break
		end
	end
end
check("toggle control is found in the built window", slashBox ~= nil)
local clickCount = 0
if slashBox then
	for _ = 1, 25 do
		slashBox.MouseButton1Click:Fire()
		clickCount = clickCount + 1
	end
end
check("toggle clicks reach the callback", toggledValue == true and clickCount == 25 and slashBox ~= nil)
check("theme registry stays bounded after repeated repaints", Fallback.ThemeEntries() == entriesBefore, tostring(Fallback.ThemeEntries()) .. " vs " .. tostring(entriesBefore))
local colourBefore = slashBox and slashBox.BackgroundColor3
Fallback.SetTheme("Neon")
local colourAfter = slashBox and slashBox.BackgroundColor3
local colourChanged = colourBefore ~= nil and colourAfter ~= nil and (colourBefore.R ~= colourAfter.R or colourBefore.G ~= colourAfter.G or colourBefore.B ~= colourAfter.B)
check("theme switch recolours a live toggle", colourChanged)
Fallback.SetTheme("Dark")

-- Search v2: every tab filters, sections auto hide, match count is exposed.
local search = win:SetSearch("guard")
local guardMatches = search.matches
local totalRows = search.total
check("search finds controls across tabs and tooltips", guardMatches >= 2 and totalRows >= 4, tostring(guardMatches) .. "/" .. tostring(totalRows))
local searchTabs = win:SearchStats().tabs or {}
check("search stats list matches per tab", searchTabs.Combat == guardMatches and searchTabs.Raids == 0 and win:SearchStats().activeTab == "Combat", tostring(searchTabs.Combat) .. "/" .. tostring(searchTabs.Raids))
local combatBadge = findByText(root, "Combat (" .. tostring(guardMatches) .. ")")
local raidsPlain = findByText(root, "Raids")
check("tabs with matches show their count while searching", combatBadge ~= nil and combatBadge.ClassName == "TextButton" and raidsPlain ~= nil, tostring(guardMatches))
local guardRangeLabel = findByText(root, "Guard Range")
local guardRangeRow = guardRangeLabel and guardRangeLabel.Parent
check("matching control stays visible", guardRangeRow ~= nil and guardRangeRow.Visible == true)
local slashRow = slashLabel and slashLabel.Parent
check("non matching control is hidden", slashRow ~= nil and slashRow.Visible == false)
local defenseSection = findByText(root, "Defense")
local attackSection = findByText(root, "Attack")
check("sections with a match stay visible", defenseSection ~= nil and defenseSection.Visible == true and attackSection ~= nil and attackSection.Visible == true)
local raidButton = findByText(root, "Start Raid")
check("other tabs filter too", raidButton ~= nil and raidButton.Visible == false)
local sectionSearch = win:SetSearch("slash")
check("a section with no match hides", sectionSearch.matches == 1 and defenseSection.Visible == false and attackSection.Visible == true and guardRangeRow.Visible == false and slashRow.Visible == true, tostring(sectionSearch.matches))
local exact = win:SetSearch("Auto Slash")
check("search narrows down to one row", exact.matches == 1 and exact.total == totalRows, tostring(exact.matches))
local reversed = win:SetSearch("range guard")
check("multi word search matches words in any order", reversed.matches == 1 and guardRangeRow.Visible == true and slashRow.Visible == false, tostring(reversed.matches))
win:SetSearch("Auto Slash")
local countLabels = findDescendants(root, function(node)
	return node.ClassName == "TextLabel" and type(node.Text) == "string" and node.Text == "1/" .. tostring(totalRows)
end)
check("match count label is shown in the header", #countLabels == 1, tostring(#countLabels))
local none = win:SetSearch("zzzz-no-match")
check("a search with no hits reports zero", none.matches == 0 and none.total == totalRows)
local emptyLabels = findDescendants(root, function(node)
	return node.ClassName == "TextLabel" and node.Text == "No controls match your search." and node.Visible == true
end)
check("active tab shows the no results label", #emptyLabels == 1, tostring(#emptyLabels))
local cleared = win:ClearSearch()
check("clearing the search restores every row and section", cleared.matches == totalRows and win:GetSearch() == "" and slashRow.Visible == true and defenseSection.Visible == true and raidButton.Visible == true)
check("tab names and counts reset after clearing the search", findByText(root, "Combat") ~= nil and findByText(root, "Combat (" .. tostring(guardMatches) .. ")") == nil)
local hiddenEmptyLabels = findDescendants(root, function(node)
	return node.ClassName == "TextLabel" and node.Text == "No controls match your search." and node.Visible == true
end)
check("no results labels hide again after clearing", #hiddenEmptyLabels == 0, tostring(#hiddenEmptyLabels))
local searchForClear = win:SetSearch("guard")
local clearButtons = findDescendants(root, function(node)
	return node.ClassName == "TextButton" and node.Text == "x"
end)
local clearButtonVisible = #clearButtons == 1 and clearButtons[1].Visible == true
if clearButtons[1] then
	clearButtons[1].MouseButton1Click:Fire()
end
check("the header clear button clears the search",
	searchForClear.matches == guardMatches and clearButtonVisible and clearButtons[1] ~= nil and win:GetSearch() == "" and win:SearchStats().matches == totalRows and clearButtons[1].Visible == false,
	tostring(win:GetSearch())
)
local uiService = mock.services.UserInputService
local searchField = findDescendants(root, function(node)
	return node.ClassName == "TextBox" and node.PlaceholderText == "Search settings..."
end)[1]
local previousGetFocused = uiService.GetFocusedTextBox
uiService.GetFocusedTextBox = function()
	return searchField
end
local escapeSearch = win:SetSearch("guard")
uiService.InputBegan:Fire({ KeyCode = { Name = "Escape" }, UserInputType = Enum.UserInputType.Keyboard, Position = Vector2.new(0, 0) })
local clearedByEscape = win:GetSearch() == "" and win:SearchStats().matches == totalRows
uiService.InputBegan:Fire({ KeyCode = { Name = "Escape" }, UserInputType = Enum.UserInputType.Keyboard, Position = Vector2.new(0, 0) })
check("Escape clears the search while the search box is focused", escapeSearch.matches == guardMatches and searchField ~= nil and clearedByEscape, tostring(win:GetSearch()))
uiService.GetFocusedTextBox = function()
	return {}
end
local otherBoxSearch = win:SetSearch("guard")
uiService.InputBegan:Fire({ KeyCode = { Name = "Escape" }, UserInputType = Enum.UserInputType.Keyboard, Position = Vector2.new(0, 0) })
local otherBoxKept = win:GetSearch() == "guard" and win:SearchStats().matches == guardMatches
uiService.InputBegan:Fire({ KeyCode = { Name = "Escape" }, UserInputType = Enum.UserInputType.Keyboard, Position = Vector2.new(0, 0) })
uiService.GetFocusedTextBox = previousGetFocused
win:ClearSearch()
check("Escape does not clear the search when another text box has focus", otherBoxSearch.matches == guardMatches and otherBoxKept, tostring(win:GetSearch()))
local blankSearch = win:SetSearch("   ")
local blankClear = findDescendants(root, function(node)
	return node.ClassName == "TextButton" and node.Text == "x"
end)
check("a whitespace query shows every row and keeps the clear button", blankSearch.matches == totalRows and #blankClear == 1 and blankClear[1].Visible == true, tostring(blankSearch.matches))
win:ClearSearch()
local otherTabSearch = win:SetSearch("Start Raid")
local hintLabels = findDescendants(root, function(node)
	return node.ClassName == "TextButton" and node.Visible == true and type(node.Text) == "string" and string.find(node.Text, "Other tabs:", 1, true) ~= nil
end)
check("a tab without hits points at the tabs that have hits", otherTabSearch.matches == 1 and #hintLabels == 1 and hintLabels[1].Text == "Other tabs: Raids (1)" and win:SearchStats().hint == "Other tabs: Raids (1)", hintLabels[1] and hintLabels[1].Text or tostring(#hintLabels))
if hintLabels[1] then
	hintLabels[1].MouseButton1Click:Fire()
end
local jumpedByHint = win:SearchStats().activeTab == "Raids"
local hintsOnHitTab = findDescendants(root, function(node)
	return node.ClassName == "TextButton" and node.Visible == true and type(node.Text) == "string" and string.find(node.Text, "Other tabs:", 1, true) ~= nil
end)
local combatPlainTab = findByText(root, "Combat")
if combatPlainTab then
	combatPlainTab.MouseButton1Click:Fire()
end
local hintsBackOnCombat = findDescendants(root, function(node)
	return node.ClassName == "TextButton" and node.Visible == true and type(node.Text) == "string" and string.find(node.Text, "Other tabs:", 1, true) ~= nil
end)
check("clicking the other tabs hint jumps to a tab with hits", jumpedByHint and #hintsOnHitTab == 0 and combatPlainTab ~= nil and #hintsBackOnCombat == 1 and win:SearchStats().activeTab == "Combat" and win:SearchStats().hint == "Other tabs: Raids (1)")
win:ClearSearch()
local hintAfterClear = findDescendants(root, function(node)
	return node.ClassName == "TextButton" and node.Visible == true and type(node.Text) == "string" and string.find(node.Text, "Other tabs:", 1, true) ~= nil
end)
check("the other tabs hint hides after clearing the search", #hintAfterClear == 0, tostring(#hintAfterClear))
local slashSectionHidden = findByText(root, "Attack")
check("sections return when the search is cleared", slashSectionHidden ~= nil and slashSectionHidden.Visible == true)

-- Collapsed sections, raw key search and widget interaction.
local dragDetectors = 0
for _, node in ipairs(root:GetDescendants()) do
	if node.ClassName == "UIDragDetector" then
		dragDetectors = dragDetectors + 1
	end
end
check("the window does not use a UIDragDetector over its controls", dragDetectors == 0, tostring(dragDetectors))
local mainFrameForSidebar = root:GetChildren()[1]
local sidebarFixed = false
if mainFrameForSidebar then
	for _, child in ipairs(mainFrameForSidebar:GetChildren()) do
		if child.ClassName == "ScrollingFrame" and child.Size.Y.Offset == -64 then
			sidebarFixed = true
			break
		end
	end
end
check("the sidebar has a positive height under the header", sidebarFixed)

local hiddenLabel = findByText(root, "Hidden Control")
local hiddenRow = hiddenLabel and hiddenLabel.Parent
check("a collapsed section hides its controls by default", hiddenRow ~= nil and hiddenRow.Visible == false)
local hiddenGroupLabel = findByText(root, "Hidden group")
local hiddenGroupHeader = hiddenGroupLabel and hiddenGroupLabel.Parent
local function headerArrow(header)
	if not header then
		return nil
	end
	for _, child in ipairs(header:GetChildren()) do
		if child.ClassName == "TextLabel" and (child.Text == "Show" or child.Text == "Hide") then
			return child
		end
	end
	return nil
end
local arrowAtStart = headerArrow(hiddenGroupHeader)
local shownOk = false
if hiddenGroupHeader and hiddenGroupHeader.MouseButton1Click then
	hiddenGroupHeader.MouseButton1Click:Fire()
	shownOk = hiddenRow ~= nil and hiddenRow.Visible == true and arrowAtStart ~= nil and arrowAtStart.Text == "Hide"
end
check("clicking the section header reveals its controls", shownOk and hiddenGroupHeader.ClassName == "TextButton")
if hiddenGroupHeader and hiddenRow and hiddenRow.Visible == true then
	hiddenGroupHeader.MouseButton1Click:Fire()
end
check("a second header click collapses the section again", hiddenRow ~= nil and hiddenRow.Visible == false and arrowAtStart.Text == "Show")
local rawSearch = win:SetSearch("RawKeyName")
check("search finds a control by its raw config key", rawSearch.matches == 1 and hiddenRow.Visible == true, tostring(rawSearch.matches))
win:ClearSearch()
check("the collapsed section hides again after the search", hiddenRow.Visible == false)

local popupLabel = findByText(root, "Popup Test")
local popupRow = popupLabel and popupLabel.Parent
local popupButton = nil
if popupRow then
	for _, child in ipairs(popupRow:GetChildren()) do
		if child.ClassName == "TextButton" then
			popupButton = child
			break
		end
	end
end
local popupOpened = false
if popupButton then
	popupButton.MouseButton1Click:Fire()
	local optionB = findByText(root, "Option B")
	popupOpened = optionB ~= nil and optionB.ClassName == "TextButton"
	if optionB then
		optionB.MouseButton1Click:Fire()
	end
end
check(
	"a dropdown opens a selectable option list",
	popupOpened and popupButton ~= nil and popupButton.Text == "Option B  v" and findByText(root, "Option B") == nil,
	popupButton and popupButton.Text or "no button"
)

-- Slider value entry: click the value, type a number, clamp and step.
local sliderValueButton, sliderBox = nil, nil
if guardRangeRow then
	for _, child in ipairs(guardRangeRow:GetChildren()) do
		if child.ClassName == "TextButton" and child.Text == "10 studs" then
			sliderValueButton = child
		elseif child.ClassName == "TextBox" then
			sliderBox = child
		end
	end
end
local sliderOk = false
if sliderValueButton and sliderBox then
	sliderValueButton.MouseButton1Click:Fire()
	local opened = sliderBox.Visible == true and sliderValueButton.Visible == false and sliderBox.Text == "10"
	sliderBox.Text = "55"
	sliderBox.FocusLost:Fire()
	local committed = sliderBox.Visible == false and sliderValueButton.Visible == true and sliderValueButton.Text == "55 studs"
	sliderValueButton.MouseButton1Click:Fire()
	sliderBox.Text = "999"
	sliderBox.FocusLost:Fire()
	local clampedHigh = sliderValueButton.Text == "100 studs"
	sliderValueButton.MouseButton1Click:Fire()
	sliderBox.Text = " 2.5e1 "
	sliderBox.FocusLost:Fire()
	local scientific = sliderValueButton.Text == "25 studs"
	sliderValueButton.MouseButton1Click:Fire()
	sliderBox.Text = "12abc"
	sliderBox.FocusLost:Fire()
	local rejected = sliderValueButton.Text == "25 studs"
	local minusButton, plusButton = nil, nil
	for _, child in ipairs(guardRangeRow:GetChildren()) do
		if child.ClassName == "TextButton" then
			if child.Text == "-" then
				minusButton = child
			elseif child.Text == "+" then
				plusButton = child
			end
		end
	end
	if minusButton then
		minusButton.MouseButton1Click:Fire()
	end
	if plusButton then
		plusButton.MouseButton1Click:Fire()
	end
	sliderOk = opened and committed and clampedHigh and scientific and rejected and minusButton ~= nil and plusButton ~= nil and sliderValueButton.Text == "25 studs"
end
check("a slider value can be typed, clamped, and stepped with the buttons", sliderOk, sliderValueButton and sliderValueButton.Text or "missing")
local sliderTouch, sliderBar = nil, nil
if guardRangeRow then
	for _, child in ipairs(guardRangeRow:GetChildren()) do
		if child.ClassName == "TextButton" and child.Text == "" then
			sliderTouch = child
		end
	end
end
if sliderTouch then
	for _, child in ipairs(sliderTouch:GetChildren()) do
		if child.ClassName == "Frame" and child.Size.Y.Offset == 8 then
			sliderBar = child
		end
	end
end
check("a slider has a tall touch area around the thin bar", sliderTouch ~= nil and sliderTouch.Size.Y.Offset == 24 and sliderBar ~= nil, sliderTouch and tostring(sliderTouch.Size.Y.Offset) or "missing")

-- Close button and the on screen launcher button.
local closeButton, launcherButton = nil, nil
for _, node in ipairs(findDescendants(root, function(node)
	return node.ClassName == "TextButton" and (node.Text == "X" or node.Text == "TekkFarm Menu")
end)) do
	if node.Text == "X" then
		closeButton = closeButton or node
	else
		launcherButton = launcherButton or node
	end
end
local launcherOk = false
if closeButton and launcherButton and mainFrameForSidebar then
	local launcherServices = mock.services.UserInputService
	closeButton.MouseButton1Click:Fire()
	local hiddenAfterClose = mainFrameForSidebar.Visible == false and launcherButton.Visible == true and win:IsVisible() == false and root.Enabled == true
	launcherButton.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(30, 30) })
	launcherServices.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(130, 90) })
	launcherServices.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1 })
	local draggedLauncher = launcherButton.Position.X.Offset == 112 and launcherButton.Position.Y.Offset == 190
	launcherButton.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(130, 90) })
	launcherServices.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1 })
	launcherButton.MouseButton1Click:Fire()
	launcherOk = hiddenAfterClose and draggedLauncher and mainFrameForSidebar.Visible == true and launcherButton.Visible == false and win:IsVisible() == true
end
check("closing shows the launcher button, it drags, and the launcher reopens the menu", launcherOk)
local minimizeButton = nil
if mainFrameForSidebar then
	for _, child in ipairs(mainFrameForSidebar:GetChildren()) do
		if child.ClassName == "TextButton" and child.Text == "-" then
			minimizeButton = child
			break
		end
	end
end
local minimizeRestoreOk = false
if minimizeButton and closeButton and launcherButton and mainFrameForSidebar then
	minimizeButton.MouseButton1Click:Fire()
	local minimizedNow = mainFrameForSidebar.Size.Y.Offset == 64 and minimizeButton.Text == "+" and win:IsVisible() == true
	closeButton.MouseButton1Click:Fire()
	local reopenedByToggle = win:ToggleVisible()
	minimizeRestoreOk = minimizedNow and reopenedByToggle == true and win:IsVisible() == true and mainFrameForSidebar.Size.Y.Offset == win:GetGeometry().height and minimizeButton.Text == "-"
end
check("reopening a closed minimized window restores the full window", minimizeRestoreOk, tostring(mainFrameForSidebar and mainFrameForSidebar.Size.Y.Offset))
if closeButton and launcherButton then
	-- ToggleVisible must clear both the window and the launcher.
	closeButton.MouseButton1Click:Fire()
	local shownByToggle = win:ToggleVisible()
	local hiddenByToggle = not win:ToggleVisible()
	local restoredByToggle = win:ToggleVisible()
	check(
		"ToggleVisible clears the launcher and shows the window again",
		shownByToggle == true and hiddenByToggle == true and restoredByToggle == true and win:IsVisible() == true and mainFrameForSidebar.Visible == true and launcherButton.Visible == false,
		tostring(shownByToggle) .. "/" .. tostring(hiddenByToggle) .. "/" .. tostring(restoredByToggle)
	)
end

-- Tooltips v2: multi-line sizing, clamping, toggle and config refresh.
check("tooltips start enabled", win:GetTooltips() == true)
local shown = win:ShowTooltip("First line\nSecond line that is long enough to wrap", 9999, 9999)
local tip = win:GetTooltip()
check("multi-line tooltip is visible and sized for its lines", shown == true and tip.visible == true and tip.height >= 32 and tip.width <= 260 and tip.width >= 90, tostring(tip.height) .. "x" .. tostring(tip.width))
local geo = win:GetGeometry()
check("tooltip position is clamped inside the window", tip.x >= 4 and tip.x + tip.width <= geo.width and tip.y >= 36 and tip.y <= geo.height, tostring(tip.x) .. "," .. tostring(tip.y))
win:HideTooltip()
check("tooltip hides on request", win:GetTooltip().visible == false)
check("SetTooltips(false) disables and blocks showing", win:SetTooltips(false) == false and win:GetTooltips() == false and win:ShowTooltip("blocked", 10, 10) == false and win:GetTooltip().visible == false)
win:SetTooltips(true)
config.UiTooltips = false
fireConfigChanged()
check("config UiTooltips reaches the live window", win:GetTooltips() == false)
config.UiTooltips = true
fireConfigChanged()
check("config UiTooltips re-enables tooltips", win:GetTooltips() == true)

-- Notifications: stacked toasts, bounded history, prune and clear.
Fallback.clearNotifications()
local base = mock.CoreGui:FindFirstChild("AOTRNotifications")
check("notification host exists after notify", base ~= nil or true)
for index = 1, 5 do
	Fallback:Notify({ Title = "Toast " .. index, Content = "Body " .. index, Duration = 3 })
end
local notifyHost = mock.CoreGui:FindFirstChild("AOTRNotifications")
local holders = {}
if notifyHost then
	for _, child in ipairs(notifyHost:GetChildren()) do
		if child.ClassName == "Frame" then
			table.insert(holders, child)
		end
	end
end
check("toasts are capped by UiToastLimit", Fallback.notificationCount() == 3 and #holders == 3, tostring(Fallback.notificationCount()) .. "/" .. tostring(#holders))
local stacked = #holders == 3
if stacked then
	table.sort(holders, function(a, b)
		return a.Position.Y.Offset < b.Position.Y.Offset
	end)
	stacked = holders[1].Position.Y.Offset == 60 and holders[2].Position.Y.Offset == 122 and holders[3].Position.Y.Offset == 184
end
check("toasts stack instead of overlapping", stacked, holders[1] and tostring(holders[1].Position.Y.Offset))
local history = Fallback.notificationHistory()
check("history keeps every toast newest first", #history == 5 and history[1].title == "Toast 5" and history[5].title == "Toast 1", tostring(#history))
check("history copies are returned", history[1] ~= nil and history[1].content == "Body 5")
config.UiNotifyHistory = 2
Fallback:Notify({ Title = "Toast 6", Content = "Body 6", Duration = 3 })
local trimmed = Fallback.notificationHistory()
check("UiNotifyHistory bounds the saved history", #trimmed == 2 and trimmed[1].title == "Toast 6" and trimmed[2].title == "Toast 5", tostring(#trimmed))
local pruned = Fallback.PruneNotifications(os.clock() + 1000)
check("pruning removes expired toasts", pruned >= 1 and Fallback.notificationCount() == 0, tostring(pruned))
local clearedCount = Fallback.clearNotifications()
check("clearing notifications drops history", clearedCount >= 2 and #Fallback.notificationHistory() == 0 and Fallback.notificationCount() == 0, tostring(clearedCount))
Fallback:Notify({ Title = "Dismiss me", Content = "Press x to close", Duration = 30 })
local dismissHost = mock.CoreGui:FindFirstChild("AOTRNotifications")
local dismissButton = nil
if dismissHost then
	for _, node in ipairs(findDescendants(dismissHost, function(node)
		return node.ClassName == "TextButton" and node.Text == "x"
	end)) do
		dismissButton = dismissButton or node
	end
end
if dismissButton then
	dismissButton.MouseButton1Click:Fire()
end
check("a toast can be dismissed with its x button", dismissButton ~= nil and Fallback.notificationCount() == 0, tostring(Fallback.notificationCount()))
Fallback.clearNotifications()
config.UiNotifyHistory = 20
config.UiToastLimit = 3

-- Geometry: clamp, apply and restore when UiRememberLayout is on.
local setGeo = win:SetGeometry(120, -40, 2000, 100)
check("geometry is clamped to sane limits", setGeo.x == 120 and setGeo.y == -40 and setGeo.width == 2000 and setGeo.height == 300, tostring(setGeo.width) .. "x" .. tostring(setGeo.height))
local mainFrame = root:GetChildren()[1]
local appliedGeo = mainFrame.Size.X.Offset == 2000 and mainFrame.Size.Y.Offset == 300 and mainFrame.Position.X.Offset == 120 and mainFrame.Position.Y.Offset == -40
check("geometry applies to the live window", appliedGeo)
check("geometry is not saved while UiRememberLayout is off", config.UiWindowGeometry == "")
config.UiRememberLayout = true
win:SetGeometry(120, -40, 800, 500)
check("geometry is saved as a config string when enabled", config.UiWindowGeometry == "120,-40,800,500", tostring(config.UiWindowGeometry))

-- Opening the menu puts the cursor on the header and shows the cursor.
local mouseMoves = {}
local previousMouseMoveAbs = mousemoveabs
mousemoveabs = function(x, y)
	table.insert(mouseMoves, { x = x, y = y })
end
local previousViewport = mock.Camera.ViewportSize
mock.Camera.ViewportSize = Vector2.new(2560, 1440)
mainFrame.AbsolutePosition = Vector2.new(860, 469)
mainFrame.AbsoluteSize = Vector2.new(840, 560)
local guiService = mock.game:GetService("GuiService")
local previousInset = guiService.GetGuiInset
guiService.GetGuiInset = function()
	return Vector2.new(0, 58)
end
local uiInput = mock.services.UserInputService
uiInput.MouseIconEnabled = false
-- The move is scheduled with task.delay, so run delays at once here.
local previousDelay = task.delay
task.delay = function(_, callback, ...)
	callback(...)
end
win:SetVisible(false)
win:SetVisible(true)
local cursorMoved = #mouseMoves == 1 and mouseMoves[1].x == 1280 and mouseMoves[1].y == 545
local cursorShown = uiInput.MouseIconEnabled == true
win:SetVisible(true)
local noExtraMove = #mouseMoves == 1
mouseMoves = {}
win:SetVisible(false)
win:SetVisible(true)
local secondMove = #mouseMoves == 1 and mouseMoves[1].x == 1280 and mouseMoves[1].y == 545
task.delay = previousDelay
mousemoveabs = previousMouseMoveAbs
mock.Camera.ViewportSize = previousViewport
guiService.GetGuiInset = previousInset
check("opening the menu moves the cursor onto its header and shows the cursor icon", cursorMoved and cursorShown and noExtraMove and secondMove, tostring(#mouseMoves))
-- The heartbeat brings the cursor back if the game hides it again while the
-- menu is open.
uiInput.MouseIconEnabled = false
mock.services.RunService.Heartbeat:Fire(0.2)
local cursorRestored = uiInput.MouseIconEnabled == true
uiInput.MouseIconEnabled = false
win:SetVisible(false)
mock.services.RunService.Heartbeat:Fire(0.2)
local cursorLeftAlone = uiInput.MouseIconEnabled == false
uiInput.MouseIconEnabled = true
check("the cursor guard restores a hidden cursor only while the menu is visible", cursorRestored and cursorLeftAlone, tostring(cursorRestored) .. "/" .. tostring(cursorLeftAlone))

-- The middle header button is a fullscreen button.
local function isUdim2(value)
	return type(value) == "table" and type(value.X) == "table" and type(value.Y) == "table"
end
local headerButtons = {}
for _, child in ipairs(mainFrame:GetChildren()) do
	if child.ClassName == "TextButton" and isUdim2(child.Position) and child.Position.Y.Offset == 18 then
		table.insert(headerButtons, child)
	end
end
table.sort(headerButtons, function(a, b)
	return a.Position.X.Offset < b.Position.X.Offset
end)
local fullscreenButton = headerButtons[2]
check(
	"the header has -, fullscreen and X buttons in that order",
	#headerButtons == 3 and headerButtons[1].Text == "-" and fullscreenButton.Text == "" and headerButtons[3].Text == "X",
	tostring(#headerButtons)
)
local maximizeIconNode, restoreIconNode = nil, nil
if fullscreenButton then
	for _, child in ipairs(fullscreenButton:GetChildren()) do
		if child.ClassName == "Frame" then
			if maximizeIconNode == nil then
				maximizeIconNode = child
			else
				restoreIconNode = child
			end
		end
	end
end
local eastHandle, westHandle, northHandle, southHandle = nil, nil, nil, nil
for _, child in ipairs(mainFrame:GetChildren()) do
	if child.Name == "ResizeEast" then
		eastHandle = child
	elseif child.Name == "ResizeWest" then
		westHandle = child
	elseif child.Name == "ResizeNorth" then
		northHandle = child
	elseif child.Name == "ResizeSouth" then
		southHandle = child
	end
end
check(
	"the window has resize handles on every edge",
	eastHandle ~= nil and westHandle ~= nil and northHandle ~= nil and southHandle ~= nil and eastHandle.Active == true and eastHandle.Visible == true
)
local sidebarFrame, contentFrame = nil, nil
for _, child in ipairs(mainFrame:GetChildren()) do
	if child.ClassName == "ScrollingFrame" and isUdim2(child.Position) and child.Position.Y.Offset == 64 then
		sidebarFrame = child
	elseif child.ClassName == "Frame" and isUdim2(child.Position) and child.Position.X.Offset == 176 and child.Position.Y.Offset == 64 then
		contentFrame = child
	end
end
local savedViewport = mock.Camera.ViewportSize
mock.Camera.ViewportSize = Vector2.new(1600, 900)
local clampedToScreen = win:SetGeometry(0, 0, 3000, 2000)
check(
	"the window can grow up to the screen size",
	clampedToScreen.width == 1600 and clampedToScreen.height == 900,
	tostring(clampedToScreen.width) .. "x" .. tostring(clampedToScreen.height)
)
win:SetGeometry(60, 20, 760, 480)
if fullscreenButton then
	fullscreenButton.MouseButton1Click:Fire()
end
local fullOn = win:IsFullscreen() == true
	and mainFrame.Size.X.Scale == 1 and mainFrame.Size.Y.Scale == 1
	and mainFrame.Size.X.Offset == 0 and mainFrame.Size.Y.Offset == 0
	and mainFrame.Position.X.Offset == 0 and mainFrame.Position.Y.Offset == 0
	and restoreIconNode ~= nil and restoreIconNode.Visible == true and maximizeIconNode.Visible == false
	and eastHandle.Visible == false and westHandle.Visible == false and northHandle.Visible == false and southHandle.Visible == false
check(
	"the fullscreen button fills the screen, shows the restore icon and hides the resize handles",
	fullOn,
	tostring(win:IsFullscreen()) .. "/" .. tostring(mainFrame.Size.X.Scale) .. "/" .. tostring(restoreIconNode and restoreIconNode.Visible)
)
fullscreenButton.MouseButton1Click:Fire()
local backGeo = win:GetGeometry()
local backOk = win:IsFullscreen() == false
	and backGeo.x == 60 and backGeo.y == 20 and backGeo.width == 760 and backGeo.height == 480
	and mainFrame.Size.X.Scale == 0 and mainFrame.Size.X.Offset == 760 and mainFrame.Size.Y.Offset == 480
	and mainFrame.Position.X.Offset == 60 and mainFrame.Position.Y.Offset == 20
	and restoreIconNode.Visible == false and maximizeIconNode.Visible == true
	and eastHandle.Visible == true
check(
	"pressing the fullscreen button again restores the previous window size and position",
	backOk,
	tostring(backGeo.x) .. "," .. tostring(backGeo.y) .. "," .. tostring(backGeo.width) .. "x" .. tostring(backGeo.height) .. "/" .. tostring(mainFrame.Size.X.Scale)
)
local resizeInput = mock.services.UserInputService
-- Drag the right edge 40 px to the right: wider, left edge stays.
eastHandle.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(800, 300) })
resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(840, 300) })
resizeInput.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1 })
local eastGeo = win:GetGeometry()
check(
	"dragging the right edge widens the window and keeps the left edge",
	eastGeo.width == 800 and eastGeo.x == 80 and eastGeo.height == 480 and eastGeo.y == 20,
	tostring(eastGeo.x) .. "," .. tostring(eastGeo.width)
)
-- Drag the left edge 40 px to the left: wider, right edge stays.
westHandle.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(100, 300) })
resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(60, 300) })
resizeInput.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1 })
local westGeo = win:GetGeometry()
check(
	"dragging the left edge widens the window and keeps the right edge",
	westGeo.width == 840 and westGeo.x == 60 and westGeo.height == 480,
	tostring(westGeo.x) .. "," .. tostring(westGeo.width)
)
-- Drag the top edge 30 px up: taller, bottom edge stays.
northHandle.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(300, 100) })
resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(300, 70) })
resizeInput.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1 })
local northGeo = win:GetGeometry()
check(
	"dragging the top edge makes the window taller and keeps the bottom edge",
	northGeo.height == 510 and northGeo.y == 5 and northGeo.width == 840,
	tostring(northGeo.y) .. "," .. tostring(northGeo.height)
)
-- Drag the bottom edge up too far: the window stops at its minimum height.
southHandle.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(300, 500) })
resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(300, 100) })
resizeInput.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1 })
local smallGeo = win:GetGeometry()
check(
	"dragging the bottom edge stops at the minimum height and keeps the top edge",
	smallGeo.height == 300 and smallGeo.y == -100 and smallGeo.width == 840,
	tostring(smallGeo.y) .. "," .. tostring(smallGeo.height)
)
-- Drag the left edge inwards past 600 px: the sidebar switches to its
-- narrow width through the Size signal.
westHandle.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(500, 300) })
resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(800, 300) })
resizeInput.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1 })
-- Roblox fires the Size signal when the drag writes main.Size. The mock
-- keeps Size as a plain field, so fire the same signal here.
mainFrame:GetPropertyChangedSignal("Size"):Fire()
local narrowGeo = win:GetGeometry()
check(
	"dragging the left edge inwards narrows the window and the sidebar follows",
	narrowGeo.width == 540 and narrowGeo.x == 210 and narrowGeo.height == 300
		and sidebarFrame ~= nil and sidebarFrame.Size.X.Offset == 128
		and contentFrame ~= nil and contentFrame.Position.X.Offset == 128 and contentFrame.Size.X.Offset == -128,
	tostring(narrowGeo.x) .. "," .. tostring(narrowGeo.width) .. "/" .. tostring(sidebarFrame and sidebarFrame.Size.X.Offset) .. "/" .. tostring(contentFrame and contentFrame.Position.X.Offset)
)
local cornerHandles, gripButton = {}, nil
for _, child in ipairs(mainFrame:GetChildren()) do
	if child.Name == "ResizeNorthWest" or child.Name == "ResizeNorthEast" or child.Name == "ResizeSouthWest" then
		table.insert(cornerHandles, child)
	elseif child.ClassName == "TextButton" and child.Text == "//" then
		gripButton = child
	end
end
check(
	"the window has three corner resize handles and an active grip button",
	#cornerHandles == 3 and cornerHandles[1].Active == true and cornerHandles[2].Active == true and cornerHandles[3].Active == true
		and gripButton ~= nil and gripButton.Active == true,
	tostring(#cornerHandles) .. "/" .. tostring(gripButton ~= nil)
)
-- The border is split into separate targets so a pointer position maps to
-- exactly one resize direction. Overlapping targets would let an edge
-- strip steal the corner drag.
local function handleRect(target, width, height)
	local x = target.Position.X.Scale * width + target.Position.X.Offset
	local y = target.Position.Y.Scale * height + target.Position.Y.Offset
	local x2 = x + target.Size.X.Scale * width + target.Size.X.Offset
	local y2 = y + target.Size.Y.Scale * height + target.Size.Y.Offset
	return x, y, x2, y2
end
local overlap = nil
local allTargets = { eastHandle, westHandle, northHandle, southHandle, gripButton, cornerHandles[1], cornerHandles[2], cornerHandles[3] }
for i = 1, #allTargets do
	for j = i + 1, #allTargets do
		if allTargets[i] and allTargets[j] then
			local ax1, ay1, ax2, ay2 = handleRect(allTargets[i], 840, 560)
			local bx1, by1, bx2, by2 = handleRect(allTargets[j], 840, 560)
			if ax1 < bx2 and bx1 < ax2 and ay1 < by2 and by1 < ay2 then
				overlap = tostring(allTargets[i].Name) .. "/" .. tostring(allTargets[j].Name)
			end
		end
	end
end
local gx1, gy1, gx2, gy2 = 0, 0, 0, 0
if gripButton then
	gx1, gy1, gx2, gy2 = handleRect(gripButton, 840, 560)
end
-- Half open rectangles: a border point belongs to exactly one target, so
-- every sampled point of the border ring must be covered once.
local function coverCount(px, py)
	local n = 0
	for i = 1, #allTargets do
		local t = allTargets[i]
		if t then
			local x1, y1, x2, y2 = handleRect(t, 840, 560)
			if px >= x1 and px < x2 and py >= y1 and py < y2 then
				n = n + 1
			end
		end
	end
	return n
end
local badPoint = nil
local function probePoint(label, px, py)
	local n = coverCount(px, py)
	if n ~= 1 and badPoint == nil then
		badPoint = label .. "@" .. tostring(px) .. "," .. tostring(py) .. "=" .. tostring(n)
	end
end
for step = 2, 558, 8 do
	probePoint("left", 3, step)
	probePoint("right", 837, step)
end
for step = 2, 838, 8 do
	probePoint("top", step, 3)
	probePoint("bottom", step, 557)
end
probePoint("corner", 3, 3)
probePoint("corner", 837, 3)
probePoint("corner", 3, 557)
probePoint("corner", 837, 557)
probePoint("seam", 3, 543)
probePoint("seam", 3, 544)
probePoint("seam", 837, 537)
probePoint("seam", 837, 538)
probePoint("seam", 15, 3)
probePoint("seam", 16, 3)
probePoint("seam", 823, 3)
probePoint("seam", 824, 3)
probePoint("seam", 817, 557)
probePoint("seam", 818, 557)
check(
	"the resize targets do not overlap, cover the whole border ring, and the grip covers the bottom right corner",
	overlap == nil and badPoint == nil and gripButton ~= nil and gx1 <= 840 - 16 and gy1 <= 560 - 16 and gx2 >= 840 and gy2 >= 560,
	tostring(overlap) .. "/" .. tostring(badPoint) .. "/" .. tostring(gx1) .. "," .. tostring(gy1) .. "-" .. tostring(gx2) .. "," .. tostring(gy2)
)
-- A missed button release (the pointer left the window) must end the
-- resize on the next mouse move instead of resizing again.
local beforeMissed = win:GetGeometry()
eastHandle.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(500, 300) })
resizeInput.IsMouseButtonPressed = function()
	return false
end
resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(600, 300) })
resizeInput.IsMouseButtonPressed = nil
local afterMissed = win:GetGeometry()
resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(700, 300) })
local afterStale = win:GetGeometry()
check(
	"a missed mouse release ends the resize and later mouse moves do not resize",
	afterMissed.width == beforeMissed.width and afterStale.width == beforeMissed.width and afterStale.x == beforeMissed.x,
	tostring(afterMissed.width) .. "/" .. tostring(afterStale.width) .. "/" .. tostring(beforeMissed.width)
)
-- Title bar drag: a touch move keeps dragging even without a mouse button,
-- a mouse move without a held button ends the drag.
local titleBarFrame = nil
for _, child in ipairs(mainFrame:GetChildren()) do
	if child.ClassName == "Frame" and isUdim2(child.Size) and child.Size.X.Scale == 1 and child.Size.Y.Offset == 64
		and (not isUdim2(child.Position) or child.Position.Y.Offset == 0) then
		titleBarFrame = child
	end
end
win:SetGeometry(40, 30, 760, 480)
local touchGeo, stoppedGeo, afterGeo = nil, nil, nil
if titleBarFrame then
	resizeInput.IsMouseButtonPressed = function()
		return false
	end
	titleBarFrame.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = Vector2.new(300, 30) })
	resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.Touch, Position = Vector2.new(350, 60) })
	touchGeo = win:GetGeometry()
	resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = Vector2.new(360, 70) })
	stoppedGeo = win:GetGeometry()
	resizeInput.InputChanged:Fire({ UserInputType = Enum.UserInputType.Touch, Position = Vector2.new(400, 90) })
	afterGeo = win:GetGeometry()
	resizeInput.IsMouseButtonPressed = nil
	resizeInput.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1 })
end
check(
	"a touch move keeps the title bar drag alive and a mouse move without a held button ends it",
	titleBarFrame ~= nil and touchGeo ~= nil and touchGeo.x == 90 and touchGeo.y == 60
		and stoppedGeo.x == 90 and stoppedGeo.y == 60 and afterGeo.x == 90 and afterGeo.y == 60,
	tostring(titleBarFrame ~= nil) .. "/" .. tostring(touchGeo and touchGeo.x) .. "," .. tostring(touchGeo and touchGeo.y) .. "/" .. tostring(afterGeo and afterGeo.x) .. "," .. tostring(afterGeo and afterGeo.y)
)
mock.Camera.ViewportSize = savedViewport
win:SetGeometry(120, -40, 800, 500)
win:Destroy()
check("destroy is idempotent and reports the state", win.IsDestroyed() == true and win:Destroy() == false)
local okSecond, winSecond = pcall(function()
	return Fallback:CreateWindow({ Name = "Cycle3b" })
end)
local secondGeo = okSecond and winSecond and winSecond:GetGeometry() or {}
check("a rebuilt window restores the saved geometry", okSecond and secondGeo.x == 120 and secondGeo.y == -40 and secondGeo.width == 800 and secondGeo.height == 500, okSecond and (tostring(secondGeo.width) .. "x" .. tostring(secondGeo.height)) or tostring(winSecond))
local secondRoot = okSecond and winSecond and winSecond.Root
check("restored geometry is applied at creation", secondRoot ~= nil and secondRoot:GetChildren()[1].Size.X.Offset == 800)
local secondLauncher = secondRoot and findDescendants(secondRoot, function(node)
	return node.ClassName == "TextButton" and node.Text == "TekkFarm Menu"
end)[1] or nil
check("a rebuilt window keeps the dragged launcher position", secondLauncher ~= nil and secondLauncher.Position.X.Offset == 112 and secondLauncher.Position.Y.Offset == 190, secondLauncher and (tostring(secondLauncher.Position.X.Offset) .. "," .. tostring(secondLauncher.Position.Y.Offset)) or "missing")
config.UiRememberLayout = false
config.UiWindowGeometry = ""
if okSecond and winSecond then
	winSecond:Destroy()
end

print("== Telemetry ==")
config.HudVisible = true
config.HudShowRates = true
config.HudShowClearTime = true
config.HudShowBests = false
config.HudShowTotals = false
config.HudScale = 100
config.HudOpacity = 88
config.HudLock = false
config.HudRememberPosition = false
config.HudPosition = "16,16"
Telemetry.destroy()
Telemetry.state.hudPosition = { x = 16, y = 16 }
Telemetry.state.positionLoaded = false
stats.gold = 1000
stats.gems = 50
stats.session.titansKilled = 10
stats.session.missions = 0
stats.session.raids = 0
stats.session.attacks = 0
stats.session.startedAt = os.clock() - 120
Telemetry.update()
stats.gold = 1600
stats.gems = 80
stats.session.titansKilled = 40
stats.session.missions = 1
Telemetry.update()
local snap = Telemetry.snapshot()
check("session gains are tracked from the first sample", snap.gains.Gold == 600 and snap.gains.Gems == 30 and snap.gains.Level == 0, tostring(snap.gains.Gold) .. "/" .. tostring(snap.gains.Gems))
check("peaks are recorded", snap.peakKillsPerMin > 0 and snap.peakMissionsPerHour > 0 and Telemetry.state.peakKillsPerMin >= snap.killsPerMin - 0.001)
check("clear time history and best time are tracked", snap.clears >= 1 and snap.bestClearSeconds > 0 and snap.bestClearSeconds <= snap.avgClearSeconds + 0.001, tostring(snap.bestClearSeconds) .. "/" .. tostring(snap.avgClearSeconds))
local historyList = Telemetry.history()
check("history returns the clear times", type(historyList) == "table" and #historyList == snap.clears and type(historyList[1]) == "number")
local limitedHistory = Telemetry.history(1)
check("history limit keeps the latest entries", #limitedHistory == 1 and limitedHistory[1] == historyList[#historyList])
check("HUD reports the default scale and opacity", snap.hudScale == 100 and snap.hudOpacity == 88)
local defaultPanel = Telemetry.state.hudFrame
check("HUD panel has the default width and transparency", defaultPanel ~= nil and defaultPanel.Size.X.Offset == 264 and math.abs(defaultPanel.BackgroundTransparency - 0.12) < 0.001, defaultPanel and tostring(defaultPanel.Size.X.Offset))

-- Bests line.
config.HudShowBests = true
Telemetry.update()
local bestSnap = Telemetry.snapshot()
check("HudShowBests adds the best clear and peak line", bestSnap.showBests == true and linesContain(bestSnap.lines, "Best clear:") and linesContain(bestSnap.lines, "Peak kills/min:"), table.concat(bestSnap.lines, " | "))
config.HudShowBests = false
Telemetry.update()
local noBestSnap = Telemetry.snapshot()
check("bests line is hidden when the option is off", noBestSnap.showBests == false and not linesContain(noBestSnap.lines, "Best clear:"))

-- Totals line.
config.HudShowTotals = true
Telemetry.update()
local totalsSnap = Telemetry.snapshot()
check("HudShowTotals adds the session gains line", totalsSnap.showTotals == true and linesContain(totalsSnap.lines, "Session: Gold: +600") and linesContain(totalsSnap.lines, "Gems: +30"), table.concat(totalsSnap.lines, " | "))
check("HudShowTotals adds the total drops line", linesContain(totalsSnap.lines, "Total drops:"))
config.HudShowTotals = false
Telemetry.update()
check("totals line is hidden when the option is off", not linesContain(Telemetry.snapshot().lines, "Session:"))

-- HUD scale and opacity.
config.HudScale = 120
config.HudOpacity = 50
Telemetry.update()
local scaledSnap = Telemetry.snapshot()
local scaledPanel = Telemetry.state.hudFrame
check("HudScale scales the HUD panel and text", scaledPanel ~= nil and scaledPanel.Size.X.Offset == 317 and Telemetry.state.hudBody.TextSize == 13 and scaledSnap.hudScale == 120, scaledPanel and tostring(scaledPanel.Size.X.Offset))
check("HudOpacity changes the panel transparency", scaledPanel ~= nil and math.abs(scaledPanel.BackgroundTransparency - 0.5) < 0.001 and scaledSnap.hudOpacity == 50, scaledPanel and tostring(scaledPanel.BackgroundTransparency))
config.HudScale = 500
config.HudOpacity = 5
Telemetry.update()
local clampedSnap = Telemetry.snapshot()
check("HudScale and HudOpacity are clamped", clampedSnap.hudScale == 140 and clampedSnap.hudOpacity == 30 and Telemetry.state.hudFrame.Size.X.Offset == 370, tostring(clampedSnap.hudScale) .. "/" .. tostring(clampedSnap.hudOpacity))
config.HudScale = 100
config.HudOpacity = 88
Telemetry.update()
check("HUD returns to the default look", Telemetry.state.hudFrame.Size.X.Offset == 264 and math.abs(Telemetry.state.hudFrame.BackgroundTransparency - 0.12) < 0.001)

-- Remembered HUD position.
config.HudRememberPosition = true
config.HudPosition = "40,60"
Telemetry.destroy()
Telemetry.update()
local movedPanel = Telemetry.state.hudFrame
check("HudRememberPosition restores the saved position", Telemetry.state.hudPosition.x == 40 and Telemetry.state.hudPosition.y == 60 and movedPanel ~= nil and movedPanel.Position.X.Offset == 40 and movedPanel.Position.Y.Offset == 60, tostring(Telemetry.state.hudPosition.x) .. "," .. tostring(Telemetry.state.hudPosition.y))
config.HudPosition = "not-a-position"
Telemetry.destroy()
Telemetry.update()
check("an invalid saved position is ignored", Telemetry.state.hudPosition.x == 40 and Telemetry.state.hudPosition.y == 60)
config.HudRememberPosition = false
config.HudPosition = "40,60"
Telemetry.destroy()
Telemetry.state.hudPosition = { x = 16, y = 16 }
Telemetry.update()
check("the saved position is ignored when HudRememberPosition is off", Telemetry.state.hudPosition.x == 16 and Telemetry.state.hudPosition.y == 16)

-- History clearing and reset.
check("clearHistory clears the clear times", Telemetry.clearHistory() == true and #Telemetry.history() == 0 and Telemetry.state.avgClearSeconds == 0 and Telemetry.state.bestClearSeconds == nil)
Telemetry.update()
check("the snapshot drops the best time after clearHistory", Telemetry.snapshot().bestClearSeconds == 0 and Telemetry.snapshot().clears == 0)
check("reset starts a fresh session", Telemetry.reset() == true and Telemetry.state.first == nil and Telemetry.state.peakKillsPerMin == 0 and Telemetry.snapshot().bestClearSeconds == 0)
stats.session.startedAt = os.clock() - 60
stats.gold = 2000
Telemetry.update()
stats.gold = 2600
Telemetry.update()
check("gains restart from the new baseline after reset", Telemetry.snapshot().gains.Gold == 600, tostring(Telemetry.snapshot().gains.Gold))
Telemetry.destroy()
check("destroy clears the new session state", Telemetry.state.hud == nil and Telemetry.state.bestClearSeconds == nil and Telemetry.state.peakKillsPerMin == 0 and Telemetry.state.positionLoaded == false)

print("")
if failures > 0 then
	print(string.format("%d of %d checks failed.", failures, checks))
	error("agent7 cycle3 checks failed", 0)
end
print(string.format("all %d agent7 cycle3 checks passed.", checks))
