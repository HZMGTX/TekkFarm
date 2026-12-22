--[[
	AOTR Suite :: Telemetry
	Live session analytics and the movable telemetry HUD.

	Every second the module samples the currencies and the session
	counters, and derives rates: kills per minute, missions and raids per
	hour, average clear time, currencies per hour and drops per hour. The
	values are shown on a compact draggable ScreenGui when HudVisible is
	on, and exposed through `snapshot()` for the interface.
]]

return function(Ctx)
	local Util = Ctx.Util
	local M = {}

	local state = {
		startedAt = os.clock(),
		lastUpdate = 0,
		first = nil,
		previous = nil,
		lastRewardsVisible = false,
		clearTimes = {},
		dropEvents = 0,
		snapshot = nil,
		hud = nil,
		hudFrame = nil,
		hudBody = nil,
		hudLines = 0,
		hudPosition = { x = 16, y = 16 },
		dragConnections = {},
		avgClearSeconds = 0,
		bestClearSeconds = nil,
		peakKillsPerMin = 0,
		peakMissionsPerHour = 0,
		peakRaidsPerHour = 0,
		gains = {},
		hudLocked = false,
		previousMissions = nil,
		lastMissionAt = nil,
		hudHeader = nil,
		hudScale = 1,
		hudOpacity = 0.88,
		positionLoaded = false,
		lastPersistedPosition = nil,
	}

	local function rgb(red, green, blue)
		if Color3 and Color3.fromRGB then
			return Color3.fromRGB(red, green, blue)
		end
		return { R = red / 255, G = green / 255, B = blue / 255 }
	end

	local function number(value)
		if type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge then
			return value
		end
		return 0
	end

	local function signed(value)
		local prefix = value >= 0 and "+" or "-"
		return prefix .. Util.formatNumber(math.floor(math.abs(value) + 0.5))
	end

	local function readCurrencies()
		local out = {}
		local ok, snapshot = pcall(Ctx.Stats.snapshot)
		if ok and type(snapshot) == "table" then
			for _, entry in ipairs(Ctx.Stats.CURRENCIES or {}) do
				out[entry.key] = snapshot[entry.key]
			end
		end
		return out
	end

	local function readSession()
		local ok, session = pcall(function()
			return Ctx.Stats.session
		end)
		if ok and type(session) == "table" then
			return session
		end
		return {}
	end

	-- Settings are read defensively: a missing config table or a missing
	-- key must never break the HUD tick.
	local function readSetting(key, fallback)
		local ok, cfg = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(cfg) == "table" and cfg[key] ~= nil then
			return cfg[key]
		end
		return fallback
	end

	local function hudLocked()
		return readSetting("HudLock", false) == true
	end

	local function recordClearTime(seconds)
		if type(seconds) ~= "number" or seconds <= 0 or seconds == math.huge then
			return
		end
		table.insert(state.clearTimes, seconds)
		if #state.clearTimes > 20 then
			table.remove(state.clearTimes, 1)
		end
		if state.bestClearSeconds == nil or seconds < state.bestClearSeconds then
			state.bestClearSeconds = seconds
		end
	end

	local function averageClearTime()
		if #state.clearTimes == 0 then
			return 0
		end
		local total = 0
		for _, value in ipairs(state.clearTimes) do
			total = total + value
		end
		return total / #state.clearTimes
	end

	------------------------------------------------------------------
	-- HUD
	------------------------------------------------------------------

	local function addDragConnection(connection)
		if connection then
			table.insert(state.dragConnections, connection)
		end
		return connection
	end

	local function removeDragConnection(connection)
		for index = #state.dragConnections, 1, -1 do
			if state.dragConnections[index] == connection then
				table.remove(state.dragConnections, index)
			end
		end
	end

	local function destroyHud()
		for _, connection in ipairs(state.dragConnections) do
			pcall(function()
				connection:Disconnect()
			end)
		end
		state.dragConnections = {}
		if state.hud then
			pcall(function()
				state.hud:Destroy()
			end)
		end
		state.hud = nil
		state.hudFrame = nil
		state.hudBody = nil
		state.hudHeader = nil
		state.hudLines = 0
	end

	local function parsePosition(text)
		if type(text) ~= "string" then
			return nil
		end
		local x, y = string.match(text, "^%s*(%-?%d+)%s*,%s*(%-?%d+)%s*$")
		if not x then
			return nil
		end
		return {
			x = math.clamp(math.floor(tonumber(x) or 0), 0, 8000),
			y = math.clamp(math.floor(tonumber(y) or 0), 0, 8000),
		}
	end

	local function persistPosition()
		if readSetting("HudRememberPosition", false) ~= true then
			return false
		end
		local text = string.format("%d,%d", math.floor(state.hudPosition.x), math.floor(state.hudPosition.y))
		if state.lastPersistedPosition == text then
			return true
		end
		local ok = pcall(function()
			if Ctx.Config and type(Ctx.Config.Set) == "function" then
				Ctx.Config.Set("HudPosition", text)
			end
		end)
		if ok then
			state.lastPersistedPosition = text
		end
		return ok
	end

	-- Restores the saved HUD position once per session when the user enabled
	-- HudRememberPosition. Runs lazily so a config change before the HUD is
	-- created is picked up.
	local function loadPosition()
		if state.positionLoaded then
			return
		end
		state.positionLoaded = true
		if readSetting("HudRememberPosition", false) ~= true then
			return
		end
		local parsed = parsePosition(readSetting("HudPosition", ""))
		if parsed then
			state.hudPosition = parsed
			state.lastPersistedPosition = string.format("%d,%d", parsed.x, parsed.y)
		end
	end

	local function readPercent(key, fallback, minimum, maximum)
		local value = tonumber(readSetting(key, fallback))
		if value == nil then
			value = fallback
		end
		return math.clamp(value, minimum, maximum)
	end

	-- True while the left mouse button is held. A missed release (the pointer
	-- left the window) must end the HUD drag instead of following every later
	-- mouse move. When the API is missing the button is assumed to be held.
	local function mouseButtonHeld(userInput)
		local ok, pressed = pcall(function()
			return userInput:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
		end)
		return not ok or pressed ~= false
	end

	local function makeDraggable(frame)
		pcall(function()
			local userInput = game:GetService("UserInputService")
			if not userInput or not frame.InputBegan then
				return
			end
			addDragConnection(frame.InputBegan:Connect(function(input)
				if not input or not input.UserInputType or not input.Position then
					return
				end
				if hudLocked() then
					return
				end
				if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
					local startX = tonumber(input.Position.X) or 0
					local startY = tonumber(input.Position.Y) or 0
					local originX, originY = state.hudPosition.x, state.hudPosition.y
					local moveConnection, endConnection
					local function stopDrag(persist)
						if moveConnection then
							pcall(function()
								moveConnection:Disconnect()
							end)
							removeDragConnection(moveConnection)
							moveConnection = nil
						end
						if endConnection then
							pcall(function()
								endConnection:Disconnect()
							end)
							removeDragConnection(endConnection)
							endConnection = nil
						end
						if persist then
							persistPosition()
						end
					end
					moveConnection = addDragConnection(userInput.InputChanged:Connect(function(move)
						if move and move.Position then
							if hudLocked() then
								stopDrag(true)
								return
							end
							if move.UserInputType == Enum.UserInputType.MouseMovement and not mouseButtonHeld(userInput) then
								stopDrag(true)
								return
							end
							local mx = tonumber(move.Position.X) or 0
							local my = tonumber(move.Position.Y) or 0
							state.hudPosition.x = math.max(0, originX + (mx - startX))
							state.hudPosition.y = math.max(0, originY + (my - startY))
							pcall(function()
								frame.Position = UDim2.fromOffset(state.hudPosition.x, state.hudPosition.y)
							end)
						end
					end))
					endConnection = addDragConnection(userInput.InputEnded:Connect(function(endInput)
						if endInput and endInput.UserInputType == input.UserInputType then
							stopDrag(true)
						end
					end))
				end
			end))
		end)
	end

	local function ensureHud()
		if state.hud and state.hudFrame then
			if state.hudFrame.Parent ~= nil then
				return true
			end
			destroyHud()
		end
		loadPosition()
		local ok, screen, frame, body, header = pcall(function()
			local host = Util.getGuiHost()
			local gui = Instance.new("ScreenGui")
			gui.Name = "AOTRTelemetryHUD"
			gui.ResetOnSpawn = false
			gui.DisplayOrder = 998
			gui.IgnoreGuiInset = true
			gui.Parent = host

			local panel = Instance.new("Frame")
			panel.Name = "Panel"
			panel.BackgroundColor3 = rgb(14, 14, 18)
			panel.BackgroundTransparency = 0.12
			panel.BorderSizePixel = 0
			panel.Position = UDim2.fromOffset(state.hudPosition.x, state.hudPosition.y)
			panel.Size = UDim2.fromOffset(264, 60)
			panel.Parent = gui

			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(0, 8)
			corner.Parent = panel

			local stroke = Instance.new("UIStroke")
			stroke.Color = rgb(52, 52, 62)
			stroke.Thickness = 1
			stroke.Transparency = 0.4
			stroke.Parent = panel

			local header = Instance.new("TextButton")
			header.Name = "Header"
			header.BackgroundTransparency = 1
			header.Text = "TekkFarm Telemetry"
			header.TextSize = 12
			header.TextXAlignment = Enum.TextXAlignment.Left
			header.TextColor3 = rgb(120, 170, 255)
			header.Size = UDim2.new(1, -16, 0, 22)
			header.Position = UDim2.fromOffset(10, 4)
			header.AutoButtonColor = false
			header.Parent = panel

			local text = Instance.new("TextLabel")
			text.Name = "Body"
			text.BackgroundTransparency = 1
			text.Text = ""
			text.TextSize = 11
			text.TextXAlignment = Enum.TextXAlignment.Left
			text.TextYAlignment = Enum.TextYAlignment.Top
			text.TextColor3 = rgb(225, 225, 232)
			text.Size = UDim2.new(1, -20, 0, 40)
			text.Position = UDim2.fromOffset(10, 26)
			text.Parent = panel

			return gui, panel, text, header
		end)
		if ok and screen and frame and body then
			state.hud = screen
			state.hudFrame = frame
			state.hudBody = body
			state.hudHeader = header
			makeDraggable(frame)
			return true
		end
		return false
	end

	local function applyHudLook(scale, opacity)
		if not (state.hudFrame and state.hudBody) then
			return
		end
		local factor = scale or 1
		local alpha = opacity or 0.88
		pcall(function()
			state.hudFrame.BackgroundTransparency = 1 - alpha
			if state.hudHeader then
				state.hudHeader.TextSize = math.max(9, math.floor(12 * factor + 0.5))
			end
			state.hudBody.TextSize = math.max(8, math.floor(11 * factor + 0.5))
		end)
	end

	local function renderHud(lines, scale, opacity)
		local wantedLines = #lines
		-- Keep the same HUD instance when the line count changes. Rebuilding
		-- it would drop the drag listener and flicker every update.
		if not (state.hud and state.hudFrame and state.hudBody and state.hudFrame.Parent ~= nil) then
			destroyHud()
			if not ensureHud() then
				return
			end
		end
		local factor = scale or state.hudScale or 1
		local alpha = opacity or state.hudOpacity or 0.88
		state.hudScale = factor
		state.hudOpacity = alpha
		state.hudLines = wantedLines
		local lineHeight = math.max(11, math.floor(15 * factor + 0.5))
		local width = math.floor(264 * factor + 0.5)
		local height = 34 + wantedLines * lineHeight + 8
		applyHudLook(factor, alpha)
		pcall(function()
			state.hudFrame.Size = UDim2.fromOffset(width, height)
			state.hudBody.Size = UDim2.new(1, -20, 0, wantedLines * lineHeight + 4)
			state.hudBody.Text = table.concat(lines, "\n")
		end)
	end

	------------------------------------------------------------------
	-- Sampling
	------------------------------------------------------------------

	local function updateInternal()
		local now = os.clock()
		local dt = now - (state.lastUpdate > 0 and state.lastUpdate or now)
		state.lastUpdate = now
		loadPosition()
		local currenciesList = (Ctx.Stats and Ctx.Stats.CURRENCIES) or {}

		local uptime = now - state.startedAt
		local session = readSession()
		if type(session.startedAt) == "number" then
			local sessionUptime = now - session.startedAt
			if sessionUptime > 0 then
				uptime = sessionUptime
			end
		end
		if uptime < 0 then
			uptime = 0
		end
		local safeUptime = math.max(uptime, 1)

		local currencies = readCurrencies()
		if state.first == nil then
			state.first = currencies
		end
		local previous = state.previous or currencies

		-- A drop event is a tick where at least one currency went up.
		local gained = false
		for key, value in pairs(currencies) do
			if type(value) == "number" and type(previous[key]) == "number" and value > previous[key] then
				gained = true
				break
			end
		end
		if gained then
			state.dropEvents = state.dropEvents + 1
		end
		state.previous = currencies

		local kills = number(session.titansKilled)
		local missions = number(session.missions)
		local raids = number(session.raids)
		local attacks = number(session.attacks)

		if state.previousMissions == nil then
			state.previousMissions = missions
		end
		if state.lastMissionAt == nil then
			state.lastMissionAt = now
		end

		local recordedClear = false
		-- Mission end detection for the average clear time.
		if dt > 0.05 then
			local rewardsVisible = false
			local okRewards, visible = pcall(Ctx.GameUI.rewardsVisible)
			if okRewards then
				rewardsVisible = visible == true
			end
			if rewardsVisible and not state.lastRewardsVisible then
				local duration = 0
				local okDuration, value = pcall(Ctx.Safety.lastDuration)
				if okDuration and type(value) == "number" then
					duration = value
				end
				if duration <= 0 then
					local okElapsed, elapsed = pcall(Ctx.Safety.elapsed)
					if okElapsed and type(elapsed) == "number" then
						duration = elapsed
					end
				end
				if duration > 0 then
					recordClearTime(duration)
					recordedClear = true
				end
			end
			state.lastRewardsVisible = rewardsVisible
		end

		-- A rising mission counter is also a completed clear, even when the
		-- rewards window was missed between two samples.
		local missionDelta = missions - state.previousMissions
		if missionDelta > 0 then
			if not recordedClear then
				local duration = 0
				local okDuration, value = pcall(Ctx.Safety.lastDuration)
				if okDuration and type(value) == "number" then
					duration = value
				end
				if duration <= 0 then
					duration = now - state.lastMissionAt
				end
				if duration <= 0 then
					duration = 1
				end
				recordClearTime(duration)
			end
			state.previousMissions = missions
			state.lastMissionAt = now
		elseif missionDelta < 0 then
			state.previousMissions = missions
			state.lastMissionAt = now
		end

		local killsPerMin = kills / safeUptime * 60
		local attacksPerMin = attacks / safeUptime * 60
		local missionsPerHour = missions / safeUptime * 3600
		local raidsPerHour = raids / safeUptime * 3600
		local dropsPerHour = state.dropEvents / safeUptime * 3600
		local averageClear = averageClearTime()
		state.avgClearSeconds = averageClear
		if killsPerMin > state.peakKillsPerMin then
			state.peakKillsPerMin = killsPerMin
		end
		if missionsPerHour > state.peakMissionsPerHour then
			state.peakMissionsPerHour = missionsPerHour
		end
		if raidsPerHour > state.peakRaidsPerHour then
			state.peakRaidsPerHour = raidsPerHour
		end
		local showRates = readSetting("HudShowRates", true) ~= false
		local showClear = readSetting("HudShowClearTime", true) ~= false
		local showBests = readSetting("HudShowBests", false) == true
		local showTotals = readSetting("HudShowTotals", false) == true
		local scale = readPercent("HudScale", 100, 80, 140) / 100
		local opacity = readPercent("HudOpacity", 88, 30, 100) / 100
		state.hudLocked = hudLocked()

		local perHour = {}
		local currencyLines = {}
		local gains = {}
		if uptime >= 1 then
			for _, entry in ipairs(currenciesList) do
				local key = entry.key
				local current = type(currencies[key]) == "number" and currencies[key] or nil
				local firstValue = type(state.first[key]) == "number" and state.first[key] or current
				local delta = 0
				if current ~= nil and firstValue ~= nil then
					delta = current - firstValue
				end
				gains[key] = delta
				local rate = delta / safeUptime * 3600
				perHour[key] = rate
				if key ~= "Level" then
					table.insert(currencyLines, string.format("%s/hr: %s", entry.label, signed(rate)))
				end
			end
		else
			for _, entry in ipairs(currenciesList) do
				perHour[entry.key] = 0
				gains[entry.key] = 0
				if entry.key ~= "Level" then
					table.insert(currencyLines, string.format("%s/hr: +0", entry.label))
				end
			end
		end
		state.gains = gains

		local lines = {}
		table.insert(lines, "Uptime: " .. Util.formatDuration(uptime))
		table.insert(lines, string.format("Kills/min: %.1f", killsPerMin))
		if showClear then
			table.insert(lines, string.format("Missions/hr: %d | Raids/hr: %d", math.floor(missionsPerHour), math.floor(raidsPerHour)))
			table.insert(lines, "Avg clear: " .. (averageClear > 0 and Util.formatDuration(averageClear) or "--"))
		end
		if showBests then
			local bestText = state.bestClearSeconds and Util.formatDuration(state.bestClearSeconds) or "--"
			table.insert(lines, string.format("Best clear: %s | Peak kills/min: %.1f", bestText, state.peakKillsPerMin))
		end
		if showRates then
			for index = 1, #currencyLines, 2 do
				if currencyLines[index + 1] then
					table.insert(lines, currencyLines[index] .. " | " .. currencyLines[index + 1])
				else
					table.insert(lines, currencyLines[index])
				end
			end
			table.insert(lines, string.format("Drops/hr: %d", math.floor(dropsPerHour)))
		else
			local totals = {}
			for _, entry in ipairs(currenciesList) do
				local key = entry.key
				if key ~= "Level" then
					local value = type(currencies[key]) == "number" and currencies[key] or 0
					table.insert(totals, string.format("%s: %s", entry.label, Util.formatNumber(value)))
				end
			end
			for index = 1, #totals, 2 do
				if totals[index + 1] then
					table.insert(lines, totals[index] .. " | " .. totals[index + 1])
				else
					table.insert(lines, totals[index])
				end
			end
			table.insert(lines, string.format("Drops: %d", state.dropEvents))
		end
		if showTotals then
			local sessionParts = {}
			for _, entry in ipairs(currenciesList) do
				local key = entry.key
				if key ~= "Level" then
					table.insert(sessionParts, string.format("%s: %s", entry.label, signed(gains[key] or 0)))
				end
			end
			if #sessionParts > 0 then
				table.insert(lines, "Session: " .. table.concat(sessionParts, " | "))
			end
			table.insert(lines, string.format("Total drops: %d", state.dropEvents))
		end
		if attacks > 0 then
			table.insert(lines, string.format("Attacks/min: %.1f", attacksPerMin))
		end

		state.snapshot = {
			uptime = uptime,
			killsPerMin = killsPerMin,
			missionsPerHour = missionsPerHour,
			raidsPerHour = raidsPerHour,
			avgClearSeconds = averageClear,
			bestClearSeconds = state.bestClearSeconds or 0,
			peakKillsPerMin = state.peakKillsPerMin,
			peakMissionsPerHour = state.peakMissionsPerHour,
			peakRaidsPerHour = state.peakRaidsPerHour,
			gains = gains,
			drops = state.dropEvents,
			clears = #state.clearTimes,
			perHour = perHour,
			dropsPerHour = dropsPerHour,
			attacksPerMin = attacksPerMin,
			showRates = showRates,
			showClearTime = showClear,
			showBests = showBests,
			showTotals = showTotals,
			hudScale = math.floor(scale * 100 + 0.5),
			hudOpacity = math.floor(opacity * 100 + 0.5),
			lines = lines,
		}

		local show = false
		local okSettings, cfg = pcall(function()
			return Ctx.Config.Get()
		end)
		if okSettings and type(cfg) == "table" then
			show = cfg.HudVisible == true
		end
		if show then
			renderHud(lines, scale, opacity)
		else
			destroyHud()
		end
	end

	-- Live state for diagnostics, the hub and the test runners.
	M.state = state

	M.update = function()
		local ok, err = pcall(updateInternal)
		if not ok then
			Util.warn("telemetry:", tostring(err))
		end
	end

	M.snapshot = function()
		if state.snapshot then
			return state.snapshot
		end
		return {
			uptime = 0,
			killsPerMin = 0,
			missionsPerHour = 0,
			raidsPerHour = 0,
			avgClearSeconds = 0,
			bestClearSeconds = 0,
			peakKillsPerMin = 0,
			peakMissionsPerHour = 0,
			peakRaidsPerHour = 0,
			gains = {},
			drops = 0,
			clears = 0,
			perHour = {},
			dropsPerHour = 0,
			attacksPerMin = 0,
			showRates = true,
			showClearTime = true,
			showBests = false,
			showTotals = false,
			hudScale = 100,
			hudOpacity = 88,
			lines = {},
		}
	end

	-- Session history helpers for the interface and the debug console.
	M.history = function(limit)
		local out = {}
		local first = 1
		local maximum = tonumber(limit)
		if maximum and maximum > 0 and #state.clearTimes > maximum then
			first = #state.clearTimes - maximum + 1
		end
		for index = first, #state.clearTimes do
			table.insert(out, state.clearTimes[index])
		end
		return out
	end

	M.clearHistory = function()
		state.clearTimes = {}
		state.avgClearSeconds = 0
		state.bestClearSeconds = nil
		return true
	end

	-- Resets the session counters without rebuilding the HUD or losing the
	-- saved position. The next update starts a fresh session baseline.
	M.reset = function()
		state.startedAt = os.clock()
		state.lastUpdate = 0
		state.first = nil
		state.previous = nil
		state.lastRewardsVisible = false
		state.clearTimes = {}
		state.dropEvents = 0
		state.snapshot = nil
		state.avgClearSeconds = 0
		state.bestClearSeconds = nil
		state.peakKillsPerMin = 0
		state.peakMissionsPerHour = 0
		state.peakRaidsPerHour = 0
		state.gains = {}
		state.previousMissions = nil
		state.lastMissionAt = nil
		return true
	end

	M.destroy = function()
		destroyHud()
		state.snapshot = nil
		state.first = nil
		state.previous = nil
		state.lastRewardsVisible = false
		state.clearTimes = {}
		state.dropEvents = 0
		state.avgClearSeconds = 0
		state.bestClearSeconds = nil
		state.peakKillsPerMin = 0
		state.peakMissionsPerHour = 0
		state.peakRaidsPerHour = 0
		state.gains = {}
		state.previousMissions = nil
		state.lastMissionAt = nil
		state.lastUpdate = 0
		state.startedAt = os.clock()
		state.hudLocked = false
		state.positionLoaded = false
		state.lastPersistedPosition = nil
		state.hudScale = 1
		state.hudOpacity = 0.88
	end

	return M
end
