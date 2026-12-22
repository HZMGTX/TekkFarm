-- Evolution Cycle 4 check runner: Economy, Claim, Boosts, AfkLoop, AutoStart.
-- Covers the new limits (RollStopPause, SalvageMinLevel, BoostBuyInterval,
-- BoostBuyLimit, ClaimCooldown, AutoStartFailLimit) and the fixes of the
-- cycle: promo retry after a missing button, Unequipped gear in smart
-- equip, claim captions that are already claimed or locked, boost shop
-- pause and mission guards, anti-stuck under Kaitun Loop and the Auto
-- Start fail limit.
-- Run: tools/luau/luau.exe tools/agent_checks/cycle4_economy.lua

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

------------------------------------------------------------------
-- Part 1: plain table interface for Economy, Claim and Boosts
------------------------------------------------------------------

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
	function n:FindFirstChild(name, recursive)
		for _, child in ipairs(self.children) do
			if child.Name == name then
				return child
			end
			if recursive then
				local found = child:FindFirstChild(name, true)
				if found then
					return found
				end
			end
		end
		return nil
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

local ctx = { state = { running = true } }
ctx.Util = load("../../src/Util")(ctx)
ctx.Config = load("../../src/Config")(ctx)
ctx.Stats = load("../../src/Stats")(ctx)
local inMissionValue = false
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
ctx.Remotes = { postAny = function() return false end, post = function() return false end }
ctx.GameUI = mockGameUI
ctx.Core = load("../../src/Core")(ctx)
local Economy = load("../../src/Features/Economy")(ctx)
ctx.Economy = Economy
local Claim = load("../../src/Features/Claim")(ctx)
ctx.Claim = Claim
local Boosts = load("../../src/Features/Boosts")(ctx)
ctx.Boosts = Boosts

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

local function names(list)
	local out = {}
	for _, item in ipairs(list) do
		table.insert(out, tostring(item.Name))
	end
	return table.concat(out, ",")
end

------------------------------------------------------------------
-- New keys and their neutral defaults
------------------------------------------------------------------

check(
	"Cycle 4 economy keys have neutral defaults",
	cfg.BoostBuyInterval == 5 and cfg.BoostBuyLimit == 0 and cfg.RollStopPause == 30
		and cfg.SalvageMinLevel == 0 and cfg.AutoStartFailLimit == 0 and cfg.ClaimCooldown == 3,
	tostring(cfg.BoostBuyInterval) .. "/" .. tostring(cfg.BoostBuyLimit) .. "/" .. tostring(cfg.RollStopPause)
		.. "/" .. tostring(cfg.SalvageMinLevel) .. "/" .. tostring(cfg.AutoStartFailLimit) .. "/" .. tostring(cfg.ClaimCooldown)
)

------------------------------------------------------------------
-- RollStopPause
------------------------------------------------------------------

resetUI()
button("SpinTab", "Spin")
local spinPanel = add(root, node("Frame", "SpinPanel"))
local spinButton = add(spinPanel, node("TextButton", "SpinButton", "Spin 1"))
local spinCounter = 0
local nextSpinText = "Plain Blade"
clickHooks.onClick = function(target)
	if target == spinButton then
		spinCounter = spinCounter + 1
		local result = add(spinPanel, node("TextButton", "ResultLabel", nextSpinText .. " " .. tostring(spinCounter)))
		result.Active = false
	end
end
cfg.AutoRoll = true
cfg.AutoEquipBest = false
cfg.RollMaxSpins = 50
cfg.RollSessionLimit = 0
cfg.RollStopKeywords = { "Mythical" }
cfg.RollStopFamilies = {}
cfg.RollStopClans = {}
cfg.RollStopMemories = {}
cfg.RollStopPause = 120
Economy.resetRolls()
Economy.state.rollPanelOpen = false
nextSpinText = "Mythical Blade"
local stopRoll = Economy.runOnce("roll")
local pauseLeft = Economy.state.rollPausedUntil - ctx.Util.now()
check(
	"a roll stop match pauses for RollStopPause seconds instead of the fixed 30",
	stopRoll == 1 and tostring(Economy.state.stopReason):find("mythical", 1, true) ~= nil and pauseLeft > 118 and pauseLeft <= 121,
	tostring(stopRoll) .. " " .. tostring(Economy.state.stopReason) .. " pause=" .. tostring(pauseLeft)
)

