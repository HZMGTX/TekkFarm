-- Temporary check for src/Features/Economy.lua (Agent 4).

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

local clicks = {}
local root = node("Frame", "Root")
local function button(name, text, parent)
	local b = add(parent or root, node("TextButton", name, text))
	return b
end

local function descendantsOf(n, want, out)
	out = out or {}
	for _, child in ipairs(n.children) do
		if child:IsA(want) then
			table.insert(out, child)
		end
		descendantsOf(child, want, out)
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
	for _, item in ipairs(descendantsOf(searchRoot or root, "TextButton")) do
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
	for _, item in ipairs(descendantsOf(searchRoot or root, "TextButton")) do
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

local function run()
	local realWait = task.wait
	task.wait = function() end
	local ctx = { state = {} }
	ctx.Util = load("../../src/Util")(ctx)
	ctx.Config = load("../../src/Config")(ctx)
	ctx.Stats = load("../../src/Stats")(ctx)
	ctx.Safety = { inMission = function() return false end, lastDuration = function() return 0 end, elapsed = function() return 0 end }
	ctx.Diagnostics = { toast = function() end, error = function() end }
	ctx.Hub = {}
	ctx.Webhook = {}
	ctx.Claim = { dailyReward = function() return 0 end }
	ctx.GameUI = mockGameUI
	ctx.state.running = true
	ctx.Core = load("../../src/Core")(ctx)
	local Economy = load("../../src/Features/Economy")(ctx)
	ctx.Economy = Economy

	local failures = 0
	local function check(name, cond, detail)
		if cond then
			print("ok   " .. name)
		else
			failures = failures + 1
			print("FAIL " .. name .. (detail and (" -> " .. tostring(detail)) or ""))
		end
	end

	check("factory returns table", type(Economy) == "table")
	check("update with defaults is safe", pcall(Economy.update))
	check("runOnce unknown kind returns 0", Economy.runOnce("nothing") == 0)
	check("lobby action with empty UI returns 0", Economy.runOnce("quests") == 0)

	-- Quests
	local questsTab = button("QuestsTab", "Quests")
	local panel = add(root, node("Frame", "QuestPanel"))
	local dailyTab = add(panel, node("TextButton", "DailyTab", "Daily"))
	local claimButton = add(panel, node("TextButton", "ClaimButton", "Claim"))
	local closeButton = add(panel, node("TextButton", "CloseButton", "Close"))
	ctx.Config.Get().QuestCategories = { "Daily" }
	local claimed = Economy.runOnce("quests")
	check("quests clicks Claim", claimed >= 1, claimed)

	-- Promo codes
	local redeemTab = button("RedeemTab", "Redeem")
	local promoPanel = add(root, node("Frame", "PromoPanel"))
	local box = add(promoPanel, node("TextBox", "CodeBox", ""))
	local redeemButton = add(promoPanel, node("TextButton", "RedeemButton", "Redeem"))
	ctx.Config.Get().PromoCodes = { "AOTR2026" }
	local redeemed = Economy.runOnce("promo")
	check("promo redeems once", redeemed == 1, redeemed)
	check("promo sets the code text", box.Text == "AOTR2026", box.Text)
	check("promo does not retry the same code immediately", Economy.runOnce("promo") == 0)

	-- Roll filter
	local spinTab = button("SpinTab", "Spin")
	local spinPanel = add(root, node("Frame", "SpinPanel"))
	local spinButton = add(spinPanel, node("TextButton", "SpinButton", "Spin"))
	ctx.Config.Get().AutoRoll = true
	ctx.Config.Get().RollMaxSpins = 5
	ctx.Config.Get().RollStopKeywords = { "Mythical" }
	Economy.resetRolls()
	local originalClick = ctx.Util.click
	ctx.Util.click = function(target)
		originalClick(target)
		table.insert(clicks, target)
		if target == spinButton then
			-- simulate a result label appearing after the roll
			local result = add(spinPanel, node("TextButton", "ResultLabel", "Mythical Blade"))
			result.Active = false
		end
		return true
	end
	local rolled = Economy.runOnce("roll")
	check("roll performs one spin", rolled == 1 and Economy.state.rolls == 1, rolled)
	check("roll stops on the target keyword", tostring(Economy.state.stopReason):find("mythical", 1, true) ~= nil, Economy.state.stopReason)
	check("roll pauses after a stop", Economy.runOnce("roll") == 0)

	-- Salvage protection
	local invTab = button("InvTab", "Inventory")
	local invPanel = add(root, node("Frame", "InvPanel"))
	local rowCommon = add(invPanel, node("Frame", "RowCommon"))
	add(rowCommon, node("TextLabel", "NameLabel", "Common Cloak"))
	local sellCommon = add(rowCommon, node("TextButton", "SellCommon", "Sell"))
	local rowLegend = add(invPanel, node("Frame", "RowLegend"))
	add(rowLegend, node("TextLabel", "NameLabel", "Legendary Blade"))
	add(rowLegend, node("TextButton", "SellLegend", "Sell"))
	ctx.Util.click = originalClick
	ctx.Config.Get().SalvageRarities = { "Common" }
	local salvaged = Economy.runOnce("salvage")
	check("salvage sells common gear", salvaged == 1, salvaged)

	-- Update loop with every feature enabled must not error
	ctx.Config.Get().AutoQuests = true
	ctx.Config.Get().AutoEventRewards = true
	ctx.Config.Get().AutoPromoCodes = true
	ctx.Config.Get().AutoOpenChests = true
	ctx.Config.Get().AutoSalvage = true
	ctx.Config.Get().AutoCraft = true
	ctx.Config.Get().AutoUpgradeGear = true
	ctx.Config.Get().AutoEquipBest = true
	Economy.state.lastRun = 0
	check("update with everything enabled is safe", pcall(Economy.update))
	check("state has counters", type(Economy.state.counts) == "table" and Economy.state.actions >= 3, Economy.state.actions)

	------------------------------------------------------------------
	-- Cycle 2 checks: session budget, auto equip, keep list, priority
	------------------------------------------------------------------

	local cfg = ctx.Config.Get()
	local clickedTargets = {}
	local nextSpinText = "Plain Blade"
	local function clearClicks()
		for index = #clickedTargets, 1, -1 do
			clickedTargets[index] = nil
		end
	end
	local function positionOf(target)
		for index, value in ipairs(clickedTargets) do
			if value == target then
				return index
			end
		end
		return nil
	end
	ctx.Util.click = function(target)
		originalClick(target)
		table.insert(clickedTargets, target)
		if target == spinButton then
			local result = add(spinPanel, node("TextButton", "ResultLabel", nextSpinText))
			result.Active = false
		end
		return true
	end

	check("resetRolls clears both counters and the stop state", Economy.resetRolls() == true and Economy.state.rolls == 0 and Economy.state.sessionRolls == 0 and Economy.state.stopReason == nil)

	-- Roll session budget
	cfg.AutoRoll = true
	cfg.RollMaxSpins = 50
	cfg.RollStopKeywords = {}
	cfg.RollStopFamilies = {}
	cfg.RollStopClans = {}
	cfg.RollStopMemories = {}
	cfg.RollSessionLimit = 2
	cfg.AutoEquipBest = false
	Economy.state.rollPanelOpen = false
	nextSpinText = "Plain Blade"
	check("budget roll 1 succeeds", Economy.runOnce("roll") == 1 and Economy.state.sessionRolls == 1, Economy.state.sessionRolls)
	local budgetSecond = Economy.runOnce("roll")
	check("budget roll 2 reaches the session budget", budgetSecond == 1 and Economy.state.sessionRolls == 2 and tostring(Economy.state.stopReason):find("budget", 1, true) ~= nil, tostring(Economy.state.stopReason))
	check("budget blocks the next roll", Economy.runOnce("roll") == 0)
	check("budget leaves per-run counters intact", Economy.state.rolls == 2)

	-- Switching AutoRoll off starts a fresh session next time
	cfg.AutoRoll = false
	Economy.state.lastRun = 0
	Economy.update()
	check("turning AutoRoll off resets the session", Economy.state.autoRollActive == false and Economy.state.sessionRolls == 0 and Economy.state.rolls == 0 and Economy.state.stopReason == nil and Economy.state.rollPanelOpen == false)

	-- Auto equip after roll
	local gearRow = add(invPanel, node("Frame", "RowEquip"))
	add(gearRow, node("TextLabel", "NameLabel", "Mythical Blade"))
	local equipMythical = add(gearRow, node("TextButton", "EquipMythical", "Equip Mythical"))
	cfg.AutoRoll = true
	cfg.AutoEquipBest = true
	cfg.RollStopKeywords = { "Mythical" }
	cfg.RollSessionLimit = 0
	Economy.state.nextAt.roll = ctx.Util.now() + 3600
	Economy.state.lastRun = 0
	Economy.update()
	check("turning AutoRoll on starts a session", Economy.state.autoRollActive == true and Economy.state.sessionRolls == 0)
	nextSpinText = "Mythical Blade"
	clearClicks()
	local equipBefore = Economy.state.counts.equip or 0
	local equipRoll = Economy.runOnce("roll")
	check("roll on a stop match returns 1", equipRoll == 1, equipRoll)
	check("auto equip after roll bumps the equip count", (Economy.state.counts.equip or 0) > equipBefore, tostring(Economy.state.counts.equip))
	check("auto equip after roll clicks the new item's equip button", positionOf(equipMythical) ~= nil)

	-- Salvage keep keywords and locked/equipped protection
	local rowKeep = add(invPanel, node("Frame", "RowKeep"))
	add(rowKeep, node("TextLabel", "NameLabel", "Common Lucky Charm"))
	local sellKeep = add(rowKeep, node("TextButton", "SellLuckyCharm", "Sell Common Lucky Charm"))
	local rowLocked = add(invPanel, node("Frame", "RowLocked"))
	add(rowLocked, node("TextLabel", "NameLabel", "Common Boots"))
	local sellLocked = add(rowLocked, node("TextButton", "SellLocked", "Sell Common Boots Locked"))
	cfg.AutoRoll = false
	cfg.SalvageRarities = { "Common" }
	cfg.SalvageKeepKeywords = { "Lucky Charm" }
	clearClicks()
	local keptSalvage = Economy.runOnce("salvage")
	check("salvage sells the unprotected common item", keptSalvage == 1, keptSalvage)
	check("salvage still clicks the sell button", positionOf(sellCommon) ~= nil)
	check("salvage keep keywords protect matching items", positionOf(sellKeep) == nil)
	check("salvage protects locked or equipped items", positionOf(sellLocked) == nil)

	-- Upgrade priority
	button("UpgradeTab", "Upgrade")
	local upgradePanel = add(root, node("Frame", "UpgradePanel"))
	local rowUpCommon = add(upgradePanel, node("Frame", "UpRowCommon"))
	add(rowUpCommon, node("TextLabel", "NameLabel", "Common Boots"))
	local upCommon = add(rowUpCommon, node("TextButton", "UpgradeCommon", "Upgrade Common Boots"))
	local rowUpMyth = add(upgradePanel, node("Frame", "UpRowMyth"))
	add(rowUpMyth, node("TextLabel", "NameLabel", "Mythical Boots"))
	local upMyth = add(rowUpMyth, node("TextButton", "UpgradeMythical", "Upgrade Mythical Boots"))
	cfg.UpgradePriority = "Lowest Rarity"
	clearClicks()
	local upLow = Economy.runOnce("upgrade")
	local commonPos = positionOf(upCommon)
	local mythPos = positionOf(upMyth)
	check("upgrade pass clicks both gear rows", upLow == 2 and commonPos ~= nil and mythPos ~= nil, tostring(upLow))
	check("lowest rarity priority upgrades common before mythical", commonPos ~= nil and mythPos ~= nil and commonPos < mythPos, tostring(commonPos) .. "/" .. tostring(mythPos))
	cfg.UpgradePriority = "Highest Rarity"
	clearClicks()
	local upHigh = Economy.runOnce("upgrade")
	commonPos = positionOf(upCommon)
	mythPos = positionOf(upMyth)
	check("highest rarity priority upgrades mythical before common", upHigh == 2 and commonPos ~= nil and mythPos ~= nil and mythPos < commonPos, tostring(commonPos) .. "/" .. tostring(mythPos))

	-- Memory enchant stop filter
	cfg.AutoRoll = true
	cfg.AutoEquipBest = false
	cfg.RollStopKeywords = {}
	cfg.RollStopMemories = { "Speed Memory" }
	Economy.resetRolls()
	Economy.state.rollPanelOpen = false
	nextSpinText = "Speed Memory III"
	local memRoll = Economy.runOnce("roll")
	check("roll stops on a memory enchant keyword", memRoll == 1 and tostring(Economy.state.stopReason):find("speed memory", 1, true) ~= nil, tostring(Economy.state.stopReason))

	-- Five features wired into the run loop: salvage keep list, upgrade
	-- priority, session budget, memories filter and auto equip after roll.
	ctx.Util.click = originalClick

	task.wait = realWait
	if failures > 0 then
		error(failures .. " checks failed", 0)
	end
	print("all agent 4 checks passed")
end

run()
