--[[
	AOTR Suite :: Features / Economy
	Progression, gacha filters, crafting and gear automation.

	Everything in here is driven through the game interface by keywords,
	the same way the Claim module works. Panels are opened by clicking a
	real visible button, actions are capped per pass, and the panel is
	closed again so the player is not left stuck in a menu.

	Supported:
		AutoQuests        - daily / weekly / story / side quests
		AutoEventRewards  - event, login and calendar rewards
		AutoPromoCodes    - redeems the codes listed in PromoCodes
		AutoOpenChests    - opens chests and crates
		AutoSalvage       - sells junk gear by rarity, never top rarities
		AutoRoll          - spins with stop filters (Family / Clan / keywords)
		AutoCraft         - crafts and forges items
		AutoUpgradeGear   - upgrades and enhances gear
		AutoEquipBest     - equips the highest rarity loadout

	Extra filters and limits:
		RollSessionLimit    - stop rolling after N spins in one AutoRoll session
		SalvageKeepKeywords - words that protect an item from salvage
		UpgradePriority     - "Lowest Rarity" or "Highest Rarity" upgrade order
		RollStopMemories    - stop keyword group for memory enchants
		SalvageDupesOnly    - only salvage duplicate rows and keep one copy
		SalvageMaxPerPass   - cap on salvage actions per pass
		RollSessionStats    - record roll counters and history, exportable to a log
		ChestBatchLimit     - cap on opened chests per pass
		ChestStopKeywords   - stop the chest batch when a new label matches
		UpgradeMaxPerPass   - cap on upgrade actions per pass
		UpgradeStopLevel    - skip gear at or above this level (0 = off)
		EquipSmartScore     - rank gear rows by a computed score before equipping
		EquipMaxPerPass     - cap on equip actions per pass

	All lobby actions wait until the player is out of a mission, so no
	menu is opened in the middle of a fight.
]]