cfg.RollStopPause = 0
cfg.RollStopKeywords = {}
Economy.resetRolls()
Economy.state.rollPanelOpen = false
nextSpinText = "Plain Blade"
local zeroRoll = Economy.runOnce("roll")
check(
	"RollStopPause 0 keeps the next plain roll running",
	zeroRoll == 1 and Economy.state.rollPausedUntil == 0 and Economy.state.stopReason == nil,
	tostring(zeroRoll) .. " pauseUntil=" .. tostring(Economy.state.rollPausedUntil)
)

cfg.RollStopKeywords = { "Mythical" }
Economy.resetRolls()
Economy.state.rollPanelOpen = false
nextSpinText = "Mythical Blade"
local zeroStop = Economy.runOnce("roll")
local afterZeroStop = Economy.runOnce("roll")
check(
	"RollStopPause 0 does not block the roll right after a stop match",
	zeroStop == 1 and afterZeroStop == 1,
	tostring(zeroStop) .. "/" .. tostring(afterZeroStop)
)
cfg.RollStopKeywords = {}
cfg.RollStopPause = 30
Economy.resetRolls()

------------------------------------------------------------------
-- SalvageMinLevel
------------------------------------------------------------------

resetUI()
button("InventoryTab", "Inventory")
local invPanel = add(root, node("Frame", "InvPanel"))
local rowLow = add(invPanel, node("Frame", "RowLow"))
add(rowLow, node("TextLabel", "LowName", "Common Boots Lv 3"))
local sellLow = add(rowLow, node("TextButton", "SellCommonLow", "Sell"))
local rowHigh = add(invPanel, node("Frame", "RowHigh"))
add(rowHigh, node("TextLabel", "HighName", "Common Boots Lv 25"))
local sellHigh = add(rowHigh, node("TextButton", "SellCommonHigh", "Sell"))
cfg.SalvageRarities = { "Common" }
cfg.SalvageKeepKeywords = {}
cfg.SalvageDupesOnly = false
cfg.SalvageMaxPerPass = 8
cfg.SalvageMinLevel = 20
local minSalvage = Economy.runOnce("salvage")
check(
	"salvage with SalvageMinLevel 20 sells the level 3 row and keeps the level 25 row",
	minSalvage == 1 and contains(sellLow, clicked) and not contains(sellHigh, clicked),
	tostring(minSalvage) .. " [" .. names(clicked) .. "]"
)
clicked = {}
cfg.SalvageMinLevel = 30
local allSalvage = Economy.runOnce("salvage")
check(
	"salvage with a minimum level above both rows sells both",
	allSalvage == 2 and contains(sellLow, clicked) and contains(sellHigh, clicked),
	tostring(allSalvage) .. " [" .. names(clicked) .. "]"
)
cfg.SalvageMinLevel = 0

------------------------------------------------------------------
-- Smart equip: Unequipped rows are candidates
------------------------------------------------------------------

resetUI()
button("InventoryTab", "Inventory")
invPanel = add(root, node("Frame", "InvPanel"))
local function gearRow(parentNode, label, buttonName)
	local row = add(parentNode, node("Frame", "Row" .. buttonName))
	add(row, node("TextLabel", "NameLabel", label))
	local btn = add(row, node("TextButton", buttonName, "Equip"))
	btn.Text = "Equip"
	return btn
