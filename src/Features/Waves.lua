--[[
	AOTR Suite :: Features / Waves
	Wave mode helpers.

	Supports
		TargetBoss             - prioritise the boss titan of the wave
		WavesUpgrades          - upgrade the gear every wave
		AutoBuyUpgradesWaves   - buy the upgrades from the wave shop
		AutoWaveDie / WaveToDieAt - end the run on a given wave
		WavesAutoSkip          - vote to skip the wave
		WavesRollBlessing      - reroll the blessing
		WavesGetCrates         - open the wave crates

	All of it is written so it keeps working during a kaitun, where the
	mission restarts constantly: the wave state is rebuilt every frame from
	the interface instead of being cached across sessions.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Waves = {}

	local state = {
		currentWave = 0,
		lastWave = 0,
		died = false,
		lastAction = 0,
		bossPriorityOwned = false,
		previousPriority = nil,
		blessingRolls = 0,
	}

	------------------------------------------------------------------
	-- Wave detection
	------------------------------------------------------------------

	-- Reads the wave counter from the interface. The HUD can hold several
	-- labels with the word "wave" (headers, shop buttons), so the scan
	-- looks for the first wave text that also carries a number.
	Waves.currentWave = function()
		local hud = Ctx.GameUI.hud()
		if not hud then
			return state.currentWave
		end
		local wave = nil
		local scanned = 0
		local function scan(node)
			if wave ~= nil or scanned >= 400 then
				return
			end
			scanned = scanned + 1
			if node:IsA("TextLabel") or node:IsA("TextButton") then
				local text = node.Text or ""
				if string.find(string.lower(text), "wave", 1, true) then
					local digits = string.match(text, "(%d+)")
					if digits then
						wave = tonumber(digits)
					end
				end
			end
			if wave == nil then
				for _, child in ipairs(node:GetChildren()) do
					scan(child)
					if wave ~= nil or scanned >= 400 then
						return
					end
				end
			end
		end
		scan(hud)
		if wave == nil then
			-- No wave label carries a number yet: keep the wave we have.
			return state.currentWave
		end
		state.currentWave = wave
		return state.currentWave
	end

	------------------------------------------------------------------
	-- Buttons
	------------------------------------------------------------------

	local function clickAny(keywords)
		local root = Ctx.GameUI.interface()
		local matches = Ctx.GameUI.findClickables(root, keywords, true)
		for _, button in ipairs(matches) do
			if button.Active then
				Util.click(button)
				return true
			end
		end
		return false
	end

	------------------------------------------------------------------
	-- Actions
	------------------------------------------------------------------

	-- Votes to skip the current wave.
	Waves.skip = function()
		return clickAny({ "Skip", "Vote Skip", "Proceed" })
	end

	-- Rerolls the current blessing.
	Waves.rollBlessing = function()
		return clickAny({ "Reroll", "Roll", "Blessing" })
	end

	-- Upgrades the gear between waves.
	Waves.upgrade = function()
		return clickAny({ "Upgrade", "Upgrade Gear", "Improve" })
	end

	-- Opens the wave crates.
	Waves.getCrates = function()
		return clickAny({ "Crate", "Open Chest", "Open Crate" })
	end

	-- Buys the upgrades that are listed in the config.
	Waves.buyUpgrades = function()
		local settings = Ctx.Config.Get()
		local list = settings.WavesUpgradesToBuy
		if type(list) == "string" then
			list = { list }
		end
		if type(list) ~= "table" or #list == 0 then
			return false
		end
		local bought = false
		for _, upgrade in ipairs(list) do
			if type(upgrade) == "string" and upgrade ~= "" then
				if clickAny({ upgrade }) then
					bought = true
					task.wait(0.15)
				end
			end
		end
		return bought
	end

	------------------------------------------------------------------
	-- Dying on a wave
	------------------------------------------------------------------

	-- Ends the run on the configured wave. The character walks into a
	-- titan so the server applies the death.
	Waves.die = function()
		local player = Util.LocalPlayer
		local character = player and player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not root then
			return false
		end
		if clickAny({ "Die", "Give Up", "Surrender" }) then
			state.died = true
			return true
		end
		local titans = Ctx.Targets.getTitans()
		if #titans > 0 and titans[1].nape then
			root.CFrame = CFrame.new(titans[1].nape.Position)
			state.died = true
			return true
		end
		return false
	end

	------------------------------------------------------------------
	-- Boss targeting
	------------------------------------------------------------------

	-- When TargetBoss is on, the farm prefers the boss of the wave. The
	-- priority the suite replaced is restored once TargetBoss is turned
	-- off again (unless the user picked another priority in between).
	Waves.applyTargetBoss = function()
		local settings = Ctx.Config.Get()
		if settings.TargetBoss ~= true then
			if state.bossPriorityOwned == true then
				if settings.TargetPriority == "Bosses First" then
					settings.TargetPriority = state.previousPriority or "Closest"
				end
				state.bossPriorityOwned = false
				state.previousPriority = nil
			end
			return false
		end
		if settings.TargetPriority ~= "Bosses First" then
			if state.bossPriorityOwned ~= true then
				state.bossPriorityOwned = true
				state.previousPriority = settings.TargetPriority or "Closest"
			end
			settings.TargetPriority = "Bosses First"
		end
		return true
	end

	------------------------------------------------------------------
	-- Main update
	------------------------------------------------------------------

	Waves.update = function()
		local settings = Ctx.Config.Get()
		-- Keep the target priority in sync even outside a mission, so
		-- turning TargetBoss off in the lobby restores it as well.
		Waves.applyTargetBoss()

		if not Ctx.Safety.inMission() then
			-- A new session starts, the wave counter restarts as well.
			if state.currentWave ~= 0 or state.lastWave ~= 0 or state.blessingRolls ~= 0 then
				state.currentWave = 0
				state.lastWave = 0
				state.died = false
				state.blessingRolls = 0
			end
			return
		end

		Waves.currentWave()

		-- Announce each new wave once, including the first wave of a session.
		if state.currentWave ~= state.lastWave then
			local previous = state.lastWave
			local rising = state.currentWave > previous
			state.lastWave = state.currentWave
			if rising and settings.WavesAnnounceWave == true then
				pcall(function()
					if Ctx.Diagnostics and type(Ctx.Diagnostics.toast) == "function" then
						Ctx.Diagnostics.toast("TekkFarm Wave", "Wave " .. tostring(state.currentWave) .. " started", 3)
					end
				end)
				pcall(function()
					if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" then
						Ctx.Webhook.alert("Wave", "Wave " .. tostring(state.currentWave) .. " started", { "Previous wave: " .. tostring(previous) })
					end
				end)
			end
		end

		local now = Util.now()
		local interval = Util.clamp(tonumber(settings.WavesActionInterval) or 0.6, 0.3, 5)
		if now - state.lastAction < interval then
			return
		end
		state.lastAction = now

		if settings.WavesAutoSkip == true then
			Waves.skip()
		end
		if settings.WavesRollBlessing == true then
			local maxRolls = math.floor(Util.clamp(tonumber(settings.WavesBlessingMaxRolls) or 0, 0, 50))
			if maxRolls <= 0 or (state.blessingRolls or 0) < maxRolls then
				if Waves.rollBlessing() then
					state.blessingRolls = (state.blessingRolls or 0) + 1
				end
			end
		else
			state.blessingRolls = 0
		end
		if settings.WavesAutoUpgrade == true then
			Waves.upgrade()
		end
		if settings.WavesBuyUpgrades == true then
			Waves.buyUpgrades()
		end
		if settings.WavesGetCrates == true then
			Waves.getCrates()
		end

		-- Auto die at a given wave.
		local dieAt = settings.WaveToDieAt or 0
		if settings.AutoWaveDie == true and dieAt > 0 and state.currentWave >= dieAt and not state.died then
			Waves.die()
		end
	end

	Waves.state = state

	return Waves
end
