--[[
	AOTR Suite :: Hub
	The user interface.

	The UI is built on Rayfield, which is vendored in vendor/source.lua,
	and falls back to the built in FallbackUI when Rayfield cannot open a
	window. Every control writes straight into the shared config table,
	and the config tab persists the changes to disk.

	Tabs are grouped by area: Combat, Raids, Shifter, Farming, Gacha/Gear,
	Macros, Visuals, Safety, Config and Diagnostics. The config tab also
	offers one click preset profiles, and keybinds are captured live.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Hub = {}

	local Rayfield = Ctx.Rayfield
	local Config = Ctx.Config

	local window = nil
	local profileDropdown = nil
	local statsParagraph = nil
	local gachaParagraph = nil
	local macroParagraph = nil
	local visualsParagraph = nil
	local telemetryParagraph = nil
	local saveTimer = 0
	local loopsStarted = false
	local newProfileName = ""
	local taskInputText = ""
	local selectedTask = 1
	local uiProvider = nil
	local listeningKey = nil
	local inputConnected = false
	local inputConnection = nil
	local configUnsubscribe = nil
	local hubStopped = false
	local loopGeneration = 0
	local keyButtons = {}
	local ownerParagraph = nil
	local refreshAdmin = nil
	local configReleaseArmedAt = 0
	local resetSettingsArmedAt = 0
	local resetSettingsButton = nil
	local deleteProfileArmedAt = 0
	local deleteProfileButton = nil
	local deleteProfileName = nil
	local adminInputs = {}

	-- Every control that mirrors a config value, so it can be refreshed.
	local bindings = {}

	------------------------------------------------------------------
	-- Control labels
	------------------------------------------------------------------
	-- Settings use short code names in the config file. The menu shows a
	-- readable title instead, so a control says what it does without the
	-- user having to know the internal key.

	local LABELS = {
		SpearBossOnly = "Spears On Bosses Only",
		NapeExtendSize = "Nape Extend Size",
		CritDamage = "Auto Crit Damage",
		AutoDodgeIgnoreTarget = "Dodge Ignores Target",
		TargetMaxDistance = "Max Target Distance",
		RaidTargetStick = "Target Stick Time",
		RaidWeakPointDamage = "Weak Point Damage",
		RaidStageAlerts = "Raid Stage Alerts",
		ShifterCycleMaxAttempts = "Shifter Cycle Max Attempts",
		ShifterMasteryDelay = "Mastery Pass Delay",
		WavesAnnounceWave = "Announce New Wave",
		WavesActionInterval = "Wave Action Interval",
		WavesBlessingMaxRolls = "Max Blessing Rolls",
		BoostBuyInterval = "Boost Shop Interval",
		BoostBuyLimit = "Boost Buy Limit",
		RollStopPause = "Pause After Stop",
		SalvageMinLevel = "Salvage Min Level",
		AutoStartFailLimit = "Auto Start Fail Limit",
		ClaimCooldown = "Claim Interval",
		MacroLoopDelay = "Loop Pass Delay",
		TaskLoopLimit = "Loop Limit",
		OptimizerScanInterval = "Effect Scan Interval",
		WatchdogErrorLimit = "Loop Error Limit",
		EspTracerBossesOnly = "Tracer Bosses Only",
		StealthHeatDecay = "Heat Decay",
		StealthHeatHopAt = "Hop At Heat",
		StealthAlertToast = "Alert Toasts",
		WebhookGlobalCooldown = "Alert Global Cooldown",
		WebhookKindCooldown = "Alert Kind Cooldown",
		PanicHistoryLimit = "Panic History Limit",
		AutoFarm = "Auto Farm",
		MultiHit = "Multi Hit",
		BossDamage = "Boss Hits",
		HitDistance = "Hit Range",
		ItemtoBuyWith = "Boost Currency",
		Kaitun = "Kaitun Loop",
		WebhookLink = "Webhook URL",
		RetreatHpPercent = "Retreat At HP %",
		RetreatRecoverPercent = "Return At HP %",
		TargetHysteresis = "Target Stickiness",
		MasteryFarm = "Farm Mastery",
		ThemeName = "Theme",
		HudVisible = "Show HUD",
		UiOpacity = "Menu Opacity",
		UiCompact = "Compact Rows",
		HudLock = "Lock HUD",
		EspMaxDistance = "ESP Range",
		WaveToDieAt = "Die At Wave",
		ProximityAction = "Nearby Player Action",
		PotatoMode = "Potato Mode",
		FpsCap = "FPS Cap",
		AutoPotatoFps = "Potato Below FPS",
		GcAggressive = "Aggressive Garbage Collection",
		WatchdogTimeout = "Stall Timeout",
		WatchdogMaxRestarts = "Max Restarts",
		DiagnosticsBuffer = "Log Buffer Size",
		AdminRemoteSpy = "Remote Spy",
		AdminSpyBuffer = "Spy Buffer Size",
		AdminTeleportOffset = "Teleport Offset",
		AdminConfirmRisky = "Confirm Risky Commands",
		AutoExec = "Auto Run On Teleport",
		RollSessionLimit = "Session Spin Limit",
		EspColorTitans = "Titan Color",
		EspColorBosses = "Boss Color",
		EspColorNapes = "Nape Color",
		EspColorDrops = "Drop Color",
		EspTracerColor = "Tracer Color",
		UiTooltips = "Show Tooltips",
		UiNotifyHistory = "Notification History",
		UiToastLimit = "Max Toasts",
		UiRememberLayout = "Remember Window Layout",
		UiWindowGeometry = "Saved Window Layout",
		HudShowBests = "HUD: Show Bests",
		HudShowTotals = "HUD: Show Totals",
		HudRememberPosition = "Remember HUD Position",
		HudPosition = "HUD Position",
		ProximityStaffOnly = "Only React To Staff",
		RollHistoryLimit = "Roll History Size",
		ChestBatchLimit = "Chests Per Pass",
		EquipSmartScore = "Smart Gear Score",
		EquipMaxPerPass = "Equip Per Pass",
		BattlePassAutoSweep = "Battle Pass Auto Sweep",
		RejoinTarget = "Rejoin Target",
		NextStagePolicy = "Next Stage Policy",
		DropSweepCount = "Drop Sweep Passes",
		HopOnLowPlayers = "Hop On Few Players",
		LobbyPreset = "Lobby Preset",
		MacroPlaybackMode = "Playback Order",
		MacroCheckpoint = "Save Macro Checkpoint",
		MacroRecordKeys = "Record Keys",
		MacroRecordActionsOnly = "Record Actions Only",
		MacroWaypointSpacing = "Waypoint Spacing",
		TaskTimeoutScale = "Timeout Scale",
		TaskPersistProgress = "Persist Queue Progress",
		ShifterTreePlan = "Skill Tree Plan",
		ShifterTreeMaxClicks = "Skill Tree Clicks",
		ShifterCustomStats = "Custom Stats",
		ShifterStatClicks = "Stat Clicks Per Pass",
		ShifterMasteryRetryLimit = "Mastery Retries",
		RaidHardenedWarn = "Hardened Warn Time",
		HopPingWeight = "Ping Weight",
		SalvageKeepKeywords = "Never Salvage Keywords",
	}

	local ACRONYM_MAP = {
		Esp = "ESP",
		Hud = "HUD",
		Ui = "UI",
		Afk = "AFK",
		Hp = "HP",
		Fps = "FPS",
		Fov = "FOV",
		Id = "ID",
		Ids = "IDs",
		Mb = "MB",
		Ms = "ms",
		Pvp = "PvP",
		Gc = "GC",
		Ram = "RAM",
	}
	local SMALL_WORDS = {
		On = true,
		Or = true,
		To = true,
		At = true,
		In = true,
		If = true,
		By = true,
		Per = true,
		With = true,
		For = true,
		And = true,
		The = true,
	}

	local function controlLabel(key)
		if LABELS[key] then
			return LABELS[key]
		end
		local spaced = string.gsub(key, "(%l)(%u)", "%1 %2")
		spaced = string.gsub(spaced, "(%u)(%u%l)", "%1 %2")
		local words = {}
		for word in string.gmatch(spaced, "%S+") do
			local acronym = ACRONYM_MAP[word]
			if acronym then
				table.insert(words, acronym)
			elseif #words > 0 and SMALL_WORDS[word] then
				table.insert(words, string.lower(word))
			else
				table.insert(words, word)
			end
		end
		return table.concat(words, " ")
	end

	------------------------------------------------------------------
	-- Helpers
	------------------------------------------------------------------

	local function settings()
		return Config.Get()
	end

	local function adminStatus()
		local Admin = Ctx.Admin
		if not Admin or type(Admin.status) ~= "function" then
			return { available = false, claimed = false, isOwner = false, reason = "the admin module is not available" }
		end
		local ok, status = pcall(Admin.status)
		if ok and type(status) == "table" then
			return status
		end
		return { available = false, claimed = false, isOwner = false, reason = "the owner status could not be read" }
	end

	local function ownerSummary()
		local status = adminStatus()
		if status.pinned then
			if status.isOwner then
				return string.format(
					"Owner: %s (ID %s). The Admin panel is pinned to this account.",
					tostring(status.ownerName or "?"),
					tostring(status.ownerUserId or "?")
				)
			end
			local pinnedText = type(status.pinnedIds) == "table" and table.concat(status.pinnedIds, ", ") or tostring(status.ownerUserId or "?")
			return string.format(
				"Locked to the pinned owners (IDs %s). The Admin panel stays hidden for this account.",
				pinnedText
			)
		end
		if status.available == false then
			return "Owner lock unavailable: " .. tostring(status.reason or "no file access") .. "."
		end
		if status.isOwner then
			return string.format(
				"Owner: %s (ID %s). The Admin tab is unlocked for this account.",
				tostring(status.ownerName or "?"),
				tostring(status.ownerUserId or "?")
			)
		elseif status.claimed then
			return string.format(
				"Locked to %s (ID %s). The Admin panel stays hidden for this account.",
				tostring(status.ownerName or "?"),
				tostring(status.ownerUserId or "?")
			)
		end
		local account = ""
		if status.localName then
			account = string.format(" (%s, ID %s)", tostring(status.localName), tostring(status.localUserId or "?"))
		end
		return "No owner is claimed. Claim the Admin panel for this account" .. account .. ". Only the claimed account can open the Admin tab."
	end

	local function notify(title, content, duration)
		local provider = uiProvider or Rayfield
		if not provider then
			return
		end
		pcall(function()
			provider:Notify({
				Title = title,
				Content = content,
				Duration = duration or 4,
			})
		end)
	end

	-- Schedules a save a moment after the last change, so dragging a
	-- slider does not write a hundred files.
	local function scheduleSave()
		if hubStopped then
			return
		end
		saveTimer = Util.now()
	end

	local function register(element, name, kind, extra)
		table.insert(bindings, {
			element = element,
			name = name,
			kind = kind,
			extra = extra,
		})
		return element
	end

	local function createToggle(tab, name, default, tooltip)
		local current = settings()[name]
		if current == nil then
			current = default or false
		end
		local element = tab:CreateToggle({
			Name = controlLabel(name),
			CurrentValue = current == true,
			Flag = "AOTR_" .. name,
			Tooltip = tooltip,
			Callback = function(value)
				Config.Set(name, value == true)
				scheduleSave()
			end,
		})
		return register(element, name, "toggle")
	end

	local function createDropdown(tab, name, options, default, after, tooltip)
		local current = settings()[name]
		if current == nil then
			current = default or options[1]
		end
		local element = tab:CreateDropdown({
			Name = controlLabel(name),
			Options = options,
			CurrentOption = { current },
			MultipleOptions = false,
			Flag = "AOTR_" .. name,
			Tooltip = tooltip,
			Callback = function(option)
				local value = type(option) == "table" and option[1] or option
				Config.Set(name, value)
				if type(after) == "function" then
					pcall(after, value)
				end
				scheduleSave()
			end,
		})
		return register(element, name, "dropdown")
	end

	local function createSlider(tab, name, range, increment, suffix, default, tooltip)
		local current = settings()[name]
		if type(current) ~= "number" then
			current = default or range[1]
		end
		local element = tab:CreateSlider({
			Name = controlLabel(name),
			Range = range,
			Increment = increment,
			Suffix = suffix,
			CurrentValue = current,
			Flag = "AOTR_" .. name,
			Tooltip = tooltip,
			Callback = function(value)
				Config.Set(name, value)
				scheduleSave()
			end,
		})
		return register(element, name, "slider", { min = range[1], max = range[2] })
	end

	local function createInput(tab, name, placeholder, default, tooltip, label, after)
		local current = settings()[name]
		if type(current) ~= "string" then
			current = default or ""
		end
		local element = tab:CreateInput({
			Name = label or controlLabel(name),
			CurrentValue = current,
			PlaceholderText = placeholder,
			RemoveTextAfterFocusLost = false,
			Flag = "AOTR_" .. name,
			Tooltip = tooltip,
			Callback = function(text)
				local value = tostring(text or "")
				Config.Set(name, value)
				scheduleSave()
				if type(after) == "function" then
					pcall(after, value)
				end
			end,
		})
		return register(element, name, "input")
	end

	-- A list of strings that is edited as one comma separated line.
	local function createListInput(tab, name, placeholder, tooltip)
		local current = settings()[name]
		if type(current) ~= "table" then
			current = {}
		end
		local element = tab:CreateInput({
			Name = controlLabel(name),
			CurrentValue = table.concat(current, ", "),
			PlaceholderText = placeholder,
			RemoveTextAfterFocusLost = false,
			Flag = "AOTR_" .. name,
			Tooltip = tooltip,
			Callback = function(text)
				local list = {}
				for piece in string.gmatch(tostring(text or ""), "([^,]+)") do
					local trimmed = piece:match("^%s*(.-)%s*$")
					if trimmed ~= "" then
						table.insert(list, trimmed)
					end
				end
				Config.Set(name, list)
				scheduleSave()
			end,
		})
		return register(element, name, "list")
	end

	local function createButton(tab, name, callback, tooltip)
		return tab:CreateButton({
			Name = name,
			Tooltip = tooltip,
			Callback = callback,
		})
	end

	local function setButtonName(element, newName)
		if element == nil then
			return
		end
		if type(element) == "table" and type(element.Set) == "function" then
			-- Rayfield buttons take a plain string. The built in buttons
			-- have a raw Text field and no Set method.
			local ok = pcall(element.Set, element, newName)
			if not ok then
				pcall(function()
					element.Text = newName
				end)
			end
		else
			pcall(function()
				element.Text = newName
			end)
		end
	end

	-- Calls a method of a module that may not be present yet.
	local function callModule(moduleName, method, ...)
		local module = Ctx[moduleName]
		if not module or type(module[method]) ~= "function" then
			notify("Unavailable", moduleName .. "." .. method .. " is not available.", 4)
			return false, nil
		end
		local ok, result = pcall(module[method], ...)
		if not ok then
			notify("Error", tostring(result), 5)
			return false, result
		end
		return true, result
	end

	------------------------------------------------------------------
	-- Keybinds
	------------------------------------------------------------------

	local function keyDisplayName(actionName)
		local keys = settings().Keybinds
		local value = type(keys) == "table" and keys[actionName] or nil
		return tostring(value or "None")
	end

	local function refreshKeyButtons()
		for action, element in pairs(keyButtons) do
			local state = listeningKey == action and "press a key..." or keyDisplayName(action)
			setButtonName(element, "Keybind: " .. action .. " [" .. state .. "]")
		end
	end

	local function createKeybind(tab, action, label, tooltip)
		local element = createButton(tab, "", function()
			listeningKey = action
			refreshKeyButtons()
			notify("Keybinds", "Press the new key for " .. label .. ". Escape cancels.", 3)
		end, tooltip)
		keyButtons[action] = element
		refreshKeyButtons()
		return element
	end

	------------------------------------------------------------------
	-- Presets
	------------------------------------------------------------------

	local PRESETS = {
		["Legit/Stealth"] = {
			AutoFarm = true,
			CombatEngine = "Nape Orbit",
			Humanizer = true,
			ProximityDetect = true,
			ProximityAction = "Pause",
			CameraSmooth = true,
			AutoCrit = false,
			AutoDodge = false,
			InfiniteSpears = false,
			DamageExtender = false,
			MultiHit = 3,
			AutoReload = true,
			AutoRefill = true,
			CombatCombo = false,
			LungeDodge = true,
			AutoParry = true,
			LowHpRetreat = true,
			TargetHysteresis = 15,
			ShifterEjectHp = 10,
			RaidEvacHold = 0.5,
			RaidSupplyMemory = true,
			RejoinBackoff = true,
			UiCompact = true,
			HudLock = true,
			EspCurrentTarget = true,
			EspMaxDistance = 1500,
			HumanizeMaxSpeed = 120,
			PanicRestoreCamera = true,
			MacroSpeed = 1,
			MacroSmooth = true,
			MacroSmoothTime = 0.3,
			TaskRetryLimit = 1,
			TaskContinueOnError = true,
			HumanizeBurstChance = 10,
			HumanizeBreakEvery = 20,
			HumanizeBreakLength = 20,
			ProximityStaffOnly = true,
			AutoDodgeIgnoreTarget = true,
			TargetMaxDistance = 1200,
			RollStopPause = 60,
		},
		["Speed-Farm"] = {
			AutoFarm = true,
			CombatEngine = "Aerial Dive",
			MultiHit = 9,
			OrbitVelocity = 240,
			OrbitRadius = 14,
			PredictionEnabled = true,
			AutoCrit = true,
			AutoReload = true,
			AutoRefill = true,
			CombatCombo = true,
			ComboLength = 6,
			ComboInterval = 0.25,
			LungeDodge = true,
			ThreatHorizon = 0.5,
			ShifterAuto = true,
			ShifterBurstOnAwaken = true,
			ShifterGaugePredict = true,
			ShifterTransformLead = 1.5,
			ShifterEjectHp = 20,
			UpgradePriority = "Lowest Rarity",
			HopPingCheck = true,
			MaxPing = 200,
			DropMagnetRadius = 150,
			MacroSpeed = 1.5,
			MacroSmooth = false,
			TaskRetryLimit = 1,
			TaskContinueOnError = true,
			HudLock = true,
			EspDistanceLabels = true,
			EspMaxDistance = 2000,
			PanicRestoreCamera = true,
			GasGuard = true,
			DashAssist = true,
			AutoSalvage = true,
			AutoUpgradeGear = true,
			AutoEquipBest = true,
			SalvageDupesOnly = true,
			EquipSmartScore = true,
			UpgradeStopLevel = 20,
			CritDamage = 700,
			AutoDodgeIgnoreTarget = true,
			RollStopPause = 10,
			LobbyPreset = "Speed Mission",
		},
		["Raid-Carry"] = {
			AutoFarm = true,
			RaidSolver = true,
			TargetPriority = "Smart",
			RaidWeakPointFirst = true,
			RaidDodge = true,
			RaidEvac = true,
			RaidMinionClear = true,
			MultiHit = 9,
			BossDamage = 9,
			LungeDodge = true,
			AutoParry = true,
			ParryWindow = 0.3,
			LowHpRetreat = true,
			RetreatHpPercent = 25,
			RetreatRecoverPercent = 55,
			RaidEnrageGuard = true,
			RaidEnrageHp = 25,
			RaidEnrageDistance = 40,
			RaidPhaseAlerts = true,
			RaidSupplyMemory = true,
			RaidSupplyCooldown = 15,
			RaidEvacHold = 0.6,
			RaidScanInterval = 0.15,
			ShifterBurstOnAwaken = true,
			ShifterGaugePredict = true,
			ShifterGaugeAt = 100,
			ShifterTransformLead = 2,
			MacroSpeed = 1,
			TaskRetryLimit = 2,
			TaskContinueOnError = true,
			HudLock = true,
			EspCurrentTarget = true,
			EspDistanceLabels = true,
			WaypointBeacon = true,
			PanicRestoreCamera = true,
			WebhookMentionOnRare = true,
			GasGuard = true,
			InfiniteStamina = true,
			CounterAttack = true,
			PredictionAccel = true,
			FinishTargetHp = 20,
			RaidStageMachine = true,
			RaidBossProfiles = true,
			RaidSmartEvac = true,
			RaidLeadDodge = true,
			ShifterAuto = true,
			ShifterCycle = true,
			ShifterSaveForBoss = true,
			ShifterBossScore = true,
			ShifterBossLockRange = 300,
			RaidTargetStick = 6,
			RaidWeakPointDamage = 900,
			RaidStageAlerts = true,
			CritDamage = 700,
			SpearBossOnly = true,
			AutoDodgeIgnoreTarget = true,
			LobbyPreset = "Hard Raid",
		},
		["Full-AFK"] = {
			AutoFarm = true,
			AfkLoop = true,
			AutoStart = true,
			Kaitun = true,
			AutoNextStage = true,
			AutoStillPlaying = true,
			AutoRejoin = true,
			AntiStuck = true,
			AutoCollectDrops = true,
			AutoReload = true,
			AutoRefill = true,
			LungeDodge = true,
			AutoParry = true,
			LowHpRetreat = true,
			TargetHysteresis = 15,
			ShifterBurstOnAwaken = true,
			ShifterGaugePredict = true,
			ShifterEjectHp = 15,
			ShifterTransformLead = 1.5,
			RollSessionLimit = 100,
			RejoinBackoff = true,
			RejoinMaxAttempts = 5,
			HopCooldown = 20,
			MacroSmooth = true,
			MacroSmoothTime = 0.25,
			TaskRetryLimit = 3,
			TaskContinueOnError = true,
			UiOpacity = 85,
			HudLock = true,
			EspMaxDistance = 1200,
			PanicRestoreCamera = true,
			WebhookMentionOnRare = true,
			AutoPotato = true,
			AutoPotatoFps = 40,
			AutoPotatoHold = 5,
			GcAggressive = false,
			WatchdogMaxRestarts = 5,
			WatchdogStallAlerts = true,
			DiagnosticsBuffer = 200,
			GasGuard = true,
			SmartHopScoring = true,
			HopAvoidVisited = true,
			IdleNudge = true,
			AdaptiveQuality = true,
			LodOptimize = true,
			WatchdogBackoff = true,
			WatchdogAutoRecover = true,
			TaskPersistProgress = true,
			WebhookSummary = true,
			RollSessionStats = true,
			BattlePassAutoSweep = true,
			ShifterAuto = true,
			ShifterCycle = true,
			AutoStartFailLimit = 5,
			ClaimCooldown = 5,
			MacroLoopDelay = 1,
			WatchdogErrorLimit = 10,
			PanicHistoryLimit = 20,
		},
		["Potato-AFK"] = {
			PotatoMode = 3,
			MemoryCleanup = true,
			AutoFarm = true,
			Kaitun = true,
			AfkLoop = true,
			HudVisible = false,
			TitanEsp = false,
			DropMagnetRadius = 60,
			HopPingCheck = true,
			MaxPing = 300,
			MacroSpeed = 1,
			MacroSmooth = false,
			TaskRetryLimit = 2,
			TaskContinueOnError = true,
			UiOpacity = 70,
			UiCompact = true,
			HudLock = true,
			EspMaxDistance = 800,
			PanicRestoreCamera = true,
			AutoPotato = true,
			AutoPotatoFps = 50,
			AutoPotatoHold = 3,
			GcAggressive = true,
			KeepEffects = {},
			WatchdogMaxRestarts = 3,
			WatchdogStallAlerts = false,
			SmartHopScoring = true,
			HopAvoidVisited = true,
			IdleNudge = true,
			RamGuard = true,
			RamLimitMb = 2500,
			AdaptiveQuality = true,
			LodOptimize = true,
			TerrainOptimize = true,
			LightingOptimize = true,
			AdaptiveQualityFps = 45,
			AdaptiveQualityHold = 2,
			TargetMaxDistance = 600,
			OptimizerScanInterval = 15,
			ClaimCooldown = 10,
			MacroLoopDelay = 1,
		},
	}

	local PRESET_ORDER = { "Legit/Stealth", "Speed-Farm", "Raid-Carry", "Full-AFK", "Potato-AFK" }

	local PRESET_HINTS = {
		["Legit/Stealth"] = "Low profile setup: humanizer, proximity pause, dodge, parry and retreat.",
		["Speed-Farm"] = "Fast farming: aerial dive combat, combo, shifter burst and auto salvage.",
		["Raid-Carry"] = "Raid focused: raid solver, weak points, enrage guard, dodges and counters.",
		["Full-AFK"] = "Hands off loop: auto start, next stage, rejoin, AFK loop, watchdogs and summaries.",
		["Potato-AFK"] = "Low end setup: potato mode 3, memory cleanup, no ESP and a small HUD.",
	}

	-- Read only views for tests and diagnostics.
	Hub.presetNames = PRESET_ORDER

	Hub.presetInfo = function(name)
		local preset = PRESETS[name]
		if not preset then
			return nil
		end
		return Util.deepCopy(preset)
	end

	-- Keys that at least one preset controls. Switching presets resets these
	-- to their defaults first, so a value from the previous preset never
	-- leaks into the new one. Settings no preset touches (webhook URL,
	-- keybinds, custom lists, promo codes) are left alone.
	local presetManagedKeys = nil
	local function managedKeys()
		if presetManagedKeys == nil then
			presetManagedKeys = {}
			for _, preset in pairs(PRESETS) do
				for key in pairs(preset) do
					presetManagedKeys[key] = true
				end
			end
		end
		return presetManagedKeys
	end

	local function presetValue(value)
		if type(value) == "table" then
			return Util.deepCopy(value)
		end
		return value
	end

	local function applyPreset(name)
		local preset = PRESETS[name]
		if not preset then
			return false
		end
		for key in pairs(managedKeys()) do
			if preset[key] == nil and Config.DEFAULTS[key] ~= nil then
				Config.Set(key, presetValue(Config.DEFAULTS[key]))
			end
		end
		for key, value in pairs(preset) do
			Config.Set(key, presetValue(value))
		end
		Hub.refresh()
		scheduleSave()
		pcall(function()
			Config.Save()
		end)
		notify("Preset", "Applied preset: " .. name, 4)
		return true
	end

	Hub.applyPreset = applyPreset

	------------------------------------------------------------------
	-- Refresh
	------------------------------------------------------------------

	-- Pushes the values of the active profile back into the controls.
	Hub.refresh = function()
		if hubStopped or window == nil then
			return
		end
		local current = settings()
		for _, binding in ipairs(bindings) do
			local value = current[binding.name]
			pcall(function()
				if binding.kind == "toggle" then
					binding.element:Set(value == true)
				elseif binding.kind == "slider" then
					if type(value) == "number" then
						local minimum = binding.extra and binding.extra.min or value
						local maximum = binding.extra and binding.extra.max or value
						binding.element:Set(Util.clamp(value, minimum, maximum))
					end
				elseif binding.kind == "input" then
					binding.element:Set(tostring(value or ""))
				elseif binding.kind == "list" then
					if type(value) == "table" then
						binding.element:Set(table.concat(value, ", "))
					end
				elseif binding.kind == "dropdown" then
					if type(value) == "string" then
						binding.element:Set({ value })
					end
				end
			end)
		end
		refreshKeyButtons()
	end

	------------------------------------------------------------------
	-- Build
	------------------------------------------------------------------

	Hub.build = function()
		-- A rebuild must never stack windows, listeners or refresh loops.
		if window ~= nil or inputConnection ~= nil then
			Hub.destroy()
		end
		hubStopped = false
		loopGeneration = loopGeneration + 1
		uiProvider = nil
		loopsStarted = false
		inputConnected = false
		listeningKey = nil
		saveTimer = 0
		keyButtons = {}
		bindings = {}
		profileDropdown = nil
		statsParagraph = nil
		gachaParagraph = nil
		macroParagraph = nil
		visualsParagraph = nil
		telemetryParagraph = nil
		ownerParagraph = nil
		refreshAdmin = nil
		configReleaseArmedAt = 0
		resetSettingsArmedAt = 0
		resetSettingsButton = nil
		deleteProfileArmedAt = 0
		deleteProfileButton = nil
		deleteProfileName = nil
		adminInputs = {}

		local windowSettings = {
			Name = "TekkFarm | Attack on Titan: Revolution",
			LoadingTitle = "TekkFarm",
			LoadingSubtitle = "Attack on Titan: Revolution",
			ConfigurationSaving = {
				Enabled = false,
			},
			KeySystem = false,
		}

		-- Rayfield loads its window from a Roblox asset, and a lot of
		-- executors block that call. When it fails the built in interface
		-- takes over so the suite is always visible.
		local created = nil
		if Rayfield then
			local ok, result = pcall(function()
				return Rayfield:CreateWindow(windowSettings)
			end)
			if ok and result then
				created = result
				uiProvider = Rayfield
			else
				Util.warn("Rayfield could not open a window:", tostring(result))
			end
		end

		if not created then
			Util.warn("using the built in interface")
			local Fallback = Ctx.FallbackUI
			created = Fallback:CreateWindow(windowSettings)
			uiProvider = Fallback
		end

		window = created

		--------------------------------------------------------------
		-- Tab: Combat
		--------------------------------------------------------------
		local combat = window:CreateTab("Combat", 0)
		combat:CreateSection("Combat")
		createSlider(combat, "MultiHit", { 1, 10 }, 1, " targets", 9, "Targets touched by one swing.")
		createSlider(combat, "BossDamage", { 0, 20 }, 1, " hits", 9, "Extra hitbox registrations on bosses.")
		createToggle(combat, "DamageExtender", false, "Scale the registered hitbox damage.")
		createSlider(combat, "DamageMultiplier", { 1, 50 }, 1, "x", 3, "Multiplier used by Damage Extender.")
		createToggle(combat, "InfiniteSpears", false, "Refill spear ammo before each burst.")
		createToggle(combat, "SpearBossOnly", false, "Use spears only on bosses.")
		createToggle(combat, "AutoUseSkills", false, "Cast equipped skills when off cooldown.")
		createToggle(combat, "NapeExtend", false, "Enlarge nape hitboxes for more reliable hits.")
		createSlider(combat, "NapeExtendSize", { 8, 32 }, 1, " studs", 12, "Nape size in studs used by Nape Extend.")

		combat:CreateSection("Combat engine")
		createDropdown(combat, "CombatEngine", { "Classic", "Nape Orbit", "Behind-Neck Lock", "Bezier Strike", "Hit and Run", "Aerial Dive" }, "Classic", nil, "Movement pattern used around the target.")
		createSlider(combat, "OrbitRadius", { 5, 80 }, 1, " studs", 18, "Distance kept from the nape while orbiting.")
		createSlider(combat, "OrbitElevation", { 0, 120 }, 2, " studs", 12, "Height above the nape.")
		createSlider(combat, "OrbitPitch", { -45, 45 }, 1, " deg", 0, "Pitch offset of the orbit plane.")
		createSlider(combat, "OrbitVelocity", { 40, 600 }, 10, " speed", 140, "Speed of the orbit motion.")
		createSlider(combat, "StrafeSpeed", { 20, 600 }, 10, " speed", 120, "Sideways speed used when dodging.")
		createToggle(combat, "PredictionEnabled", true, "Lead the target using its velocity.")
		createSlider(combat, "PredictionLead", { 0, 1 }, 0.05, " s", 0.15, "Seconds of velocity prediction.")
		createToggle(combat, "AutoCrit", false, "Register a critical hitbox at the right moment.")
		createSlider(combat, "CritWindow", { 0.1, 2 }, 0.05, " s", 0.35, "Timing window for auto crit.")
		createSlider(combat, "CritDamage", { 100, 5000 }, 50, "", 500, "Hitbox damage used by Auto Crit.")
		createToggle(combat, "AutoDodge", false, "Strafe away when a titan is in reach.")
		createSlider(combat, "DodgeRange", { 5, 120 }, 1, " studs", 28, "Danger distance that triggers a dodge.")
		createToggle(combat, "AutoDodgeIgnoreTarget", false, "Do not dodge away from the titan you are attacking.")
		createToggle(combat, "AntiRagdoll", true, "Recover automatically from a ragdoll state.")
		createToggle(combat, "FallProtection", true, "Limit fall speed before landing.")
		createToggle(combat, "AutoBladeSwap", false, "Reload the next blade set when one breaks.")

		combat:CreateSection("Combo & survival", true)
		createToggle(combat, "CombatCombo", false, "Enable the combo rhythm chain (slash, spear, power slash).")
		createSlider(combat, "ComboLength", { 1, 8 }, 1, " actions", 4)
		createSlider(combat, "ComboInterval", { 0.15, 2 }, 0.05, " s", 0.35)
		createSlider(combat, "TargetHysteresis", { 0, 200 }, 5, " studs", 0, "0 = off. Keep the current target until another one is better by this margin.")
		createToggle(combat, "LungeDodge", false, "Evade titan lunges predicted from velocity.")
		createSlider(combat, "ThreatHorizon", { 0.1, 2 }, 0.05, " s", 0.6)
		createToggle(combat, "AutoParry", false, "Counter a lunge inside the parry window.")
		createSlider(combat, "ParryWindow", { 0.05, 0.6 }, 0.05, " s", 0.25)
		createToggle(combat, "LowHpRetreat", false, "Back away while health is low.")
		createSlider(combat, "RetreatHpPercent", { 5, 90 }, 1, " %", 30)
		createSlider(combat, "RetreatRecoverPercent", { 5, 100 }, 1, " %", 55)

		combat:CreateSection("Survival & counters", true)
		createToggle(combat, "GasGuard", false, "Refill or leave gas when the gas meter drops.")
		createSlider(combat, "GasRefillPercent", { 5, 60 }, 5, " %", 20, "Gas percent that triggers a refill.")
		createToggle(combat, "InfiniteStamina", false, "Keep stamina refilled while moving.")
		createToggle(combat, "DashAssist", false, "Add a short dash burst toward the target.")
		createSlider(combat, "DashBoost", { 50, 600 }, 10, " speed", 200, "Extra speed used by dash assist.")
		createToggle(combat, "CounterAttack", false, "Strike back after a parry or a blocked lunge.")
		createSlider(combat, "CounterWindow", { 0.1, 1.5 }, 0.05, " s", 0.45, "Time window for a counter attack.")
		createSlider(combat, "CounterDamage", { 100, 2000 }, 50, "", 600, "Hitbox damage used by the counter attack.")
		createToggle(combat, "PredictionAccel", false, "Add target acceleration to the prediction.")
		createSlider(combat, "PredictionMaxLead", { 0, 0.5 }, 0.05, " s", 0.3, "Maximum lead time with acceleration prediction.")
		createDropdown(combat, "OrbitDirection", { "Auto", "Clockwise", "Counter-Clockwise" }, "Auto", nil, "Orbit direction around the target.")
		createSlider(combat, "OrbitFlipInterval", { 0, 30 }, 1, " s", 0, "Flip the orbit direction after this many seconds. 0 = off.")
		createSlider(combat, "FinishTargetHp", { 0, 60 }, 5, " %", 0, "Stay on a target below this health percent until it dies. 0 = off.")

		--------------------------------------------------------------
		-- Tab: Raids
		--------------------------------------------------------------
		local raids = window:CreateTab("Raids", 0)
		raids:CreateSection("Raid solver")
		createToggle(raids, "RaidSolver", false, "Enable the raid state machine.")
		createToggle(raids, "RaidDodge", true, "Dodge incoming projectiles and boulders.")
		createToggle(raids, "RaidEvac", true, "Leave danger zones before they explode.")
		createToggle(raids, "RaidWeakPointFirst", true, "Target weak points while bosses are hardened.")
		createToggle(raids, "RaidMinionClear", true, "Clear minions before focusing the boss.")
		createSlider(raids, "RaidMinionThreshold", { 1, 20 }, 1, "", 3, "Minions needed to switch to add clearing.")
		createSlider(raids, "RaidMinionRadius", { 30, 500 }, 10, " studs", 120, "Search radius for minions.")
		createSlider(raids, "RaidDangerRadius", { 10, 200 }, 5, " studs", 45, "Danger zone radius to avoid.")
		createSlider(raids, "RaidDodgeSpeed", { 50, 600 }, 10, " speed", 180, "Speed of the dodge movement.")
		createSlider(raids, "RaidEvacSpeed", { 50, 800 }, 10, " speed", 220, "Speed of the evacuation movement.")
		createToggle(raids, "RaidAutoSupply", true, "Route to a supply station when blades break.")

		raids:CreateSection("Boss phases & supply", true)
		createToggle(raids, "RaidEnrageGuard", false, "Kite a boss below the enrage health threshold.")
		createSlider(raids, "RaidEnrageHp", { 5, 95 }, 5, " %", 30)
		createSlider(raids, "RaidEnrageDistance", { 10, 120 }, 2, " studs", 36)
		createToggle(raids, "RaidPhaseAlerts", false, "Announce boss phase changes.")
		createSlider(raids, "RaidPhaseAlertCooldown", { 3, 60 }, 1, " s", 15)
		createToggle(raids, "RaidSupplyMemory", false, "Cache supply stations and route to the nearest one.")
		createSlider(raids, "RaidSupplyCooldown", { 0, 120 }, 5, " s", 5)
		createSlider(raids, "RaidSupplyRange", { 4, 80 }, 1, " studs", 10)
		createSlider(raids, "RaidEvacHold", { 0, 5 }, 0.5, " s", 0)
		createSlider(raids, "RaidScanInterval", { 0.05, 1 }, 0.05, " s", 0.2)

		raids:CreateSection("Advanced solver", true)
		createToggle(raids, "RaidStageMachine", false, "Track the raid stage and pick the right action for each stage.")
		createToggle(raids, "RaidBossProfiles", false, "Read the boss kind and use its weak points.")
		createSlider(raids, "RaidBurstWindow", { 1, 10 }, 0.5, " s", 4, "Burst window after a boss is staggered.")
		createDropdown(raids, "RaidWeakPointOrder", { "Default", "Core First", "Limbs First" }, "Default", nil, "Order used to clear weak points.")
		createSlider(raids, "RaidColossalRadius", { 1, 2 }, 0.05, "x", 1.3, "Radius multiplier for colossal weak points.")
		createSlider(raids, "RaidAberrantRange", { 5, 80 }, 1, " studs", 25, "Range kept from an aberrant boss.")
		createToggle(raids, "RaidSmartEvac", false, "Choose the evacuation direction with the most room.")
		createToggle(raids, "RaidLeadDodge", false, "Lead the dodge using the projectile velocity.")
		createSlider(raids, "RaidLeadTime", { 0.1, 1.5 }, 0.05, " s", 0.4, "Lead time for the lead dodge.")
		createToggle(raids, "RaidEscortDefense", false, "Stay near and defend the escort target.")
		createSlider(raids, "RaidEscortRadius", { 30, 400 }, 10, " studs", 120, "Radius around the escort target to defend.")
		createToggle(raids, "RaidWaveTracker", false, "Track waves and remaining titans.")
		createToggle(raids, "RaidMechanicTimers", false, "Show timers for raid mechanics.")
		createSlider(raids, "RaidHardenedWarn", { 3, 60 }, 1, " s", 12, "Warn this many seconds before a boss hardens.")
		createDropdown(raids, "RaidSupplyChoice", { "Nearest", "Safest" }, "Nearest", nil, "Supply station choice.")
		createSlider(raids, "RaidTargetStick", { 0, 15 }, 0.5, " s", 0, "Keep the same raid target this long. 0 = off.")
		createSlider(raids, "RaidWeakPointDamage", { 50, 5000 }, 50, "", 500, "Hitbox damage used on weak points.")
		createToggle(raids, "RaidStageAlerts", false, "Announce raid stage changes.")

		raids:CreateSection("Auto Start")
		createToggle(raids, "AutoStart", false)
		createDropdown(raids, "AutoStartType", { "Missions", "Raids" }, "Missions")
		createDropdown(raids, "AutoStartMap", {
			"Shiganshina",
			"Trost",
			"Outskirts",
			"Giant Forest",
			"Utgard",
			"Docks",
			"Stohess",
			"Chapel",
		}, "Shiganshina")
		createDropdown(raids, "AutoStartObjective", { "Breach", "Skirmish", "Protect", "Clear" }, "Breach")
		local difficultyNames = {}
		for _, entry in ipairs(Config.DIFFICULTIES) do
			table.insert(difficultyNames, entry.name)
		end
		createDropdown(raids, "AutoStartDifficulty", difficultyNames, "Hardest (w/ Freedom)")
		createListInput(raids, "AutoStartModifiers", "Nightmare, Oddball, Fog")
		createToggle(raids, "PlayBoostedMap", false)
		createToggle(raids, "Kaitun", false, "Auto play loop: starts sessions and farms without turning Auto Farm or Auto Start on.")
		createToggle(raids, "AutoReturn", false)
		createSlider(raids, "ReturnAmount", { 1, 100 }, 1, " missions", 15)
		createSlider(raids, "AutoStartFailLimit", { 0, 20 }, 1, " fails", 0, "Stop trying to start after this many failures in a row. 0 = off.")

		raids:CreateSection("Waves", true)
		createToggle(raids, "TargetBoss", false)
		createToggle(raids, "WavesAutoSkip", false)
		createToggle(raids, "WavesRollBlessing", false)
		createToggle(raids, "WavesAutoUpgrade", false)
		createToggle(raids, "WavesBuyUpgrades", false)
		createToggle(raids, "WavesGetCrates", false)
		createToggle(raids, "AutoWaveDie", false)
		createSlider(raids, "WaveToDieAt", { 0, 100 }, 1, "", 0)
		createListInput(raids, "WavesUpgradesToBuy", "Damage, Speed")
		createSlider(raids, "WavesBlessingMaxRolls", { 0, 50 }, 1, " rolls", 0, "Stop blessing rerolls after this many per wave session. 0 = unlimited.")
		createSlider(raids, "WavesActionInterval", { 0.3, 5 }, 0.1, " s", 0.6, "Seconds between wave actions.")
		createToggle(raids, "WavesAnnounceWave", false, "Announce each new wave.")

		--------------------------------------------------------------
		-- Tab: Shifter
		--------------------------------------------------------------
		local shifter = window:CreateTab("Shifter", 0)
		shifter:CreateSection("Titan shifter")
		createToggle(shifter, "ShifterAuto", false, "Automate the shifter form.")
		createSlider(shifter, "ShifterTransformAt", { 5, 95 }, 5, "%", 65, "Health percent that triggers a transform.")
		createListInput(shifter, "ShifterSkillQueue", "Skill 1, Skill 2, Skill 3, Skill 4")
		createToggle(shifter, "ShifterAutoEject", false)
		createSlider(shifter, "ShifterEjectAt", { 5, 95 }, 5, "%", 25, "Health percent that triggers an eject.")
		createToggle(shifter, "ShifterBossLock", true)
		createDropdown(shifter, "StatPreset", { "Full DMG", "Balanced", "Crit/Speed", "Tank", "Speed" }, "Balanced")
		createToggle(shifter, "AutoStatDistribute", false)
		createToggle(shifter, "AutoAwakening", false)
		createToggle(shifter, "AutoResonance", false)
		createToggle(shifter, "MasteryFarm", false)

		shifter:CreateSection("Shifter mastery", true)
		createToggle(shifter, "ShifterBurstOnAwaken", false, "Fire every ready skill right after awakening or resonance.")
		createToggle(shifter, "ShifterGaugePredict", false, "Read the titan gauge and transform before it fills.")
		createSlider(shifter, "ShifterGaugeAt", { 1, 100 }, 1, "%", 100)
		createSlider(shifter, "ShifterTransformLead", { 0, 10 }, 0.25, " s", 1)
		createSlider(shifter, "ShifterEjectHp", { 0, 100 }, 5, "%", 0, "Eject when titan-form health drops to this percent. 0 disables.")

		shifter:CreateSection("Prestige")
		createToggle(shifter, "AutoPrestige", false)
		createSlider(shifter, "PrestigeToStopAt", { 1, 50 }, 1, "", 5)

		shifter:CreateSection("Skill tree", true)
		createToggle(shifter, "AutoSkillTree", false)
		createDropdown(shifter, "LeftPath", { "Skill Cooldown", "Damage", "Damage Reduction", "Health" }, "Skill Cooldown")
		createDropdown(shifter, "MiddlePath", { "Skill Cooldown", "Damage", "Damage Reduction", "Health" }, "Damage")
		createDropdown(shifter, "RightPath", { "Skill Cooldown", "Damage", "Damage Reduction", "Health" }, "Damage Reduction")
		createDropdown(shifter, "PathPriority", { "Left", "Middle", "Right" }, "Middle")

		shifter:CreateSection("Cycle & masteries", true)
		createToggle(shifter, "ShifterCycle", false, "Transform, burst, eject and repeat.")
		createSlider(shifter, "ShifterCycleDelay", { 1, 60 }, 1, " s", 6, "Delay between shifter cycles.")
		createListInput(shifter, "ShifterOpener", "Skill 2, Skill 4", "Skills used right after a transform.")
		createToggle(shifter, "ShifterSaveForBoss", false, "Save the titan form for a boss.")
		createSlider(shifter, "ShifterBossPhaseHp", { 5, 95 }, 5, " %", 50, "Boss health percent that unlocks the saved form.")
		createToggle(shifter, "ShifterBossScore", false, "Score targets and prefer bosses.")
		createSlider(shifter, "ShifterBossLockRange", { 0, 1500 }, 50, " studs", 0, "Boss lock range. 0 = off.")
		createDropdown(shifter, "ShifterTreePlan", { "Path Priority", "Round Robin", "Even Split", "Focus First" }, "Path Priority", nil, "How skill tree clicks are shared.")
		createSlider(shifter, "ShifterTreeMaxClicks", { 1, 12 }, 1, "", 4, "Maximum skill tree clicks per pass.")
		createListInput(shifter, "ShifterCustomStats", "Damage, Health", "Stat names for the custom stat preset.")
		createSlider(shifter, "ShifterStatClicks", { 1, 10 }, 1, "", 3, "Stat clicks per pass for the custom preset.")
		createSlider(shifter, "ShifterMasteryRetryLimit", { 0, 500 }, 10, "", 0, "Mastery retry limit. 0 = unlimited.")
		createSlider(shifter, "ShifterMasteryDelay", { 1, 30 }, 1, " s", 3, "Seconds between mastery passes.")
		createSlider(shifter, "ShifterCycleMaxAttempts", { 0, 50 }, 1, "", 0, "Stop a shifter cycle after this many transform attempts. 0 = unlimited.")
		createToggle(shifter, "ShifterComboTrigger", false, "Start the opener combo after an awakening or resonance.")
		createSlider(shifter, "ShifterComboWindow", { 1, 30 }, 1, " s", 8, "Time window for the combo trigger.")

		--------------------------------------------------------------
		-- Tab: Farming
		--------------------------------------------------------------
		local farm = window:CreateTab("Farming", 0)
		farm:CreateSection("Farming")
		createToggle(farm, "AutoFarm", false)
		createDropdown(farm, "FarmMethod", { "Blade", "Hover", "Teleport" }, "Blade")
		createDropdown(farm, "TargetPriority", { "Closest", "Bosses First", "Crawlers & Abnormals", "Lowest HP", "Smart" }, "Closest")
		createToggle(farm, "DisableHovering", false)
		createToggle(farm, "TeleportTitans", false)
		createSlider(farm, "HoverHeight", { 0, 600 }, 5, " studs", 265)
		createSlider(farm, "HoverSpeed", { 500, 8000 }, 100, "", 3000)
		createSlider(farm, "BehindNapeDistance", { 0, 20 }, 0.5, " studs", 2)
		createSlider(farm, "HitDistance", { 50, 2000 }, 50, " studs", 1000)
		createSlider(farm, "TargetMaxDistance", { 0, 2000 }, 50, " studs", 0, "Ignore titans farther than this. 0 = off.")

		farm:CreateSection("Reload & Refill")
		createToggle(farm, "AutoReload", false)
		createDropdown(farm, "ReloadStation", { "Safest", "Nearest" }, "Safest")
		createToggle(farm, "AutoRefill", false)
		local safetyValue = settings().SafetyTime
		if type(safetyValue) ~= "number" then
			safetyValue = 30
		end
		local safetySlider = farm:CreateSlider({
			Name = "Safety Time",
			Range = { 30, 600 },
			Increment = 5,
			Suffix = " s",
			CurrentValue = math.max(30, safetyValue),
			Flag = "AOTR_SafetyTime",
			Tooltip = "Minimum mission timer is 30 seconds.",
			Callback = function(value)
				-- The mission timer never goes below 30 seconds.
				Config.Set("SafetyTime", math.max(30, value))
				scheduleSave()
			end,
		})
		register(safetySlider, "SafetyTime", "slider", { min = 30, max = 600 })
		farm:CreateParagraph({
			Title = "Minimum mission timer is 30 seconds.",
			Content = "The suite leaves a mission only after the real mission timer passed the value above.",
		})

		farm:CreateSection("Rewards")
		createToggle(farm, "ClaimAchievements", false)
		createToggle(farm, "ClaimQuests", false)
		createToggle(farm, "ClaimBattlePass", true)
		farm:CreateParagraph({
			Title = "Auto Claim Daily Reward",
			Content = "Always active. There is no toggle for it.",
		})
		createToggle(farm, "BuyBoosts", false)
		createDropdown(farm, "ItemtoBuyWith", Config.CURRENCIES, "Canes")
		createListInput(farm, "Boosts", "2x Gold Boost [2h], 2x XP Boost [1h]")
		createSlider(farm, "BoostBuyInterval", { 2, 120 }, 1, " s", 5, "Seconds between boost shop passes.")
		createSlider(farm, "BoostBuyLimit", { 0, 999 }, 1, "", 0, "Stop buying boosts after this many in one session. 0 = unlimited.")
		createSlider(farm, "ClaimCooldown", { 1, 60 }, 1, " s", 3, "Seconds between claim passes.")

		farm:CreateSection("Server hop & lobby", true)
		createToggle(farm, "SmartHopScoring", false, "Score servers before hopping.")
		createSlider(farm, "HopPingWeight", { 0, 10 }, 1, "", 1, "Ping weight in the server score.")
		createToggle(farm, "HopAvoidVisited", false, "Skip servers visited recently.")
		createSlider(farm, "HopBlacklistMinutes", { 1, 120 }, 1, " min", 15, "Minutes a visited server stays on the list.")
		createSlider(farm, "HopBlacklistSize", { 1, 50 }, 1, "", 12, "Number of visited servers kept.")
		createDropdown(farm, "RejoinTarget", { "Public Server", "Private Server If Set", "Best Server" }, "Public Server", nil, "Server used when rejoining.")
		createDropdown(farm, "NextStagePolicy", { "Next Then Retry", "Always Next", "Always Retry", "Stop If No Next" }, "Next Then Retry", nil, "What to do when a stage ends.")
		createSlider(farm, "DropSweepCount", { 1, 5 }, 1, "", 1, "Drop sweep passes per collect.")
		createSlider(farm, "DropMagnetStrength", { 50, 400 }, 10, "", 90, "Pull strength for drop collection.")
		createToggle(farm, "IdleNudge", false, "Nudge the character after a long idle time.")
		createSlider(farm, "IdleNudgeInterval", { 30, 300 }, 10, " s", 120, "Seconds between idle nudges.")
		createToggle(farm, "HopOnLowPlayers", false, "Hop when the server has too few players.")
		createSlider(farm, "HopMinPlayers", { 0, 20 }, 1, "", 0, "Minimum player count before a hop.")
		createDropdown(farm, "LobbyPreset", { "Custom", "Speed Mission", "Hard Raid", "Chill Mission" }, "Custom", nil, "Lobby preset applied by Auto Start.")

		--------------------------------------------------------------
		-- Tab: Gacha/Gear
		--------------------------------------------------------------
		local gacha = window:CreateTab("Gacha/Gear", 0)
		gacha:CreateSection("Quests & rewards")
		createToggle(gacha, "AutoQuests", false, "Claim finished daily, weekly, story and side quests.")
		createListInput(gacha, "QuestCategories", "Daily, Weekly, Story, Side")
		createToggle(gacha, "AutoEventRewards", false)
		createToggle(gacha, "AutoPromoCodes", false)
		createListInput(gacha, "PromoCodes", "CODE1, CODE2")

		gacha:CreateSection("Chests & salvage")
		createToggle(gacha, "AutoOpenChests", false)
		createToggle(gacha, "AutoSalvage", false)
		createListInput(gacha, "SalvageRarities", "Common, Uncommon")
		createListInput(gacha, "SalvageKeepKeywords", "Lucky Charm, Event")

		gacha:CreateSection("Spins")
		createToggle(gacha, "AutoRoll", false, "Roll until a stop keyword is found.")
		createListInput(gacha, "RollStopKeywords", "Mythical, Legendary, Artifact")
		createListInput(gacha, "RollStopFamilies", "target family names")
		createListInput(gacha, "RollStopClans", "target clan names")
		createListInput(gacha, "RollStopMemories", "Speed Memory, ...")
		createSlider(gacha, "RollMaxSpins", { 1, 500 }, 1, " spins", 50)
		createSlider(gacha, "RollSessionLimit", { 0, 500 }, 5, " spins", 0, "Stop Auto Roll after this many spins in one AutoRoll session. 0 = off.")
		createSlider(gacha, "RollStopPause", { 0, 600 }, 5, " s", 30, "Pause after a roll stop match before rolling again.")
		createButton(gacha, "Stop auto roll now", function()
			Config.Set("AutoRoll", false)
			Hub.refresh()
			scheduleSave()
			notify("Gacha", "Auto roll stopped.", 3)
		end)
		gachaParagraph = gacha:CreateParagraph({
			Title = "Gacha & Gear status",
			Content = "waiting for data",
		})

		gacha:CreateSection("Gear")
		createToggle(gacha, "AutoCraft", false)
		createToggle(gacha, "AutoUpgradeGear", false)
		createToggle(gacha, "AutoEquipBest", false)
		createDropdown(gacha, "UpgradePriority", { "Lowest Rarity", "Highest Rarity" }, "Lowest Rarity", nil, "Rarity order for the upgrade pass.")
		createButton(gacha, "Equip best loadout now", function()
			local ok, count = callModule("Economy", "runOnce", "equip")
			if ok then
				notify("Gear", "Equip actions: " .. tostring(count or 0), 3)
			end
		end)
		createButton(gacha, "Salvage junk now", function()
			local ok, count = callModule("Economy", "runOnce", "salvage")
			if ok then
				notify("Gear", "Salvage actions: " .. tostring(count or 0), 3)
			end
		end)

		gacha:CreateSection("Automation limits", true)
		createToggle(gacha, "RollSessionStats", false, "Keep roll statistics for each Auto Roll session.")
		createSlider(gacha, "RollHistoryLimit", { 0, 200 }, 10, " entries", 50, "Roll results kept in history. 0 = off.")
		createSlider(gacha, "ChestBatchLimit", { 1, 50 }, 1, "", 8, "Maximum chests opened per pass.")
		createListInput(gacha, "ChestStopKeywords", "Mythical, Secret", "Stop opening chests when one of these is found.")
		createToggle(gacha, "SalvageDupesOnly", false, "Salvage duplicate items only.")
		createSlider(gacha, "SalvageMaxPerPass", { 1, 30 }, 1, "", 8, "Maximum salvage actions per pass.")
		createSlider(gacha, "SalvageMinLevel", { 0, 50 }, 1, "", 0, "Never salvage items at or above this level. 0 = off.")
		createSlider(gacha, "UpgradeMaxPerPass", { 1, 30 }, 1, "", 6, "Maximum upgrade actions per pass.")
		createSlider(gacha, "UpgradeStopLevel", { 0, 50 }, 1, "", 0, "Stop upgrading at this level. 0 = off.")
		createToggle(gacha, "EquipSmartScore", false, "Equip gear by a computed score.")
		createSlider(gacha, "EquipMaxPerPass", { 1, 24 }, 1, "", 6, "Maximum equip actions per pass.")
		createDropdown(gacha, "ClaimOrder", { "Default", "Battle Pass First", "Daily First", "Achievements First" }, "Default", nil, "Order used to claim rewards.")
		createToggle(gacha, "BattlePassAutoSweep", false, "Claim all ready battle pass rewards in one pass.")

		--------------------------------------------------------------
		-- Tab: Macros
		--------------------------------------------------------------
		local macros = window:CreateTab("Macros", 0)
		macros:CreateSection("Macro recorder")
		createInput(macros, "ActiveMacro", "route name", "", "Name of the macro to record or play.")
		createToggle(macros, "MacroLoop", false, "Loop the macro until stopped.")
		createSlider(macros, "MacroSpeed", { 0.25, 4 }, 0.05, "x", 1, "Playback speed of recorded macros.")
		createSlider(macros, "MacroLoopDelay", { 0, 60 }, 1, " s", 0, "Pause between macro loop passes.")
		createToggle(macros, "MacroSmooth", false, "Glide between waypoints instead of jumping.")
		createSlider(macros, "MacroSmoothTime", { 0.05, 2 }, 0.05, " s", 0.25)
		createButton(macros, "Start recording", function()
			local name = Util.sanitizeName(settings().ActiveMacro ~= "" and settings().ActiveMacro or "route")
			local ok = callModule("MacroRecorder", "startRecording", name)
			if ok then
				notify("Macro", "Recording: " .. name, 3)
			end
		end)
		createButton(macros, "Stop recording", function()
			local ok = callModule("MacroRecorder", "stopRecording")
			if ok then
				notify("Macro", "Recording stopped and saved.", 3)
			end
		end)
		createButton(macros, "Play active macro", function()
			local name = tostring(settings().ActiveMacro or "")
			if name == "" then
				notify("Macro", "Set ActiveMacro to a macro name first.", 4)
				return
			end
			local ok = callModule("MacroRecorder", "play", name, nil)
			if ok then
				notify("Macro", "Playing: " .. name, 3)
			end
		end)
		createButton(macros, "Stop playback", function()
			local ok = callModule("MacroRecorder", "stop")
			if ok then
				notify("Macro", "Playback stopped.", 3)
			end
		end)
		createButton(macros, "Delete active macro", function()
			local name = tostring(settings().ActiveMacro or "")
			if name == "" then
				notify("Macro", "Set ActiveMacro to a macro name first.", 4)
				return
			end
			local ok = callModule("MacroRecorder", "delete", name)
			if ok then
				notify("Macro", "Deleted: " .. name, 3)
			end
		end)

		macros:CreateSection("Task sequencer")
		local taskInput = macros:CreateInput({
			Name = "New task",
			CurrentValue = "",
			PlaceholderText = "Raids:10, Claim, Roll, Hop",
			RemoveTextAfterFocusLost = false,
			Flag = "AOTR_TaskInput",
			Tooltip = "Format: Claim, Quests, Events, Promo, Chests, Roll, Craft, Equip, Raids:<n>, Missions:<n>, Macro:<name>, Hop, Wait:<seconds>, Reload, Webhook, Stop. Conditions: If:<Setting> or IfNot:<Setting> gate the next step. Groups: Repeat:<n>:<Task>, Parallel:<A>|<B>, and @<seconds> sets a task timeout.",
			Callback = function(text)
				taskInputText = tostring(text or "")
			end,
		})
		createButton(macros, "Add task from box", function()
			local text = tostring(taskInputText or ""):match("^%s*(.-)%s*$")
			if text == "" then
				notify("Sequencer", "Type a task name in the New task box first.", 4)
				return
			end
			local ok = callModule("TaskSequencer", "addTask", text)
			if ok then
				taskInputText = ""
				pcall(function()
					taskInput:Set("")
				end)
				notify("Sequencer", "Added task: " .. text, 3)
			end
		end)
		createButton(macros, "Clear queue", function()
			callModule("TaskSequencer", "setQueue", {})
			notify("Sequencer", "Queue cleared.", 3)
		end)
		createButton(macros, "Select next task", function()
			selectedTask = selectedTask + 1
			notify("Sequencer", "Selected task index: " .. tostring(selectedTask), 2)
		end)
		createButton(macros, "Move selected task up", function()
			callModule("TaskSequencer", "moveTask", selectedTask, -1)
		end)
		createButton(macros, "Move selected task down", function()
			callModule("TaskSequencer", "moveTask", selectedTask, 1)
		end)
		createButton(macros, "Remove selected task", function()
			callModule("TaskSequencer", "removeTask", selectedTask)
		end)
		createButton(macros, "Start queue", function()
			local calledOk, started = callModule("TaskSequencer", "start")
			if calledOk and started then
				notify("Sequencer", "Queue started.", 3)
			elseif calledOk then
				local reason = nil
				pcall(function()
					reason = Ctx.TaskSequencer.state and Ctx.TaskSequencer.state.lastError
				end)
				notify("Sequencer", tostring(reason or "The queue could not start."), 5)
			end
		end)
		createButton(macros, "Stop queue", function()
			callModule("TaskSequencer", "stop")
			notify("Sequencer", "Queue stopped.", 3)
		end)
		createToggle(macros, "TaskLoop", false, "Repeat the queue when it finishes.")
		createSlider(macros, "TaskRetryLimit", { 0, 10 }, 1, " retries", 0, "Retries for a task that fails or times out.")
		createToggle(macros, "TaskContinueOnError", true, "Keep the queue running after a task fails; off stops it.")
		createToggle(macros, "AutoExec", false, "Queue this script on teleport so the queue survives server hops.")
		macroParagraph = macros:CreateParagraph({
			Title = "Macros & Queue",
			Content = "waiting for data",
		})

		macros:CreateSection("Playback & checkpoints", true)
		createDropdown(macros, "MacroPlaybackMode", { "Forward", "Reverse", "Ping-Pong" }, "Forward", nil, "Waypoint playback order.")
		createToggle(macros, "MacroCheckpoint", false, "Save a checkpoint so playback can resume.")
		createToggle(macros, "MacroRecordKeys", true, "Record key presses while recording.")
		createToggle(macros, "MacroRecordActionsOnly", false, "Record actions only, not movement.")
		createSlider(macros, "MacroWaypointSpacing", { 0.5, 10 }, 0.5, " studs", 1.5, "Minimum distance between recorded waypoints.")
		createSlider(macros, "TaskTimeoutScale", { 0.25, 4 }, 0.25, "x", 1, "Scale the timeouts of sequencer tasks.")
		createSlider(macros, "TaskRetryDelay", { 0, 30 }, 1, " s", 0, "Delay before a task retry.")
		createSlider(macros, "TaskLoopLimit", { 0, 1000 }, 10, " loops", 0, "Stop a looping queue after this many loops. 0 = unlimited.")
		createToggle(macros, "TaskPersistProgress", false, "Save sequencer progress so it can resume after a restart.")

		--------------------------------------------------------------
		-- Tab: Visuals
		--------------------------------------------------------------
		local visuals = window:CreateTab("Visuals", 0)
		visuals:CreateSection("ESP")
		createToggle(visuals, "TitanEsp", false, "Master ESP switch for titans and napes.")
		createToggle(visuals, "EspNapes", true, "Mark nape hitboxes.")
		createToggle(visuals, "EspBosses", true, "Highlight bosses in red with a BOSS label.")
		createToggle(visuals, "EspStations", false, "Mark refill stations.")
		createToggle(visuals, "EspDrops", false, "Mark drops on the ground.")
		createToggle(visuals, "EspPlayers", false, "Highlight other players.")
		createToggle(visuals, "EspDangerZones", true, "Highlight danger areas and projectiles.")
		createToggle(visuals, "EspTracers", false, "Draw tracer lines to targets.")
		createToggle(visuals, "EspTracerBossesOnly", false, "Draw tracers only to bosses.")
		createSlider(visuals, "EspMaxDistance", { 0, 5000 }, 50, " studs", 0, "Hide all ESP beyond this distance. 0 = unlimited.")
		createToggle(visuals, "EspDistanceLabels", false, "Append the distance in studs to nape, station, drop and marker labels.")
		createToggle(visuals, "EspCurrentTarget", false, "Mark the current combat target on the nape.")
		createToggle(visuals, "WaypointBeacon", false, "Mark the active macro or task waypoint in the world.")
		visualsParagraph = visuals:CreateParagraph({
			Title = "ESP status",
			Content = "idle",
		})

		visuals:CreateSection("Performance")
		createToggle(visuals, "NoTitanLag", true)
		createToggle(visuals, "DisableRendering", true)

		visuals:CreateSection("Interface & HUD")
		createDropdown(visuals, "ThemeName", Ctx.FallbackUI.THEMES or { "Dark", "Midnight", "Ocean", "Crimson", "Forest" }, "Dark", function(value)
			pcall(function()
				Ctx.FallbackUI.SetTheme(value)
			end)
		end, "Colour theme of the built in interface.")
		createToggle(visuals, "HudVisible", true, "Show the live telemetry HUD.")
		createSlider(visuals, "UiOpacity", { 40, 100 }, 5, "%", 100, "Background opacity of the built in window. 100 = solid, 40 = most transparent.")
		createToggle(visuals, "UiCompact", false, "Use shorter rows and hide paragraph body text.")
		visuals:CreateParagraph({
			Title = "Menu tips",
			Content = "Drag the title bar to move the menu. Double click the title bar to center it. Drag any edge or corner to resize the menu. Press the square button between - and X for fullscreen; press it again to go back. Close with X and open again with the TekkFarm Menu button on screen or the ToggleUI keybind.",
		})
		createButton(visuals, "Switch to next theme", function()
			local nextName = "Dark"
			if type(Ctx.FallbackUI.NextTheme) == "function" then
				local okNext, result = pcall(Ctx.FallbackUI.NextTheme)
				if okNext and type(result) == "string" then
					nextName = result
				end
			end
			Config.Set("ThemeName", nextName)
			if window and type(window.SetTheme) == "function" then
				pcall(window.SetTheme, window, nextName)
			end
			Hub.refresh()
			scheduleSave()
			notify("Interface", "Theme: " .. tostring(nextName), 3)
		end, "Switch to the next colour theme and save it.")
		createButton(visuals, "Reset menu layout", function()
			Config.Set("UiWindowGeometry", "")
			if window and type(window.ResetGeometry) == "function" then
				pcall(window.ResetGeometry, window)
			elseif window and type(window.SetGeometry) == "function" then
				pcall(window.SetGeometry, window, 0, 0, 840, 560)
			end
			Hub.refresh()
			scheduleSave()
			notify("Interface", "Menu layout reset to the center.", 3)
		end, "Clear the saved window layout and move the menu back to the center.")
		createToggle(visuals, "HudShowRates", true, "Show per-hour currency and drop rates in the HUD.")
		createToggle(visuals, "HudShowClearTime", true, "Show missions per hour and average clear time in the HUD.")
		createToggle(visuals, "HudLock", false, "Lock the telemetry HUD in place.")
		telemetryParagraph = visuals:CreateParagraph({
			Title = "Live telemetry",
			Content = "waiting for data",
		})

		visuals:CreateSection("Cycle 3 ESP", true)
		createToggle(visuals, "EspChams", false, "Draw chams on titans.")
		createDropdown(visuals, "EspChamsMode", { "AlwaysOnTop", "Occluded" }, "AlwaysOnTop", nil, "Chams draw mode.")
		createSlider(visuals, "EspChamFill", { 0, 100 }, 5, " %", 30, "Chams fill transparency.")
		createToggle(visuals, "EspHealthBars", false, "Draw health bars above titans.")
		createToggle(visuals, "EspThreatArrows", false, "Draw arrows toward threats.")
		createSlider(visuals, "EspArrowRange", { 50, 2000 }, 50, " studs", 400, "Maximum range for threat arrows.")
		createDropdown(visuals, "EspTracerOrigin", { "Bottom", "Center", "Top", "Left", "Right" }, "Bottom", nil, "Screen edge used as the tracer origin.")
		createInput(visuals, "EspTracerColor", "#RRGGBB", "", "Override the tracer color.")
		createInput(visuals, "EspColorTitans", "#RRGGBB", "", "Override the titan color.")
		createInput(visuals, "EspColorBosses", "#RRGGBB", "", "Override the boss color.")
		createInput(visuals, "EspColorNapes", "#RRGGBB", "", "Override the nape color.")
		createInput(visuals, "EspColorDrops", "#RRGGBB", "", "Override the drop color.")
		createToggle(visuals, "WaypointPath", false, "Draw the recorded macro path.")
		createSlider(visuals, "CameraFov", { 0, 120 }, 5, " deg", 0, "Camera field of view. 0 = game default.")
		createSlider(visuals, "CameraMaxZoom", { 0, 400 }, 10, " studs", 0, "Maximum zoom out distance. 0 = off.")
		createToggle(visuals, "CameraOrbit", false, "Orbit the camera around the character.")
		createSlider(visuals, "CameraOrbitRadius", { 8, 80 }, 2, " studs", 24, "Orbit camera radius.")
		createSlider(visuals, "CameraOrbitSpeed", { 5, 180 }, 5, " deg/s", 30, "Orbit camera speed.")
		createSlider(visuals, "CameraOrbitHeight", { 0, 40 }, 2, " studs", 8, "Orbit camera height.")

		visuals:CreateSection("Interface & HUD v2", true)
		createToggle(visuals, "UiTooltips", true, "Show control tooltips.")
		createSlider(visuals, "UiNotifyHistory", { 0, 200 }, 10, " toasts", 20, "Number of notifications kept in history.")
		createSlider(visuals, "UiToastLimit", { 1, 8 }, 1, " toasts", 3, "Maximum toasts on screen at once.")
		createToggle(visuals, "UiRememberLayout", false, "Remember window layout between sessions.")
		createInput(visuals, "UiWindowGeometry", "x,y,w,h", "", "Saved window geometry.")
		createToggle(visuals, "HudShowBests", false, "Show best session values in the HUD.")
		createToggle(visuals, "HudShowTotals", false, "Show lifetime totals in the HUD.")
		createSlider(visuals, "HudScale", { 80, 140 }, 5, "%", 100, "HUD scale.")
		createSlider(visuals, "HudOpacity", { 30, 100 }, 5, "%", 88, "HUD opacity.")
		createToggle(visuals, "HudRememberPosition", false, "Remember the HUD position.")
		createInput(visuals, "HudPosition", "16,16", "16,16", "Saved HUD position.")

		--------------------------------------------------------------
		-- Tab: Safety
		--------------------------------------------------------------
		local safety = window:CreateTab("Safety", 0)
		safety:CreateSection("Detection")
		createToggle(safety, "AntiAFK", true)
		createToggle(safety, "ShadowBanCheck", false)
		createButton(safety, "Check shadow ban now", function()
			local clean, flags = Ctx.ShadowBan.check()
			if clean then
				notify("Shadow ban", "No restriction flags were found.")
			else
				notify("Shadow ban", "Flags found: " .. table.concat(flags, ", "), 7)
			end
		end)

		safety:CreateSection("Humanizer & camera")
		createToggle(safety, "Humanizer", false, "Add human like delays and variance.")
		createSlider(safety, "HumanizeJitter", { 0, 80 }, 5, "%", 25)
		createSlider(safety, "ReactionDelay", { 0, 1 }, 0.05, " s", 0.12)
		createSlider(safety, "OrbitVariance", { 0, 1 }, 0.05, "", 0.2)
		createToggle(safety, "CameraSmooth", false)
		createSlider(safety, "HumanizeMaxSpeed", { 0, 500 }, 25, " studs/s", 0, "Limit camera turn speed while the humanizer is on. 0 = off.")
		createToggle(safety, "PanicRestoreCamera", false, "Restore the camera position saved when the suite started when panic is pressed.")

		safety:CreateSection("Proximity detector")
		createToggle(safety, "ProximityDetect", false, "Pause or hop when a player or staff member comes close.")
		createSlider(safety, "ProximityRadius", { 10, 500 }, 10, " studs", 80)
		createDropdown(safety, "ProximityAction", { "Pause", "Server Hop", "Notify" }, "Pause")
		createListInput(safety, "StaffKeywords", "Admin, Moderator, Staff, Owner, Creator, Developer")
		createListInput(safety, "ProximityWhitelist", "Friend1, Friend2", "Player names that never count as nearby threats (Name or DisplayName).")

		safety:CreateSection("Keybinds")
		createKeybind(safety, "ToggleUI", "show or hide the interface", "Capture a new key for this action.")
		createKeybind(safety, "ToggleFarm", "toggle AutoFarm", "Capture a new key for this action.")
		createKeybind(safety, "ToggleESP", "toggle the ESP", "Capture a new key for this action.")
		createKeybind(safety, "Panic", "panic key handled by the Panic module", "Capture a new key for this action.")

		safety:CreateSection("AFK loop & server", true)
		createToggle(safety, "AfkLoop", false, "Hands free loop that keeps sessions running.")
		createToggle(safety, "AutoJoinLobby", false)
		createToggle(safety, "AutoNextStage", false)
		createToggle(safety, "AutoCollectDrops", false)
		createToggle(safety, "AntiStuck", true)
		createSlider(safety, "AntiStuckTimeout", { 1, 15 }, 1, " s", 3)
		createToggle(safety, "AutoStillPlaying", true)
		createToggle(safety, "AutoRejoin", false)
		createToggle(safety, "AutoServerHop", false)
		createDropdown(safety, "ServerHopMode", { "Lowest Players", "Lowest Ping", "Active Event" }, "Lowest Players")
		createSlider(safety, "ServerHopMaxPlayers", { 1, 20 }, 1, "", 3)
		createToggle(safety, "HopPingCheck", false, "Skip laggy servers and hop away from high ping.")
		createSlider(safety, "MaxPing", { 50, 1000 }, 25, " ms", 250)
		createSlider(safety, "HopCooldown", { 5, 600 }, 5, " s", 20)
		createToggle(safety, "RejoinBackoff", false, "Exponential delay between rejoin attempts.")
		createSlider(safety, "RejoinMaxAttempts", { 1, 20 }, 1, "", 5)
		createSlider(safety, "DropMagnetRadius", { 10, 500 }, 10, " studs", 120)
		createInput(safety, "PrivateServerCode", "-", "-")
		createToggle(safety, "LeaveIfMorePlayers", false)
		createToggle(safety, "AutoSelectSlot", true)
		createDropdown(safety, "Slot", { "A", "B", "C", "D" }, "B")
		createSlider(safety, "StreakAmount", { 0, 1000000 }, 1000, "", 0)
		createToggle(safety, "StreakDie", false)

		safety:CreateSection("Optimizer", true)
		createSlider(safety, "PotatoMode", { 0, 3 }, 1, "", 0, "0 off, 1 particles and shadows, 2 textures and quality, 3 3D rendering off.")
		createSlider(safety, "FpsCap", { 0, 240 }, 10, " fps", 0, "0 = off. Needs executor support.")
		createToggle(safety, "MemoryCleanup", true)
		createSlider(safety, "MemoryCleanupInterval", { 15, 900 }, 15, " s", 120)
		createToggle(safety, "MultiInstanceSync", false)
		createToggle(safety, "AutoPotato", false, "Raise potato mode to 3 when FPS stays low, then return to your level.")
		createSlider(safety, "AutoPotatoFps", { 20, 120 }, 5, " fps", 45)
		createSlider(safety, "AutoPotatoHold", { 0, 60 }, 1, " s", 4)
		createListInput(safety, "KeepEffects", "Aura, Trail", "Effect names or parent names that potato mode must never strip.")
		createToggle(safety, "GcAggressive", false, "Run two full garbage collections per cleanup for long AFK sessions.")

		safety:CreateSection("Webhook & alerts")
		createToggle(safety, "Webhook", false)
		createInput(safety, "WebhookLink", "https://discord.com/api/webhooks/...", "")
		createToggle(safety, "ShowUsername", true)
		createToggle(safety, "SendSafetyUpdate", false)
		createToggle(safety, "WebhookAlerts", false, "Send color coded alerts for rare drops, clears, level ups and disconnects.")
		createListInput(safety, "RareDropKeywords", "Mythical, Legendary, Artifact, Secret")
		createInput(safety, "WebhookMention", "123456789012345678 or <@&roleId>", "", "Mention added to rare drop and raid clear alerts.")
		createToggle(safety, "WebhookMentionOnRare", false, "Add the mention to rare drop and raid clear alerts.")
		createButton(safety, "Send test webhook", function()
			if Ctx.Webhook.test() then
				notify("Webhook", "The test message was sent.")
			else
				notify("Webhook", "The message could not be sent, check the URL.", 5)
			end
		end)
		statsParagraph = safety:CreateParagraph({
			Title = "Player Stats",
			Content = "waiting for data",
		})

		safety:CreateSection("Watchdog & debugging", true)
		createToggle(safety, "Watchdog", true, "Restart loops that stall.")
		createSlider(safety, "WatchdogTimeout", { 2, 60 }, 1, " s", 5)
		createToggle(safety, "DebugLogging", false)
		createSlider(safety, "WatchdogMaxRestarts", { 0, 50 }, 1, " restarts", 0, "0 = unlimited. A loop that reaches the limit is disabled.")
		createToggle(safety, "WatchdogStallAlerts", false, "Send a webhook alert when the watchdog restarts a stalled loop.")

		safety:CreateSection("Humanizer & proximity v2", true)
		createSlider(safety, "ReactionDelayMin", { 0, 1 }, 0.01, " s", 0, "Minimum reaction delay.")
		createSlider(safety, "HumanizeBurstChance", { 0, 100 }, 5, " %", 0, "Chance to start a fast burst.")
		createSlider(safety, "HumanizeBurstDuration", { 0.5, 10 }, 0.5, " s", 1.5, "Length of a fast burst.")
		createSlider(safety, "HumanizeBreakEvery", { 0, 120 }, 5, " min", 0, "Take a break after this many minutes. 0 = off.")
		createSlider(safety, "HumanizeBreakLength", { 5, 120 }, 5, " s", 15, "Length of a humanizer break.")
		createToggle(safety, "ProximityStaffOnly", false, "Only react to players with a staff keyword.")
		createSlider(safety, "ProximityScanInterval", { 0.1, 2 }, 0.1, " s", 0.5, "Seconds between proximity scans.")
		createSlider(safety, "ProximityAlertCooldown", { 5, 300 }, 5, " s", 30, "Cooldown between proximity alerts.")
		createSlider(safety, "ProximityHopCooldown", { 0, 60 }, 1, " s", 5, "Cooldown between proximity hops.")
		createSlider(safety, "ProximityChatMemory", { 0, 300 }, 10, " s", 60, "Seconds of staff chat kept as evidence.")
		createSlider(safety, "StealthHeatDecay", { 0, 20 }, 1, " /s", 2, "Heat lost per second when no one is nearby.")
		createSlider(safety, "StealthHeatHopAt", { 0, 100 }, 5, "", 0, "Hop when heat reaches this value. 0 = off.")
		createToggle(safety, "StealthAlertToast", true, "Show a toast on proximity alerts.")
		createSlider(safety, "WebhookQueueSize", { 1, 64 }, 1, "", 8, "Webhook queue size.")
		createSlider(safety, "WebhookRetries", { 0, 5 }, 1, "", 0, "Webhook retry count.")
		createSlider(safety, "WebhookRetryDelay", { 0, 10 }, 0.5, " s", 1, "Webhook retry delay.")
		createToggle(safety, "WebhookSummary", false, "Send summary webhook messages.")
		createSlider(safety, "WebhookSummaryInterval", { 60, 1800 }, 60, " s", 300, "Seconds between summary messages.")
		createSlider(safety, "WebhookGlobalCooldown", { 0, 60 }, 1, " s", 2, "Minimum seconds between any two webhook alerts.")
		createSlider(safety, "WebhookKindCooldown", { 0, 120 }, 1, " s", 5, "Minimum seconds between alerts of the same kind.")
		createSlider(safety, "PanicHoldTime", { 0, 5 }, 0.5, " s", 0, "Hold time for the panic action.")
		createToggle(safety, "PanicRejoin", false, "Rejoin the server on panic.")
		createToggle(safety, "PanicDisableAll", false, "Disable all automation on panic.")
		createToggle(safety, "PanicRestoreCharacter", true, "Restore the character state on panic.")
		createToggle(safety, "PanicAuditLog", false, "Write a panic audit log.")
		createSlider(safety, "PanicHistoryLimit", { 1, 100 }, 1, "", 10, "Panic history entries kept.")

		safety:CreateSection("Optimizer v2", true)
		createToggle(safety, "RamGuard", false, "Run garbage collection when memory is high.")
		createSlider(safety, "RamLimitMb", { 250, 8000 }, 250, " MB", 2000, "Memory limit for the RAM guard.")
		createToggle(safety, "AdaptiveQuality", false, "Lower quality when FPS is low and restore it later.")
		createSlider(safety, "AdaptiveQualityFps", { 20, 120 }, 5, " fps", 45, "FPS threshold for adaptive quality.")
		createSlider(safety, "AdaptiveQualityHold", { 0, 60 }, 1, " s", 3, "Seconds to wait before restoring quality.")
		createToggle(safety, "LodOptimize", false, "Reduce level of detail beyond a distance.")
		createToggle(safety, "TerrainOptimize", false, "Reduce terrain quality.")
		createToggle(safety, "LightingOptimize", false, "Reduce lighting effects.")
		createListInput(safety, "ExtraEffectClasses", "Part, MeshPart", "More class names that potato mode removes.")
		createSlider(safety, "OptimizerScanInterval", { 1, 60 }, 1, " s", 5, "Seconds between effect scans.")

		safety:CreateSection("Watchdog & diagnostics v2", true)
		createToggle(safety, "WatchdogBackoff", false, "Wait longer between restarts.")
		createSlider(safety, "WatchdogBackoffMax", { 2, 120 }, 1, " s", 30, "Maximum backoff delay.")
		createToggle(safety, "WatchdogAutoRecover", false, "Recover dead loops after a delay.")
		createSlider(safety, "WatchdogRecoverDelay", { 5, 600 }, 5, " s", 60, "Delay before auto recover.")
		createSlider(safety, "WatchdogErrorLimit", { 0, 100 }, 1, " errors", 0, "Disable a loop after this many errors in a row. 0 = off.")
		createToggle(safety, "DiagnosticsGroupErrors", false, "Group equal errors in the diagnostics report.")
		createToggle(safety, "DiagnosticsAutoExport", false, "Export the report after repeated errors.")
		createSlider(safety, "DiagnosticsAutoExportAfter", { 2, 50 }, 1, " hits", 3, "Error count that triggers an auto export.")
		createInput(safety, "RemoteLogFilter", "filter text", "", "Only show remote calls that match this text.")
		createToggle(safety, "DebugConsole", false, "Enable the diagnostics command console.")
		createSlider(safety, "InspectMaxLines", { 20, 200 }, 10, " lines", 80, "Maximum lines shown by the state inspector.")

		--------------------------------------------------------------
		-- Tab: Config
		--------------------------------------------------------------
		local configTab = window:CreateTab("Config", 0)
		configTab:CreateSection("Profile")

		local function profileNames()
			local names = {}
			for _, profile in ipairs(Config.listProfiles()) do
				table.insert(names, profile.name)
			end
			if #names == 0 then
				table.insert(names, Config.DEFAULT_PROFILE)
			end
			return names
		end

		profileDropdown = configTab:CreateDropdown({
			Name = "Config Profile",
			Options = profileNames(),
			CurrentOption = { Config.ActiveProfile },
			MultipleOptions = false,
			Flag = "AOTR_ConfigProfile",
			Callback = function(option)
				local name = type(option) == "table" and option[1] or option
				if name and name ~= Config.ActiveProfile then
					Config.Select(name)
					notify("Config", "Loaded profile: " .. name)
					-- The controls read from the config table, so they are
					-- refreshed to show the values of the new profile.
					Hub.refresh()
				end
			end,
		})

		configTab:CreateInput({
			Name = "New profile name",
			CurrentValue = "",
			PlaceholderText = "my farm config",
			RemoveTextAfterFocusLost = false,
			Flag = "AOTR_NewProfileName",
			Callback = function(text)
				newProfileName = tostring(text or "")
			end,
		})

		createButton(configTab, "Create profile", function()
			local name = Util.sanitizeName(newProfileName)
			if name == "" or name == "default" then
				notify("Config", "Enter a name for the new profile.")
				return
			end
			Config.New(name)
			newProfileName = ""
			notify("Config", "Created profile: " .. name)
			profileDropdown:Refresh(profileNames())
		end)

		createButton(configTab, "Save config now", function()
			if Config.Save() then
				notify("Config", "Saved to " .. Config.profilePath(Config.ActiveProfile))
			else
				notify("Config", "The config could not be saved.", 5)
			end
		end)

		createButton(configTab, "Reload config from disk", function()
			if Config.loadProfile(Config.ActiveProfile) then
				notify("Config", "Reloaded profile: " .. Config.ActiveProfile)
				Hub.refresh()
			else
				notify("Config", "No file found for this profile.", 4)
			end
		end)

		deleteProfileButton = createButton(configTab, "Delete profile", function()
			local targetName = Config.ActiveProfile
			local now = Util.now()
			if deleteProfileArmedAt > 0 and now - deleteProfileArmedAt <= 10 and deleteProfileName == targetName then
				deleteProfileArmedAt = 0
				deleteProfileName = nil
				setButtonName(deleteProfileButton, "Delete profile")
				Config.Delete(targetName)
				notify("Config", "Deleted profile: " .. targetName)
				profileDropdown:Refresh(profileNames())
				Hub.refresh()
				return
			end
			local armedAt = now
			deleteProfileArmedAt = armedAt
			deleteProfileName = targetName
			setButtonName(deleteProfileButton, "Click again to delete profile")
			notify("Config", "Click Delete profile again within 10 seconds to confirm deleting " .. tostring(targetName) .. ".", 5)
			pcall(task.delay, 10, function()
				if deleteProfileArmedAt == armedAt then
					deleteProfileArmedAt = 0
					deleteProfileName = nil
					if not hubStopped then
						setButtonName(deleteProfileButton, "Delete profile")
					end
				end
			end)
		end, "Delete the active profile and its saved file. Click twice to confirm.")

		configTab:CreateParagraph({
			Title = "Config folder",
			Content = Config.CONFIG_FOLDER,
		})

		configTab:CreateSection("Owner lock")
		ownerParagraph = configTab:CreateParagraph({
			Title = "Owner lock",
			Content = ownerSummary(),
		})
		local function normalizePinnedOwnerText(text)
			local raw = tostring(text or ""):match("^%s*(.-)%s*$") or ""
			if raw == "" then
				return ""
			end
			local parts = {}
			local seen = {}
			for token in raw:gmatch("[^,%s;]+") do
				if token:match("^%d+$") == nil or (tonumber(token) or 0) <= 0 then
					return nil
				end
				local id = tostring(math.floor(tonumber(token)))
				if not seen[id] then
					seen[id] = true
					table.insert(parts, id)
				end
			end
			return #parts > 0 and table.concat(parts, ", ") or ""
		end
		local pinnedOwnerValue = normalizePinnedOwnerText(settings().AdminPinnedOwnerId) or ""
		createInput(configTab, "AdminPinnedOwnerId", "Roblox UserId or list", "", "Pin the Admin owner lock to one or more Roblox UserIds (comma separated) before the first claim. Leave empty to use owner.json or AOTRSuite/owner.pin.", "Pinned owner UserIds", function(text)
			local normalized = normalizePinnedOwnerText(text)
			if normalized == nil then
				notify("Owner lock", "Pinned owner UserIds must be digits separated by commas, or empty.", 4)
				Config.Set("AdminPinnedOwnerId", pinnedOwnerValue)
				pcall(Hub.build)
				return
			end
			Config.Set("AdminPinnedOwnerId", normalized)
			if normalized == pinnedOwnerValue then
				return
			end
			pinnedOwnerValue = normalized
			pcall(Hub.build)
		end)
		createButton(configTab, "Claim owner (this account)", function()
			local Admin = Ctx.Admin
			if not Admin or type(Admin.claim) ~= "function" then
				notify("Owner lock", "The admin module is not available.", 5)
				return
			end
			local okCall, claimed, message = pcall(Admin.claim)
			if okCall and claimed then
				notify("Owner lock", tostring(message or "Owner claimed."), 5)
				pcall(Hub.build)
			else
				notify("Owner lock", tostring(okCall and message or claimed), 5)
			end
		end, "Lock the Admin tab to this Roblox account. Only the owner sees it.")
		createButton(configTab, "Release owner lock", function()
			local Admin = Ctx.Admin
			local status = adminStatus()
			if not Admin or type(Admin.release) ~= "function" then
				notify("Owner lock", "The admin module is not available.", 5)
				return
			end
			if not status.isOwner then
				notify("Owner lock", "Only the current owner can release the lock.", 4)
				return
			end
			if configReleaseArmedAt > 0 and Util.now() - configReleaseArmedAt <= 10 then
				configReleaseArmedAt = 0
				local okCall, released, message = pcall(Admin.release, true)
				if okCall and released then
					notify("Owner lock", tostring(message or "Owner lock released."), 5)
					pcall(Hub.build)
				else
					notify("Owner lock", tostring(okCall and message or released), 5)
				end
				return
			end
			configReleaseArmedAt = Util.now()
			notify("Owner lock", "Click Release owner lock again within 10 seconds to confirm.", 5)
		end, "Release the owner lock so another account can claim it. Click twice to confirm.")

		configTab:CreateSection("Quick presets")
		for _, presetName in ipairs(PRESET_ORDER) do
			local hint = PRESET_HINTS[presetName]
			createButton(configTab, "Preset: " .. presetName, function()
				applyPreset(presetName)
			end, "Apply the " .. presetName .. " preset to the active profile." .. (hint and (" " .. hint) or ""))
		end
		configTab:CreateParagraph({
			Title = "Presets",
			Content = "Presets apply a set of options and save the active profile. Adjust them afterwards to fit your account.",
		})
		configTab:CreateParagraph({
			Title = "Reset to defaults",
			Content = "The reset button restores every setting except keybinds and profiles. It asks for a second click to prevent accidents.",
		})
		resetSettingsButton = createButton(configTab, "Reset all settings to defaults", function()
			if resetSettingsArmedAt > 0 and Util.now() - resetSettingsArmedAt <= 10 then
				resetSettingsArmedAt = 0
				setButtonName(resetSettingsButton, "Reset all settings to defaults")
				local skip = { ConfigProfile = true, ConfigSchema = true, Keybinds = true, TaskQueue = true }
				local defaults = Config.DEFAULTS or {}
				for key, value in pairs(defaults) do
					if not skip[key] then
						local copy = value
						if type(value) == "table" and type(Util.deepCopy) == "function" then
							copy = Util.deepCopy(value)
						end
						Config.Set(key, copy)
					end
				end
				if window and type(window.SetTheme) == "function" then
					pcall(window.SetTheme, window, settings().ThemeName or "Dark")
				end
				Hub.refresh()
				pcall(function()
					Config.Save()
				end)
				notify("Config", "All settings were reset to their defaults.", 4)
				return
			end
			local armedAt = Util.now()
			resetSettingsArmedAt = armedAt
			setButtonName(resetSettingsButton, "Click again to reset all settings")
			notify("Config", "Click Reset all settings to defaults again within 10 seconds to confirm.", 5)
			pcall(task.delay, 10, function()
				if resetSettingsArmedAt == armedAt then
					resetSettingsArmedAt = 0
					if not hubStopped then
						setButtonName(resetSettingsButton, "Reset all settings to defaults")
					end
				end
			end)
		end, "Reset every setting except keybinds and profiles to its default value. Click twice to confirm.")

		--------------------------------------------------------------
		-- Tab: Diagnostics
		--------------------------------------------------------------
		local diagnostics = window:CreateTab("Diagnostics", 0)
		diagnostics:CreateSection("Boot report")
		local reportParagraph = diagnostics:CreateParagraph({
			Title = "Status",
			Content = "collecting...",
		})
		local consoleParagraph = diagnostics:CreateParagraph({
			Title = "Debug console (latest)",
			Content = "no log lines yet",
		})
		local remoteParagraph = diagnostics:CreateParagraph({
			Title = "Remote logger (latest)",
			Content = "no remote calls yet",
		})
		local inspectorParagraph = diagnostics:CreateParagraph({
			Title = "State inspector",
			Content = "(no state)",
		})

		local function refreshReport()
			if hubStopped then
				return
			end
			pcall(function()
				reportParagraph:Set({
					Title = "Status",
					Content = Ctx.Diagnostics.report(),
				})
			end)
			pcall(function()
				local lines = {}
				if type(Ctx.Diagnostics.recentLogs) == "function" then
					local okLogs, logs = pcall(Ctx.Diagnostics.recentLogs, 14)
					if okLogs and type(logs) == "table" then
						lines = logs
					end
				end
				consoleParagraph:Set({
					Title = "Debug console (latest)",
					Content = #lines > 0 and table.concat(lines, "\n") or "no log lines yet",
				})
			end)
			pcall(function()
				local lines = {}
				if type(Ctx.Diagnostics.remoteLog) == "function" then
					local okLogs, logs = pcall(Ctx.Diagnostics.remoteLog, 10)
					if okLogs and type(logs) == "table" then
						lines = logs
					end
				end
				remoteParagraph:Set({
					Title = "Remote logger (latest)",
					Content = #lines > 0 and table.concat(lines, "\n") or "no remote calls yet",
				})
			end)
			pcall(function()
				local text = "unavailable"
				if type(Ctx.Diagnostics.inspect) == "function" then
					local okInspect, result = pcall(Ctx.Diagnostics.inspect, Ctx)
					if okInspect and type(result) == "string" then
						text = result
					end
				end
				inspectorParagraph:Set({
					Title = "State inspector",
					Content = #text > 0 and text or "(no state)",
				})
			end)
		end

		diagnostics:CreateSection("Debug console commands")
		local diagnosticInputText = ""
		local diagnosticInput = diagnostics:CreateInput({
			Name = "Debug command",
			CurrentValue = "",
			PlaceholderText = "help",
			RemoveTextAfterFocusLost = false,
			Flag = "AOTR_DiagnosticCommand",
			Tooltip = "Commands: help, report, health, watchdog, inspect <Module>, logs <n>, errors, clear, export. Turn on DebugConsole on the Safety tab.",
			Callback = function(text)
				diagnosticInputText = tostring(text or "")
			end,
		})
		local diagnosticOutputParagraph = diagnostics:CreateParagraph({
			Title = "Debug console output",
			Content = "Type help and press Run diagnostic command.",
		})
		createButton(diagnostics, "Run diagnostic command", function()
			local text = tostring(diagnosticInputText or "")
			if text:match("^%s*$") then
				notify("Diagnostics", "Type a command first. Try help.", 4)
				return
			end
			local ok, success, output = pcall(Ctx.Diagnostics.command, text)
			if not ok then
				notify("Diagnostics", tostring(success), 5)
				diagnosticOutputParagraph:Set({ Title = "Debug console output", Content = tostring(success) })
				return
			end
			diagnosticOutputParagraph:Set({ Title = "Debug console output", Content = tostring(output or "") })
			notify("Diagnostics", success and "Command done." or tostring(output), success and 3 or 5)
			if success then
				diagnosticInputText = ""
				pcall(function()
					diagnosticInput:Set("")
				end)
			end
		end)

		createButton(diagnostics, "Refresh diagnostics", refreshReport)
		createButton(diagnostics, "Show report on screen", function()
			Ctx.Diagnostics.toast("TekkFarm", Ctx.Diagnostics.report(), 12)
		end)
		createButton(diagnostics, "Clear console and remote log", function()
			if type(Ctx.Diagnostics.clear) == "function" then
				pcall(Ctx.Diagnostics.clear, false)
			end
			refreshReport()
		end)
		createButton(diagnostics, "Export report", function()
			local ok, path = false, nil
			if type(Ctx.Diagnostics.export) == "function" then
				ok, path = pcall(Ctx.Diagnostics.export)
			end
			if ok and path then
				notify("Diagnostics", "Report saved: " .. tostring(path), 5)
			else
				notify("Diagnostics", "The report could not be exported.", 5)
			end
		end)
		createSlider(diagnostics, "DiagnosticsBuffer", { 100, 2000 }, 50, " lines", 200, "Number of log lines kept for the debug console.")
		diagnostics:CreateParagraph({
			Title = "Log file",
			Content = "AOTR_boot_log.txt (next to the executor files)",
		})

		--------------------------------------------------------------
		-- Tab: Admin (owner only)
		--------------------------------------------------------------
		local statusNow = adminStatus()
		if statusNow.isOwner and Ctx.Admin then
			local Admin = Ctx.Admin
			local admin = window:CreateTab("Admin", 0)

			admin:CreateSection("Owner")
			local adminOwnerParagraph = admin:CreateParagraph({
				Title = "Owner",
				Content = ownerSummary(),
			})
			createButton(admin, "Copy server info", function()
				local okText, text = pcall(Admin.serverSummary)
				if okText and type(text) == "string" and Admin.copy(text) then
					notify("Admin", "Server info copied to the clipboard.", 4)
				else
					notify("Admin", "Clipboard is not available; the server info is shown on this tab.", 5)
				end
			end, "Copy the server summary to the clipboard.")

			admin:CreateSection("Server")
			local adminServerParagraph = admin:CreateParagraph({
				Title = "Server",
				Content = "collecting...",
			})
			createButton(admin, "Copy Job ID", function()
				local okInfo, info = pcall(Admin.serverInfo)
				local jobId = okInfo and type(info) == "table" and tostring(info.jobId or "") or ""
				if jobId ~= "" and Admin.copy(jobId) then
					notify("Admin", "Job ID copied: " .. jobId, 4)
				else
					notify("Admin", "The Job ID could not be copied.", 5)
				end
			end, "Copy the server JobId to the clipboard.")

			admin:CreateSection("Players")
			local adminPlayersParagraph = admin:CreateParagraph({
				Title = "Online players",
				Content = "collecting...",
			})
			adminInputs.player = ""
			admin:CreateInput({
				Name = "Player name or ID",
				CurrentValue = "",
				PlaceholderText = "Tester or 123456",
				RemoveTextAfterFocusLost = false,
				Flag = "AOTR_AdminPlayerQuery",
				Tooltip = "Player used by the teleport and spectate buttons.",
				Callback = function(text)
					adminInputs.player = tostring(text or "")
				end,
			})
			createButton(admin, "Teleport to player", function()
				local query = string.gsub(tostring(adminInputs.player or ""), "^%s*(.-)%s*$", "%1")
				if query == "" then
					notify("Admin", "Enter a player name or ID first.", 4)
					return
				end
				local okCall, moved, message = pcall(Admin.teleportToPlayer, query)
				notify("Admin", tostring(okCall and message or moved), okCall and moved and 4 or 5)
			end, "Move your character next to the named player.")
			createButton(admin, "Spectate player", function()
				local query = string.gsub(tostring(adminInputs.player or ""), "^%s*(.-)%s*$", "%1")
				if query == "" then
					notify("Admin", "Enter a player name or ID first.", 4)
					return
				end
				local okCall, watching, message = pcall(Admin.spectate, query)
				notify("Admin", tostring(okCall and message or watching), okCall and watching and 4 or 5)
			end, "Point the camera at the named player.")
			createButton(admin, "Stop spectating", function()
				local okCall, stopped, message = pcall(Admin.stopSpectate)
				notify("Admin", tostring(okCall and message or stopped), okCall and stopped and 4 or 5)
			end, "Restore the normal camera.")
			createButton(admin, "Refresh players", function()
				if refreshAdmin then
					pcall(refreshAdmin)
				end
				notify("Admin", "Player list refreshed.", 3)
			end, "Reload the server, player and spy panels.")

			admin:CreateSection("Teleport")
			adminInputs.coords = ""
			admin:CreateInput({
				Name = "Coordinates (x, y, z)",
				CurrentValue = "",
				PlaceholderText = "0, 50, 0",
				RemoveTextAfterFocusLost = false,
				Flag = "AOTR_AdminCoords",
				Tooltip = "Target position for the teleport button.",
				Callback = function(text)
					adminInputs.coords = tostring(text or "")
				end,
			})
			createButton(admin, "Teleport to coordinates", function()
				local x, y, z = string.match(tostring(adminInputs.coords or ""), "^%s*([%-%d%.]+)[%s,]+([%-%d%.]+)[%s,]+([%-%d%.]+)%s*$")
				x, y, z = tonumber(x), tonumber(y), tonumber(z)
				if x == nil or y == nil or z == nil then
					notify("Admin", "Enter coordinates as x, y, z.", 4)
					return
				end
				local okCall, moved, message = pcall(Admin.teleportTo, x, y, z)
				notify("Admin", tostring(okCall and message or moved), okCall and moved and 4 or 5)
			end, "Move your character to the coordinates.")
			createButton(admin, "Copy my coordinates", function()
				local okCall, shown, output = pcall(Admin.runCommand, "coords")
				local text = okCall and shown and output or nil
				if type(text) == "string" and Admin.copy(text) then
					notify("Admin", "Coordinates copied: " .. text, 4)
				else
					notify("Admin", type(text) == "string" and text or "The coordinates could not be read.", 5)
				end
			end, "Copy your current position to the clipboard.")

			admin:CreateSection("Remote spy")
			createToggle(admin, "AdminRemoteSpy", false, "Record outgoing remote calls for the remote spy panel.")
			createSlider(admin, "AdminSpyBuffer", { 20, 2000 }, 10, " calls", 200, "Number of remote calls kept by the spy.")
			local adminSpyParagraph = admin:CreateParagraph({
				Title = "Remote spy",
				Content = "no remote calls captured",
			})
			createButton(admin, "Clear spy buffer", function()
				local spy = Ctx.RemoteSpy
				if spy and type(spy.clear) == "function" then
					pcall(spy.clear)
				end
				if refreshAdmin then
					pcall(refreshAdmin)
				end
				notify("Admin", "Remote spy buffer cleared.", 3)
			end, "Empty the remote spy history.")
			createButton(admin, "Export spy log", function()
				local spy = Ctx.RemoteSpy
				if not spy or type(spy.export) ~= "function" then
					notify("Admin", "The remote spy module is not available.", 4)
					return
				end
				local okCall, path, message = pcall(spy.export)
				if okCall and path then
					notify("Admin", "Spy log saved: " .. tostring(path), 5)
				else
					notify("Admin", tostring(okCall and message or path), 5)
				end
			end, "Write the remote spy log into AOTRSuite/logs.")

			admin:CreateSection("Master switches")
			createButton(admin, "Enable all automation", function()
				local okCall, done, message = pcall(Admin.setAutomation, true)
				notify("Admin", tostring(okCall and message or done), okCall and done and 4 or 5)
				Hub.refresh()
			end, "Turn on every automation feature of the suite.")
			createButton(admin, "Disable all automation", function()
				local okCall, done, message = pcall(Admin.setAutomation, false)
				notify("Admin", tostring(okCall and message or done), okCall and done and 4 or 5)
				Hub.refresh()
			end, "Turn every automation feature off.")

			admin:CreateSection("Admin settings")
			createToggle(admin, "AdminConfirmRisky", true, "Require the word confirm after risky console commands (hop, rejoin, panic, release).")
			createSlider(admin, "AdminTeleportOffset", { 0, 30 }, 1, " studs", 4, "Distance kept from a player when teleporting to them.")

			admin:CreateSection("Command console")
			admin:CreateParagraph({
				Title = "Commands",
				Content = type(Admin.helpText) == "function" and Admin.helpText() or "",
			})
			adminInputs.command = ""
			admin:CreateInput({
				Name = "Command",
				CurrentValue = "",
				PlaceholderText = "help",
				RemoveTextAfterFocusLost = false,
				Flag = "AOTR_AdminCommand",
				Tooltip = "Console command. Press Run command to execute it.",
				Callback = function(text)
					adminInputs.command = tostring(text or "")
				end,
			})
			local adminCommandParagraph = admin:CreateParagraph({
				Title = "Command output",
				Content = "Type help and press Run command.",
			})
			local adminHistoryParagraph = admin:CreateParagraph({
				Title = "Command history",
				Content = "(empty)",
			})
			createButton(admin, "Run command", function()
				local text = tostring(adminInputs.command or "")
				if text:match("^%s*$") then
					notify("Admin", "Enter a command first. Type help for the list.", 4)
					return
				end
				local okCall, success, output = pcall(Admin.runCommand, text)
				if not okCall then
					notify("Admin", tostring(success), 5)
				else
					notify("Admin", success and "Command done." or tostring(output), success and 3 or 5)
				end
				if refreshAdmin then
					pcall(refreshAdmin)
				end
			end, "Run the command in the console.")

			refreshAdmin = function()
				if hubStopped then
					return
				end
				pcall(function()
					adminOwnerParagraph:Set({ Title = "Owner", Content = ownerSummary() })
				end)
				pcall(function()
					local okInfo, text = pcall(Admin.serverSummary)
					if okInfo and type(text) == "string" then
						adminServerParagraph:Set({ Title = "Server", Content = text })
					end
				end)
				pcall(function()
					local okPlayers, text = pcall(Admin.playersSummary, 12)
					if okPlayers and type(text) == "string" then
						adminPlayersParagraph:Set({ Title = "Online players", Content = text })
					end
				end)
				pcall(function()
					local spy = Ctx.RemoteSpy
					local text = "the remote spy module is not available"
					if spy then
						local lines = {}
						if type(spy.summary) == "function" then
							local okSummary, summary = pcall(spy.summary, 4)
							if okSummary and type(summary) == "string" then
								table.insert(lines, summary)
							end
						end
						if type(spy.recentLines) == "function" then
							local okRecent, recent = pcall(spy.recentLines, 8)
							if okRecent and type(recent) == "table" and #recent > 0 then
								table.insert(lines, "")
								table.insert(lines, "Recent:")
								for _, line in ipairs(recent) do
									table.insert(lines, tostring(line))
								end
							end
						end
						if #lines > 0 then
							text = table.concat(lines, "\n")
						end
					end
					adminSpyParagraph:Set({ Title = "Remote spy", Content = text })
				end)
				pcall(function()
					local output = "(no output)"
					if type(Admin.lastOutput) == "function" then
						local okOutput, text = pcall(Admin.lastOutput)
						if okOutput and type(text) == "string" and text ~= "" then
							output = text
						end
					end
					adminCommandParagraph:Set({ Title = "Command output", Content = output })
				end)
				pcall(function()
					local history = {}
					if type(Admin.history) == "function" then
						local okHistory, list = pcall(Admin.history)
						if okHistory and type(list) == "table" then
							history = list
						end
					end
					local lines = {}
					for index = #history, math.max(1, #history - 7), -1 do
						local entry = history[index]
						if type(entry) == "table" then
							table.insert(
								lines,
								string.format(
									"[%s] %s%s",
									entry.ok and "ok" or "fail",
									tostring(entry.command or "?"),
									entry.ok and "" or (" - " .. tostring(entry.output or ""))
								)
							)
						end
					end
					adminHistoryParagraph:Set({ Title = "Command history", Content = #lines > 0 and table.concat(lines, "\n") or "(empty)" })
				end)
			end
			pcall(refreshAdmin)
		end

		------------------------------------------------------------------
		-- Live stats refresh
		------------------------------------------------------------------
		local function refreshStats()
			if hubStopped then
				return
			end
			if ownerParagraph then
				pcall(function()
					ownerParagraph:Set({ Title = "Owner lock", Content = ownerSummary() })
				end)
			end
			if refreshAdmin then
				pcall(refreshAdmin)
			end
			local snapshot = Ctx.Stats.snapshot()
			local lines = {}
			for _, entry in ipairs(Ctx.Stats.CURRENCIES) do
				local value = snapshot[entry.key]
				if type(value) == "number" then
					table.insert(lines, string.format("%s: %s", entry.label, Util.formatNumber(value)))
				end
			end
			table.insert(lines, "")
			table.insert(lines, string.format("Missions: %d", snapshot.session.missions))
			table.insert(lines, string.format("Raids: %d", snapshot.session.raids))
			table.insert(lines, string.format("Waves: %d", snapshot.session.waves))
			table.insert(lines, string.format("Titans killed: %d", snapshot.session.titansKilled))
			table.insert(lines, string.format("Reloads: %d", snapshot.session.bladesReloaded))
			table.insert(lines, string.format("Session: %s", Util.formatDuration(snapshot.sessionSeconds)))
			pcall(function()
				statsParagraph:Set({
					Title = "Player Stats",
					Content = table.concat(lines, "\n"),
				})
			end)

			if macroParagraph then
				pcall(function()
					local names = {}
					if Ctx.MacroRecorder and type(Ctx.MacroRecorder.list) == "function" then
						local okList, list = pcall(Ctx.MacroRecorder.list)
						if okList and type(list) == "table" then
							names = list
						end
					end
					local macroState = (Ctx.MacroRecorder and Ctx.MacroRecorder.state) or {}
					local queue = {}
					if Ctx.TaskSequencer and type(Ctx.TaskSequencer.getQueue) == "function" then
						local okQueue, list = pcall(Ctx.TaskSequencer.getQueue)
						if okQueue and type(list) == "table" then
							queue = list
						end
					end
					local queueState = (Ctx.TaskSequencer and Ctx.TaskSequencer.state) or {}
					local summary = {
						"Macros: " .. (#names > 0 and table.concat(names, ", ") or "none"),
						string.format("Recording: %s | Playing: %s (%s)", tostring(macroState.recording == true), tostring(macroState.playing == true), tostring(macroState.currentMacro or "-")),
						string.format("Queue (%d): %s", #queue, #queue > 0 and table.concat(queue, " -> ") or "empty"),
						string.format("Queue running: %s | Step: %s", tostring(queueState.running == true), tostring(queueState.currentTask or "-")),
					}
					macroParagraph:Set({
						Title = "Macros & Queue",
						Content = table.concat(summary, "\n"),
					})
				end)
			end

			if visualsParagraph then
				pcall(function()
					local visualsState = (Ctx.Visuals and Ctx.Visuals.state) or {}
					visualsParagraph:Set({
						Title = "ESP status",
						Content = string.format(
							"Active: %s\nTitans: %s | Napes: %s | Stations: %s | Drops: %s | Players: %s | Dangers: %s | Tracers: %s",
							tostring(visualsState.active == true),
							tostring(visualsState.titans or 0),
							tostring(visualsState.napes or 0),
							tostring(visualsState.stations or 0),
							tostring(visualsState.drops or 0),
							tostring(visualsState.players or 0),
							tostring(visualsState.dangers or 0),
							tostring(visualsState.tracers or 0)
						),
					})
				end)
			end

			if telemetryParagraph then
				pcall(function()
					local snapshotData = {}
					if Ctx.Telemetry and type(Ctx.Telemetry.snapshot) == "function" then
						local okSnap, data = pcall(Ctx.Telemetry.snapshot)
						if okSnap and type(data) == "table" then
							snapshotData = data
						end
					end
					local telemetryLines = snapshotData.lines
					telemetryParagraph:Set({
						Title = "Live telemetry",
						Content = (type(telemetryLines) == "table" and #telemetryLines > 0) and table.concat(telemetryLines, "\n") or "waiting for data",
					})
				end)
			end

			if gachaParagraph then
				pcall(function()
					local gachaState = (Ctx.Economy and Ctx.Economy.state) or {}
					gachaParagraph:Set({
						Title = "Gacha & Gear status",
						Content = string.format(
							"Rolls: %s\nLast result: %s\nStop reason: %s\nActions: %s",
							tostring(gachaState.rolls or 0),
							tostring(gachaState.lastRollResult or "-"),
							tostring(gachaState.stopReason or "-"),
							tostring(gachaState.actions or 0)
						),
					})
				end)
			end
		end

		------------------------------------------------------------------
		-- Keybind listener, auto save and live refresh loops
		------------------------------------------------------------------

		local function toggleWindowVisibility()
			local win = Hub.window()
			if win == nil then
				return
			end
			-- Rayfield and the built in window both toggle through
			-- SetVisibility / SetVisible with a boolean.
			local visible = true
			if type(win.IsVisible) == "function" then
				local okVisible, value = pcall(win.IsVisible, win)
				if okVisible then
					visible = value == true
				end
			end
			if type(win.SetVisibility) == "function" then
				pcall(win.SetVisibility, win, not visible)
			elseif type(win.SetVisible) == "function" then
				pcall(win.SetVisible, win, not visible)
			end
		end

		if not inputConnected then
			inputConnected = true
			local okConnect = pcall(function()
				local userInput = game:GetService("UserInputService")
				local signal = userInput and userInput.InputBegan
				if signal == nil then
					return
				end
				inputConnection = signal:Connect(function(input)
					if hubStopped then
						return
					end
					if not input or input.KeyCode == nil then
						return
					end
					local okName, keyName = pcall(function()
						return input.KeyCode.Name
					end)
					if not okName or keyName == nil then
						keyName = tostring(input.KeyCode)
					end
					keyName = tostring(keyName)

					if listeningKey then
						if keyName == "Escape" then
							listeningKey = nil
						else
							local keys = settings().Keybinds
							if type(keys) ~= "table" then
								keys = {}
								settings().Keybinds = keys
							end
							keys[listeningKey] = keyName
							listeningKey = nil
							scheduleSave()
						end
						refreshKeyButtons()
						return
					end

					-- Do not trigger hotkeys while a text box is focused.
					local focused = nil
					pcall(function()
						if userInput and type(userInput.GetFocusedTextBox) == "function" then
							focused = userInput:GetFocusedTextBox()
						end
					end)
					if focused then
						return
					end

					local keys = settings().Keybinds
					if type(keys) ~= "table" then
						return
					end
					local function matches(action)
						local bound = keys[action]
						return type(bound) == "string" and bound ~= "" and string.lower(bound) == string.lower(keyName)
					end

					-- The panic key itself is handled by the Panic module.
					if matches("ToggleUI") then
						toggleWindowVisibility()
					elseif matches("ToggleFarm") then
						Config.Set("AutoFarm", settings().AutoFarm ~= true)
						Hub.refresh()
						scheduleSave()
					elseif matches("ToggleESP") then
						Config.Set("TitanEsp", settings().TitanEsp ~= true)
						Hub.refresh()
						scheduleSave()
					end
				end)
			end)
			if not okConnect then
				Util.warn("the keybind listener could not be attached")
			end
		end

		if type(configUnsubscribe) ~= "function" then
			local okSub, unsubscribe = pcall(Config.onChanged, function()
				if hubStopped then
					return
				end
				scheduleSave()
			end)
			if okSub and type(unsubscribe) == "function" then
				configUnsubscribe = unsubscribe
			end
		end

		if not loopsStarted then
			loopsStarted = true
			local myGeneration = loopGeneration

			-- The config is written a moment after the last change, so
			-- dragging a slider does not write a hundred files. Both
			-- loops end with the window and the generation token, so a
			-- rebuild never runs two copies of them.
			task.spawn(function()
				while not hubStopped and myGeneration == loopGeneration do
					task.wait(1)
					if hubStopped or myGeneration ~= loopGeneration then
						break
					end
					if saveTimer > 0 and Util.now() - saveTimer > 1.5 then
						saveTimer = 0
						Config.Save()
					end
				end
			end)

			task.spawn(function()
				while not hubStopped and myGeneration == loopGeneration do
					task.wait(2)
					if hubStopped or myGeneration ~= loopGeneration then
						break
					end
					pcall(refreshStats)
					pcall(refreshReport)
				end
			end)
		end

		return window
	end

	-- Tears the interface down for good: the hotkey listener, the config
	-- listener, the refresh loops and the window itself. Stop and Panic
	-- call this so nothing keeps running against a dead config.
	Hub.destroy = function()
		hubStopped = true
		loopGeneration = loopGeneration + 1
		if inputConnection then
			pcall(function()
				inputConnection:Disconnect()
			end)
			inputConnection = nil
		end
		inputConnected = false
		if type(configUnsubscribe) == "function" then
			pcall(configUnsubscribe)
			configUnsubscribe = nil
		end
		listeningKey = nil
		saveTimer = 0
		local oldWindow = window
		window = nil
		if oldWindow then
			pcall(function()
				if type(oldWindow.Destroy) == "function" then
					oldWindow:Destroy()
				elseif type(oldWindow.destroy) == "function" then
					oldWindow:destroy()
				end
			end)
		end
		uiProvider = nil
		ownerParagraph = nil
		refreshAdmin = nil
		configReleaseArmedAt = 0
		resetSettingsArmedAt = 0
		resetSettingsButton = nil
		deleteProfileArmedAt = 0
		deleteProfileButton = nil
		deleteProfileName = nil
		adminInputs = {}
	end

	Hub.window = function()
		return window
	end

	-- One place answers whether the menu window is on screen, whichever
	-- provider built it (Rayfield and the built in window both have
	-- IsVisible). The Auto Farm attack click asks this before it sends a
	-- synthetic click, so a swing never lands while the player is clicking
	-- a menu button.
	Util.menuVisibleCheck = function()
		local win = window
		if win == nil then
			return false
		end
		if type(win.IsVisible) == "function" then
			local ok, visible = pcall(win.IsVisible, win)
			return ok and visible == true
		end
		return false
	end

	-- Which interface library ended up being used, shown in the console.
	Hub.providerName = function()
		if uiProvider == Rayfield then
			return "Rayfield"
		end
		if uiProvider then
			return "built in"
		end
		return "none"
	end

	Hub.notify = notify

	-- Current values of the keybind buttons, for the diagnostics tab.
	Hub.keybindState = function()
		return listeningKey
	end

	return Hub
end