return function(Ctx)
	local Util = Ctx.Util
	local GameUI = Ctx.GameUI

	local Economy = {}

	------------------------------------------------------------------
	-- State
	------------------------------------------------------------------

	local state = {
		counts = {},
		actions = 0,
		lastKind = nil,
		lastRun = 0,
		stopReason = nil,
		rolls = 0,
		lastRollResult = "",
		rollPausedUntil = 0,
		rollPanelOpen = false,
		rollOpener = nil,
		sessionRolls = 0,
		autoRollActive = false,
		rollHistory = {},
		rollStats = { sessions = 0, spins = 0, stops = 0, matched = 0, byNeedle = {}, lastStopAt = 0, lastSessionAt = 0 },
		chestStopReason = nil,
		chestOpened = 0,
		triedCodes = {},
		nextAt = {},
		lastError = nil,
	}

	Economy.state = state

	Economy.presets = {
		"quests",
		"events",
		"promo",
		"chests",
		"salvage",
		"roll",
		"craft",
		"upgrade",
		"equip",
	}

	-- Cadence of every automatic action, in seconds.
	local INTERVALS = {
		quests = 15,
		events = 20,
		promo = 10,
		chests = 8,
		salvage = 8,
		roll = 0,
		craft = 8,
		upgrade = 8,
		equip = 10,
	}

	-- Config key that turns each action on.
	local ENABLE_KEYS = {
		quests = "AutoQuests",
		events = "AutoEventRewards",
		promo = "AutoPromoCodes",
		chests = "AutoOpenChests",
		salvage = "AutoSalvage",
		roll = "AutoRoll",
		craft = "AutoCraft",
		upgrade = "AutoUpgradeGear",
		equip = "AutoEquipBest",
	}

	local EQUIP_RARITIES = { "Mythical", "Legendary", "Epic", "Rare", "Uncommon", "Common" }
	local RARITY_ASCENDING = { "Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythical" }
	local PROTECTED_RARITIES = { "mythical", "legendary", "epic", "artifact", "secret" }
	local PROTECTED_WORDS = { "equipped", "locked", "favorite", "favourite" }

	------------------------------------------------------------------
	-- Small helpers
	------------------------------------------------------------------

	local function config()
		return Ctx.Config.Get()
	end

	-- Public methods may be called directly without a settings table.
	local function normalizeSettings(settings)
		if type(settings) == "table" then
			return settings
		end
		local ok, current = pcall(config)
		if ok and type(current) == "table" then
			return current
		end
		return {}
	end

	local function asList(value)
		if type(value) == "string" then
			local trimmed = value:match("^%s*(.-)%s*$")
			if trimmed ~= "" then
				return { trimmed }
			end
			return {}
		end
		if type(value) ~= "table" then
			return {}
		end
		local list = {}
		for _, item in ipairs(value) do
			if type(item) == "string" then
				local trimmed = item:match("^%s*(.-)%s*$")
				if trimmed ~= "" then
					table.insert(list, trimmed)
				end
			end
		end
		return list
	end

	local function lowerList(list)
		local lowered = {}
		for _, item in ipairs(list) do
			table.insert(lowered, string.lower(tostring(item)))
		end
		return lowered
	end

	local function toast(text)
		local diagnostics = Ctx.Diagnostics
		if diagnostics and type(diagnostics.toast) == "function" then
			pcall(diagnostics.toast, "Economy", tostring(text), 5)
		end
	end

	local function record(name, amount)
		amount = tonumber(amount) or 1
		local stats = Ctx.Stats
		if not stats then
			return
		end
		if type(stats.record) == "function" then
			pcall(stats.record, name, amount)
		elseif type(stats.session) == "table" then
			stats.session[name] = (tonumber(stats.session[name]) or 0) + amount
		end
	end

	local function bump(kind, amount)
		amount = tonumber(amount) or 0
		if amount <= 0 then
			return
		end
		state.counts[kind] = (state.counts[kind] or 0) + amount
		state.actions = state.actions + amount
	end

	local function interface()
		local ok, root = pcall(function()
			return GameUI.interface()
		end)
		if ok then
			return root
		end
		return nil
	end

	local function canClick(button)
		if not button then
			return false
		end
		local ok, usable = pcall(function()
			if not button:IsA("GuiObject") then
				return false
			end
			if button.Active == false then
				return false
			end
			if button.Selectable == false then
				return false
			end
			return Util.isVisible(button)
		end)
		return ok and usable == true
	end

	-- Visible text of a button: its own Text, its name, or the first label
	-- inside it for image buttons.
	local function labelOf(node)
		local pieces = { tostring(node.Name or "") }
		local okText, text = pcall(function()
			return node.Text
		end)
		if okText and type(text) == "string" and text ~= "" then
			table.insert(pieces, text)
		else
			local okLabel, label = pcall(function()
				return node:FindFirstChildWhichIsA("TextLabel", true)
			end)
			if okLabel and label then
				local okInner, inner = pcall(function()
					return label.Text
				end)
				if okInner and type(inner) == "string" and inner ~= "" then
					table.insert(pieces, inner)
				end
			end
		end
		return string.lower(table.concat(pieces, " "))
	end

	local function containsAny(haystack, needles)
		for _, needle in ipairs(needles) do
			local lowered = string.lower(tostring(needle))
			if lowered ~= "" and string.find(haystack, lowered, 1, true) then
				return true, needle
			end
		end
		return false, nil
	end

	local function matchesIn(root, keywords, requireVisible)
		local ok, result = pcall(function()
			return GameUI.findClickables(root, keywords, requireVisible)
		end)
		if ok and type(result) == "table" then
			return result
		end
		return {}
	end

	local function clickFirst(root, keywords, requireVisible)
		for _, button in ipairs(matchesIn(root, keywords, requireVisible)) do
			if canClick(button) then
				local ok = pcall(Util.click, button)
				if ok then
					return true
				end
			end
		end
		return false
	end

	-- Clicks up to `limit` visible enabled buttons whose label matches
	-- one of the keywords and none of the skip words.
	local function clickButtons(root, keywords, limit, skip, exclude)
		limit = limit or 5
		local clicked = 0
		local seen = {}
		for _, button in ipairs(matchesIn(root, keywords, true)) do
			if clicked >= limit then
				break
			end
			if button and button ~= exclude and not seen[button] and canClick(button) then
				seen[button] = true
				local label = labelOf(button)
				if not containsAny(label, skip or {}) then
					local ok = pcall(Util.click, button)
					if ok then
						clicked = clicked + 1
						task.wait(0.1)
					end
				end
			end
		end
		return clicked
	end

	-- Walks up a few parents from an entry to find a button inside the
	-- same row (Equip next to an item, Sell next to a piece of gear).
	-- `visited` is shared across one pass, so the same button is never
	-- clicked twice when several rows climb to the same parent button.
	local function clickInRow(node, keywords, climb, visited)
		local seen = {}
		local current = node
		for _ = 1, (climb or 3) do
			if not current then
				break
			end
			for _, button in ipairs(matchesIn(current, keywords, true)) do
				if button and not seen[button] and not (visited and visited[button]) and canClick(button) then
					seen[button] = true
					local label = labelOf(button)
					if label ~= "" then
						local ok = pcall(Util.click, button)
						if ok then
							if visited then
								visited[button] = true
							end
							return 1
						end
					end
				end
			end
			local okParent, parent = pcall(function()
				return current.Parent
			end)
			if not okParent then
				break
			end
			current = parent
		end
		return 0
	end

	-- Visible text around a row, used to protect high rarity gear from
	-- being salvaged by accident.
	local function rowText(node, climb)
		local pieces = {}
		local current = node
		for _ = 1, (climb or 2) do
			if not current then
				break
			end
			local okChildren, children = pcall(function()
				return current:GetChildren()
			end)
			if okChildren and type(children) == "table" and #children <= 30 then
				local okDeep, labels = pcall(function()
					return Util.findAllDeep(current, function(item)
						return item:IsA("TextLabel") or item:IsA("TextButton")
					end, 2)
				end)
				if okDeep and type(labels) == "table" then
					local added = 0
					for _, label in ipairs(labels) do
						if added >= 12 then
							break
						end
						local okText, text = pcall(function()
							return label.Text
						end)
						if okText and type(text) == "string" and text ~= "" then
							table.insert(pieces, text)
							added = added + 1
						end
					end
				end
			end
			local okParent, parent = pcall(function()
				return current.Parent
			end)
			if not okParent then
				break
			end
			current = parent
		end
		return string.lower(table.concat(pieces, " "))
	end

	------------------------------------------------------------------
	-- Small numeric and row helpers
	------------------------------------------------------------------

	local function clampInt(value, fallback, minimum, maximum)
		local number = tonumber(value)
		if number == nil or number ~= number then
			number = fallback
		end
		number = math.floor(number)
		if number < minimum then
			number = minimum
		end
		if number > maximum then
			number = maximum
		end
		return number
	end

	-- Finds the action button for a row without clicking it: the same walk
	-- clickInRow uses, so candidates can be grouped by their button first.
	local function findRowButton(node, keywords, climb)
		local current = node
		for _ = 1, (climb or 2) do
			if not current then
				break
			end
			for _, button in ipairs(matchesIn(current, keywords, true)) do
				if canClick(button) then
					return button
				end
			end
			local okParent, parent = pcall(function()
				return current.Parent
			end)
			if not okParent then
				break
			end
			current = parent
		end
		return nil
	end

	-- Reads "Lv 12", "Lv.12" or "Level 12" from a row text.
	local function rowLevel(text)
		local lowered = string.lower(tostring(text or ""))
		local level = lowered:match("lv%.?%s*(%d+)") or lowered:match("level%s*(%d+)")
		return tonumber(level)
	end

	-- Visible text of the interface with a count for every label, so a
	-- result can be told apart from the labels that were already there.
	local function collectTexts(root)
		local map = {}
		local ok, entries = pcall(function()
			return GameUI.collectText(root)
		end)
		if ok and type(entries) == "table" then
			for _, entry in ipairs(entries) do
				if type(entry) == "table" and type(entry.text) == "string" then
					map[entry.text] = (map[entry.text] or 0) + 1
				end
			end
		end
		return map
	end

	local function newTexts(before, after)
		local list = {}
		for text, count in pairs(after) do
			if count > (before[text] or 0) then
				table.insert(list, text)
			end
		end
		table.sort(list)
		return list
	end

	------------------------------------------------------------------
	-- Roll session statistics
	------------------------------------------------------------------

	local function ensureRollStats()
		local stats = state.rollStats
		if type(stats) ~= "table" then
			stats = { sessions = 0, spins = 0, stops = 0, matched = 0, byNeedle = {} }
			state.rollStats = stats
		end
		if type(stats.byNeedle) ~= "table" then
			stats.byNeedle = {}
		end
		if type(state.rollHistory) ~= "table" then
			state.rollHistory = {}
		end
		return stats
	end

	local function noteStop(reason)
		local stats = ensureRollStats()
		state.stopReason = reason
		stats.stops = (tonumber(stats.stops) or 0) + 1
		stats.lastStopAt = Util.now()
	end

	local function recordRoll(settings, resultText, matchedWord)
		local stats = ensureRollStats()
		stats.spins = (tonumber(stats.spins) or 0) + 1
		stats.lastResult = tostring(resultText or "")
		if matchedWord then
			stats.matched = (tonumber(stats.matched) or 0) + 1
			stats.byNeedle[matchedWord] = (tonumber(stats.byNeedle[matchedWord]) or 0) + 1
		end
		if settings.RollSessionStats ~= true then
			return
		end
		local limit = clampInt(settings.RollHistoryLimit, 50, 0, 200)
		if limit > 0 then
			table.insert(state.rollHistory, {
				at = Util.now(),
				spin = state.rolls,
				sessionSpin = state.sessionRolls,
				result = tostring(resultText or ""),
				matched = matchedWord ~= nil,
				needle = matchedWord,
			})
			while #state.rollHistory > limit do
				table.remove(state.rollHistory, 1)
			end
		end
	end

	------------------------------------------------------------------
	-- Panels
	------------------------------------------------------------------

	-- Opens a panel by clicking a visible tab or button that matches the
	-- keywords. Returns the button that was clicked (truthy) or false.
	local function openPanel(keywords)
		local root = interface()
		if not root then
			return false
		end
		for _, button in ipairs(matchesIn(root, keywords, true)) do
			if canClick(button) then
				local ok = pcall(Util.click, button)
				if ok then
					task.wait(0.3)
					return button
				end
			end
		end
		return false
	end

	-- Click the close / back button of the open panel.
	local function closePanel()
		local root = interface()
		if not root then
			return false
		end
		local clicked = clickFirst(root, { "Close", "Back", "Return", "Exit" }, true)
		if not clicked then
			local okDeep, found = pcall(function()
				return Util.findDeep(root, function(node)
					if not (node:IsA("TextButton") or node:IsA("ImageButton")) then
						return false
					end
					local name = string.lower(tostring(node.Name or ""))
					return name == "close" or name == "x" or name == "exit" or name == "back"
				end, 12)
			end)
			if okDeep and found and canClick(found) then
				clicked = pcall(Util.click, found)
			end
		end
		if clicked then
			task.wait(0.2)
			return true
		end
		return false
	end

	-- Clicks a tab inside the open panel when it exists.
	local function clickTab(root, keywords)
		if not root then
			return false
		end
		for _, button in ipairs(matchesIn(root, keywords, true)) do
			if canClick(button) then
				local ok = pcall(Util.click, button)
				if ok then
					task.wait(0.25)
					return true
				end
			end
		end
		return false
	end

	local function findTextBox(root)
		if not root then
			return nil
		end
		local ok, box = pcall(function()
			return Util.findDeep(root, function(node)
				return node:IsA("TextBox")
			end, 10)
		end)
		if ok then
			return box
		end
		return nil
	end

	------------------------------------------------------------------
	-- Quests
	------------------------------------------------------------------

	Economy.quests = function(settings)
		settings = normalizeSettings(settings)
		if not openPanel({ "Quests", "Quest" }) then
			return 0
		end
		local root = interface()
		local total = 0
		for _, category in ipairs(asList(settings.QuestCategories)) do
			if total >= 12 then
				break
			end
			clickTab(root, { category })
			total = total + clickButtons(root, { "Claim All", "Claim", "Collect" }, 4, { "Locked", "Not Ready" })
		end
		total = total + clickButtons(root, { "Accept All", "Accept" }, 3, { "Locked" })
		if total > 0 then
			record("questsClaimed", total)
		end
		closePanel()
		return total
	end

	------------------------------------------------------------------
	-- Event rewards
	------------------------------------------------------------------

	Economy.events = function(settings)
		settings = normalizeSettings(settings)
		if not openPanel({ "Event", "Events" }) then
			return 0
		end
		local root = interface()
		local total = 0
		for _, tab in ipairs({ "Event Rewards", "Rewards", "Login", "Check-in", "Check In", "Calendar", "Limited" }) do
			if total >= 10 then
				break
			end
			clickTab(root, { tab })
			total = total + clickButtons(root, { "Claim All", "Claim", "Collect", "Check In", "Check-in" }, 4, { "Locked", "Not Ready" })
		end
		closePanel()
		return total
	end

	------------------------------------------------------------------
	-- Promo codes
	------------------------------------------------------------------

	Economy.promo = function(settings)
		settings = normalizeSettings(settings)
		local codes = asList(settings.PromoCodes)
		if #codes == 0 then
			return 0
		end
		local opener = openPanel({ "Redeem", "Promo Code", "Promo", "Codes", "Code" })
		if not opener then
			return 0
		end
		local root = interface()
		local box = findTextBox(root)
		if not box then
			closePanel()
			return 0
		end
		-- Keep the tried code map bounded: drop entries older than the retry
		-- window once it grows past 100 codes.
		local triedCount = 0
		for _ in pairs(state.triedCodes) do
			triedCount = triedCount + 1
		end
		if triedCount > 100 then
			local cutoff = Util.now() - 300
			for key, at in pairs(state.triedCodes) do
				if (tonumber(at) or 0) <= cutoff then
					state.triedCodes[key] = nil
				end
			end
		end
		local total = 0
		for _, code in ipairs(codes) do
			local now = Util.now()
			local last = state.triedCodes[code]
			if last == nil or now - last >= 300 then
				local okSet = pcall(function()
					box.Text = code
				end)
				if okSet then
					-- Click the redeem button next to the text box first, so
					-- the tab that opened the panel is never clicked again.
					local clicked = 0
					local scope = nil
					pcall(function()
						scope = box.Parent
					end)
					for _ = 1, 3 do
						if not scope or clicked > 0 then
							break
						end
						clicked = clickButtons(scope, { "Redeem", "Claim", "Apply", "Submit" }, 1, { "Close", "Back" }, opener)
						if clicked == 0 then
							local okParent, parent = pcall(function()
								return scope.Parent
							end)
							if not okParent then
								break
							end
							scope = parent
						end
					end
					if clicked == 0 then
						clicked = clickButtons(root, { "Redeem", "Claim", "Apply", "Submit" }, 1, { "Close", "Back" }, opener)
					end
					if clicked > 0 then
						-- Only a code that was really submitted is remembered, so
						-- a missing button can be retried on the next pass.
						state.triedCodes[code] = now
						total = total + clicked
						task.wait(0.35)
					end
				end
			end
		end
		closePanel()
		return total
	end

	------------------------------------------------------------------
	-- Chests and crates
	------------------------------------------------------------------

	Economy.chests = function(settings)
		settings = normalizeSettings(settings)
		local limit = clampInt(settings.ChestBatchLimit, 8, 1, 50)
		local stopKeywords = lowerList(asList(settings.ChestStopKeywords))
		if not openPanel({ "Chest", "Chests", "Crate", "Crates" }) then
			return 0
		end
		local root = interface()
		state.chestStopReason = nil
		local before = nil
		if #stopKeywords > 0 then
			before = collectTexts(root)
		end
		local total = clickButtons(root, { "Open All", "Open Chest", "Open Crate", "Open" }, limit, {
			"Buy",
			"Purchase",
			"Shop",
			"Robux",
			"Close",
			"Back",
		})
		if total > 0 then
			state.chestOpened = (tonumber(state.chestOpened) or 0) + total
		end
		if before and total > 0 then
			local fresh = newTexts(before, collectTexts(interface()))
			local stopped = nil
			for _, text in ipairs(fresh) do
				local lowered = string.lower(text)
				for _, needle in ipairs(stopKeywords) do
					if needle ~= "" and string.find(lowered, needle, 1, true) then
						stopped = text
						break
					end
				end
				if stopped then
					break
				end
			end
			if stopped then
				state.chestStopReason = stopped
				toast("Auto chests stopped on: " .. stopped)
				if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" and settings.WebhookAlerts == true then
					pcall(Ctx.Webhook.alert, "ChestRare", "Chest batch stopped", { "Result: " .. stopped })
				end
			end
		end
		closePanel()
		return total
	end

	------------------------------------------------------------------
	-- Salvage junk gear
	------------------------------------------------------------------

	local SELL_KEYWORDS = { "Sell", "Salvage", "Dismantle", "Delete" }
	local EQUIP_KEYWORDS = { "Equip", "Wear" }

	Economy.salvage = function(settings)
		settings = normalizeSettings(settings)
		local rarities = asList(settings.SalvageRarities)
		if #rarities == 0 then
			return 0
		end
		local keepKeywords = asList(settings.SalvageKeepKeywords)
		local maxPerPass = clampInt(settings.SalvageMaxPerPass, 8, 1, 30)
		local dupesOnly = settings.SalvageDupesOnly == true
		local minLevel = clampInt(settings.SalvageMinLevel, 0, 0, 50)
		openPanel({ "Inventory", "Gear", "Items", "Bag" })
		local root = interface()
		if not root then
			return 0
		end
		local total = 0
		local seen = {}
		local visited = {}
		-- Collect the unprotected rows first and group them by their action
		-- button, so a label and its button never count as two rows.
		local candidates = {}
		local byButton = {}
		local textCounts = {}
		for _, rarity in ipairs(rarities) do
			for _, entry in ipairs(matchesIn(root, { rarity }, true)) do
				if entry and not seen[entry] then
					seen[entry] = true
					local button = findRowButton(entry, SELL_KEYWORDS, 2)
					local key = button or entry
					if not byButton[key] then
						local text = rowText(button or entry, 2)
						local protected = containsAny(text, PROTECTED_RARITIES)
							or containsAny(text, PROTECTED_WORDS)
							or containsAny(text, keepKeywords)
							or (minLevel > 0 and (rowLevel(text) or 0) >= minLevel)
						if not protected then
							byButton[key] = true
							textCounts[text] = (textCounts[text] or 0) + 1
							table.insert(candidates, { entry = entry, text = text })
						end
					end
				end
			end
		end
		local keptText = {}
		for _, candidate in ipairs(candidates) do
			if total >= maxPerPass then
				break
			end
			local text = candidate.text
			local allowed = true
			if dupesOnly then
				if (textCounts[text] or 0) < 2 then
					allowed = false
				elseif not keptText[text] then
					-- Keep the first copy of every duplicate group.
					keptText[text] = true
					allowed = false
				end
			end
			if allowed then
				local clicked = clickInRow(candidate.entry, SELL_KEYWORDS, 2, visited)
				if clicked > 0 then
					task.wait(0.15)
					clickButtons(root, { "Confirm Salvage", "Confirm Sell", "Confirm" }, 1, { "Cancel", "No" })
					total = total + clicked
				end
			end
		end
		if total > 0 then
			record("itemsSalvaged", total)
		end
		closePanel()
		return total
	end

	------------------------------------------------------------------
	-- Auto roll / spins
	------------------------------------------------------------------

	local function pickRollButton(root, opener)
		local priority = { "1x", "x1", "spin 1", "roll 1", "summon 1", "roll x1", "spin x1" }
		for _, keyword in ipairs(priority) do
			for _, button in ipairs(matchesIn(root, { keyword }, true)) do
				if button ~= opener and canClick(button) then
					return button
				end
			end
		end
		for _, keyword in ipairs({ "Spin", "Roll", "Summon", "Draw" }) do
			for _, button in ipairs(matchesIn(root, { keyword }, true)) do
				if button ~= opener and canClick(button) then
					local label = labelOf(button)
					local skip = string.find(label, "10x", 1, true)
						or string.find(label, "x10", 1, true)
						or string.find(label, "10 spin", 1, true)
						or string.find(label, "auto", 1, true)
						or string.find(label, "stop", 1, true)
					if not skip then
						return button
					end
				end
			end
		end
		return nil
	end

	local function stopOnMatch(settings, texts)
		local groups = {
			asList(settings.RollStopKeywords),
			asList(settings.RollStopFamilies),
			asList(settings.RollStopClans),
			asList(settings.RollStopMemories),
		}
		local needles = {}
		for _, group in ipairs(groups) do
			for _, word in ipairs(lowerList(group)) do
				table.insert(needles, word)
			end
		end
		if #needles == 0 then
			return nil, nil
		end
		for _, text in ipairs(texts) do
			local lowered = string.lower(text)
			for _, needle in ipairs(needles) do
				if needle ~= "" and string.find(lowered, needle, 1, true) then
					return text, needle
				end
			end
		end
		return nil, nil
	end

	Economy.roll = function(settings)
		settings = normalizeSettings(settings)
		local now = Util.now()
		if now < state.rollPausedUntil then
			return 0
		end
		local maxSpins = clampInt(settings.RollMaxSpins, 50, 1, 100000)
		local sessionLimit = clampInt(settings.RollSessionLimit, 0, 0, 100000)
		if sessionLimit > 0 and state.sessionRolls >= sessionLimit then
			if state.stopReason == nil then
				state.stopReason = string.format("session budget reached (%d spins)", sessionLimit)
			end
			if state.rollPanelOpen then
				pcall(closePanel)
				state.rollPanelOpen = false
				state.rollOpener = nil
			end
			return 0
		end
		if state.rolls >= maxSpins then
			if state.stopReason == nil then
				state.stopReason = "max spins reached"
			end
			if state.rollPanelOpen then
				pcall(closePanel)
				state.rollPanelOpen = false
				state.rollOpener = nil
			end
			return 0
		end

		local root = interface()
		if not root then
			if state.rollPanelOpen then
				state.rollPanelOpen = false
				state.rollOpener = nil
			end
			return 0
		end
		if not state.rollPanelOpen then
			local opener = openPanel({ "Spin", "Roll", "Summon", "Gacha", "Wheel", "Banner" })
			if not opener then
				return 0
			end
			state.rollPanelOpen = true
			state.rollOpener = opener
			root = interface()
			if not root then
				return 0
			end
		end

		local button = pickRollButton(root, state.rollOpener)
		if not button then
			closePanel()
			state.rollPanelOpen = false
			state.rollOpener = nil
			return 0
		end

		local before = collectTexts(root)
		local okClick = pcall(Util.click, button)
		if not okClick then
			return 0
		end
		state.rolls = state.rolls + 1
		state.sessionRolls = state.sessionRolls + 1
		record("rolls", 1)
		task.wait(0.45)

		root = interface()
		local after = collectTexts(root)
		local fresh = newTexts(before, after)
		local resultText = fresh[1] or ""
		state.lastRollResult = resultText

		local matchedText, matchedWord = stopOnMatch(settings, fresh)
		recordRoll(settings, resultText, matchedWord)
		if matchedText then
			noteStop(string.format("matched '%s' (%s)", matchedWord, matchedText))
			state.rollPausedUntil = Util.now() + clampInt(settings.RollStopPause, 30, 0, 600)
			state.rollPanelOpen = false
			state.rollOpener = nil
			closePanel()
			toast("Auto Roll stopped on: " .. matchedText)
			if Ctx.Hub and type(Ctx.Hub.notify) == "function" then
				pcall(Ctx.Hub.notify, "Auto Roll", "Stopped on: " .. matchedText, 6)
			end
			if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" and settings.WebhookAlerts then
				pcall(Ctx.Webhook.alert, "RollStop", "Auto Roll stopped", { "Result: " .. matchedText })
			end
			-- Equip the new item right away when best loadout equip is on.
			if settings.AutoEquipBest == true then
				local okEquip, equipped = pcall(Economy.equip, settings)
				equipped = okEquip and (tonumber(equipped) or 0) or 0
				if equipped > 0 then
					bump("equip", equipped)
				end
			end
		elseif state.rolls >= maxSpins then
			noteStop("max spins reached")
			state.rollPanelOpen = false
			state.rollOpener = nil
			closePanel()
			toast("Auto Roll finished " .. tostring(maxSpins) .. " spins.")
		elseif sessionLimit > 0 and state.sessionRolls >= sessionLimit then
			noteStop(string.format("session budget reached (%d spins)", sessionLimit))
			state.rollPanelOpen = false
			state.rollOpener = nil
			closePanel()
			toast("Auto Roll session budget reached: " .. tostring(sessionLimit) .. " spins.")
			if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" and settings.WebhookAlerts then
				pcall(Ctx.Webhook.alert, "RollStop", "Auto Roll session budget reached", { "Spins: " .. tostring(sessionLimit) })
			end
		end
		return 1
	end

	-- Resets both spin counters and the stop state.
	Economy.resetRolls = function()
		state.rolls = 0
		state.sessionRolls = 0
		state.stopReason = nil
		state.rollPausedUntil = 0
		state.lastRollResult = ""
		state.rollOpener = nil
		return true
	end

	-- Called when AutoRoll is switched off: closes the stop state, the
	-- panel flags and the session budget so the next enable starts clean.
	Economy.resetRollStop = function()
		Economy.resetRolls()
		state.rollPanelOpen = false
		return true
	end

	-- Session statistics snapshot: cumulative counters, per filter match
	-- counts sorted by count and a copy of the recent history entries.
	Economy.rollStats = function()
		local stats = ensureRollStats()
		local byNeedle = {}
		for word, count in pairs(stats.byNeedle) do
			table.insert(byNeedle, { word = word, count = tonumber(count) or 0 })
		end
		table.sort(byNeedle, function(a, b)
			if a.count == b.count then
				return a.word < b.word
			end
			return a.count > b.count
		end)
		local history = {}
		for _, entry in ipairs(state.rollHistory) do
			table.insert(history, entry)
		end
		return {
			sessions = tonumber(stats.sessions) or 0,
			spins = tonumber(stats.spins) or 0,
			stops = tonumber(stats.stops) or 0,
			matched = tonumber(stats.matched) or 0,
			sessionSpins = tonumber(state.sessionRolls) or 0,
			rolls = tonumber(state.rolls) or 0,
			lastResult = state.lastRollResult or "",
			stopReason = state.stopReason,
			byNeedle = byNeedle,
			history = history,
		}
	end

	Economy.rollSummary = function()
		local stats = ensureRollStats()
		return table.concat({
			string.format("spins: %d", tonumber(stats.spins) or 0),
			string.format("sessions: %d", tonumber(stats.sessions) or 0),
			string.format("stops: %d", tonumber(stats.stops) or 0),
			string.format("matches: %d", tonumber(stats.matched) or 0),
			string.format("history: %d", #state.rollHistory),
			"last: " .. tostring(state.lastRollResult ~= "" and state.lastRollResult or "-"),
		}, " | ")
	end

	Economy.resetRollStats = function()
		state.rollStats = { sessions = 0, spins = 0, stops = 0, matched = 0, byNeedle = {}, lastStopAt = 0, lastSessionAt = 0 }
		state.rollHistory = {}
		return true
	end

	Economy.exportRollStats = function()
		if type(writefile) ~= "function" then
			return false, "this executor has no file access"
		end
		if type(makefolder) == "function" then
			pcall(makefolder, "AOTRSuite")
			pcall(makefolder, "AOTRSuite/logs")
		end
		local okDate, stamp = pcall(function()
			return os.date("%Y%m%d-%H%M%S")
		end)
		if not okDate or type(stamp) ~= "string" or stamp == "" then
			stamp = tostring(math.floor(Util.now()))
		end
		local path = "AOTRSuite/logs/roll-stats-" .. stamp .. ".txt"
		if type(isfile) == "function" then
			local suffix = 2
			while suffix <= 100 do
				local okExists, exists = pcall(isfile, path)
				if not okExists or exists ~= true then
					break
				end
				path = "AOTRSuite/logs/roll-stats-" .. stamp .. "-" .. tostring(suffix) .. ".txt"
				suffix = suffix + 1
			end
		end
		local stats = ensureRollStats()
		local summary = Economy.rollStats()
		local lines = {
			"TekkFarm roll session statistics",
			"sessions: " .. tostring(summary.sessions),
			"spins: " .. tostring(summary.spins),
			"stops: " .. tostring(summary.stops),
			"matches: " .. tostring(summary.matched),
			"session spins: " .. tostring(summary.sessionSpins),
			"last result: " .. tostring(summary.lastResult ~= "" and summary.lastResult or "-"),
			"stop reason: " .. tostring(summary.stopReason or "-"),
			"",
			"matches by filter:",
		}
		if #summary.byNeedle == 0 then
			table.insert(lines, "  (none)")
		else
			for _, entry in ipairs(summary.byNeedle) do
				table.insert(lines, string.format("  %s x%d", entry.word, entry.count))
			end
		end
		table.insert(lines, "")
		table.insert(lines, "history:")
		if #summary.history == 0 then
			table.insert(lines, "  (empty)")
		else
			for _, entry in ipairs(summary.history) do
				table.insert(lines, string.format(
					"  [spin %s / session %s] %s%s",
					tostring(entry.spin),
					tostring(entry.sessionSpin),
					tostring(entry.result or ""),
					entry.needle and ("  <" .. tostring(entry.needle) .. ">") or ""
				))
			end
		end
		local okWrite, err = pcall(writefile, path, table.concat(lines, "\n"))
		if not okWrite then
			return false, "the roll statistics could not be written: " .. tostring(err)
		end
		stats.lastExport = path
		return true, path
	end

	------------------------------------------------------------------
	-- Crafting and upgrades
	------------------------------------------------------------------

	Economy.craft = function(settings)
		settings = normalizeSettings(settings)
		if not openPanel({ "Craft", "Crafting", "Forge", "Workshop" }) then
			return 0
		end
		local root = interface()
		local total = clickButtons(root, { "Craft All", "Craft", "Forge", "Create", "Combine" }, 6, {
			"Close",
			"Back",
			"Cancel",
			"Disassemble",
		})
		closePanel()
		return total
	end

	Economy.upgrade = function(settings)
		settings = normalizeSettings(settings)
		local maxPerPass = clampInt(settings.UpgradeMaxPerPass, 6, 1, 30)
		local stopLevel = clampInt(settings.UpgradeStopLevel, 0, 0, 50)
		if not openPanel({ "Upgrade", "Upgrades", "Enhance", "Gear" }) then
			return 0
		end
		local root = interface()
		if not root then
			return 0
		end
		local total = 0
		local blocked = 0
		local priority = tostring(settings.UpgradePriority or "Lowest Rarity")
		local order = RARITY_ASCENDING
		if priority == "Highest Rarity" then
			order = EQUIP_RARITIES
		end
		local seen = {}
		local visited = {}
		for _, rarity in ipairs(order) do
			if total >= maxPerPass then
				break
			end
			for _, entry in ipairs(matchesIn(root, { rarity }, true)) do
				if total >= maxPerPass then
					break
				end
				if entry and not seen[entry] then
					seen[entry] = true
					local text = rowText(entry, 2)
					local maxed = string.find(text, "max", 1, true) ~= nil
					local level = rowLevel(text)
					local atCap = stopLevel > 0 and level ~= nil and level >= stopLevel
					if maxed or atCap then
						blocked = blocked + 1
					else
						local clicked = clickInRow(entry, { "Upgrade", "Enhance", "Level Up" }, 2, visited)
						if clicked > 0 then
							task.wait(0.15)
							total = total + clicked
						end
					end
				end
			end
		end
		-- The blanket fallback only runs when no row was skipped on purpose.
		if total == 0 and blocked == 0 then
			total = clickButtons(root, { "Upgrade All", "Max", "Upgrade", "Enhance" }, maxPerPass, {
				"Close",
				"Back",
				"Cancel",
				"Sell",
			})
		end
		closePanel()
		return total
	end

	-- Gear score used by the smart equip mode: rarity rank is the base, a
	-- level adds 5 points, an enhancement adds 10 per step and the special
	-- rarities get a flat bonus.
	Economy.gearScore = function(text)
		local lowered = string.lower(tostring(text or ""))
		local score = 0
		for index, rarity in ipairs(RARITY_ASCENDING) do
			if string.find(lowered, string.lower(rarity), 1, true) then
				score = index * 100
			end
		end
		local level = rowLevel(lowered)
		if level then
			score = score + level * 5
		end
		local enhance = lowered:match("%+%s*(%d+)") or lowered:match("enhance%s*%+?%s*(%d+)") or lowered:match("star%s*(%d+)")
		if enhance and tonumber(enhance) then
			score = score + tonumber(enhance) * 10
		end
		if string.find(lowered, "artifact", 1, true) or string.find(lowered, "secret", 1, true) then
			score = score + 250
		end
		return score
	end

	Economy.equip = function(settings)
		settings = normalizeSettings(settings)
		local maxPerPass = clampInt(settings.EquipMaxPerPass, 6, 1, 24)
		local smart = settings.EquipSmartScore == true
		openPanel({ "Inventory", "Gear", "Loadout", "Equipment", "Items" })
		local root = interface()
		if not root then
			return 0
		end
		local total = 0
		local seen = {}
		local visited = {}
		local function tryEntry(entry)
			local clicked = clickInRow(entry, EQUIP_KEYWORDS, 2, visited)
			if clicked > 0 then
				task.wait(0.15)
				total = total + clicked
			end
		end
		if smart then
			-- Rank every candidate row by its score and equip the best first;
			-- rows that are already equipped are skipped.
			local candidates = {}
			local byButton = {}
			for _, entry in ipairs(matchesIn(root, RARITY_ASCENDING, true)) do
				if entry and not seen[entry] then
					seen[entry] = true
					local button = findRowButton(entry, EQUIP_KEYWORDS, 2)
					local key = button or entry
					if not byButton[key] then
						byButton[key] = true
						local text = rowText(button or entry, 2)
						-- "Unequipped" also contains "equipped": only a row in the
						-- equipped state is skipped.
						local equipped = string.find(string.lower(text), "unequipped", 1, true) == nil
							and containsAny(text, { "equipped" })
						if not equipped then
							table.insert(candidates, { entry = entry, score = Economy.gearScore(text), order = #candidates + 1 })
						end
					end
				end
			end
			table.sort(candidates, function(a, b)
				if a.score == b.score then
					return a.order < b.order
				end
				return a.score > b.score
			end)
			for _, candidate in ipairs(candidates) do
				if total >= maxPerPass then
					break
				end
				tryEntry(candidate.entry)
			end
		else
			for _, rarity in ipairs(EQUIP_RARITIES) do
				if total >= maxPerPass then
					break
				end
				for _, entry in ipairs(matchesIn(root, { rarity }, true)) do
					if total >= maxPerPass then
						break
					end
					if entry and not seen[entry] then
						seen[entry] = true
						tryEntry(entry)
					end
				end
			end
		end
		if total == 0 then
			total = clickButtons(root, { "Best Loadout", "Equip Best", "Equip All", "Best" }, math.min(3, maxPerPass), {
				"Close",
				"Back",
				"Cancel",
			})
		end
		closePanel()
		return total
	end

	------------------------------------------------------------------
	-- Runner
	------------------------------------------------------------------

	-- Runs one action pass of a single kind and returns the number of
	-- actions that were performed.
	Economy.runOnce = function(kind)
		kind = string.lower(tostring(kind or ""))
		local ctxState = Ctx.state
		if type(ctxState) == "table" and (ctxState.pausedByStealth == true or ctxState.panic == true) then
			return 0
		end
		local okMission, inMission = pcall(function()
			return Ctx.Safety.inMission()
		end)
		if okMission and inMission then
			-- Panels are never opened in the middle of a mission.
			return 0
		end

		local settings = config()
		local handlers = {
			claim = function()
				local claim = Ctx.Claim
				if not claim then
					return 0
				end
				if type(claim.claimAll) == "function" then
					local okAll, total = pcall(claim.claimAll, settings)
					if okAll then
						return tonumber(total) or 0
					end
				end
				local total = 0
				if type(claim.dailyReward) == "function" then
					total = total + (tonumber(claim.dailyReward()) or 0)
				end
				if settings.ClaimAchievements and type(claim.achievements) == "function" then
					total = total + (tonumber(claim.achievements()) or 0)
				end
				if settings.ClaimQuests and type(claim.quests) == "function" then
					total = total + (tonumber(claim.quests()) or 0)
				end
				return total
			end,
			quests = function()
				return Economy.quests(settings)
			end,
			events = function()
				return Economy.events(settings)
			end,
			promo = function()
				return Economy.promo(settings)
			end,
			chests = function()
				return Economy.chests(settings)
			end,
			salvage = function()
				return Economy.salvage(settings)
			end,
			roll = function()
				return Economy.roll(settings)
			end,
			craft = function()
				return Economy.craft(settings)
			end,
			upgrade = function()
				return Economy.upgrade(settings)
			end,
			equip = function()
				return Economy.equip(settings)
			end,
		}

		local handler = handlers[kind]
		if not handler then
			return 0
		end
		state.lastKind = kind
		local ok, result = pcall(handler)
		if not ok then
			state.lastError = tostring(result)
			Util.warn("economy " .. kind .. " failed:", result)
			return 0
		end
		local count = tonumber(result) or 0
		bump(kind, count)
		return count
	end

	------------------------------------------------------------------
	-- Main update (1 second loop)
	------------------------------------------------------------------

	Economy.update = function()
		local now = Util.now()
		if now - state.lastRun < 0.75 then
			return
		end
		state.lastRun = now

		local settings = normalizeSettings(nil)
		-- Each AutoRoll enable is a new session: switching the toggle off
		-- clears the stop state, the spin counters and the session budget.
		if settings.AutoRoll == true then
			if state.autoRollActive ~= true then
				state.autoRollActive = true
				local stats = ensureRollStats()
				stats.sessions = (tonumber(stats.sessions) or 0) + 1
				stats.lastSessionAt = now
			end
		elseif state.autoRollActive == true then
			state.autoRollActive = false
			Economy.resetRollStop()
		else
			state.rollPanelOpen = false
			state.rollOpener = nil
		end

		local ctxState = Ctx.state
		if type(ctxState) == "table" and (ctxState.pausedByStealth == true or ctxState.panic == true) then
			return
		end
		local okMission, inMission = pcall(function()
			return Ctx.Safety.inMission()
		end)
		if okMission and inMission then
			if state.rollPanelOpen then
				state.rollPanelOpen = false
				state.rollOpener = nil
			end
			return
		end

		for _, kind in ipairs(Economy.presets) do
			local key = ENABLE_KEYS[kind]
			if key and settings[key] == true then
				local interval = INTERVALS[kind] or 8
				local dueAt = state.nextAt[kind] or 0
				if now >= dueAt then
					state.nextAt[kind] = now + interval
					Economy.runOnce(kind)
				end
			end
		end
	end

	return Economy
end
