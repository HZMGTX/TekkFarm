--[[
	AOTR Suite :: Features / Panic
	The panic key.

	One key press (Keybinds.Panic, default "End"):
		* disables every farm toggle and saves the config
		* restores the character (collision, ragdoll state, velocity)
		* restores the camera snapshot taken when the key was armed when
		  PanicRestoreCamera is on
		* sends a Discord alert when alerts are on
		* calls the suite Stop handle: loops stop, features restore
		  themselves and the interface is destroyed

	The key listener is a single UserInputService connection that is only
	armed through Panic.arm(handle) once the suite finished booting.

	Cycle 3 additions:
		PanicHoldTime      seconds to confirm with a second key press (0 = off)
		PanicRejoin        emergency rejoin after the panic cleanup
		PanicDisableAll    also turn off every extra automation toggle
		PanicRestoreCharacter  restore collision and state (default on)
		PanicAuditLog      append each panic to AOTRSuite/panic-log.txt
	Panic.tick(time) fires a countdown, Panic.pending() shows the remaining
	seconds and Panic.history() returns the last panic events.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local Panic = {}

	local state = {
		armed = false,
		triggered = false,
		lastTriggeredAt = 0,
		key = "End",
		connection = nil,
		handle = nil,
		savedCamera = nil,
		cameraSnapshotAt = 0,
		cameraRestored = false,
		cameraRestores = 0,
		cameraRestoreError = nil,
		pendingUntil = nil,
		countdowns = 0,
		rejoinAttempts = 0,
		lastRejoinOk = nil,
		lastRejoinError = nil,
		history = {},
		historyLimit = 10,
		auditWrites = 0,
		triggers = 0,
		lastReason = nil,
		lastAudit = nil,
		characterRestored = false,
	}

	Panic.state = state
	Panic.auditPath = "AOTRSuite/panic-log.txt"

	-- Extra toggles that PanicDisableAll turns off, on top of the three
	-- toggles that are always disabled by a panic.
	local EXTRA_AUTOMATION_TOGGLES = {
		"AutoReload",
		"AutoRefill",
		"AutoUseSkills",
		"AutoJoinLobby",
		"AutoNextStage",
		"AutoCollectDrops",
		"AfkLoop",
		"AutoRejoin",
		"AutoServerHop",
		"RaidSolver",
		"ShifterAuto",
		"AutoQuests",
		"AutoEventRewards",
		"AutoOpenChests",
		"AutoSalvage",
		"AutoRoll",
		"AutoCraft",
		"AutoUpgradeGear",
		"AutoEquipBest",
		"WavesAutoSkip",
		"WavesRollBlessing",
		"WavesAutoUpgrade",
		"WavesBuyUpgrades",
		"WavesGetCrates",
		"ClaimAchievements",
		"ClaimQuests",
		"ClaimBattlePass",
		"AutoWaveDie",
		"StreakDie",
		"LeaveIfMorePlayers",
		"MasteryFarm",
		"AutoStatDistribute",
		"AutoAwakening",
		"AutoResonance",
		"BuyBoosts",
		"AutoPotato",
	}

	------------------------------------------------------------------
	-- Key matching
	------------------------------------------------------------------

	local function keyName(keyCode)
		if keyCode == nil then
			return ""
		end
		local ok, name = pcall(function()
			return keyCode.Name
		end)
		if ok and type(name) == "string" then
			return name
		end
		return tostring(keyCode)
	end

	local function configuredKey(current)
		if type(current) == "table" and type(current.Keybinds) == "table" then
			local value = current.Keybinds.Panic
			if type(value) == "string" and value ~= "" then
				return value
			end
		end
		return state.key or "End"
	end

	local function matchesPanic(input, current)
		if type(input) ~= "table" and type(input) ~= "userdata" then
			return false
		end
		local pressed = keyName(input.KeyCode)
		if pressed == "" then
			return false
		end
		local wanted = configuredKey(current)
		return string.lower(pressed) == string.lower(wanted)
	end

	------------------------------------------------------------------
	-- Recovery
	------------------------------------------------------------------

	local function currentTime()
		if Core and type(Core.now) == "function" then
			return Core.now()
		end
		return os.clock()
	end

	local function panicSettings()
		local ok, result = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(result) == "table" then
			return result
		end
		return {}
	end

	local function holdTime(current)
		if type(current) ~= "table" then
			current = panicSettings()
		end
		return Util.clamp(tonumber(current.PanicHoldTime) or 0, 0, 5)
	end

	local function historyLimit(current)
		if type(current) ~= "table" then
			current = panicSettings()
		end
		return math.floor(Util.clamp(tonumber(current.PanicHistoryLimit) or 10, 1, 100))
	end

	-- Seconds left on a pending panic countdown, or nil when none is armed.
	Panic.pending = function()
		if state.pendingUntil == nil then
			return nil
		end
		local remaining = state.pendingUntil - currentTime()
		if remaining <= 0 then
			return 0
		end
		return remaining
	end

	Panic.cancel = function()
		local had = state.pendingUntil ~= nil
		state.pendingUntil = nil
		return had
	end

	-- Fires a pending countdown once its time is up. Called from the
	-- Stealth heartbeat with the current time.
	Panic.tick = function(time)
		if state.pendingUntil == nil then
			return false
		end
		if Ctx.state.panic == true then
			state.pendingUntil = nil
			return false
		end
		local now = tonumber(time) or currentTime()
		if now < state.pendingUntil then
			return false
		end
		state.pendingUntil = nil
		Panic.trigger("countdown")
		return true
	end

	local function emergencyRejoin(current)
		current = type(current) == "table" and current or panicSettings()
		if current.PanicRejoin ~= true then
			return false, "disabled"
		end
		state.rejoinAttempts = (state.rejoinAttempts or 0) + 1
		local player = nil
		pcall(function()
			if type(Util.refreshLocalPlayer) == "function" then
				player = Util.refreshLocalPlayer()
			end
			if player == nil then
				player = Util.LocalPlayer
			end
			if player == nil then
				local players = game:GetService("Players")
				player = players and players.LocalPlayer
			end
		end)
		if player == nil then
			state.lastRejoinOk = false
			state.lastRejoinError = "the local player is not available"
			return false, state.lastRejoinError
		end
		local ok, err = pcall(function()
			local teleportService = game:GetService("TeleportService")
			if not teleportService or type(teleportService.TeleportToPlaceInstance) ~= "function" then
				error("TeleportService is not available")
			end
			teleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, player)
		end)
		if ok then
			state.lastRejoinOk = true
			state.lastRejoinError = nil
			return true, nil
		end
		state.lastRejoinOk = false
		state.lastRejoinError = tostring(err)
		return false, tostring(err)
	end

	local function recordAudit(entry, current)
		state.history = state.history or {}
		table.insert(state.history, entry)
		local limit = historyLimit(current)
		state.historyLimit = limit
		while #state.history > limit do
			table.remove(state.history, 1)
		end
		state.lastAudit = entry
		if current.PanicAuditLog ~= true then
			return false
		end
		local okWrite = pcall(function()
			local stamp = os.date("!%Y-%m-%dT%H:%M:%SZ")
			local line = string.format(
				"%s panic player=%s reason=%s disabled=%d character=%s camera=%s rejoin=%s\n",
				stamp,
				tostring(entry.player or "?"),
				tostring(entry.reason or "key"),
				tonumber(entry.disabled) or 0,
				tostring(entry.characterRestored),
				tostring(entry.cameraRestored),
				tostring(entry.rejoin)
			)
			local path = Panic.auditPath
			local existing = ""
			if type(readfile) == "function" then
				local okRead, data = pcall(readfile, path)
				if okRead and type(data) == "string" then
					existing = data
				end
			end
			if type(writefile) ~= "function" then
				error("writefile is not available")
			end
			writefile(path, existing .. line)
		end)
		if okWrite then
			state.auditWrites = (state.auditWrites or 0) + 1
		end
		return okWrite
	end

	Panic.history = function(limit)
		local list = {}
		for _, entry in ipairs(state.history or {}) do
			table.insert(list, entry)
		end
		limit = tonumber(limit)
		if limit == nil then
			limit = historyLimit()
		end
		limit = math.floor(limit)
		if limit >= 0 and limit < #list then
			local tail = {}
			for index = #list - limit + 1, #list do
				table.insert(tail, list[index])
			end
			return tail
		end
		return list
	end

	local function cameraObject()
		local ok, camera = pcall(function()
			if workspace and workspace.CurrentCamera then
				return workspace.CurrentCamera
			end
			return nil
		end)
		if ok and camera then
			return camera
		end
		return nil
	end

	-- Takes the camera snapshot that PanicRestoreCamera puts back. Called
	-- when the panic key is armed, so the snapshot is the camera state before
	-- anything else touches it.
	Panic.captureCamera = function()
		local camera = cameraObject()
		if not camera then
			state.savedCamera = nil
			return false
		end
		local ok, snapshot = pcall(function()
			local info = {}
			info.cframe = camera.CFrame
			local okType, cameraType = pcall(function()
				return camera.CameraType
			end)
			if okType then
				info.cameraType = cameraType
			end
			local okSubject, cameraSubject = pcall(function()
				return camera.CameraSubject
			end)
			if okSubject then
				info.cameraSubject = cameraSubject
			end
			return info
		end)
		if not ok or type(snapshot) ~= "table" or snapshot.cframe == nil then
			state.savedCamera = nil
			return false
		end
		state.savedCamera = snapshot
		state.cameraSnapshotAt = currentTime()
		return true
	end

	Panic.restoreCamera = function(current)
		if type(current) ~= "table" or current.PanicRestoreCamera ~= true then
			state.cameraRestored = false
			return false
		end
		local snapshot = state.savedCamera
		if type(snapshot) ~= "table" or snapshot.cframe == nil then
			state.cameraRestored = false
			return false
		end
		local camera = cameraObject()
		if not camera then
			state.cameraRestored = false
			return false
		end
		local ok, applied = pcall(function()
			if snapshot.cameraType ~= nil then
				pcall(function()
					camera.CameraType = snapshot.cameraType
				end)
			end
			if snapshot.cameraSubject ~= nil then
				pcall(function()
					camera.CameraSubject = snapshot.cameraSubject
				end)
			end
			camera.CFrame = snapshot.cframe
			return true
		end)
		state.cameraRestored = ok and applied == true
		if state.cameraRestored then
			state.cameraRestores = state.cameraRestores + 1
			state.cameraRestoreError = nil
		else
			state.cameraRestoreError = tostring(applied)
		end
		return state.cameraRestored
	end

	local function restoreCharacter()
		local character, root, humanoid
		local ok, err = pcall(function()
			character, root, humanoid = Core.player()
		end)
		if not ok then
			return false
		end
		if character then
			pcall(function()
				-- Collision has to be restored on every part, including
				-- nested rig parts, not only the direct children.
				local parts = character:GetDescendants()
				for _, part in ipairs(parts) do
					if part:IsA("BasePart") then
						part.CanCollide = true
					end
				end
			end)
		end
		if humanoid then
			pcall(function()
				humanoid.PlatformStand = false
			end)
			pcall(function()
				humanoid.Sit = false
			end)
			pcall(function()
				local enum = Enum.HumanoidStateType
				if enum and enum.GettingUp then
					humanoid:ChangeState(enum.GettingUp)
				end
			end)
		end
		if root then
			pcall(function()
				root.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
			end)
		end
		return true
	end

	------------------------------------------------------------------
	-- Trigger
	------------------------------------------------------------------

	Panic.trigger = function(reason)
		local time = currentTime()

		state.pendingUntil = nil
		state.triggered = true
		state.lastTriggeredAt = time
		state.cameraRestored = false
		state.triggers = (state.triggers or 0) + 1
		state.lastReason = tostring(reason or "key")

		Ctx.state.panic = true
		Ctx.state.pausedByStealth = true
		Ctx.state.running = false

		local current = panicSettings()

		state.characterRestored = false
		if current.PanicRestoreCharacter ~= false then
			pcall(function()
				state.characterRestored = restoreCharacter() == true
			end)
		end

		pcall(Panic.restoreCamera, current)

		local disabled = { "AutoFarm", "AutoStart", "Kaitun" }
		local seen = { AutoFarm = true, AutoStart = true, Kaitun = true }
		if current.PanicDisableAll == true then
			for _, key in ipairs(EXTRA_AUTOMATION_TOGGLES) do
				if not seen[key] then
					seen[key] = true
					table.insert(disabled, key)
				end
			end
		end
		for _, key in ipairs(disabled) do
			current[key] = false
		end
		pcall(function()
			Ctx.Config.notifyChanged()
		end)
		if type(Ctx.Config.Save) == "function" then
			pcall(Ctx.Config.Save)
		end

		pcall(function()
			if Ctx.Stats and type(Ctx.Stats.record) == "function" then
				Ctx.Stats.record("panics", 1)
			elseif Ctx.Stats and type(Ctx.Stats.session) == "table" then
				Ctx.Stats.session.panics = (tonumber(Ctx.Stats.session.panics) or 0) + 1
			end
		end)

		local playerName = "?"
		pcall(function()
			if Util.LocalPlayer then
				playerName = tostring(Util.LocalPlayer.Name)
			end
		end)

		local disabledNote = tostring(#disabled) .. " toggles"
		if #disabled <= 8 then
			disabledNote = table.concat(disabled, ", ")
		end

		-- The alert goes out before the suite shuts down.
		pcall(function()
			if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" then
				Ctx.Webhook.alert("Panic", "Panic key pressed", {
					"Player: " .. playerName,
					"Reason: " .. state.lastReason,
					"Disabled: " .. disabledNote,
					"The suite was unloaded.",
				})
			end
		end)

		pcall(function()
			if Ctx.Diagnostics and type(Ctx.Diagnostics.toast) == "function" then
				Ctx.Diagnostics.toast("TekkFarm", "Panic key pressed, suite unloaded.", 8)
			end
		end)

		local rejoinOk, rejoinError = false, nil
		if current.PanicRejoin == true then
			pcall(function()
				rejoinOk, rejoinError = emergencyRejoin(current)
			end)
		end

		local entry = {
			at = time,
			player = playerName,
			reason = state.lastReason,
			disabled = #disabled,
			characterRestored = state.characterRestored == true,
			cameraRestored = state.cameraRestored == true,
			rejoin = rejoinOk == true,
			rejoinError = rejoinError,
		}
		pcall(recordAudit, entry, current)

		-- Release the stealth chat watches before the suite shuts down.
		pcall(function()
			if Ctx.Stealth and type(Ctx.Stealth.destroy) == "function" then
				Ctx.Stealth.destroy()
			end
		end)

		local handle = state.handle
		if type(handle) == "table" and type(handle.Stop) == "function" then
			pcall(handle.Stop)
		end

		Panic.disarm()
		return true
	end

	------------------------------------------------------------------
	-- Arm / disarm
	------------------------------------------------------------------

	Panic.disarm = function()
		state.pendingUntil = nil
		if state.connection then
			pcall(function()
				state.connection:Disconnect()
			end)
			state.connection = nil
		end
		state.armed = false
	end

	Panic.arm = function(handle)
		state.handle = handle
		Panic.disarm()

		local current = nil
		pcall(function()
			current = Ctx.Config.Get()
		end)
		state.key = configuredKey(current)
		-- Snapshot the camera before play starts; the trigger restores it
		-- only when PanicRestoreCamera is on.
		pcall(Panic.captureCamera)

		local ok, service = pcall(function()
			return game:GetService("UserInputService")
		end)
		if not ok or not service or not service.InputBegan then
			return false
		end

		local connected = pcall(function()
			state.connection = service.InputBegan:Connect(function(input, gameProcessed)
				if gameProcessed == true then
					return
				end
				if Ctx.state.panic == true then
					return
				end
				local live = nil
				pcall(function()
					live = Ctx.Config.Get()
				end)
				state.key = configuredKey(live or current)
				if matchesPanic(input, live or current) then
					local hold = holdTime(live or current)
					if hold > 0 and state.pendingUntil == nil then
						state.pendingUntil = currentTime() + hold
						state.countdowns = (state.countdowns or 0) + 1
						pcall(function()
							if Ctx.Diagnostics and type(Ctx.Diagnostics.toast) == "function" then
								Ctx.Diagnostics.toast("TekkFarm", "Press the panic key again within " .. string.format("%.1f", hold) .. "s to confirm.", 3)
							end
						end)
					else
						Panic.trigger()
					end
				end
			end)
		end)

		state.armed = connected and state.connection ~= nil
		return state.armed
	end

	Panic.isListening = function()
		return state.armed == true
	end

	return Panic
end
