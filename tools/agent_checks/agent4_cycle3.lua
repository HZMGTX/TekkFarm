-- Agent 4 (Evolution Cycle 3) check runner: Economy + Claim.
-- Covers the new progression/gacha/economy/claim features and hardening:
-- roll session statistics and export, chest batch limit and stop keywords,
-- salvage duplicates-only mode and per pass cap, upgrade cap and stop level,
-- smart gear score equip, claim order, battle pass sweep and claim guards.

local cls = { TextButton = true, TextBox = true, TextLabel = true, Frame = true, ImageButton = true }

local function node(class, name, text)
	local n = {
		ClassName = class,
		Name = name or class,
		Text = text or "",
		Visible = true,
		Active = true,
		Selectable = true,
		AbsolutePosition = { X = 10, Y = 10 },
		AbsoluteSize = { X = 80, Y = 24 },
		Parent = nil,
		children = {},
	}
	function n:IsA(want)
		if want == self.ClassName then
			return true
		end
		if want == "GuiObject" then
			return cls[self.ClassName] == true
		end
		return false
	end
	function n:GetChildren()
		return self.children
	end
	function n:GetDescendants()
		local out = {}
		local function walk(item)
			for _, child in ipairs(item.children) do
				table.insert(out, child)
				walk(child)
			end
		end
		walk(self)
		return out
	end
	function n:FindFirstAncestorOfClass()
		return nil
	end
	function n:FindFirstChildWhichIsA(want, recursive)
		for _, child in ipairs(self.children) do
			if child:IsA(want) then
				return child
			end
			if recursive then
				local found = child:FindFirstChildWhichIsA(want, true)
				if found then
					return found
				end
			end
		end
		return nil
	end
	return n
end

local function add(parent, child)
	child.Parent = parent
	table.insert(parent.children, child)
	return child
end

local services = {}
local function service(name)
	if not services[name] then
		services[name] = { Name = name }
	end
	return services[name]
end
services.Players = { LocalPlayer = nil }
services.VirtualInputManager = { SendMouseButtonEvent = function() end, SendKeyEvent = function() end }

game = { GetService = function(_, name) return service(name) end }
workspace = service("Workspace")
task = { wait = function() end, spawn = function(fn) fn() end, delay = function(_, fn) fn() end, cancel = function() end }
warn = function() end
typeof = function(value)
	if type(value) == "table" and value.ClassName then
		return "Instance"
	end
	return type(value)
end

local root = node("Frame", "Root")

local function findButtons(searchRoot, want, out)
	out = out or {}
	for _, child in ipairs((searchRoot or root).children) do
		if child:IsA(want) then
			table.insert(out, child)
		end
		findButtons(child, want, out)
	end
	return out
end

local mockGameUI = {}
mockGameUI.interface = function()
	return root
end
mockGameUI.findClickables = function(searchRoot, keywords, requireVisible)
	if type(keywords) == "string" then
		keywords = { keywords }
	end
	local results = {}
	for _, item in ipairs(findButtons(searchRoot or root, "TextButton")) do
		local label = (tostring(item.Text) .. " " .. tostring(item.Name)):lower()
		for _, keyword in ipairs(keywords) do
			if string.find(label, string.lower(keyword), 1, true) then
				if not requireVisible or item.Visible then
					table.insert(results, item)
				end
				break
			end
		end
	end
	return results
end
mockGameUI.collectText = function(searchRoot)
	local out = {}
	for _, item in ipairs(findButtons(searchRoot or root, "TextButton")) do
		if item.Visible and item.Text ~= "" then
			table.insert(out, { text = item.Text, node = item })
		end
	end
	return out
end

local function load(path)
	local factory = require(path)
	setfenv(factory, getfenv(0))
	return factory
end

local checks, failures = 0, 0
local function check(name, cond, detail)
	checks = checks + 1
	if cond then
		print("ok   " .. name)
	else
		failures = failures + 1
		print("FAIL " .. name .. (detail ~= nil and (" -> " .. tostring(detail)) or ""))
	end
end