end
local equipEpic = gearRow(invPanel, "Epic Blade Lv 1 Unequipped", "EquipEpic1")
local equipMyth = gearRow(invPanel, "Mythical Blade Lv 5 Equipped", "EquipMythical2")
local equipRare = gearRow(invPanel, "Rare Artifact Bow +3 Unequipped", "EquipRareArtifact3")
cfg.AutoRoll = false
cfg.EquipSmartScore = true
cfg.EquipMaxPerPass = 6
local smartEquipped = Economy.runOnce("equip")
check(
	"smart equip treats Unequipped rows as candidates and skips Equipped rows",
	smartEquipped == 2 and contains(equipEpic, clicked) and contains(equipRare, clicked) and not contains(equipMyth, clicked),
	tostring(smartEquipped) .. " [" .. names(clicked) .. "]"
)
cfg.EquipSmartScore = false
cfg.EquipMaxPerPass = 6

------------------------------------------------------------------
-- Promo code is only marked tried after a redeem click
------------------------------------------------------------------

resetUI()
button("RedeemTab", "Redeem")
local promoPanel = add(root, node("Frame", "PromoPanel"))
local box = add(promoPanel, node("TextBox", "CodeBox", ""))
cfg.AutoPromoCodes = true
cfg.PromoCodes = { "CYCLE4" }
Economy.state.triedCodes = {}
local promoMiss = Economy.runOnce("promo")
check(
	"a promo code without a redeem button is not marked as tried",
	promoMiss == 0 and Economy.state.triedCodes["CYCLE4"] == nil and box.Text == "CYCLE4",
	tostring(promoMiss) .. " tried=" .. tostring(Economy.state.triedCodes["CYCLE4"]) .. " text=" .. tostring(box.Text)
)
local redeemButton = add(promoPanel, node("TextButton", "RedeemButton", "Redeem"))
clicked = {}
local promoHit = Economy.runOnce("promo")
check(
	"the same promo code is retried once a redeem button exists and is marked tried",
	promoHit == 1 and box.Text == "CYCLE4" and contains(redeemButton, clicked) and Economy.state.triedCodes["CYCLE4"] ~= nil,
	tostring(promoHit) .. " [" .. names(clicked) .. "] tried=" .. tostring(Economy.state.triedCodes["CYCLE4"])
)
local promoAgain = Economy.runOnce("promo")
check("a redeemed promo code is not retried right away", promoAgain == 0, tostring(promoAgain))
cfg.AutoPromoCodes = false
cfg.PromoCodes = {}

------------------------------------------------------------------
-- Claim: captions that are not claimable are skipped
------------------------------------------------------------------

resetUI()
button("DailyOpener", "Daily Reward")
local dailyPanel = add(root, node("Frame", "DailyPanel"))
local dailyActive = add(dailyPanel, node("TextButton", "DailyClaim", "Claim"))
dailyActive.claimLike = true
local dailyUnclaimed = add(dailyPanel, node("TextButton", "DailyUnclaimed", "Unclaimed"))
dailyUnclaimed.claimLike = true
local dailyClaimed = add(dailyPanel, node("TextButton", "DailyClaimed", "Claimed"))
dailyClaimed.claimLike = true
local dailyAlready = add(dailyPanel, node("TextButton", "DailyAlready", "Already claimed"))
dailyAlready.claimLike = true
local dailyLocked = add(dailyPanel, node("TextButton", "ClaimLockedRow", "Claim"))
dailyLocked.claimLike = true
add(dailyLocked, node("TextLabel", "LockedTag", "Locked"))
local dailyNotReady = add(dailyPanel, node("TextButton", "ClaimNotReadyRow", "Not Ready"))
dailyNotReady.claimLike = true
button("AchOpener", "Achievements")
local achPanel = add(root, node("Frame", "AchPanel"))
local achClaim = add(achPanel, node("TextButton", "AchClaim", "Claim All"))
achClaim.claimLike = true
button("QuestOpener", "Quests")
local questPanel = add(root, node("Frame", "QuestPanel"))
local questClaim = add(questPanel, node("TextButton", "QuestClaim", "Claim"))
questClaim.claimLike = true

local claimLog = {}
clickHooks.onClick = function(target)
	if target.claimLike == true and target.Active ~= false then
		target.Active = false
		table.insert(claimLog, target)
	end
