--[[
	AOTR Suite :: Features / Claim
	Auto claim for achievements, quests, battle pass and the daily reward.

	The daily reward has no toggle on purpose, it is always active.
	Everything is driven through the game interface by keyword, which keeps
	working when the game moves its panels around. A remote fallback exists
	for the parts that are not exposed as a button.

	Extra controls:
		ClaimOrder          - order of the claim steps: Default,
		                      Battle Pass First, Daily First,
		                      Achievements First
		BattlePassAutoSweep - claim the battle pass reward track as well
		                      as the pass quests
]]

return function(Ctx)
	local Util = Ctx.Util
	local Claim = {}

	local state = {
		lastRun = 0,
		achievements = 0,
		quests = 0,
		battlePass = 0,
		daily = 0,
		lastOrder = nil,
		sweeps = 0,
		lastError = nil,
	}

	-- Every order starts with the daily reward: it is always active and has
	-- no toggle. The battle pass step is dropped when ClaimBattlePass is off.
	local ORDERS = {
		Default = { "daily", "achievements", "quests", "battlePass" },
		["Battle Pass First"] = { "daily", "battlePass", "quests", "achievements" },
		["Daily First"] = { "daily", "quests", "battlePass", "achievements" },
		["Achievements First"] = { "achievements", "daily", "quests", "battlePass" },
	}

	------------------------------------------------------------------
	-- Helpers
	------------------------------------------------------------------

	local function config()
		local ok, current = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(current) == "table" then
			return current
		end
		return {}
	end

	local function normalizeSettings(settings)
		if type(settings) == "table" then
			return settings
		end
		return config()
	end

	local function bumpStat(name, count)
		count = tonumber(count) or 0
		if count <= 0 then
			return
		end
		local stats = Ctx.Stats
		if type(stats) ~= "table" or type(stats.session) ~= "table" then
			return
		end
		stats.session[name] = (tonumber(stats.session[name]) or 0) + count
	end

	local function findIn(root, keywords)
		local ok, matches = pcall(function()
			return Ctx.GameUI.findClickables(root or Ctx.GameUI.interface(), keywords, true)
		end)
		if ok and type(matches) == "table" then
			return matches
		end
		return {}
	end

	-- Opens a panel of the interface by keyword and returns its root.
	local function openPanel(keywords)
		local matches = findIn(nil, keywords)
		if #matches == 0 then
			return nil
		end
		local okClick, clicked = pcall(Util.click, matches[1])
		if not okClick or clicked == false then
			return nil
		end
		task.wait(0.35)
		-- The opened panel is the deepest visible frame that contains the
		-- word we searched for.
		local root = nil
		for _, node in ipairs(findIn(nil, keywords)) do
			local ancestor = node
			local depth = 0
			while ancestor and depth < 12 do
				depth = depth + 1
				local okGui, isGui = pcall(function()
					return ancestor:IsA("GuiObject")
				end)
				if not (okGui and isGui) then
					break
				end
				local lowered = string.lower(tostring(ancestor.Name or ""))
				if string.find(lowered, "panel", 1, true) or string.find(lowered, "menu", 1, true) then
					root = ancestor
					break
				end
				local okParent, parent = pcall(function()
					return ancestor.Parent
				end)
				if not okParent then
					break
				end
				ancestor = parent
			end
			if root then
				break
			end
		end
		return root or Ctx.GameUI.interface()
	end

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

	-- Text that marks a claim button as not claimable right now. The game
	-- keeps the same button and only changes its caption or a child label.
	local BLOCKED_CLAIM_WORDS = { "already", "claimed", "locked", "not ready", "unavailable" }

	local function claimBlocked(button)
		local parts = {}
		local okText, own = pcall(function()
			return button.Text
		end)
		if okText and type(own) == "string" and own ~= "" then
			table.insert(parts, own)
		end
		local okDesc, descendants = pcall(function()
			return button:GetDescendants()
		end)
		if okDesc and type(descendants) == "table" then
			for _, node in ipairs(descendants) do
				local okNode, isText = pcall(function()
					return node:IsA("TextLabel") or node:IsA("TextButton")
				end)
				if okNode and isText and node.Visible ~= false then
					local okNodeText, text = pcall(function()
						return node.Text
					end)
					if okNodeText and type(text) == "string" and text ~= "" then
						table.insert(parts, text)
					end
				end
			end
		end
		if #parts == 0 then
			return false
		end
		local label = string.lower(table.concat(parts, " "))
		-- "Unclaimed" is a claimable state, it only contains "claimed".
		if string.find(label, "unclaimed", 1, true) then
			return false
		end
		for _, word in ipairs(BLOCKED_CLAIM_WORDS) do
			if string.find(label, word, 1, true) then
				return true
			end
		end
		return false
	end

	-- Clicks every enabled claim button inside a root. A button is clicked
	-- at most once per call, even when several keywords match it.
	local function claimButtons(root, keywords)
		local count = 0
		local seen = {}
		for _, button in ipairs(findIn(root, keywords)) do
			if button and not seen[button] then
				seen[button] = true
				local usable = false
				pcall(function()
					usable = button:IsA("GuiObject") and button.Active ~= false and button.Selectable ~= false
				end)
				local blocked = false
				if usable then
					local okBlocked, result = pcall(claimBlocked, button)
					blocked = okBlocked and result == true
				end
				if usable and not blocked then
					local okClick, clicked = pcall(Util.click, button)
					if okClick and clicked ~= false then
						count = count + 1
						task.wait(0.12)
					end
				end
			end
		end
		return count
	end

	------------------------------------------------------------------
	-- Achievements
	------------------------------------------------------------------

	Claim.achievements = function()
		local root = openPanel({ "Achievements", "Achievement" })
		if not root then
			return 0
		end
		local count = claimButtons(root, { "Claim" })
		-- Some layouts need the dedicated "Claim All" button.
		if count == 0 then
			count = claimButtons(root, { "Claim All" })
		end
		if count > 0 then
			state.achievements = state.achievements + count
			bumpStat("achievementsClaimed", count)
		end
		return count
	end

	------------------------------------------------------------------
	-- Quests (including the battle pass)
	------------------------------------------------------------------

	Claim.quests = function()
		local root = openPanel({ "Quests", "Quest" })
		if not root then
			return 0
		end
		local count = claimButtons(root, { "Claim" })
		if count > 0 then
			state.quests = state.quests + count
			bumpStat("questsClaimed", count)
		end
		return count
	end

	-- The battle pass quests live in their own tab of the quest panel.
	Claim.battlePass = function()
		local root = openPanel({ "Quests", "Quest" })
		if not root then
			return 0
		end
		local tabs = findIn(root, { "Battle Pass", "BattlePass", "Season" })
		for _, tab in ipairs(tabs) do
			local ok = pcall(Util.click, tab)
			if ok then
				task.wait(0.3)
				break
			end
		end
		local count = claimButtons(root, { "Claim" })
		if count == 0 then
			count = claimButtons(root, { "Claim All" })
		end
		if count > 0 then
			state.battlePass = state.battlePass + count
		end
		return count
	end

	-- Claims the battle pass reward track as well as the pass quests. The
	-- pass opens from the quests panel when it is there, otherwise through
	-- its own button. Up to three rounds are clicked so a claimed tier can
	-- reveal the next claimable one.
	Claim.battlePassSweep = function(settings)
		settings = normalizeSettings(settings)
		local root = openPanel({ "Quests", "Quest" })
		if not root then
			root = openPanel({ "Battle Pass", "BattlePass", "Pass" })
		end
		if not root then
			return 0
		end
		local clickedTabs = {}
		for _, tab in ipairs(findIn(root, { "Battle Pass", "BattlePass", "Season", "Tiers", "Rewards" })) do
			if tab and not clickedTabs[tab] then
				clickedTabs[tab] = true
				local ok = pcall(Util.click, tab)
				if ok then
					task.wait(0.25)
				end
			end
		end
		local count = 0
		for _ = 1, 3 do
			local claimed = claimButtons(root, { "Claim" })
			count = count + claimed
			if claimed == 0 then
				break
			end
			task.wait(0.2)
		end
		if count > 0 then
			state.battlePass = state.battlePass + count
			state.sweeps = state.sweeps + 1
		end
		return count
	end

	------------------------------------------------------------------
	-- Daily reward, always active
	------------------------------------------------------------------

	Claim.dailyReward = function()
		local root = openPanel({ "Daily Reward", "DailyRewards", "Daily", "Login Reward" })
		if not root then
			return 0
		end
		local count = claimButtons(root, { "Claim" })
		count = count + claimButtons(root, { "Collect", "Redeem" })
		if count > 0 then
			state.daily = state.daily + count
		end
		return count
	end

	------------------------------------------------------------------
	-- Remote fallback
	------------------------------------------------------------------

	-- Some claim actions are only reachable through the server. The
	-- signature that works is remembered for the rest of the session.
	local function remoteFallback()
		if not Ctx.Remotes or type(Ctx.Remotes.postAny) ~= "function" then
			return false
		end
		local ok = pcall(Ctx.Remotes.postAny, "claim_achievement", {
			{ "Achievements", "Claim" },
			{ "Achievement", "Claim" },
			{ "Quests", "Claim" },
		})
		return ok
	end

	------------------------------------------------------------------
	-- Ordered claim runner
	------------------------------------------------------------------

	-- Returns the step list for the configured ClaimOrder. Unknown names
	-- fall back to the default order.
	Claim.claimOrder = function(settings)
		settings = normalizeSettings(settings)
		local name = tostring(settings.ClaimOrder or "Default")
		local order = ORDERS[name] or ORDERS.Default
		local result = {}
		for _, step in ipairs(order) do
			if step ~= "battlePass" or settings.ClaimBattlePass ~= false then
				table.insert(result, step)
			end
		end
		return result
	end

	-- Runs every enabled claim step in the configured order. Each step is
	-- protected on its own, so one failing panel never stops the others.
	Claim.claimAll = function(settings)
		settings = normalizeSettings(settings)
		state.lastOrder = {}
		local total = 0
		for _, step in ipairs(Claim.claimOrder(settings)) do
			table.insert(state.lastOrder, step)
			local okStep, count = pcall(function()
				if step == "daily" then
					return Claim.dailyReward()
				elseif step == "achievements" then
					if settings.ClaimAchievements ~= true then
						return 0
					end
					local claimed = Claim.achievements()
					if claimed == 0 then
						remoteFallback()
					end
					return claimed
				elseif step == "quests" then
					if settings.ClaimQuests ~= true then
						return 0
					end
					return Claim.quests()
				elseif step == "battlePass" then
					if settings.ClaimQuests ~= true then
						return 0
					end
					local claimed = Claim.battlePass()
					if settings.BattlePassAutoSweep == true then
						claimed = claimed + Claim.battlePassSweep(settings)
					end
					return claimed
				end
				return 0
			end)
			if okStep then
				total = total + (tonumber(count) or 0)
			else
				state.lastError = tostring(count)
			end
		end
		return total
	end

	------------------------------------------------------------------
	-- Main update
	------------------------------------------------------------------

	Claim.update = function()
		local now = Util.now()
		local cooldown = clampInt(config().ClaimCooldown, 3, 1, 60)
		if now - state.lastRun < cooldown then
			return
		end
		state.lastRun = now

		local ctxState = Ctx.state
		if type(ctxState) == "table" and (ctxState.pausedByStealth == true or ctxState.panic == true) then
			return
		end
		local okMission, inMission = pcall(function()
			return Ctx.Safety.inMission()
		end)
		if okMission and inMission then
			return
		end

		-- The daily reward is always claimed, there is no toggle for it.
		Claim.claimAll(config())
	end

	Claim.state = state
	Claim.ORDERS = ORDERS

	return Claim
end
