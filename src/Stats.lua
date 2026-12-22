--[[
	AOTR Suite :: Stats
	Reads the player currencies and keeps the session counters.

	Pumpkins are a first class currency here: they show up in the player
	stats block and in the drop list of the Discord webhook.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Stats = {}

	local Players = game:GetService("Players")

	-- Currencies the game exposes, with the attribute / leaderstat names
	-- that are used for them.
	Stats.CURRENCIES = {
		{ key = "Gold", label = "Gold", names = { "Gold", "Coins", "Currency" } },
		{ key = "Gems", label = "Gems", names = { "Gems", "Gem", "Diamonds" } },
		{ key = "Canes", label = "Canes", names = { "Canes", "Cane", "Stick" } },
		{ key = "Pumpkins", label = "Pumpkins", names = { "Pumpkins", "Pumpkin" } },
		{ key = "XP", label = "XP", names = { "XP", "Experience", "Exp" } },
		{ key = "Level", label = "Level", names = { "Level", "Rank", "Lv" } },
	}

	------------------------------------------------------------------
	-- Value lookup
	------------------------------------------------------------------

	-- Roblox exposes typeof, the fallback keeps the module usable in a
	-- plain Lua environment.
	local function isInstance(value)
		if typeof then
			return typeof(value) == "Instance"
		end
		return type(value) == "Instance"
	end

	local function readFromStat(value)
		if type(value) == "number" then
			return value
		end
		if type(value) == "string" then
			local number = value:match("(%d+)")
			return tonumber(number)
		end
		if isInstance(value) then
			if value:IsA("NumberValue") or value:IsA("IntValue") or value:IsA("FloatValue") then
				return value.Value
			end
			if value:IsA("StringValue") then
				return tonumber((value.Value or ""):match("(%d+)"))
			end
		end
		return nil
	end

	-- Looks a currency up in leaderstats, in player attributes and in the
	-- replicated data folders the game keeps on the player.
	Stats.readCurrency = function(key)
		local player = Util.LocalPlayer or Players.LocalPlayer
		if not player then
			return nil
		end
		local definition = nil
		for _, entry in ipairs(Stats.CURRENCIES) do
			if entry.key == key then
				definition = entry
				break
			end
		end
		if not definition then
			return nil
		end

		local found = nil
		pcall(function()
			local leaderstats = player:FindFirstChild("leaderstats")
			if leaderstats then
				for _, name in ipairs(definition.names) do
					local value = readFromStat(leaderstats:FindFirstChild(name))
					if value ~= nil then
						found = value
						break
					end
				end
			end
		end)
		if found ~= nil then
			return found
		end

		local okAttr, attributes = pcall(function()
			return player:GetAttributes()
		end)
		if okAttr and type(attributes) == "table" then
			for _, name in ipairs(definition.names) do
				local value = readFromStat(attributes[name])
				if value ~= nil then
					return value
				end
			end
		end

		-- Some currencies only exist inside a replicated folder.
		for _, folderName in ipairs({ "Stats", "Currencies", "PlayerData", "Data" }) do
			local folder = player:FindFirstChild(folderName)
			if folder then
				for _, name in ipairs(definition.names) do
					local value = readFromStat(folder:FindFirstChild(name))
					if value ~= nil then
						return value
					end
				end
			end
		end

		return nil
	end

	------------------------------------------------------------------
	-- Session counters
	------------------------------------------------------------------

	Stats.SESSION_FIELDS = {
		"missions",
		"raids",
		"waves",
		"titansKilled",
		"bladesReloaded",
		"boostsBought",
		"achievementsClaimed",
		"questsClaimed",
		"attacks",
		"skillsUsed",
		"rolls",
		"itemsSalvaged",
		"taskRuns",
		"macroRuns",
		"dropsCollected",
		"stuckRecoveries",
		"panics",
		"skillPointsSpent",
		"webhookAlerts",
	}

	local function freshSession()
		local session = { startedAt = Util.now() }
		for _, field in ipairs(Stats.SESSION_FIELDS) do
			session[field] = 0
		end
		return session
	end

	Stats.session = freshSession()

	-- Increments one session counter. Unknown names are ignored.
	Stats.record = function(name, amount)
		if type(name) ~= "string" or name == "" then
			return 0
		end
		amount = tonumber(amount) or 1
		local current = Stats.session[name]
		if type(current) ~= "number" then
			current = 0
		end
		Stats.session[name] = current + amount
		return Stats.session[name]
	end

	Stats.reset = function()
		local started = Util.now()
		for _, field in ipairs(Stats.SESSION_FIELDS) do
			Stats.session[field] = 0
		end
		Stats.session.startedAt = started
	end

	------------------------------------------------------------------
	-- Snapshot
	------------------------------------------------------------------

	Stats.snapshot = function()
		local snapshot = {}
		for _, entry in ipairs(Stats.CURRENCIES) do
			local ok, value = pcall(Stats.readCurrency, entry.key)
			snapshot[entry.key] = ok and value or nil
		end
		local player = Util.LocalPlayer or (Players and Players.LocalPlayer) or nil
		snapshot.username = (player and player.Name) or "Unknown"
		snapshot.displayName = (player and player.DisplayName) or "Unknown"
		snapshot.session = Util.deepCopy(Stats.session)
		snapshot.sessionSeconds = Util.now() - Stats.session.startedAt
		return snapshot
	end

	return Stats
end