local inMissionValue = false
local ctx = { state = { running = true } }
ctx.Util = load("../../src/Util")(ctx)
ctx.Config = load("../../src/Config")(ctx)
ctx.Stats = load("../../src/Stats")(ctx)
ctx.Core = load("../../src/Core")(ctx)
ctx.Safety = {
	inMission = function()
		return inMissionValue
	end,
	lastDuration = function()
		return 0
	end,
	elapsed = function()
		return 0
	end,
}
ctx.Diagnostics = { toast = function() end, error = function() end }
ctx.Hub = {}
ctx.Webhook = {}
ctx.Remotes = { postAny = function() return false end }
ctx.GameUI = mockGameUI
local Economy = load("../../src/Features/Economy")(ctx)
ctx.Economy = Economy
local Claim = load("../../src/Features/Claim")(ctx)
ctx.Claim = Claim

local cfg = ctx.Config.Get()

local clicked = {}
local clickHooks = { onClick = nil }
local originalClick = ctx.Util.click
ctx.Util.click = function(target)
	table.insert(clicked, target)
	if clickHooks.onClick then
		clickHooks.onClick(target)
	end
	return originalClick(target)
end

local function resetUI()
	root.children = {}
	clicked = {}
	clickHooks.onClick = nil
end

local function button(name, text, parent)
	return add(parent or root, node("TextButton", name, text))
end

local function contains(target, list)
	for _, item in ipairs(list) do
		if item == target then
			return true
		end
	end
	return false
end

local function indexOf(target, list)
	for index, item in ipairs(list) do
		if item == target then
			return index
		end
	end
	return nil
end

local function labelLower(target)
	return (tostring(target.Text or "") .. " " .. tostring(target.Name or "")):lower()
end

local function isClaimButton(target)
	local label = labelLower(target)
	return string.find(label, "claim", 1, true) ~= nil
end

------------------------------------------------------------------
-- Load and defaults
------------------------------------------------------------------

check("Economy and Claim are loaded", type(Economy) == "table" and type(Claim) == "table" and type(Claim.claimAll) == "function")
check("roll stats API is exported", type(Economy.rollStats) == "function" and type(Economy.rollSummary) == "function" and type(Economy.exportRollStats) == "function" and type(Economy.resetRollStats) == "function")
check("gear score API is exported", type(Economy.gearScore) == "function" and type(Economy.gearScore("Rare Artifact Bow +3")) == "number")
check("economy update with defaults is safe", pcall(Economy.update))
check("claim update with empty UI is safe", pcall(Claim.update))

------------------------------------------------------------------
-- Roll session statistics and history
------------------------------------------------------------------

resetUI()
button("GachaTab", "Gacha")
local spinPanel = add(root, node("Frame", "SpinPanel"))
local spinButton = add(spinPanel, node("TextButton", "RollX1Button", "Spin 1"))
local spinText = "Plain Blade"
local spinCounter = 0
clickHooks.onClick = function(target)
	if target == spinButton then
		spinCounter = spinCounter + 1
		local result = add(spinPanel, node("TextButton", "ResultLabel", spinText .. " " .. tostring(spinCounter)))
		if spinText == "Plain Blade" then
			result.Text = "Plain Blade " .. tostring(spinCounter)
		else
			result.Text = spinText .. " " .. tostring(spinCounter)
		end
		result.Active = false
	end
end
cfg.AutoRoll = false
cfg.RollStopKeywords = {}
cfg.RollStopFamilies = {}
cfg.RollStopClans = {}
cfg.RollStopMemories = {}
cfg.RollMaxSpins = 50
cfg.RollSessionLimit = 0
cfg.RollHistoryLimit = 3
cfg.RollSessionStats = true
Economy.resetRollStats()
Economy.resetRollStop()
Economy.state.lastRun = 0
Economy.update()
cfg.AutoRoll = true
Economy.state.lastRun = 0
Economy.state.nextAt.roll = ctx.Util.now() + 3600
Economy.update()
check("enabling AutoRoll opens a statistics session", Economy.state.autoRollActive == true and Economy.rollStats().sessions == 1, Economy.rollStats().sessions)

