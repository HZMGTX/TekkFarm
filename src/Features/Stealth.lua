--[[
	AOTR Suite :: Features / Stealth
	Humanization, camera smoothing, proximity detection and alert triggers.

	Everything here is opt-in through the Config keys:
		Humanizer / HumanizeJitter / HumanizeMaxSpeed / ReactionDelay /
		ReactionDelayMin / OrbitVariance
		HumanizeBurstChance / HumanizeBurstDuration
		HumanizeBreakEvery / HumanizeBreakLength
		CameraSmooth
		ProximityDetect / ProximityRadius / ProximityAction / StaffKeywords /
		ProximityWhitelist / ProximityStaffOnly / ProximityScanInterval /
		ProximityAlertCooldown / ProximityHopCooldown / ProximityChatMemory
		WebhookAlerts / RareDropKeywords

	Cycle 3 additions: humanizer pause bursts and session rest schedule,
	granular reaction range, chat based staff evidence, staff only scanning,
	configurable scan and alert pacing, server hop cooldown, disconnect
	detection, session heat score and counters.

	Cycle 4 additions: configurable heat decay and heat hop trigger
	(StealthHeatDecay, StealthHeatHopAt), alert toast switch
	(StealthAlertToast), and the Alert action releases a stale pause.

	The module is passive unless a feature is enabled. It never fires game
	remotes. When the detector pauses the farm it remembers the previous
	value of AutoFarm and restores it as soon as the area is clear again.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local Stealth = {}

	local Players = game:GetService("Players")

	local state = {
		nearby = {},
		count = 0,
		paused = false,
		pausedAt = 0,
		lastAlertAt = 0,
		lastProximityScan = -math.huge,
		lastLevelCheck = -math.huge,
		lastRewardsCheck = -math.huge,
		cameraSmoothed = false,
		cameraSpeedCapActive = false,
		rewardsWasVisible = false,
		rareAlerted = false,
		lastRareDrops = {},
		lastRareDropAt = 0,
		level = nil,
		savedAutoFarm = nil,
		savedAutoFarmChanged = false,
		lastNotifyAt = -math.huge,
		lastHopRequestAt = -math.huge,
		humanizer = { enabled = false, jitter = 0, maxSpeed = 0, reactionDelay = 0, variance = 1 },
		bursting = false,
		burstUntil = 0,
		bursts = 0,
		resting = false,
		restUntil = 0,
		breaks = 0,
		sessionStartedAt = nil,
		lastBurstRoll = -math.huge,
		heat = 0,
		heatUpdatedAt = nil,
		scans = 0,
		nearbySeen = 0,
		staffSeen = 0,
		pauses = 0,
		alerts = 0,
		hopRequests = 0,
		disconnectAlerts = 0,
		chatFlags = {},
		chatConnections = {},
		localWasPresent = nil,
		lastPlayerName = nil,
	}

	Stealth.state = state

	local smoothedCamera = nil

	------------------------------------------------------------------
	-- Small helpers
	------------------------------------------------------------------

	local function now()
		if Core and type(Core.now) == "function" then
			return Core.now()
		end
		return os.clock()
	end

	local function settings()
		local ok, result = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(result) == "table" then
			return result
		end
		return {}
	end

	local function containsKeyword(text, keywords)
		if type(text) ~= "string" or text == "" then
			return false
		end
		if type(keywords) ~= "table" then
			return false
		end
		local lowered = string.lower(text)
		for _, keyword in ipairs(keywords) do
			local needle = string.lower(tostring(keyword or ""))
			if needle ~= "" and string.find(lowered, needle, 1, true) then
				return true
			end
		end
		return false
	end

	local function trimmedLower(value)
		local text = tostring(value or ""):match("^%s*(.-)%s*$") or ""
		return string.lower(text)
	end

	-- True when the player is on the proximity whitelist. Both Name and
	-- DisplayName are compared, case-insensitive and trimmed. A whitelisted
	-- player never counts as a nearby threat, not even with a staff name.
	Stealth.isWhitelisted = function(player, whitelist)
		if not player or type(whitelist) ~= "table" or #whitelist == 0 then
			return false
		end
		local keys = {}
		for _, entry in ipairs(whitelist) do
			if type(entry) == "string" then
				local key = trimmedLower(entry)
				if key ~= "" then
					keys[key] = true
				end
			end
		end
		if next(keys) == nil then
			return false
		end
		local names = {}
		pcall(function()
			names[1] = player.Name
			names[2] = player.DisplayName
		end)
		for _, name in ipairs(names) do
			if type(name) == "string" and name ~= "" and keys[trimmedLower(name)] == true then
				return true
			end
		end
		return false
	end

	------------------------------------------------------------------
	-- Humanizer
	------------------------------------------------------------------
	-- Base values come in seconds or speeds; when the humanizer is off
	-- every helper is the identity so callers do not need a branch.

	Stealth.jitter = function(base)
		base = tonumber(base) or 0
		local current = settings()
		if current.Humanizer ~= true then
			return base
		end
		local percent = Util.clamp(tonumber(current.HumanizeJitter) or 0, 0, 80)
		if percent <= 0 then
			return base
		end
		local factor = 1 + (math.random() * 2 - 1) * (percent / 100)
		return math.max(0, base * factor)
	end

	Stealth.reactionDelay = function()
		local current = settings()
		if current.Humanizer ~= true then
			return 0
		end
		local limit = Util.clamp(tonumber(current.ReactionDelay) or 0, 0, 1)
		if limit <= 0 then
			return 0
		end
		local minimum = Util.clamp(tonumber(current.ReactionDelayMin) or 0, 0, limit)
		if minimum >= limit then
			return limit
		end
		return minimum + math.random() * (limit - minimum)
	end

	Stealth.variance = function()
		local current = settings()
		if current.Humanizer ~= true then
			return 1
		end
		local amount = Util.clamp(tonumber(current.OrbitVariance) or 0, 0, 1)
		if amount <= 0 then
			return 1
		end
		local value = 1 + (math.random() * 2 - 1) * amount
		return math.max(0.1, value)
	end

	local function burstRemaining(time)
		if state.bursting ~= true then
			return 0
		end
		return math.max(0, (state.burstUntil or 0) - (time or now()))
	end

	-- Full delay for one humanized action: base delay, the reaction range
	-- and any remaining pause burst. Returns base unchanged when the
	-- humanizer is off.
	Stealth.actionDelay = function(base)
		base = tonumber(base) or 0
		local current = settings()
		if current.Humanizer ~= true then
			return base
		end
		return base + Stealth.reactionDelay() + burstRemaining(now())
	end

	Stealth.isBursting = function()
		return state.bursting == true
	end

	Stealth.isResting = function()
		return state.resting == true
	end

	Stealth.pendingBurst = function()
		return burstRemaining(now())
	end

	-- Publishes the humanizer values for other modules (CombatPro, RaidSolver).
	local function cameraSpeedCap(current)
		if current.Humanizer ~= true then
			return 0
		end
		return Util.clamp(tonumber(current.HumanizeMaxSpeed) or 0, 0, 5000)
	end

	local function publishHumanizer(current)
		local info = state.humanizer
		info.enabled = current.Humanizer == true
		info.jitter = Util.clamp(tonumber(current.HumanizeJitter) or 0, 0, 80)
		info.maxSpeed = cameraSpeedCap(current)
		info.reactionDelay = Util.clamp(tonumber(current.ReactionDelay) or 0, 0, 1)
		info.reactionMin = Util.clamp(tonumber(current.ReactionDelayMin) or 0, 0, 1)
		info.variance = Util.clamp(tonumber(current.OrbitVariance) or 0, 0, 1)
		info.burstChance = Util.clamp(tonumber(current.HumanizeBurstChance) or 0, 0, 100)
		info.burstDuration = Util.clamp(tonumber(current.HumanizeBurstDuration) or 1.5, 0.5, 10)
		info.breakEvery = Util.clamp(tonumber(current.HumanizeBreakEvery) or 0, 0, 120)
		info.breakLength = Util.clamp(tonumber(current.HumanizeBreakLength) or 15, 5, 120)
		info.bursting = state.bursting == true
		info.resting = state.resting == true
		info.heat = state.heat
		Ctx.state.humanizer = info
	end

	------------------------------------------------------------------
	-- Humanizer pacing: pause bursts and play/rest schedule
	------------------------------------------------------------------

	local function humanizerPacing(current, time, dt)
		if current.Humanizer ~= true then
			state.bursting = false
			state.burstUntil = 0
			state.resting = false
			state.restUntil = 0
			state.sessionStartedAt = nil
			state.lastBurstRoll = time
			return
		end
		local duration = Util.clamp(tonumber(current.HumanizeBurstDuration) or 1.5, 0.5, 10)
		local chance = Util.clamp(tonumber(current.HumanizeBurstChance) or 0, 0, 100)
		if state.bursting and time >= (state.burstUntil or 0) then
			state.bursting = false
			state.burstUntil = 0
		end
		if not state.bursting and chance > 0 and time - (state.lastBurstRoll or -math.huge) >= 1 then
			state.lastBurstRoll = time
			if math.random() * 100 < chance then
				state.bursting = true
				state.bursts = (state.bursts or 0) + 1
				-- Random length between half and full duration.
				state.burstUntil = time + duration * (0.5 + math.random() * 0.5)
			end
		end
		local breakEvery = Util.clamp(tonumber(current.HumanizeBreakEvery) or 0, 0, 120) * 60
		local breakLength = Util.clamp(tonumber(current.HumanizeBreakLength) or 15, 5, 120)
		if breakEvery > 0 then
			if state.sessionStartedAt == nil then
				state.sessionStartedAt = time
			end
			if state.resting and time >= (state.restUntil or 0) then
				state.resting = false
				state.restUntil = 0
				state.sessionStartedAt = time
			elseif not state.resting and time - state.sessionStartedAt >= breakEvery then
				state.resting = true
				state.restUntil = time + breakLength
				state.sessionStartedAt = time
				state.breaks = (state.breaks or 0) + 1
			end
		else
			state.resting = false
			state.restUntil = 0
			state.sessionStartedAt = nil
		end
	end

	Stealth.resetSession = function()
		state.bursting = false
		state.burstUntil = 0
		state.resting = false
		state.restUntil = 0
		state.sessionStartedAt = nil
		state.bursts = 0
		state.breaks = 0
		state.lastBurstRoll = -math.huge
		return true
	end

	------------------------------------------------------------------
	-- Camera smoothing
	------------------------------------------------------------------
	-- A gentle low pass filter on the camera CFrame. It does nothing when
	-- there is no camera (test mock) and both CameraSmooth and the humanizer
	-- speed cap are off. HumanizeMaxSpeed (studs per second, 0 = off) limits
	-- how far the camera may move in one frame so fast snaps look natural.

	local function clampCameraStep(previous, target, maxDistance)
		if previous == nil or target == nil then
			return target
		end
		local ok, clamped = pcall(function()
			local fromPos = previous.Position
			local toPos = target.Position
			if fromPos == nil or toPos == nil then
				return target
			end
			local dx = (toPos.X or 0) - (fromPos.X or 0)
			local dy = (toPos.Y or 0) - (fromPos.Y or 0)
			local dz = (toPos.Z or 0) - (fromPos.Z or 0)
			local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
			if distance <= maxDistance or distance < 1e-6 then
				return target
			end
			local factor = maxDistance / distance
			return CFrame.new(
				(fromPos.X or 0) + dx * factor,
				(fromPos.Y or 0) + dy * factor,
				(fromPos.Z or 0) + dz * factor
			)
		end)
		if ok and clamped ~= nil then
			return clamped
		end
		return target
	end

	local function updateCamera(dt, current)
		local smoothing = current.CameraSmooth == true
		local cap = cameraSpeedCap(current)
		if not smoothing and cap <= 0 then
			smoothedCamera = nil
			state.cameraSpeedCapActive = false
			if state.cameraSmoothed then
				state.cameraSmoothed = false
			end
			return
		end
		dt = tonumber(dt) or 0.016
		if dt < 0 then
			dt = 0
		end
		local ok, camera = pcall(function()
			return workspace.CurrentCamera
		end)
		if not ok or not camera then
			smoothedCamera = nil
			state.cameraSmoothed = false
			state.cameraSpeedCapActive = false
			return
		end
		local frameOk, frame = pcall(function()
			return camera.CFrame
		end)
		if not frameOk or frame == nil then
			return
		end
		if smoothedCamera == nil then
			smoothedCamera = frame
		else
			local previous = smoothedCamera
			local alpha = smoothing and Util.clamp(dt * 8, 0, 1) or 1
			local lerpOk, lerped = pcall(function()
				return previous:Lerp(frame, alpha)
			end)
			if not lerpOk or lerped == nil then
				lerped = frame
			end
			if cap > 0 then
				local clamped = clampCameraStep(previous, lerped, cap * dt)
				state.cameraSpeedCapActive = clamped ~= lerped
				smoothedCamera = clamped
			else
				state.cameraSpeedCapActive = false
				smoothedCamera = lerped
			end
		end
		local applied = pcall(function()
			camera.CFrame = smoothedCamera
		end)
		state.cameraSmoothed = applied
	end

	------------------------------------------------------------------
	-- Proximity detection
	------------------------------------------------------------------

	Stealth.isStaff = function(player, keywords)
		if not player then
			return false
		end
		if type(keywords) ~= "table" then
			keywords = settings().StaffKeywords
		end
		local ok, staff = pcall(function()
			if containsKeyword(player.Name, keywords) then
				return true
			end
			if containsKeyword(player.DisplayName, keywords) then
				return true
			end
			local team = player.Team
			if team and containsKeyword(team.Name, keywords) then
				return true
			end
			local attributes = player:GetAttributes()
			if type(attributes) == "table" then
				for key, value in pairs(attributes) do
					if containsKeyword(tostring(key), keywords) then
						if value == true or type(value) == "string" then
							return true
						end
					end
					if type(value) == "string" and containsKeyword(value, keywords) then
						return true
					end
				end
			end
			for _, child in ipairs(player:GetChildren()) do
				if child:IsA("BoolValue") and child.Value == true and containsKeyword(child.Name, keywords) then
					return true
				end
			end
			return false
		end)
		return ok and staff == true
	end

	local function playerRootPosition(player)
		if not player then
			return nil
		end
		local ok, position = pcall(function()
			local character = player.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			if root then
				return root.Position
			end
			return nil
		end)
		if ok then
			return position
		end
		return nil
	end

	local function releasePause(current)
		if not state.paused and Ctx.state.pausedByStealth ~= true then
			state.savedAutoFarm = nil
			state.savedAutoFarmChanged = false
			return
		end
		if state.savedAutoFarmChanged == true and state.savedAutoFarm ~= nil and Ctx.state.panic ~= true then
			current.AutoFarm = state.savedAutoFarm
			pcall(function()
				Ctx.Config.notifyChanged()
			end)
		end
		state.savedAutoFarm = nil
		state.savedAutoFarmChanged = false
		state.paused = false
		if Ctx.state.panic ~= true then
			Ctx.state.pausedByStealth = false
		end
	end

	local function engagePause(current)
		if state.savedAutoFarm == nil then
			state.savedAutoFarm = current.AutoFarm
			state.savedAutoFarmChanged = false
			if current.AutoFarm == true then
				current.AutoFarm = false
				state.savedAutoFarmChanged = true
				pcall(function()
					Ctx.Config.notifyChanged()
				end)
			end
		end
		if not state.paused then
			state.pausedAt = now()
			state.pauses = (state.pauses or 0) + 1
		end
		state.paused = true
		Ctx.state.pausedByStealth = true
	end

	------------------------------------------------------------------
	-- Chat evidence and chat watches
	------------------------------------------------------------------
	-- A chat message that names a staff keyword marks the player as staff
	-- for ProximityChatMemory seconds. The flag is only evidence: a
	-- whitelisted player is still ignored.

	local function chatTtl(current)
		return Util.clamp(tonumber(current.ProximityChatMemory) or 60, 0, 600)
	end

	Stealth.noteChat = function(player, message)
		if player == nil or type(message) ~= "string" then
			return false
		end
		local current = settings()
		local keywords = current.StaffKeywords
		if type(keywords) ~= "table" or #keywords == 0 then
			return false
		end
		if not containsKeyword(message, keywords) then
			return false
		end
		state.chatFlags[player] = {
			at = now(),
			message = message:sub(1, 120),
		}
		return true
	end

	Stealth.hasChatFlag = function(player)
		local entry = player ~= nil and state.chatFlags[player] or nil
		if type(entry) ~= "table" then
			return false
		end
		local ttl = chatTtl(settings())
		if ttl <= 0 then
			return false
		end
		return now() - (tonumber(entry.at) or 0) <= ttl
	end

	Stealth.clearChatMemory = function()
		state.chatFlags = {}
		return true
	end

	local function pruneChat(current, time)
		local ttl = chatTtl(current)
		for player, entry in pairs(state.chatFlags) do
			if type(entry) ~= "table" or ttl <= 0 or time - (tonumber(entry.at) or 0) > ttl then
				state.chatFlags[player] = nil
			end
		end
	end

	local function disconnectChatWatches()
		for player, connection in pairs(state.chatConnections or {}) do
			pcall(function()
				if connection and type(connection.Disconnect) == "function" then
					connection:Disconnect()
				end
			end)
			state.chatConnections[player] = nil
		end
		state.chatConnections = {}
	end

	Stealth.destroy = function()
		-- Never leave a stealth pause behind (AutoFarm saved off) when the
		-- suite stops while a pause is active.
		releasePause(settings())
		disconnectChatWatches()
		state.chatFlags = {}
		smoothedCamera = nil
		state.cameraSmoothed = false
		state.cameraSpeedCapActive = false
		return true
	end

	local function ensureChatWatch(player)
		if player == nil or state.chatConnections[player] ~= nil then
			return
		end
		pcall(function()
			local signal = player.Chatted
			if signal == nil or type(signal.Connect) ~= "function" then
				return
			end
			state.chatConnections[player] = signal:Connect(function(message)
				pcall(Stealth.noteChat, player, message)
			end)
		end)
	end

	local function pruneChatWatches(present)
		for player, connection in pairs(state.chatConnections) do
			if not present[player] then
				pcall(function()
					if connection and type(connection.Disconnect) == "function" then
						connection:Disconnect()
					end
				end)
				state.chatConnections[player] = nil
			end
		end
	end

	local function scanProximity(current, time)
		local nearby = {}
		local present = {}
		pruneChat(current, time)
		if current.ProximityDetect ~= true then
			pruneChatWatches({})
		end
		if current.ProximityDetect == true then
			local localPlayer = nil
			pcall(function()
				localPlayer = Util.refreshLocalPlayer()
			end)
			local localPlayerObject = localPlayer or Players.LocalPlayer
			local _, root = Core.player()
			local localPosition = nil
			if root then
				pcall(function()
					localPosition = root.Position
				end)
			end
			local radius = Util.clamp(tonumber(current.ProximityRadius) or 80, 10, 500)
			local listed, players = pcall(function()
				return Players:GetPlayers()
			end)
			local staffOnly = current.ProximityStaffOnly == true
			if listed and type(players) == "table" then
				for _, player in ipairs(players) do
					if player ~= localPlayerObject and not Stealth.isWhitelisted(player, current.ProximityWhitelist) then
						present[player] = true
						ensureChatWatch(player)
						local distance = math.huge
						local otherPosition = playerRootPosition(player)
						if localPosition and otherPosition then
							distance = Core.vec.magnitude(Core.vec.sub(otherPosition, localPosition))
						end
						local chatFlag = Stealth.hasChatFlag(player)
						local staff = Stealth.isStaff(player, current.StaffKeywords) or chatFlag
						if staff or (not staffOnly and distance <= radius) then
							local name = tostring(player.Name or "?")
							local displayName = tostring(player.DisplayName or name)
							table.insert(nearby, {
								name = name,
								displayName = displayName,
								distance = distance == math.huge and -1 or distance,
								staff = staff,
								chat = chatFlag,
							})
						end
					end
				end
			end
			pruneChatWatches(present)
			table.sort(nearby, function(a, b)
				if a.staff ~= b.staff then
					return a.staff
				end
				if a.distance < 0 and b.distance < 0 then
					return a.name < b.name
				end
				if a.distance < 0 then
					return false
				end
				if b.distance < 0 then
					return true
				end
				return a.distance < b.distance
			end)
		end

		state.nearby = nearby
		state.count = #nearby
		state.lastProximityScan = time
		state.scans = (state.scans or 0) + 1

		-- Session heat: decays over time, rises while players or staff are
		-- nearby. Staff and chat evidence weigh more than a passer by.
		local elapsed = 0
		if state.heatUpdatedAt ~= nil then
			elapsed = math.max(0, time - state.heatUpdatedAt)
		end
		state.heatUpdatedAt = time
		local decay = Util.clamp(tonumber(current.StealthHeatDecay) or 2, 0, 20)
		local heat = math.max(0, (tonumber(state.heat) or 0) - elapsed * decay)
		if #nearby > 0 then
			state.nearbySeen = (state.nearbySeen or 0) + #nearby
			local gain = 0
			for _, entry in ipairs(nearby) do
				if entry.staff then
					gain = gain + 25
					state.staffSeen = (state.staffSeen or 0) + 1
				else
					gain = gain + 6
				end
			end
			heat = heat + math.min(gain, 45)
		end
		state.heat = math.min(100, heat)

		-- Heat limit: a full heat score requests one server hop through the
		-- same request flag as the Server Hop action and cools back to zero.
		if current.ProximityDetect == true then
			local hopAt = Util.clamp(tonumber(current.StealthHeatHopAt) or 0, 0, 100)
			if hopAt > 0 and state.heat >= hopAt then
				local hopCooldown = Util.clamp(tonumber(current.ProximityHopCooldown) or 5, 0, 300)
				if Ctx.state.requestServerHop ~= true and time - (tonumber(state.lastHopRequestAt) or -math.huge) >= hopCooldown then
					state.lastHopRequestAt = time
					state.hopRequests = (state.hopRequests or 0) + 1
					Ctx.state.requestServerHop = true
					state.heat = 0
				end
			end
		end

		if current.ProximityDetect ~= true then
			releasePause(current)
			return
		end

		if #nearby == 0 then
			releasePause(current)
			return
		end

		local action = current.ProximityAction or "Pause"
		local lines = {}
		for index, entry in ipairs(nearby) do
			if index <= 6 then
				local suffix = entry.staff and " [staff]" or ""
				local distanceText = entry.distance >= 0 and string.format(" (%.0f studs)", entry.distance) or ""
				table.insert(lines, entry.displayName .. " (@" .. entry.name .. ")" .. suffix .. distanceText)
			end
		end

		if action == "Pause" then
			engagePause(current)
		elseif action == "Server Hop" then
			local hopCooldown = Util.clamp(tonumber(current.ProximityHopCooldown) or 5, 0, 300)
			if not state.paused then
				state.pausedAt = time
				state.pauses = (state.pauses or 0) + 1
			end
			if Ctx.state.requestServerHop ~= true and time - (tonumber(state.lastHopRequestAt) or -math.huge) >= hopCooldown then
				state.lastHopRequestAt = time
				state.hopRequests = (state.hopRequests or 0) + 1
				Ctx.state.requestServerHop = true
			end
			state.paused = true
			-- The shared pause flag lets every module hold still until the
			-- hop is done, also while the lobby gate is closed.
			Ctx.state.pausedByStealth = true
		else
			local alertCooldown = Util.clamp(tonumber(current.ProximityAlertCooldown) or 30, 5, 300)
			-- Alert mode never holds a pause left over from Pause or Server Hop.
			releasePause(current)
			if time - state.lastNotifyAt >= alertCooldown then
				state.lastNotifyAt = time
				state.lastAlertAt = time
				state.alerts = (state.alerts or 0) + 1
				if current.StealthAlertToast ~= false then
					pcall(function()
						if Ctx.Diagnostics and type(Ctx.Diagnostics.toast) == "function" then
							Ctx.Diagnostics.toast("TekkFarm", "Players nearby: " .. tostring(#nearby), 5)
						end
					end)
				end
				pcall(function()
					if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" then
						Ctx.Webhook.alert("Staff", "Players nearby", lines)
					end
				end)
			end
		end
	end

	Stealth.nearbyPlayers = function()
		return state.nearby
	end

	Stealth.shouldPause = function()
		if Ctx.state.panic == true then
			return true
		end
		if Ctx.state.pausedByStealth == true then
			return true
		end
		local current = settings()
		if current.Humanizer == true and (state.bursting == true or state.resting == true) then
			return true
		end
		return current.ProximityDetect == true
			and current.ProximityAction == "Pause"
			and state.count > 0
	end

	Stealth.heat = function()
		return tonumber(state.heat) or 0
	end

	Stealth.stats = function()
		local chatCount = 0
		for _ in pairs(state.chatFlags or {}) do
			chatCount = chatCount + 1
		end
		return {
			scans = state.scans or 0,
			nearbySeen = state.nearbySeen or 0,
			staffSeen = state.staffSeen or 0,
			pauses = state.pauses or 0,
			bursts = state.bursts or 0,
			breaks = state.breaks or 0,
			hopRequests = state.hopRequests or 0,
			alerts = state.alerts or 0,
			disconnectAlerts = state.disconnectAlerts or 0,
			chatFlags = chatCount,
			heat = state.heat or 0,
			nearby = state.count or 0,
			paused = state.paused == true,
			bursting = state.bursting == true,
			resting = state.resting == true,
		}
	end

	Stealth.resetStats = function()
		state.scans = 0
		state.nearbySeen = 0
		state.staffSeen = 0
		state.pauses = 0
		state.alerts = 0
		state.hopRequests = 0
		state.disconnectAlerts = 0
		state.heat = 0
		state.heatUpdatedAt = nil
		state.chatFlags = {}
		return true
	end

	------------------------------------------------------------------
	-- Alert triggers (rare drops, level up)
	------------------------------------------------------------------

	local function checkRareDrops(current, time)
		local okVisible, visible = pcall(function()
			return Ctx.GameUI.rewardsVisible()
		end)
		local rewardsVisible = okVisible and visible == true
		if rewardsVisible and not state.rewardsWasVisible then
			state.rareAlerted = false
			local okEntries, entries = pcall(function()
				return Ctx.GameUI.collectText(Ctx.GameUI.rewards(), nil)
			end)
			local matched = {}
			if okEntries and type(entries) == "table" then
				local keywords = current.RareDropKeywords or {}
				local seen = {}
				for _, entry in ipairs(entries) do
					local text = entry and entry.text
					if type(text) == "string" and containsKeyword(text, keywords) then
						local key = string.lower(text)
						if not seen[key] then
							seen[key] = true
							table.insert(matched, text)
							if #matched >= 8 then
								break
							end
						end
					end
				end
			end
			state.lastRareDrops = matched
			if #matched > 0 and not state.rareAlerted then
				state.rareAlerted = true
				state.lastRareDropAt = time
				if current.WebhookAlerts == true then
					pcall(function()
						if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" then
							Ctx.Webhook.alert("RareDrop", "Rare drop detected", matched)
						end
					end)
				end
			end
		end
		state.rewardsWasVisible = rewardsVisible
	end

	local function checkLevel(current, time)
		local ok, snapshot = pcall(function()
			return Ctx.Stats.snapshot()
		end)
		if not ok or type(snapshot) ~= "table" then
			return
		end
		local level = snapshot.Level
		if type(level) ~= "number" then
			return
		end
		if state.level == nil then
			state.level = level
			return
		end
		if level > state.level then
			local previous = state.level
			state.level = level
			if current.WebhookAlerts == true then
				pcall(function()
					if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" then
						Ctx.Webhook.alert("LevelUp", "Level up", {
							string.format("Level: %s -> %s", Util.formatNumber(previous), Util.formatNumber(level)),
							"Player: " .. tostring(snapshot.displayName or snapshot.username or "?"),
						})
					end
				end)
			end
		end
	end

	-- A lost local player (kick, disconnect, server change) is reported once
	-- per loss. The flag clears when the player is back.
	local function checkDisconnect(current, time)
		local present = false
		pcall(function()
			local player = Players.LocalPlayer
			present = player ~= nil
			if present then
				state.lastPlayerName = tostring(player.Name or "?")
			end
		end)
		if state.localWasPresent == nil then
			state.localWasPresent = present
			return
		end
		if state.localWasPresent == true and present == false then
			state.localWasPresent = false
			state.disconnectAlerts = (state.disconnectAlerts or 0) + 1
			if current.WebhookAlerts == true then
				pcall(function()
					if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" then
						Ctx.Webhook.alert("Disconnect", "Player disconnected", {
							"Player: " .. tostring(state.lastPlayerName or "?"),
							"The local player left the server or lost connection.",
						})
					end
				end)
			end
		elseif state.localWasPresent == false and present == true then
			state.localWasPresent = true
		end
	end

	------------------------------------------------------------------
	-- Main update (Heartbeat)
	------------------------------------------------------------------

	Stealth.update = function(dt)
		if Ctx.state.panic == true then
			disconnectChatWatches()
			return
		end
		if Ctx.state.running == false then
			disconnectChatWatches()
		end
		local current = settings()
		local time = now()

		local okPacing = pcall(humanizerPacing, current, time, dt)
		if not okPacing then
			state.lastHumanizerError = "pacing"
		end
		local okHumanizer = pcall(publishHumanizer, current)
		if not okHumanizer then
			state.lastHumanizerError = "humanizer"
		end

		pcall(updateCamera, dt, current)

		local scanInterval = Util.clamp(tonumber(current.ProximityScanInterval) or 0.5, 0.1, 5)
		if time - state.lastProximityScan >= scanInterval then
			pcall(scanProximity, current, time)
		end

		if time - state.lastLevelCheck >= 1 then
			state.lastLevelCheck = time
			pcall(checkLevel, current, time)
		end

		if time - state.lastRewardsCheck >= 0.4 then
			state.lastRewardsCheck = time
			pcall(checkRareDrops, current, time)
		end

		pcall(checkDisconnect, current, time)
		pcall(function()
			if Ctx.Panic and type(Ctx.Panic.tick) == "function" then
				Ctx.Panic.tick(time)
			end
		end)
		pcall(function()
			if Ctx.Webhook and type(Ctx.Webhook.tick) == "function" then
				Ctx.Webhook.tick(time)
			end
		end)
	end

	return Stealth
end