end
cfg.ClaimAchievements = true
cfg.ClaimQuests = true
cfg.ClaimBattlePass = true
cfg.BattlePassAutoSweep = false
cfg.ClaimOrder = "Default"
local claimedTotal = Claim.claimAll(cfg)
local function inClaimLog(target)
	return contains(target, claimLog)
end
check(
	"claim skips Claimed, Already claimed, Locked and Not Ready buttons and clicks the active and Unclaimed ones",
	claimedTotal == 4 and inClaimLog(dailyActive) and inClaimLog(dailyUnclaimed) and inClaimLog(achClaim) and inClaimLog(questClaim)
		and not inClaimLog(dailyClaimed) and not inClaimLog(dailyAlready) and not inClaimLog(dailyLocked) and not inClaimLog(dailyNotReady),
	tostring(claimedTotal) .. " [" .. names(claimLog) .. "]"
)

------------------------------------------------------------------
-- ClaimCooldown
------------------------------------------------------------------

resetUI()
button("DailyOpener", "Daily Reward")
dailyPanel = add(root, node("Frame", "DailyPanel"))
dailyActive = add(dailyPanel, node("TextButton", "DailyClaim", "Claim"))
dailyActive.claimLike = true
claimLog = {}
clickHooks.onClick = function(target)
	if target.claimLike == true and target.Active ~= false then
		target.Active = false
		table.insert(claimLog, target)
	end