spinText = "Plain Blade"
local firstRoll = Economy.runOnce("roll")
local statsAfterFirst = Economy.rollStats()
check(
	"a plain roll is counted in the session statistics",
	firstRoll == 1 and statsAfterFirst.spins == 1 and statsAfterFirst.matched == 0 and #statsAfterFirst.history == 1
		and statsAfterFirst.history[1].result:find("Plain Blade", 1, true) ~= nil and statsAfterFirst.history[1].matched == false,
	tostring(statsAfterFirst.spins) .. "/" .. tostring(#statsAfterFirst.history)
)
spinText = "Mythical Blade"
cfg.RollStopKeywords = { "Mythical" }
local stopRoll = Economy.runOnce("roll")
local statsAfterStop = Economy.rollStats()
check(
	"a stop match is counted per filter and in the stop history",
	stopRoll == 1 and statsAfterStop.spins == 2 and statsAfterStop.matched == 1 and statsAfterStop.stops >= 1
		and statsAfterStop.byNeedle[1] ~= nil and statsAfterStop.byNeedle[1].word == "mythical" and statsAfterStop.byNeedle[1].count == 1
		and statsAfterStop.history[#statsAfterStop.history].matched == true and statsAfterStop.history[#statsAfterStop.history].needle == "mythical",
	tostring(statsAfterStop.matched) .. "/" .. tostring(statsAfterStop.stops)
)
check(
	"the roll summary line shows the counters",
	type(Economy.rollSummary()) == "string" and Economy.rollSummary():find("spins: 2", 1, true) ~= nil
		and Economy.rollSummary():find("matches: 1", 1, true) ~= nil and Economy.rollSummary():find("sessions: 1", 1, true) ~= nil,
	Economy.rollSummary()
)

-- History ring limit: three more rolls with a limit of two entries.
Economy.resetRollStats()
Economy.state.rolls = 0
Economy.state.sessionRolls = 0
Economy.state.stopReason = nil
Economy.state.rollPausedUntil = 0
cfg.RollStopKeywords = {}
cfg.RollMaxSpins = 50
cfg.RollHistoryLimit = 2
spinText = "Plain Blade"
for _ = 1, 3 do
	Economy.runOnce("roll")
end
local ringStats = Economy.rollStats()
check(
	"the roll history ring keeps only the newest entries",
	ringStats.spins == 3 and #ringStats.history == 2 and ringStats.history[1].spin == 2 and ringStats.history[2].spin == 3,
	tostring(#ringStats.history) .. "/" .. tostring(ringStats.history[1] and ringStats.history[1].spin)
)

-- Export with an in-memory file API.
local mockFiles = {}
local savedWritefile, savedIsfile, savedMakefolder = writefile, isfile, makefolder
writefile = function(path, content)
	mockFiles[path] = content
end
isfile = function(path)
	return mockFiles[path] ~= nil
end
makefolder = function() end
local exportOk, exportPath = Economy.exportRollStats()
check(
	"roll statistics export to a log file",
	exportOk == true and type(exportPath) == "string" and type(mockFiles[exportPath]) == "string"
		and mockFiles[exportPath]:find("TekkFarm roll session statistics", 1, true) ~= nil
		and mockFiles[exportPath]:find("spins: 3", 1, true) ~= nil,
	tostring(exportPath)
)
local secondExportOk, secondExportPath = Economy.exportRollStats()
check("a second export does not overwrite the first file", secondExportOk == true and secondExportPath ~= exportPath and mockFiles[secondExportPath] ~= nil, tostring(secondExportPath))
writefile = nil
local noFileOk, noFileMessage = Economy.exportRollStats()
check("roll statistics export fails cleanly without file access", noFileOk == false and type(noFileMessage) == "string")
writefile, isfile, makefolder = savedWritefile, savedIsfile, savedMakefolder

-- History toggle off keeps the counters but records no history.
cfg.RollSessionStats = false
Economy.resetRollStats()
Economy.state.rollPausedUntil = 0
Economy.runOnce("roll")
local offStats = Economy.rollStats()
check("statistics without history still count spins", offStats.spins == 1 and #offStats.history == 0, tostring(offStats.spins) .. "/" .. tostring(#offStats.history))
check("resetRollStats clears counters and history", Economy.resetRollStats() == true and Economy.rollStats().spins == 0 and #Economy.rollStats().history == 0)
cfg.AutoRoll = false
Economy.state.lastRun = 0
Economy.update()
check("turning AutoRoll off still resets the roll session", Economy.state.autoRollActive == false and Economy.state.rolls == 0)

------------------------------------------------------------------
-- Chest batch limit and stop keywords
------------------------------------------------------------------

resetUI()
local chestOpener = button("ChestsTab", "Chests")
local chestPanel = add(root, node("Frame", "ChestPanel"))
local chestButtons = {}
for index = 1, 5 do
	chestButtons[index] = add(chestPanel, node("TextButton", "OpenChest" .. tostring(index), "Open Chest " .. tostring(index)))
end
local chestStopText = "Mythical Crate Reward"
clickHooks.onClick = function(target)
	if contains(target, chestButtons) then
		local reward = add(chestPanel, node("TextButton", "ChestRewardLabel", chestStopText))
		reward.Active = false
	end
end
cfg.ChestStopKeywords = { "Mythical" }
cfg.ChestBatchLimit = 2
local chestOpened = Economy.runOnce("chests")
check(
	"the chest batch respects ChestBatchLimit and stops on a stop keyword",
	chestOpened == 2 and Economy.state.chestStopReason == "Mythical Crate Reward" and Economy.state.chestOpened == 2,
	tostring(chestOpened) .. " / " .. tostring(Economy.state.chestStopReason)
)
check(
	"the chest stop counted only the clicked chests",
	#clicked == 3 and contains(chestButtons[1], clicked) and contains(chestButtons[2], clicked) and not contains(chestButtons[3], clicked),
	#clicked
)

resetUI()
button("ChestsTab", "Chests")
chestPanel = add(root, node("Frame", "ChestPanel"))
chestButtons = {}
for index = 1, 5 do
	chestButtons[index] = add(chestPanel, node("TextButton", "OpenChest" .. tostring(index), "Open Chest " .. tostring(index)))
end
cfg.ChestStopKeywords = {}
cfg.ChestBatchLimit = 3
local plainChests = Economy.runOnce("chests")
check(
	"a chest batch without stop keywords opens up to the limit and clears the stop reason",
	plainChests == 3 and Economy.state.chestStopReason == nil,
	tostring(plainChests) .. " / " .. tostring(Economy.state.chestStopReason)
)

------------------------------------------------------------------
-- Salvage: duplicates only and per pass cap
------------------------------------------------------------------

-- Build rows whose button names contain the rarity keyword.
local function gearRow(parent, rarity, labelText, buttonName)
	local row = add(parent, node("Frame", buttonName .. "Row"))
	add(row, node("TextLabel", "NameLabel", labelText))
	local sell = add(row, node("TextButton", buttonName, "Sell"))
	return sell
end

resetUI()
button("InventoryTab", "Inventory")
local invPanel = add(root, node("Frame", "InvPanel"))
local sellA1 = gearRow(invPanel, "Rare", "Rare Boots", "SellRareA1")
local sellA2 = gearRow(invPanel, "Rare", "Rare Boots", "SellRareA2")
local sellB = gearRow(invPanel, "Rare", "Rare Helm", "SellRareB")
local sellC1 = gearRow(invPanel, "Rare", "Rare Gloves", "SellRareC1")
local sellC2 = gearRow(invPanel, "Rare", "Rare Gloves", "SellRareC2")
local sellC3 = gearRow(invPanel, "Rare", "Rare Gloves", "SellRareC3")
cfg.SalvageRarities = { "Rare" }
cfg.SalvageKeepKeywords = {}
cfg.SalvageDupesOnly = true
cfg.SalvageMaxPerPass = 2
local dupesSold = Economy.runOnce("salvage")
check(
	"salvage in duplicates mode keeps one copy per item and respects the cap",
	dupesSold == 2 and contains(sellA2, clicked) and contains(sellC2, clicked)
		and not contains(sellA1, clicked) and not contains(sellB, clicked) and not contains(sellC3, clicked),
	tostring(dupesSold) .. " " .. tostring(contains(sellA2, clicked)) .. "/" .. tostring(contains(sellC2, clicked))
)

resetUI()
button("InventoryTab", "Inventory")
invPanel = add(root, node("Frame", "InvPanel"))
local uncommonSells = {}
for index = 1, 4 do
	uncommonSells[index] = gearRow(invPanel, "Uncommon", "Uncommon Vest " .. tostring(index), "SellUncommon" .. tostring(index))
end
cfg.SalvageRarities = { "Uncommon" }
cfg.SalvageDupesOnly = false
cfg.SalvageMaxPerPass = 3
local cappedSold = Economy.runOnce("salvage")
check(
	"salvage respects SalvageMaxPerPass without the duplicates filter",
	cappedSold == 3 and contains(uncommonSells[1], clicked) and contains(uncommonSells[3], clicked) and not contains(uncommonSells[4], clicked),
	tostring(cappedSold)
)

------------------------------------------------------------------
-- Upgrade: per pass cap and stop level
------------------------------------------------------------------

resetUI()
button("UpgradeTab", "Upgrade")
local upgradePanel = add(root, node("Frame", "UpgradePanel"))
local function upgradeRow(labelText, buttonName)
	local row = add(upgradePanel, node("Frame", buttonName .. "Row"))
	add(row, node("TextLabel", "NameLabel", labelText))
	return add(row, node("TextButton", buttonName, "Upgrade " .. labelText))
end
local upU1 = upgradeRow("Common Boots Lv 10", "UpgradeCommonU1")
local upU2 = upgradeRow("Uncommon Boots Level 12 Max", "UpgradeUncommonU2")
local upU3 = upgradeRow("Rare Boots Lv 4", "UpgradeRareU3")
local upU4 = upgradeRow("Epic Boots Lv 7", "UpgradeEpicU4")
local upU5 = upgradeRow("Legendary Boots Lv 1", "UpgradeLegendaryU5")
cfg.UpgradePriority = "Lowest Rarity"
cfg.UpgradeStopLevel = 10
cfg.UpgradeMaxPerPass = 2
local upgrades = Economy.runOnce("upgrade")
check(
	"upgrade stops at UpgradeStopLevel, skips maxed rows and respects the cap",
	upgrades == 2 and contains(upU3, clicked) and contains(upU4, clicked)
		and not contains(upU1, clicked) and not contains(upU2, clicked) and not contains(upU5, clicked),
	tostring(upgrades)
)

resetUI()
button("UpgradeTab", "Upgrade")
upgradePanel = add(root, node("Frame", "UpgradePanel"))
local upV1 = upgradeRow("Common Boots Lv 10", "UpgradeCommonV1")
local upV2 = upgradeRow("Uncommon Boots Level 12 Max", "UpgradeUncommonV2")
local upV3 = upgradeRow("Rare Boots Lv 4", "UpgradeRareV3")
local upV4 = upgradeRow("Epic Boots Lv 7", "UpgradeEpicV4")
cfg.UpgradeStopLevel = 0
cfg.UpgradeMaxPerPass = 3
local upgradesOff = Economy.runOnce("upgrade")
check(
	"with the stop level off only maxed rows are skipped and the cap holds",
	upgradesOff == 3 and contains(upV1, clicked) and contains(upV3, clicked) and contains(upV4, clicked) and not contains(upV2, clicked),
	tostring(upgradesOff)
)

resetUI()
button("UpgradeTab", "Upgrade")
upgradePanel = add(root, node("Frame", "UpgradePanel"))
local upW1 = upgradeRow("Common Boots Lv 10", "UpgradeCommonW1")
cfg.UpgradeStopLevel = 10
cfg.UpgradeMaxPerPass = 6
local blockedUpgrade = Economy.runOnce("upgrade")
check(
	"when every row is at the stop level no fallback button is clicked",
	blockedUpgrade == 0 and not contains(upW1, clicked),
	tostring(blockedUpgrade) .. " clicks=" .. tostring(#clicked)
)

------------------------------------------------------------------
-- Equip: smart gear score ordering
------------------------------------------------------------------

check(
	"gear score ranks rarity, level and enhancement",
	Economy.gearScore("Epic Blade Lv 5 +1") == 435 and Economy.gearScore("Legendary Blade Lv 1") == 505
		and Economy.gearScore("Rare Artifact Bow +3") == 580 and Economy.gearScore("Plain Item") == 0,
	tostring(Economy.gearScore("Epic Blade Lv 5 +1")) .. "/" .. tostring(Economy.gearScore("Rare Artifact Bow +3"))
)

resetUI()
button("InventoryTab", "Inventory")
invPanel = add(root, node("Frame", "InvPanel"))
local equipEpic = gearRow(invPanel, "Epic", "Epic Blade Lv 5 +1", "EquipEpic")
equipEpic.Text = "Equip"
local equipLegend = gearRow(invPanel, "Legendary", "Legendary Blade Lv 1", "EquipLegendary")
equipLegend.Text = "Equip"
local equipMyth = gearRow(invPanel, "Mythical", "Mythical Blade Lv 1 Equipped", "EquipMythical")
equipMyth.Text = "Equip"
local equipArtifact = gearRow(invPanel, "Rare", "Rare Artifact Bow +3", "EquipRareArtifact")
equipArtifact.Text = "Equip"
cfg.EquipSmartScore = true
cfg.EquipMaxPerPass = 2
local smartEquipped = Economy.runOnce("equip")
local smartNames = {}
for _, target in ipairs(clicked) do
table.insert(smartNames, target.Name)
end
check(
	"smart equip ranks rows by score, skips equipped gear and respects the cap",
	smartEquipped == 2 and contains(equipArtifact, clicked) and contains(equipLegend, clicked)
		and not contains(equipEpic, clicked) and not contains(equipMyth, clicked),
	tostring(smartEquipped) .. " [" .. table.concat(smartNames, ", ") .. "]"
)
check(
	"smart equip clicks the best gear first",
	(indexOf(equipArtifact, clicked) or 99) < (indexOf(equipLegend, clicked) or 0),
	tostring(indexOf(equipArtifact, clicked)) .. "/" .. tostring(indexOf(equipLegend, clicked))
)
cfg.EquipSmartScore = false

resetUI()
button("InventoryTab", "Inventory")
invPanel = add(root, node("Frame", "InvPanel"))
local equipRows = {}
for index = 1, 4 do
	equipRows[index] = gearRow(invPanel, "Epic", "Epic Blade " .. tostring(index), "EquipEpic" .. tostring(index))
	equipRows[index].Text = "Equip"
end
cfg.EquipSmartScore = false
cfg.EquipMaxPerPass = 2
local plainEquipped = Economy.runOnce("equip")
check(
	"plain equip respects EquipMaxPerPass",
	plainEquipped == 2 and contains(equipRows[1], clicked) and contains(equipRows[2], clicked) and not contains(equipRows[3], clicked),
	tostring(plainEquipped)
)

------------------------------------------------------------------
-- Claim: order, battle pass sweep, pause guards and hardening
------------------------------------------------------------------

local function buildClaimUI()
	resetUI()
	button("DailyOpener", "Daily Reward")
	local dailyPanel = add(root, node("Frame", "DailyPanel"))
	local dailyClaim = add(dailyPanel, node("TextButton", "DailyClaim", "Claim Daily Reward"))
	button("AchOpener", "Achievements")
	local achPanel = add(root, node("Frame", "AchPanel"))
	local achClaim = add(achPanel, node("TextButton", "AchievementsClaim", "Claim"))
	button("QuestOpener", "Quests")
	local questPanel = add(root, node("Frame", "QuestPanel"))
	local bpTab = add(questPanel, node("TextButton", "BattlePassTab", "Battle Pass"))
	local questClaim = add(questPanel, node("TextButton", "QuestClaim", "Claim"))
	return { dailyClaim = dailyClaim, achClaim = achClaim, questClaim = questClaim, bpTab = bpTab, questPanel = questPanel }
end

local claimLog = {}
local function installClaimClick()
	claimLog = {}
	clickHooks.onClick = function(target)
		if isClaimButton(target) and target.Active ~= false then
			target.Active = false
			table.insert(claimLog, target)
		end
	end
end

local function claimSettings(order)
	cfg.ClaimAchievements = true
	cfg.ClaimQuests = true
	cfg.ClaimBattlePass = true
	cfg.BattlePassAutoSweep = false
	cfg.ClaimOrder = order or "Default"
end

local orderCases = {
	{ "Default", { "DailyClaim", "AchievementsClaim", "QuestClaim" } },
	{ "Achievements First", { "AchievementsClaim", "DailyClaim", "QuestClaim" } },
	{ "Daily First", { "DailyClaim", "QuestClaim", "AchievementsClaim" } },
	{ "Battle Pass First", { "DailyClaim", "QuestClaim", "AchievementsClaim" } },
	{ "No Such Order", { "DailyClaim", "AchievementsClaim", "QuestClaim" } },
}
for _, case in ipairs(orderCases) do
	local ui = buildClaimUI()
	installClaimClick()
	claimSettings(case[1])
	local total = Claim.claimAll(cfg)
	local names = {}
	for _, target in ipairs(claimLog) do
		table.insert(names, target.Name)
	end
	local expected = case[2]
	local matches = #names == #expected
	if matches then
		for index, name in ipairs(expected) do
			if names[index] ~= name then
				matches = false
			end
		end
	end
	check(
		"claim order '" .. case[1] .. "' runs the steps in order",
		total == 3 and matches,
		total .. " [" .. table.concat(names, ", ") .. "]"
	)
	if case[1] == "Battle Pass First" then
		check(
			"battle pass first opens the battle pass tab before claiming quests",
			indexOf(ui.bpTab, clicked) ~= nil and indexOf(ui.questClaim, clicked) ~= nil and indexOf(ui.bpTab, clicked) < indexOf(ui.questClaim, clicked),
			tostring(indexOf(ui.bpTab, clicked)) .. "/" .. tostring(indexOf(ui.questClaim, clicked))
		)
	end
end

buildClaimUI()
claimSettings("Battle Pass First")
cfg.ClaimBattlePass = false
local orderNoPass = Claim.claimOrder(cfg)
local hasPassStep = false
for _, step in ipairs(orderNoPass) do
	if step == "battlePass" then
		hasPassStep = true
	end
end
check(
	"ClaimBattlePass false drops the battle pass step from every order",
	hasPassStep == false and #orderNoPass == 3 and orderNoPass[2] == "quests",
	table.concat(orderNoPass, ",")
)
check("claimOrder falls back to the default order for unknown names", #Claim.claimOrder({ ClaimOrder = "Weird", ClaimBattlePass = true }) == 4)

-- Battle pass sweep: clicking the pass tab reveals claimable tiers one by one.
resetUI()
button("QuestOpener", "Quests")
local sweepPanel = add(root, node("Frame", "QuestPanel"))
local sweepTab = add(sweepPanel, node("TextButton", "SweepPassTab", "Battle Pass"))
local sweepCounter = 0
clickHooks.onClick = function(target)
	if target == sweepTab then
		sweepCounter = sweepCounter + 1
		local tier = add(sweepPanel, node("TextButton", "TierClaim" .. tostring(sweepCounter), "Claim Tier " .. tostring(sweepCounter)))
		tier.Active = true
	elseif isClaimButton(target) and target.Active ~= false then
		target.Active = false
	end
end
cfg.BattlePassAutoSweep = false
local sweepBefore = Claim.state.sweeps
local sweepCount = Claim.battlePassSweep(cfg)
check(
	"the battle pass sweep claims every revealed tier",
	sweepCount == 1 and Claim.state.sweeps == sweepBefore + 1 and sweepCounter == 1,
	tostring(sweepCount) .. " / " .. tostring(Claim.state.sweeps) .. " / " .. tostring(sweepCounter)
)

-- Sweep wired into claimAll when BattlePassAutoSweep is on.
resetUI()
button("QuestOpener", "Quests")
sweepPanel = add(root, node("Frame", "QuestPanel"))
sweepTab = add(sweepPanel, node("TextButton", "SweepPassTab", "Battle Pass"))
sweepCounter = 0
clickHooks.onClick = function(target)
	if target == sweepTab then
		sweepCounter = sweepCounter + 1
		local tier = add(sweepPanel, node("TextButton", "TierClaim" .. tostring(sweepCounter), "Claim Tier " .. tostring(sweepCounter)))
		tier.Active = true
	elseif isClaimButton(target) and target.Active ~= false then
		target.Active = false
	end
end
cfg.ClaimAchievements = false
cfg.ClaimQuests = true
cfg.ClaimBattlePass = true
cfg.ClaimOrder = "Default"
cfg.BattlePassAutoSweep = true
local autoSweepBefore = Claim.state.sweeps
local autoSweepTotal = Claim.claimAll(cfg)
check(
	"claimAll runs the battle pass sweep when BattlePassAutoSweep is on",
	autoSweepTotal == 2 and Claim.state.sweeps == autoSweepBefore + 1,
	tostring(autoSweepTotal) .. " / " .. tostring(Claim.state.sweeps)
)
cfg.BattlePassAutoSweep = false

-- Pause, panic and mission guards.
local ui = buildClaimUI()
installClaimClick()
cfg.ClaimAchievements = true
cfg.ClaimQuests = true
cfg.ClaimBattlePass = true
ctx.state.pausedByStealth = true
Claim.state.lastRun = 0
Claim.update()
check("claim update does nothing while stealth pause is active", #clicked == 0, #clicked)
ctx.state.pausedByStealth = false
inMissionValue = true
Claim.state.lastRun = 0
Claim.update()
check("claim update does nothing during a mission", #clicked == 0, #clicked)
inMissionValue = false
Claim.state.lastRun = 0
Claim.update()
check("claim update claims again after the guards clear", #clicked > 0 and ui.dailyClaim.Active == false, #clicked)
cfg.ClaimOrder = "Default"

-- Stats counters are bumped on claim (and missing Stats is safe).
resetUI()
local achUi = buildClaimUI()
installClaimClick()
ctx.Stats.session.achievementsClaimed = 0
ctx.Stats.session.questsClaimed = 0
Claim.claimAll(cfg)
check(
	"claimed quests and achievements are counted in the session stats",
	ctx.Stats.session.achievementsClaimed >= 1 and ctx.Stats.session.questsClaimed >= 1 and achUi.achClaim.Active == false,
	tostring(ctx.Stats.session.achievementsClaimed) .. "/" .. tostring(ctx.Stats.session.questsClaimed)
)
local savedStats = ctx.Stats
ctx.Stats = nil
local noStatsOk = pcall(function()
	Claim.state.lastRun = 0
	Claim.update()
end)
ctx.Stats = savedStats
check("claim update survives a missing Stats module", noStatsOk == true)

-- Missing Remotes and a failing interface must not crash the claim path.
local savedRemotes = ctx.Remotes
ctx.Remotes = nil
local savedFind = mockGameUI.findClickables
mockGameUI.findClickables = function()
	error("interface is gone")
end
local brokenOk, brokenTotal = pcall(Claim.claimAll, cfg)
mockGameUI.findClickables = savedFind
ctx.Remotes = savedRemotes
check(
	"claimAll survives a failing interface and missing Remotes",
	brokenOk == true and brokenTotal == 0 and type(Claim.state.lastError) ~= "number",
	tostring(brokenOk) .. " / " .. tostring(brokenTotal) .. " / " .. tostring(Claim.state.lastError)
)

-- Economy runOnce claim path uses Claim.claimAll.
resetUI()
buildClaimUI()
installClaimClick()
cfg.ClaimOrder = "Default"
cfg.ClaimBattlePass = true
cfg.ClaimAchievements = true
cfg.ClaimQuests = true
local viaEconomy = Economy.runOnce("claim")
check("Economy runOnce claim uses the ordered claim runner", viaEconomy == 3, tostring(viaEconomy))

-- Disabled toggles claim only the daily reward.
resetUI()
buildClaimUI()
installClaimClick()
cfg.ClaimAchievements = false
cfg.ClaimQuests = false
local dailyOnly = Claim.claimAll(cfg)
check("with quests and achievements off only the daily reward is claimed", dailyOnly == 1 and #claimLog == 1 and claimLog[1].Name == "DailyClaim", tostring(dailyOnly))

resetUI()
if failures > 0 then
	error(failures .. " checks failed", 0)
end
print("all " .. tostring(checks) .. " agent 4 cycle 3 checks passed")
