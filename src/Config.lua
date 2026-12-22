--[[
	AOTR Suite :: Config
	Schema + multi profile configuration store.

	Design notes
	------------
	* The schema is intentionally a superset of the classic `TekkitConfig`
	  table, so configs written for Tekkit Hub keep loading unchanged.
	* Profiles are stored one file per profile under a single folder:
	      AOTRSuite/configs/<profile>.json
	  and the active profile name lives in
	      AOTRSuite/active.txt
	  This fixes the "unorganized / duplicated config files" problem.
	* Every write goes through an atomic temp-file swap and a single flight
	  guard, which fixes the race condition on file loading.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Config = {}

	------------------------------------------------------------------
	-- Schema
	------------------------------------------------------------------

	Config.ROOT_FOLDER = "AOTRSuite"
	Config.CONFIG_FOLDER = "AOTRSuite/configs"
	Config.ACTIVE_FILE = "AOTRSuite/active.txt"
	Config.DEFAULT_PROFILE = "default"
	Config.SCHEMA_VERSION = 2

	Config.DEFAULTS = {
		-- ===== FARM =====
		AutoFarm = false,
		FarmMethod = "Blade", -- "Blade" | "Hover" | "Teleport"
		DisableHovering = false,
		TargetPriority = "Closest", -- "Closest" | "Bosses First" | "Crawlers & Abnormals" | "Lowest HP"
		HoverHeight = 265,
		HoverSpeed = 3000,
		BehindNapeDistance = 2,
		TeleportTitans = false,
		HitDistance = 1000,
		MultiHit = 9,
		BossDamage = 9,
		DamageExtender = false,
		DamageMultiplier = 3,
		InfiniteSpears = false,
		NapeExtend = false,
		TitanEsp = false,
		NoTitanLag = true,
		DisableRendering = true,
		AutoUseSkills = false,

		-- ===== RELOAD / REFILL =====
		AutoReload = false,
		AutoRefill = false,
		ReloadStation = "Safest", -- "Safest" | "Nearest"
		SafetyTime = 30, -- hard minimum is 30 seconds

		-- ===== CLAIMS =====
		ClaimAchievements = false,
		ClaimQuests = false,
		ClaimBattlePass = true,
		-- ClaimDailyReward has no toggle on purpose, it is always active.

		-- ===== BOOSTS =====
		BuyBoosts = false,
		ItemtoBuyWith = "Canes", -- "Canes" | "Gems" | "Pumpkins"
		Boosts = { "2x Gold Boost [2h]" },

		-- ===== AUTO START =====
		AutoStart = false,
		AutoStartType = "Missions", -- "Missions" | "Raids"
		AutoStartMap = "Shiganshina",
		AutoStartObjective = "Breach",
		AutoStartDifficulty = "Hardest (w/ Freedom)",
		AutoStartModifiers = {
			"No Skills",
			"No Talents",
			"Nightmare",
			"Oddball",
			"Injury Prone",
			"Chronic Injuries",
			"Fog",
			"Glass Cannon",
			"Time Trial",
		},
		PlayBoostedMap = false,
		AutoReturn = false,
		ReturnAmount = 15,
		Kaitun = false,

		-- ===== WAVES =====
		WaveToDieAt = 0,
		AutoWaveDie = false,
		WavesRollBlessing = false,
		WavesBuyUpgrades = false,
		WavesAutoUpgrade = false,
		WavesAutoSkip = false,
		WavesGetCrates = false,
		WavesUpgradesToBuy = {},
		TargetBoss = false,

		-- ===== PROGRESSION =====
		AutoPrestige = false,
		PrestigeToStopAt = 5,
		AutoSkillTree = false,
		LeftPath = "Skill Cooldown",
		MiddlePath = "Damage",
		RightPath = "Damage Reduction",
		PathPriority = "Middle",

		-- ===== WEBHOOK =====
		Webhook = false,
		WebhookLink = "",
		ShowUsername = true,
		SendSafetyUpdate = false,

		-- ===== MISC =====
		AntiAFK = true,
		ShadowBanCheck = false,
		PrivateServerCode = "-",
		LeaveIfMorePlayers = false,
		AutoSelectSlot = true,
		Slot = "A",
		StreakAmount = 0,
		StreakDie = false,

		-- ===== COMBAT ENGINE (CombatPro) =====
		CombatEngine = "Classic", -- "Classic" | "Nape Orbit" | "Behind-Neck Lock" | "Bezier Strike" | "Hit and Run" | "Aerial Dive"
		OrbitRadius = 18,
		OrbitElevation = 12,
		OrbitPitch = 0,
		OrbitVelocity = 140,
		StrafeSpeed = 120,
		PredictionEnabled = true,
		PredictionLead = 0.15,
		AutoCrit = false,
		CritWindow = 0.35,
		AutoDodge = false,
		DodgeRange = 28,
		AntiRagdoll = true,
		FallProtection = true,
		AutoBladeSwap = false,
		CombatCombo = false,
		ComboLength = 4,
		ComboInterval = 0.35,
		TargetHysteresis = 0,
		LungeDodge = false,
		ThreatHorizon = 0.6,
		AutoParry = false,
		ParryWindow = 0.25,
		LowHpRetreat = false,
		RetreatHpPercent = 30,
		RetreatRecoverPercent = 55,

		-- ===== RAID SOLVER =====
		RaidSolver = false,
		RaidDodge = true,
		RaidEvac = true,
		RaidWeakPointFirst = true,
		RaidMinionClear = true,
		RaidMinionThreshold = 3,
		RaidMinionRadius = 120,
		RaidDangerRadius = 45,
		RaidDodgeSpeed = 180,
		RaidEvacSpeed = 220,
		RaidAutoSupply = true,
		RaidEnrageGuard = false,
		RaidEnrageHp = 30,
		RaidEnrageDistance = 36,
		RaidPhaseAlerts = false,
		RaidPhaseAlertCooldown = 15,
		RaidSupplyMemory = false,
		RaidSupplyCooldown = 5,
		RaidSupplyRange = 10,
		RaidEvacHold = 0,
		RaidScanInterval = 0.2,

		-- ===== SHIFTER =====
		ShifterAuto = false,
		ShifterTransformAt = 65,
		ShifterEjectAt = 25,
		ShifterSkillQueue = { "Skill 1", "Skill 2", "Skill 3", "Skill 4" },
		ShifterAutoEject = false,
		ShifterBossLock = true,
		StatPreset = "Balanced", -- "Full DMG" | "Balanced" | "Crit/Speed"
		AutoStatDistribute = false,
		AutoAwakening = false,
		AutoResonance = false,
		MasteryFarm = false,
		ShifterBurstOnAwaken = false,
		ShifterGaugePredict = false,
		ShifterGaugeAt = 100,
		ShifterTransformLead = 1,
		ShifterEjectHp = 0,

		-- ===== ECONOMY / GACHA / GEAR =====
		AutoQuests = false,
		QuestCategories = { "Daily", "Weekly", "Story", "Side" },
		AutoEventRewards = false,
		AutoPromoCodes = false,
		PromoCodes = {},
		AutoOpenChests = false,
		AutoSalvage = false,
		SalvageRarities = { "Common", "Uncommon" },
		AutoRoll = false,
		RollStopKeywords = { "Mythical", "Legendary", "Artifact" },
		RollStopFamilies = {},
		RollStopClans = {},
		RollMaxSpins = 50,
		AutoCraft = false,
		AutoUpgradeGear = false,
		AutoEquipBest = false,
		RollSessionLimit = 0,
		RollStopMemories = {},
		SalvageKeepKeywords = {},
		UpgradePriority = "Lowest Rarity", -- "Lowest Rarity" | "Highest Rarity"

		-- ===== AFK LOOP / SERVER =====
		AfkLoop = false,
		AutoJoinLobby = false,
		AutoNextStage = false,
		AutoCollectDrops = false,
		AntiStuck = true,
		AntiStuckTimeout = 3,
		AutoStillPlaying = true,
		AutoRejoin = false,
		AutoServerHop = false,
		ServerHopMode = "Lowest Players", -- "Lowest Players" | "Lowest Ping" | "Active Event"
		ServerHopMaxPlayers = 3,
		HopPingCheck = false,
		MaxPing = 250,
		HopCooldown = 20,
		RejoinBackoff = false,
		RejoinMaxAttempts = 5,
		DropMagnetRadius = 120,

		-- ===== MACROS / SEQUENCER =====
		AutoExec = false,
		MacroLoop = false,
		ActiveMacro = "",
		TaskQueue = {},
		TaskLoop = false,
		MacroSpeed = 1,
		MacroSmooth = false,
		MacroSmoothTime = 0.25,
		TaskRetryLimit = 0,
		TaskContinueOnError = true,

		-- ===== UI / VISUALS / TELEMETRY =====
		ThemeName = "Dark", -- "Dark" | "Midnight" | "Ocean" | "Crimson" | "Forest"
		Keybinds = {
			ToggleUI = "RightShift",
			ToggleFarm = "F2",
			ToggleESP = "F3",
			Panic = "End",
		},
		EspNapes = true,
		EspBosses = true,
		EspStations = false,
		EspDrops = false,
		EspPlayers = false,
		EspDangerZones = true,
		EspTracers = false,
		HudVisible = true,
		UiOpacity = 100,
		UiCompact = false,
		HudShowRates = true,
		HudShowClearTime = true,
		HudLock = false,
		EspMaxDistance = 0,
		EspDistanceLabels = false,
		EspCurrentTarget = false,
		WaypointBeacon = false,

		-- ===== STEALTH / WEBHOOK ALERTS =====
		Humanizer = false,
		HumanizeJitter = 25,
		ReactionDelay = 0.12,
		OrbitVariance = 0.2,
		CameraSmooth = false,
		ProximityDetect = false,
		ProximityRadius = 80,
		ProximityAction = "Pause", -- "Pause" | "Server Hop" | "Notify"
		StaffKeywords = { "Admin", "Moderator", "Staff", "Owner", "Creator", "Developer" },
		WebhookAlerts = false,
		RareDropKeywords = { "Mythical", "Legendary", "Artifact", "Secret" },
		ProximityWhitelist = {},
		HumanizeMaxSpeed = 0,
		WebhookMention = "",
		WebhookMentionOnRare = false,
		PanicRestoreCamera = false,

		-- ===== OPTIMIZER =====
		PotatoMode = 0, -- 0 = off, 1..3 = increasing levels
		FpsCap = 0, -- 0 = off
		MemoryCleanup = true,
		MemoryCleanupInterval = 120,
		MultiInstanceSync = false,
		AutoPotato = false,
		AutoPotatoFps = 45,
		AutoPotatoHold = 4,
		KeepEffects = {},
		GcAggressive = false,

		-- ===== WATCHDOG / DIAGNOSTICS =====
		Watchdog = true,
		WatchdogTimeout = 5,
		DebugLogging = false,
		WatchdogMaxRestarts = 0,
		WatchdogStallAlerts = false,
		DiagnosticsBuffer = 200,

		-- ===== ADMIN / OWNER (owner claimed panel) =====
		AdminRemoteSpy = false,
		AdminSpyBuffer = 200,
		AdminTeleportOffset = 4,
		AdminConfirmRisky = true,
		AdminPinnedOwnerId = "",

		-- ===== CYCLE 3: COMBAT =====
		GasGuard = false,
		GasRefillPercent = 20,
		InfiniteStamina = false,
		DashAssist = false,
		DashBoost = 200,
		CounterAttack = false,
		CounterWindow = 0.45,
		CounterDamage = 600,
		PredictionAccel = false,
		PredictionMaxLead = 0.3,
		OrbitDirection = "Auto",
		OrbitFlipInterval = 0,
		FinishTargetHp = 0,

		-- ===== CYCLE 3: RAIDS =====
		RaidStageMachine = false,
		RaidBossProfiles = false,
		RaidBurstWindow = 4,
		RaidWeakPointOrder = "Default",
		RaidColossalRadius = 1.3,
		RaidAberrantRange = 25,
		RaidSmartEvac = false,
		RaidLeadDodge = false,
		RaidLeadTime = 0.4,
		RaidEscortDefense = false,
		RaidEscortRadius = 120,
		RaidWaveTracker = false,
		RaidMechanicTimers = false,
		RaidHardenedWarn = 12,
		RaidSupplyChoice = "Nearest",

		-- ===== CYCLE 3: SHIFTER =====
		ShifterCycle = false,
		ShifterCycleDelay = 6,
		ShifterOpener = {},
		ShifterSaveForBoss = false,
		ShifterBossPhaseHp = 50,
		ShifterBossScore = false,
		ShifterBossLockRange = 0,
		ShifterTreePlan = "Path Priority",
		ShifterTreeMaxClicks = 4,
		ShifterCustomStats = {},
		ShifterStatClicks = 3,
		ShifterMasteryRetryLimit = 0,
		ShifterComboTrigger = false,
		ShifterComboWindow = 8,

		-- ===== CYCLE 3: ECONOMY =====
		SalvageDupesOnly = false,
		SalvageMaxPerPass = 8,
		RollSessionStats = false,
		RollHistoryLimit = 50,
		ChestBatchLimit = 8,
		ChestStopKeywords = {},
		UpgradeMaxPerPass = 6,
		UpgradeStopLevel = 0,
		EquipSmartScore = false,
		EquipMaxPerPass = 6,
		ClaimOrder = "Default",
		BattlePassAutoSweep = false,

		-- ===== CYCLE 3: AFK / SERVER =====
		SmartHopScoring = false,
		HopPingWeight = 1,
		HopAvoidVisited = false,
		HopBlacklistMinutes = 15,
		HopBlacklistSize = 12,
		RejoinTarget = "Public Server",
		NextStagePolicy = "Next Then Retry",
		DropSweepCount = 1,
		DropMagnetStrength = 90,
		IdleNudge = false,
		IdleNudgeInterval = 120,
		HopOnLowPlayers = false,
		HopMinPlayers = 0,
		LobbyPreset = "Custom",

		-- ===== CYCLE 3: MACROS =====
		MacroPlaybackMode = "Forward",
		MacroCheckpoint = false,
		MacroRecordKeys = true,
		MacroRecordActionsOnly = false,
		MacroWaypointSpacing = 1.5,
		TaskTimeoutScale = 1,
		TaskRetryDelay = 0,
		TaskPersistProgress = false,

		-- ===== CYCLE 3: UI / HUD =====
		UiTooltips = true,
		UiNotifyHistory = 20,
		UiToastLimit = 3,
		UiRememberLayout = false,
		UiWindowGeometry = "",
		HudShowBests = false,
		HudShowTotals = false,
		HudScale = 100,
		HudOpacity = 90,
		HudRememberPosition = false,
		HudPosition = "16,16",

		-- ===== CYCLE 3: VISUALS =====
		EspChams = false,
		EspChamsMode = "AlwaysOnTop",
		EspChamFill = 30,
		EspHealthBars = false,
		EspThreatArrows = false,
		EspArrowRange = 400,
		EspTracerOrigin = "Bottom",
		EspTracerColor = "",
		EspColorTitans = "",
		EspColorBosses = "",
		EspColorNapes = "",
		EspColorDrops = "",
		WaypointPath = false,
		CameraFov = 0,
		CameraMaxZoom = 0,
		CameraOrbit = false,
		CameraOrbitRadius = 24,
		CameraOrbitSpeed = 30,
		CameraOrbitHeight = 8,

		-- ===== CYCLE 3: SAFETY / WEBHOOK =====
		ReactionDelayMin = 0,
		HumanizeBurstChance = 0,
		HumanizeBurstDuration = 1.5,
		HumanizeBreakEvery = 0,
		HumanizeBreakLength = 15,
		ProximityStaffOnly = false,
		ProximityScanInterval = 0.5,
		ProximityAlertCooldown = 30,
		ProximityHopCooldown = 5,
		ProximityChatMemory = 60,
		WebhookQueueSize = 8,
		WebhookRetries = 0,
		WebhookRetryDelay = 1,
		WebhookSummary = false,
		WebhookSummaryInterval = 300,
		PanicHoldTime = 0,
		PanicRejoin = false,
		PanicDisableAll = false,
		PanicRestoreCharacter = true,
		PanicAuditLog = false,

		-- ===== CYCLE 3: OPTIMIZER =====
		RamGuard = false,
		RamLimitMb = 2000,
		AdaptiveQuality = false,
		AdaptiveQualityFps = 45,
		AdaptiveQualityHold = 3,
		LodOptimize = false,
		TerrainOptimize = false,
		LightingOptimize = false,
		ExtraEffectClasses = {},

		-- ===== CYCLE 3: WATCHDOG / DIAGNOSTICS =====
		WatchdogBackoff = false,
		WatchdogBackoffMax = 30,
		WatchdogAutoRecover = false,
		WatchdogRecoverDelay = 60,
		DiagnosticsGroupErrors = false,
		DiagnosticsAutoExport = false,
		DiagnosticsAutoExportAfter = 3,
		RemoteLogFilter = "",
		DebugConsole = false,
		InspectMaxLines = 80,

		-- ===== CYCLE 4: COMBAT & FARM =====
		SpearBossOnly = false,
		NapeExtendSize = 12,
		CritDamage = 500,
		AutoDodgeIgnoreTarget = false,
		TargetMaxDistance = 0,

		-- ===== CYCLE 4: RAIDS, SHIFTER & WAVES =====
		RaidTargetStick = 0,
		RaidWeakPointDamage = 500,
		RaidStageAlerts = false,
		ShifterCycleMaxAttempts = 0,
		ShifterMasteryDelay = 3,
		WavesAnnounceWave = false,
		WavesActionInterval = 0.6,
		WavesBlessingMaxRolls = 0,

		-- ===== CYCLE 4: ECONOMY, CLAIM & BOOSTS =====
		BoostBuyInterval = 5,
		BoostBuyLimit = 0,
		RollStopPause = 30,
		SalvageMinLevel = 0,
		AutoStartFailLimit = 0,
		ClaimCooldown = 3,

		-- ===== CYCLE 4: MACROS, OPTIMIZER & WATCHDOG =====
		MacroLoopDelay = 0,
		TaskLoopLimit = 0,
		OptimizerScanInterval = 5,
		WatchdogErrorLimit = 0,
		EspTracerBossesOnly = false,

		-- ===== CYCLE 4: STEALTH, WEBHOOK & PANIC =====
		StealthHeatDecay = 2,
		StealthHeatHopAt = 0,
		StealthAlertToast = true,
		WebhookGlobalCooldown = 2,
		WebhookKindCooldown = 5,
		PanicHistoryLimit = 10,

		-- ===== PROFILE =====
		ConfigProfile = Config.DEFAULT_PROFILE,
		ConfigSchema = Config.SCHEMA_VERSION,
	}

	-- Difficulty ladder used by Auto Start. "Hardest (w/ Freedom)" is the
	-- top tier that is only selectable once Freedom is unlocked.
	Config.DIFFICULTIES = {
		{ name = "Easy", grade = 2 },
		{ name = "Normal", grade = 5 },
		{ name = "Hard", grade = 8 },
		{ name = "Severe", grade = 11 },
		{ name = "Aberrant", grade = 14 },
		{ name = "Freedom", grade = 15 },
		{ name = "Hardest (w/ Freedom)", grade = 15 },
	}

	Config.CURRENCIES = { "Canes", "Gems", "Pumpkins" }

	------------------------------------------------------------------
	-- Current state
	------------------------------------------------------------------

	Config.Data = Util.deepCopy(Config.DEFAULTS)
	Config.ActiveProfile = Config.DEFAULT_PROFILE

	------------------------------------------------------------------
	-- Filesystem helpers
	------------------------------------------------------------------

	local function ensureFolder(path)
		if not Util.hasMakeFolder then
			return
		end
		-- Walk the path and create every segment. Most executors create
		-- parents automatically, but a few do not.
		local parts = {}
		for segment in string.gmatch(path, "[^/\\]+") do
			parts[#parts + 1] = segment
		end
		local current = ""
		for _, segment in ipairs(parts) do
			current = current .. "/" .. segment
			pcall(makefolder, current)
		end
	end

	local function writeAtomic(path, content)
		if not Util.hasFileIO then
			return false
		end
		ensureFolder(Config.CONFIG_FOLDER)
		local temp = path .. ".tmp"
		local ok = pcall(function()
			writefile(temp, content)
		end)
		if not ok then
			return false
		end
		local data = Util.safe(readfile, temp)
		if data == nil then
			pcall(function()
				delfile(temp)
			end)
			return false
		end
		pcall(function()
			writefile(path, data)
		end)
		pcall(function()
			delfile(temp)
		end)
		return true
	end

	local function removeFile(path)
		if Util.hasDeleteFile then
			pcall(delfile, path)
		end
	end

	------------------------------------------------------------------
	-- Profile discovery
	------------------------------------------------------------------

	-- Profiles are compared by a normalised key, so "Farm One",
	-- "farm one" and "FarmOne" are the same profile and never end up as
	-- three separate files.
	local function profileKey(name)
		local key = string.lower(Util.sanitizeName(name))
		key = key:gsub("[%s%-]", "")
		return key
	end

	-- Lists profiles without duplicates. Files whose names only differ by
	-- case are treated as the same profile, which removes the duplicated
	-- config files that older versions produced.
	Config.listProfiles = function()
		local profiles = {}
		local seen = {}
		if not Util.hasFileIO then
			return profiles
		end
		ensureFolder(Config.CONFIG_FOLDER)
		local files = {}
		if Util.hasListFiles then
			local ok, list = pcall(listfiles, Config.CONFIG_FOLDER)
			if ok and type(list) == "table" then
				files = list
			end
		end
		if #files == 0 and Util.hasIsFile then
			-- Fall back to the known profiles we may have written before.
			for _, name in ipairs({ Config.DEFAULT_PROFILE, Config.ActiveProfile }) do
				local file = Config.CONFIG_FOLDER .. "/" .. Util.sanitizeName(name) .. ".json"
				if Util.safe(isfile, file) then
					table.insert(files, file)
				end
			end
		end
		for _, file in ipairs(files) do
			-- Backup copies live in a subfolder; recursive listfiles must not
			-- expose them as selectable profiles.
			local isBackup = type(file) == "string" and (string.find(file, "/backups/", 1, true) ~= nil or string.find(file, "\\backups\\", 1, true) ~= nil)
			if type(file) == "string" and not isBackup and file:match("%.json$") then
				local base = file:match("([^/\\]+)%.json$")
				local key = profileKey(base)
				if key ~= "" and not seen[key] then
					seen[key] = true
					table.insert(profiles, { name = base, file = file, key = key })
				end
			end
		end
		table.sort(profiles, function(a, b)
			return a.key < b.key
		end)
		return profiles
	end

	Config.profilePath = function(name)
		return Config.CONFIG_FOLDER .. "/" .. Util.sanitizeName(name) .. ".json"
	end

	------------------------------------------------------------------
	-- Schema migration
	------------------------------------------------------------------
	-- Older profiles (and TekkitConfig tables) are upgraded in place:
	-- missing keys come from DEFAULTS, wrong types are repaired, lists and
	-- keybinds are kept, and unknown keys survive. A profile loaded from
	-- an older schema is backed up before it is ever saved again.

	Config.lastMigration = nil

	local function coerceValue(defaultValue, value)
		local defaultType = type(defaultValue)
		if defaultType == "number" then
			local number = tonumber(value)
			if number == nil or number ~= number then
				return defaultValue
			end
			return number
		elseif defaultType == "boolean" then
			if type(value) == "boolean" then
				return value
			end
			return defaultValue
		elseif defaultType == "string" then
			if type(value) == "string" then
				return value
			end
			return defaultValue
		elseif defaultType == "table" then
			if type(value) ~= "table" then
				return Util.deepCopy(defaultValue)
			end
			local copy = Util.deepCopy(value)
			-- Dictionary defaults (Keybinds) get every missing entry filled.
			-- List defaults (Boosts, Keybinds lists, ...) keep the loaded list.
			local hasKeys = false
			if #defaultValue == 0 then
				for key, defaultEntry in pairs(defaultValue) do
					hasKeys = true
					copy[key] = coerceValue(defaultEntry, copy[key])
				end
			end
			if hasKeys then
				return copy
			end
			return copy
		end
		return value
	end

	Config.migrate = function(raw)
		local source = type(raw) == "table" and raw or {}
		local out = {}
		for key, defaultValue in pairs(Config.DEFAULTS) do
			if key ~= "ConfigSchema" then
				out[key] = coerceValue(defaultValue, source[key])
			end
		end
		-- Unknown keys are preserved so custom or newer options are never lost.
		for key, value in pairs(source) do
			if out[key] == nil then
				out[key] = Util.deepCopy(value)
			end
		end
		out.ConfigSchema = Config.SCHEMA_VERSION
		return out
	end

	Config.backupProfile = function(name, raw, fromVersion)
		if not Util.hasFileIO or type(raw) ~= "string" then
			return nil
		end
		local folder = Config.CONFIG_FOLDER .. "/backups"
		ensureFolder(folder)
		local path = folder .. "/" .. Util.sanitizeName(name) .. "-v" .. tostring(tonumber(fromVersion) or 1) .. ".json"
		local ok = pcall(function()
			writefile(path, raw)
		end)
		if not ok then
			return nil
		end
		Config.lastMigration = {
			profile = Util.sanitizeName(name),
			from = tonumber(fromVersion) or 1,
			to = Config.SCHEMA_VERSION,
			backup = path,
		}
		Util.log("migrated profile:", name, "from schema", tostring(fromVersion or 1), "backup:", path)
		return path
	end

	------------------------------------------------------------------
	-- Load / save with single flight guard
	------------------------------------------------------------------

	-- Any load that starts while another one is running is queued instead
	-- of racing it. Combined with the generation counter this removes the
	-- race condition on file loading entirely.
	local loadGeneration = 0
	local loadInProgress = false
	local loadWaiters = {}

	local function releaseLoad()
		loadInProgress = false
		local waiters = loadWaiters
		loadWaiters = {}
		for _, waiter in ipairs(waiters) do
			waiter()
		end
	end

	local function rawLoad(name)
		local file = Config.profilePath(name)
		if not Util.hasFileIO then
			return false
		end
		if Util.hasIsFile and not Util.safe(isfile, file) then
			return false
		end
		local raw = Util.safe(readfile, file)
		if type(raw) ~= "string" or raw == "" then
			return false
		end
		local decoded = Util.jsonDecode(raw)
		if type(decoded) ~= "table" then
			return false
		end
		local fromVersion = tonumber(decoded.ConfigSchema) or 1
		if fromVersion < Config.SCHEMA_VERSION then
			Config.backupProfile(name, raw, fromVersion)
		end
		Config.Data = Config.migrate(decoded)
		Config.Data.ConfigProfile = Util.sanitizeName(name)
		Config.Data.ConfigSchema = Config.SCHEMA_VERSION
		Config.ActiveProfile = Config.Data.ConfigProfile
		return true
	end

	Config.loadProfile = function(name)
		name = Util.sanitizeName(name or Config.ActiveProfile)
		if loadInProgress then
			-- Queue behind the running load instead of starting a second one.
			local waiter
			waiter = function()
				Config.loadProfile(name)
			end
			table.insert(loadWaiters, waiter)
			return false
		end
		loadInProgress = true
		loadGeneration = loadGeneration + 1
		local generation = loadGeneration
		local ok = false
		ok = rawLoad(name)
		if generation ~= loadGeneration then
			-- A newer load superseded this one, drop the result.
			releaseLoad()
			return false
		end
		if ok then
			Config.writeActiveProfile(name)
			Config.notifyChanged()
		end
		releaseLoad()
		return ok
	end

	Config.writeActiveProfile = function(name)
		if not Util.hasFileIO then
			return
		end
		ensureFolder(Config.ROOT_FOLDER)
		writeAtomic(Config.ACTIVE_FILE, Util.sanitizeName(name))
	end

	Config.readActiveProfile = function()
		if not Util.hasFileIO then
			return nil
		end
		local raw = Util.safe(readfile, Config.ACTIVE_FILE)
		if type(raw) ~= "string" or raw == "" then
			return nil
		end
		return Util.sanitizeName(raw)
	end

	------------------------------------------------------------------
	-- Public API
	------------------------------------------------------------------

	Config.Save = function(name)
		name = Util.sanitizeName(name or Config.ActiveProfile)
		Config.Data.ConfigProfile = name
		Config.Data.ConfigSchema = Config.SCHEMA_VERSION
		Config.ActiveProfile = name
		if not Util.hasFileIO then
			return false
		end
		ensureFolder(Config.CONFIG_FOLDER)
		local ok = writeAtomic(Config.profilePath(name), Util.jsonEncode(Config.Data) or "")
		if ok then
			Config.writeActiveProfile(name)
			-- Remove any older duplicate that maps to the same profile key.
			local key = profileKey(name)
			for _, profile in ipairs(Config.listProfiles()) do
				if profile.key == key and profile.name ~= Util.sanitizeName(name) then
					removeFile(profile.file)
				end
			end
		end
		return ok
	end

	Config.New = function(name)
		name = Util.sanitizeName(name)
		Config.Data = Util.deepCopy(Config.DEFAULTS)
		Config.Data.ConfigProfile = name
		Config.ActiveProfile = name
		return Config.Save(name)
	end

	Config.Delete = function(name)
		name = Util.sanitizeName(name)
		removeFile(Config.profilePath(name))
		if profileKey(name) == profileKey(Config.ActiveProfile) then
			Config.ActiveProfile = Config.DEFAULT_PROFILE
			Config.Data = Util.deepCopy(Config.DEFAULTS)
			Config.writeActiveProfile(Config.DEFAULT_PROFILE)
		end
		return true
	end

	Config.Select = function(name)
		name = Util.sanitizeName(name)
		if not Config.loadProfile(name) then
			-- Selecting a profile that does not exist yet creates it.
			Config.New(name)
		end
		return Config.ActiveProfile
	end

	------------------------------------------------------------------
	-- Change notification (used by the Config tab to mark it dirty)
	------------------------------------------------------------------

	local changeListeners = {}

	Config.onChanged = function(callback)
		if type(callback) ~= "function" then
			return function() end
		end
		table.insert(changeListeners, callback)
		-- Returns the unsubscribe handle so modules that are torn down
		-- (the interface on Stop) do not stay on the listener list.
		return function()
			for index = #changeListeners, 1, -1 do
				if changeListeners[index] == callback then
					table.remove(changeListeners, index)
					break
				end
			end
		end
	end

	Config.notifyChanged = function()
		for _, callback in ipairs(changeListeners) do
			pcall(callback)
		end
	end

	Config.Get = function()
		return Config.Data
	end

	-- Dotted path setter: Config.Set("Farm.HoverHeight", 300)
	Config.Set = function(path, value)
		local segments = {}
		for segment in string.gmatch(tostring(path), "[^%.]+") do
			table.insert(segments, segment)
		end
		if #segments == 0 then
			return
		end
		local node = Config.Data
		for index = 1, #segments - 1 do
			local key = segments[index]
			if type(node[key]) ~= "table" then
				node[key] = {}
			end
			node = node[key]
		end
		node[segments[#segments]] = value
		Config.notifyChanged()
	end

	------------------------------------------------------------------
	-- Boot: auto load
	------------------------------------------------------------------

	-- Auto Load Config:
	--   1. start from the defaults
	--   2. overlay a `TekkitConfig` table if the user exported one
	--   3. overlay the profile that was active last time
	Config.AutoLoad = function()
		Config.Data = Util.deepCopy(Config.DEFAULTS)

		local genv = (getgenv and getgenv()) or _G
		local tekkit = genv.TekkitConfig
		if type(tekkit) == "table" then
			Config.Data = Config.migrate(Util.deepMerge(Config.Data, tekkit))
			Util.log("merged external TekkitConfig")
		end

		local active = Config.readActiveProfile()
		if active then
			if Config.loadProfile(active) then
				Util.log("auto loaded config profile:", active)
			end
		end

		if not Util.hasFileIO then
			Util.warn("executor has no file access, config persistence is disabled")
		end
		return Config.Data
	end

	return Config
end