end
cfg.ClaimAchievements = false
cfg.ClaimQuests = false
cfg.ClaimCooldown = 30
Claim.state.lastRun = ctx.Util.now() - 10
Claim.update()
check("ClaimCooldown 30 skips a pass 10 seconds after the last one", #claimLog == 0, tostring(#claimLog))
cfg.ClaimCooldown = 5
Claim.state.lastRun = ctx.Util.now() - 10
Claim.update()
check("ClaimCooldown 5 runs a pass 10 seconds after the last one", #claimLog == 1, tostring(#claimLog))
cfg.ClaimCooldown = 3
cfg.ClaimAchievements = true
cfg.ClaimQuests = true
cfg.ClaimBattlePass = true

------------------------------------------------------------------
-- Boosts: guards, interval and limit
------------------------------------------------------------------

resetUI()
button("ShopTab", "Shop")
local shopPanel = add(root, node("Frame", "ShopPanel"))
local canesOption = add(shopPanel, node("TextButton", "CanesOption", "Canes"))
local goldEntry = add(shopPanel, node("TextButton", "BoostGold", "2x Gold Boost [2h]"))
local buyGold = add(goldEntry, node("TextButton", "Buy", "Buy"))
local xpEntry = add(shopPanel, node("TextButton", "BoostXP", "2x XP Boost [1h]"))
local buyXP = add(xpEntry, node("TextButton", "Buy", "Buy"))
cfg.BuyBoosts = true
cfg.ItemtoBuyWith = "Canes"
cfg.Boosts = { "2x Gold Boost [2h]", "2x XP Boost [1h]" }
cfg.BoostBuyInterval = 5
cfg.BoostBuyLimit = 0
Boosts.state.bought = 0
Boosts.state.lastRun = 0

clicked = {}
ctx.state.panic = true
Boosts.update()
check("Boosts does not open the shop during panic", #clicked == 0 and Boosts.state.bought == 0, "[" .. names(clicked) .. "]")
ctx.state.panic = nil
ctx.state.pausedByStealth = true
Boosts.update()
check("Boosts does not open the shop during a stealth pause", #clicked == 0 and Boosts.state.bought == 0, "[" .. names(clicked) .. "]")
ctx.state.pausedByStealth = nil
inMissionValue = true
Boosts.update()
check("Boosts does not open the shop during a mission", #clicked == 0 and Boosts.state.bought == 0, "[" .. names(clicked) .. "]")
inMissionValue = false

Boosts.state.lastRun = 0
clicked = {}
Boosts.update()
check(
	"a boost pass runs with the default interval and buys both boosts",
	Boosts.state.bought == 2 and contains(buyGold, clicked) and contains(buyXP, clicked),
	tostring(Boosts.state.bought) .. " [" .. names(clicked) .. "]"
)

cfg.BoostBuyInterval = 60
Boosts.state.lastRun = ctx.Util.now() - 10
clicked = {}
Boosts.update()
check("BoostBuyInterval 60 skips a pass 10 seconds after the last one", #clicked == 0 and Boosts.state.bought == 2, "[" .. names(clicked) .. "]")
cfg.BoostBuyInterval = 5
Boosts.state.lastRun = ctx.Util.now() - 10
clicked = {}
Boosts.update()
check("BoostBuyInterval 5 runs a pass 10 seconds after the last one", contains(buyGold, clicked) and Boosts.state.bought == 4, tostring(Boosts.state.bought))

cfg.BoostBuyLimit = 1
Boosts.state.bought = 0
Boosts.state.lastRun = 0
clicked = {}
Boosts.update()
check(
	"BoostBuyLimit 1 stops the pass after the first purchase",
	Boosts.state.bought == 1 and contains(buyGold, clicked) and not contains(buyXP, clicked),
	tostring(Boosts.state.bought) .. " [" .. names(clicked) .. "]"
)
clicked = {}
Boosts.state.lastRun = 0
Boosts.update()
check("the boost limit blocks further shop passes", #clicked == 0 and Boosts.state.bought == 1, "[" .. names(clicked) .. "]")
cfg.BoostBuyLimit = 0
Boosts.state.lastRun = 0
clicked = {}
Boosts.update()
check("BoostBuyLimit 0 removes the cap", #clicked > 0 and Boosts.state.bought == 3, tostring(Boosts.state.bought))

-- A boost with no shop button goes through the remote fallback and still counts.
cfg.BoostBuyLimit = 0
cfg.Boosts = { "Ghost Boost [9h]" }
cfg.BoostBuyInterval = 5
Boosts.state.bought = 0
Boosts.state.lastRun = 0
clicked = {}
Boosts.update()
check("a boost bought through the remote fallback counts toward BoostBuyLimit", Boosts.state.bought == 1 and #clicked > 0, tostring(Boosts.state.bought) .. " [" .. names(clicked) .. "]")
cfg.BoostBuyLimit = 1
cfg.Boosts = { "Ghost Boost [9h]", "2x Gold Boost [2h]" }
Boosts.state.bought = 0
Boosts.state.lastRun = 0
clicked = {}
Boosts.update()
check(
	"BoostBuyLimit 1 stops the pass after a remote fallback purchase",
	Boosts.state.bought == 1 and not contains(buyGold, clicked),
	tostring(Boosts.state.bought) .. " [" .. names(clicked) .. "]"
)
cfg.BoostBuyLimit = 0
cfg.Boosts = { "2x Gold Boost [2h]", "2x XP Boost [1h]" }

local savedSafety = ctx.Safety
ctx.Safety = nil
Boosts.state.lastRun = 0
local noSafetyOk = pcall(Boosts.update)
ctx.Safety = savedSafety
check("Boosts.update is safe without the Safety module", noSafetyOk == true)
cfg.BuyBoosts = false
ctx.state.panic = nil
ctx.state.pausedByStealth = nil
inMissionValue = false

------------------------------------------------------------------
-- Part 2: AfkLoop anti-stuck with Kaitun, AutoStart fail limit
-- (Roblox mock, the same setup agent5 uses)
------------------------------------------------------------------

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
warn = function() end
getgenv = function()
	return {}
end
gethui = function()
	return mock.CoreGui
end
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

local function waitSeconds(seconds)
	local started = os.clock()
	while os.clock() - started < seconds do
	end
end

local MCtx = { state = {} }
MCtx.Util = loadModule("../../src/Util")(MCtx)
MCtx.Core = loadModule("../../src/Core")(MCtx)
MCtx.Config = loadModule("../../src/Config")(MCtx)
MCtx.Config.AutoLoad()
MCtx.GameUI = loadModule("../../src/GameUI")(MCtx)
MCtx.Targets = loadModule("../../src/Targets")(MCtx)
MCtx.Stats = loadModule("../../src/Stats")(MCtx)
MCtx.Safety = loadModule("../../src/Safety")(MCtx)
MCtx.Stealth = { shouldPause = function() return false end }
MCtx.Webhook = { alert = function() end }
MCtx.AutoStart = { startMission = function() return false end }
local AfkLoop = loadModule("../../src/Features/AfkLoop")(MCtx)
MCtx.AfkLoop = AfkLoop
local settings = MCtx.Config.Get()

local character = mock.services.Players.LocalPlayer.Character
local rootPart = character:FindFirstChild("HumanoidRootPart")
rootPart.Position = Vector3.new(0, 0, 0)
rootPart.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
local nape = mock.Instance.new("BasePart", "Nape4")
nape.Position = Vector3.new(0, 0, 200)
nape.Parent = mock.Workspace
MCtx.state.target = { nape = nape }
settings.AntiStuck = true
settings.AntiStuckTimeout = 1
settings.AutoFarm = false
settings.Kaitun = false
check("antiStuck stays idle when AutoFarm and Kaitun are both off", AfkLoop.antiStuck() == false)
settings.Kaitun = true
local firstKaitun = AfkLoop.antiStuck()
waitSeconds(1.1)
local stuckBefore = AfkLoop.state.stuckEvents
local kaitunStuck = AfkLoop.antiStuck()
check(
	"antiStuck runs for Kaitun Loop without AutoFarm and nudges the character",
	firstKaitun == false and kaitunStuck == true and AfkLoop.state.stuckEvents == stuckBefore + 1 and rootPart.AssemblyLinearVelocity.Z > 0,
	tostring(kaitunStuck) .. " events=" .. tostring(AfkLoop.state.stuckEvents) .. " vz=" .. tostring(rootPart.AssemblyLinearVelocity.Z)
)
nape:Destroy()
MCtx.state.target = nil
rootPart.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
settings.Kaitun = false
settings.AntiStuck = nil
settings.AutoFarm = false

MCtx.AutoStart = nil
local AutoStart = loadModule("../../src/Features/AutoStart")(MCtx)
MCtx.AutoStart = AutoStart
local startSettings = MCtx.Config.Get()
local attempts = 0
startSettings.AutoStart = true
startSettings.AutoStartType = "Missions"
startSettings.LobbyPreset = "Custom"
startSettings.AutoStartFailLimit = 3
AutoStart.startMission = function()
	attempts = attempts + 1
	return false
end
AutoStart.startRaid = function()
	attempts = attempts + 1
	return false
end
for _ = 1, 3 do
	AutoStart.state.lastRun = 0
	AutoStart.update()
end
check(
	"three failed start attempts reach AutoStartFailLimit with a readable error",
	attempts == 3 and AutoStart.state.failStreak == 3 and AutoStart.state.failLimitHit == true
		and tostring(AutoStart.state.lastError):find("3 failed attempts", 1, true) ~= nil,
	tostring(attempts) .. " streak=" .. tostring(AutoStart.state.failStreak) .. " err=" .. tostring(AutoStart.state.lastError)
)
AutoStart.state.lastRun = 0
AutoStart.update()
check(
	"AutoStartFailLimit stops further start attempts",
	attempts == 3 and AutoStart.state.running == false and AutoStart.state.failLimitHit == true,
	tostring(attempts)
)
startSettings.AutoStart = false
AutoStart.update()
check(
	"switching Auto Start off clears the fail streak and the limit flag",
	AutoStart.state.failStreak == 0 and AutoStart.state.failLimitHit == false,
	tostring(AutoStart.state.failStreak)
)
startSettings.AutoStart = true
AutoStart.startMission = function()
	attempts = attempts + 1
	return true
end
AutoStart.state.lastRun = 0
AutoStart.update()
check(
	"re-enabling Auto Start retries and a successful start clears the fail state",
	attempts == 4 and AutoStart.state.failStreak == 0 and AutoStart.state.failLimitHit == false and AutoStart.state.running == true,
	tostring(attempts) .. " running=" .. tostring(AutoStart.state.running)
)
startSettings.AutoStartFailLimit = 0
AutoStart.startMission = function()
	attempts = attempts + 1
	return false
end
for _ = 1, 6 do
	AutoStart.state.lastRun = 0
	AutoStart.update()
end
check(
	"AutoStartFailLimit 0 keeps retrying after any number of failures",
	attempts == 10 and AutoStart.state.failLimitHit == false and AutoStart.state.failStreak == 6,
	tostring(attempts) .. " streak=" .. tostring(AutoStart.state.failStreak)
)
startSettings.AutoStart = false
AutoStart.update()

-- A stuck title screen counts toward AutoStartFailLimit, and a successful
-- start clears an old lastError.
local savedGUI = MCtx.GameUI
local savedIsVisible = MCtx.Util.isVisible
local savedClick = MCtx.Util.click
local screenNode = { Name = "Title_Screen" }
local slotsNode = { Name = "Slots" }
screenNode.FindFirstChild = function(_, name)
	if name == "Slots" then
		return slotsNode
	end
	return nil
end
local playNode = { Name = "Interact" }
local titleClicks = 0
MCtx.GameUI = {
	find = function(path)
		if path == "Title_Screen" then
			return screenNode
		end
		if path == "Title_Screen.Buttons.Play.Interact" then
			return playNode
		end
		return nil
	end,
	selectSlot = function() end,
}
MCtx.Util.isVisible = function(node)
	return node ~= nil
end
MCtx.Util.click = function()
	titleClicks = titleClicks + 1
	return true
end
startSettings.AutoStart = true
startSettings.AutoStartFailLimit = 2
AutoStart.state.failStreak = 0
AutoStart.state.failLimitHit = false
AutoStart.state.lastError = nil
local attemptsBeforeTitle = attempts
for _ = 1, 2 do
	AutoStart.state.lastRun = 0
	AutoStart.update()
end
check(
	"a stuck title screen counts toward AutoStartFailLimit",
	AutoStart.state.failStreak == 2 and AutoStart.state.failLimitHit == true and attempts == attemptsBeforeTitle
		and titleClicks >= 2 and tostring(AutoStart.state.lastError):find("2 failed attempts", 1, true) ~= nil,
	tostring(AutoStart.state.failStreak) .. "/" .. tostring(AutoStart.state.failLimitHit) .. "/" .. tostring(AutoStart.state.lastError)
)
AutoStart.state.lastRun = 0
AutoStart.update()
check(
	"the fail limit also stops title screen retries",
	attempts == attemptsBeforeTitle and titleClicks == 2 and AutoStart.state.running == false and AutoStart.state.failLimitHit == true,
	tostring(attempts) .. "/" .. tostring(titleClicks)
)
MCtx.GameUI = savedGUI
MCtx.Util.isVisible = savedIsVisible
MCtx.Util.click = savedClick
AutoStart.state.lastError = "stale error"
AutoStart.state.failStreak = 0
AutoStart.state.failLimitHit = false
startSettings.AutoStartFailLimit = 3
AutoStart.startMission = function()
	attempts = attempts + 1
	return true
end
AutoStart.state.lastRun = 0
AutoStart.update()
check(
	"a successful start clears an old lastError",
	AutoStart.state.lastError == nil and AutoStart.state.running == true and AutoStart.state.failStreak == 0,
	tostring(AutoStart.state.lastError) .. "/" .. tostring(AutoStart.state.running)
)
startSettings.AutoStart = false
AutoStart.update()

print("")
if failures > 0 then
	error(failures .. " check(s) failed", 0)
end
print("all " .. tostring(checks) .. " cycle 4 economy checks passed")
