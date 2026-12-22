--[[
	AOTR Suite :: Features / Optimizer
	Potato mode, FPS cap, memory cleanup and multi instance sync.

	Potato mode has three independent levels:
		1 - shadows and world effects off (particles, beams, trails, smoke,
		    fire, sparkles, plus any ExtraEffectClasses)
		2 - level 1 plus low graphics quality and hidden decals/textures
		3 - level 2 plus 3D rendering disabled for background farming

	Independent toggles that are not tied to a potato level:
		RamGuard / RamLimitMb       raise the level to 3 when RAM passes the limit
		AdaptiveQuality             step the level up and down one step at a time
		LodOptimize                 lower model LOD and mesh render fidelity
		TerrainOptimize             flatten terrain water and decoration
		LightingOptimize            turn off environment reflections and soft shadows

	Every property that is changed is saved once with its original value
	and restored exactly when the level is lowered, when the feature is
turned off, or when the suite stops. Saved instances are kept in weak
tables so destroyed effects and meshes are not kept alive in memory.
	Nothing here is applied unless the user selects a level above zero or
	enables a toggle: the old unused config keys `DisableRendering` and
	`NoTitanLag` are deliberately ignored.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local Optimizer = {}

	local Workspace = Util.safe(function()
		return game:GetService("Workspace")
	end)
	local RunService = Util.RunService or Util.safe(function()
		return game:GetService("RunService")
	end)
	local Lighting = Util.safe(function()
		return game:GetService("Lighting")
	end)

	------------------------------------------------------------------
	-- State
	------------------------------------------------------------------

	local state = {
		level = 0,
		appliedLevel = nil,
		fpsCap = 0,
		fpsCapSupported = nil,
		fpsCapApplied = 0,
		previousFpsCap = nil,
		effectsDisabled = 0,
		texturesDisabled = 0,
		renderDisabled = false,
		lastEffectScan = 0,
		lastCleanupAt = Util.now(),
		cleanups = 0,
		memoryKb = nil,
		peers = {},
		syncEnabled = false,
		syncKey = nil,
		lastError = nil,
		-- Auto potato and FPS sampling
		userLevel = 0,
		autoBoosted = false,
		autoPotatoCount = 0,
		lastAutoBoostAt = nil,
		lowFpsSince = nil,
		fps = nil,
		fpsSamples = 0,
		fpsWindowStart = nil,
		frameConnectionConnected = false,
		gcRuns = 0,
		stats = { fpsSamples = 0, autoBoosts = 0, gcRuns = 0, adaptiveSteps = 0, ramBoosts = 0, cleanups = 0 },
		-- RAM guard, adaptive quality, LOD and independent options
		ramMb = nil,
		ramBoosted = false,
		ramBoostCount = 0,
		lastRamBoostAt = nil,
		ramLimitMb = nil,
		adaptiveLevel = 0,
		adaptiveSince = nil,
		adaptiveSteps = 0,
		lastAdaptiveAt = nil,
		lodActive = false,
		lodWasEnabled = false,
		lodSupported = nil,
		modelsOptimized = 0,
		meshesOptimized = 0,
		lastLodScan = nil,
		terrainActive = false,
		lightingActive = false,
		effectSignature = "",
	}
	Optimizer.state = state

	local NIL = {}
	local configUnsubscribe = nil
	local frameConnection = nil
	local frameCounter = 0

	-- Saved original values, stored once per instance and property. The
	-- table has weak keys, so an instance that is destroyed while potato
	-- mode is active is collected instead of being kept alive forever.
	local savedByInstance = setmetatable({}, { __mode = "k" })

	local function attempt(label, fn)
		local ok, err = pcall(fn)
		if not ok then
			state.lastError = tostring(label) .. ": " .. tostring(err)
		end
		return ok
	end

	local function currentSettings()
		local ok, settings = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(settings) == "table" then
			return settings
		end
		return {}
	end

	local function disconnectFrameCounter()
		if frameConnection then
			pcall(function()
				frameConnection:Disconnect()
			end)
			frameConnection = nil
		end
		state.frameConnectionConnected = false
	end

	-- Fallback FPS source: count rendered frames on Heartbeat. Used only
	-- when the engine does not expose GetRealPhysicsFPS.
	local function connectFrameCounter()
		if frameConnection then
			return
		end
		local ok = pcall(function()
			if RunService and RunService.Heartbeat and type(RunService.Heartbeat.Connect) == "function" then
				frameConnection = RunService.Heartbeat:Connect(function()
					frameCounter = frameCounter + 1
				end)
			end
		end)
		state.frameConnectionConnected = ok and frameConnection ~= nil
	end

	connectFrameCounter()

	local function saveAndSet(instance, prop, newValue)
		if instance == nil then
			return false, false
		end
		local marks = savedByInstance[instance]
		if marks and marks[prop] ~= nil then
			local okWrite = pcall(function()
				instance[prop] = newValue
			end)
			return okWrite, false
		end
		local okRead, oldValue = pcall(function()
			return instance[prop]
		end)
		if not okRead then
			return false, false
		end
		local okWrite = pcall(function()
			instance[prop] = newValue
		end)
		if not okWrite then
			return false, false
		end
		if not marks then
			marks = {}
			savedByInstance[instance] = marks
		end
		marks[prop] = oldValue == nil and NIL or oldValue
		return true, true
	end

	------------------------------------------------------------------
	-- Effect and texture scans
	------------------------------------------------------------------

	local EFFECT_CLASSES = {
		"ParticleEmitter",
		"Beam",
		"Trail",
		"Smoke",
		"Fire",
		"Sparkles",
	}
	local TEXTURE_CLASSES = { "Decal", "Texture" }

	local seenEffects = setmetatable({}, { __mode = "k" })
	local seenTextures = setmetatable({}, { __mode = "k" })
	local effectCursor = 1
	local textureCursor = 1

	local function ownCharacter()
		local player = Util.refreshLocalPlayer()
		return player and player.Character or nil
	end

	local function isInsideCharacter(instance, character)
		if not character then
			return false
		end
		local ok, result = pcall(function()
			return instance:IsDescendantOf(character)
		end)
		return ok and result == true
	end

	-- KeepEffects holds words that must never be stripped from effects.
	local function keepEffectWords()
		local settings = currentSettings()
		local list = settings.KeepEffects
		if type(list) ~= "table" or #list == 0 then
			return nil
		end
		local words = {}
		for _, value in ipairs(list) do
			if type(value) == "string" then
				local word = string.lower(value):match("^%s*(.-)%s*$")
				if word ~= "" then
					table.insert(words, word)
				end
			end
		end
		if #words == 0 then
			return nil
		end
		return words
	end

	local function isKeptEffect(instance, words)
		if not words then
			return false
		end
		local ok, kept = pcall(function()
			local name = string.lower(tostring(instance.Name or ""))
			for _, word in ipairs(words) do
				if string.find(name, word, 1, true) then
					return true
				end
			end
			local parent = instance.Parent
			if parent then
				local parentName = string.lower(tostring(parent.Name or ""))
				for _, word in ipairs(words) do
					if string.find(parentName, word, 1, true) then
						return true
					end
				end
			end
			return false
		end)
		return ok and kept == true
	end

	local function matchesAnyClass(instance, classes)
		local ok, matched = pcall(function()
			for _, className in ipairs(classes) do
				if instance:IsA(className) then
					return true
				end
			end
			return false
		end)
		return ok and matched == true
	end

	local function validClassName(value)
		if type(value) ~= "string" then
			return nil
		end
		local name = string.match(value, "^%s*(.-)%s*$")
		if name == "" or #name > 40 or not string.match(name, "^[%a_][%w_]*$") then
			return nil
		end
		return name
	end

	-- ExtraEffectClasses adds user class names (for example Highlight or
	-- PointLight) to the classes stripped from level 1 and above. The
	-- signature resets the scan cache when the list changes, so a newly
	-- added class is caught on the next pass.
	local function effectClassList(settings)
		local classes = {}
		local known = {}
		for _, name in ipairs(EFFECT_CLASSES) do
			table.insert(classes, name)
			known[name] = true
		end
		local parts = {}
		local extra = settings and settings.ExtraEffectClasses
		if type(extra) == "table" then
			for _, value in ipairs(extra) do
				local name = validClassName(value)
				if name and not known[name] then
					known[name] = true
					table.insert(classes, name)
					table.insert(parts, name)
				end
			end
		end
		return classes, table.concat(parts, ",")
	end

	local function refreshEffectClasses(settings)
		local classes, signature = effectClassList(settings)
		if signature ~= state.effectSignature then
			state.effectSignature = signature
			seenEffects = setmetatable({}, { __mode = "k" })
			effectCursor = 1
			return classes, true
		end
		return classes, false
	end

	-- Walks the descendants list with a cursor so one pass never scans the
	-- whole world. Only `limit` new effects are disabled per pass.
	local function scanEffects(limit)
		if state.level < 1 or not Workspace then
			return 0
		end
		local classes = refreshEffectClasses(currentSettings())
		local okList, list = pcall(function()
			return Workspace:GetDescendants()
		end)
		if not okList or type(list) ~= "table" or #list == 0 then
			return 0
		end
		if effectCursor > #list then
			effectCursor = 1
		end
		local character = ownCharacter()
		local keepWords = keepEffectWords()
		local disabled = 0
		local visited = 0
		local maxVisited = 600
		while visited < maxVisited do
			if effectCursor > #list then
				effectCursor = 1
			end
			local instance = list[effectCursor]
			effectCursor = effectCursor + 1
			visited = visited + 1
			if instance ~= nil and not seenEffects[instance] then
				if matchesAnyClass(instance, classes) then
					-- Kept effects are never touched and stay unseen, so a
					-- removed keyword can catch them on a later pass.
					if not isInsideCharacter(instance, character) and not isKeptEffect(instance, keepWords) then
						seenEffects[instance] = true
						local ok, wasNew = saveAndSet(instance, "Enabled", false)
						if ok and wasNew then
							state.effectsDisabled = state.effectsDisabled + 1
						end
						disabled = disabled + 1
						if disabled >= limit then
							break
						end
					end
				else
					seenEffects[instance] = true
				end
			end
			if visited >= #list then
				break
			end
		end
		return disabled
	end

	local function scanTextures(limit)
		if state.level < 2 or not Workspace then
			return 0
		end
		local okList, list = pcall(function()
			return Workspace:GetDescendants()
		end)
		if not okList or type(list) ~= "table" or #list == 0 then
			return 0
		end
		if textureCursor > #list then
			textureCursor = 1
		end
		local character = ownCharacter()
		local hidden = 0
		local visited = 0
		local maxVisited = 500
		while visited < maxVisited do
			if textureCursor > #list then
				textureCursor = 1
			end
			local instance = list[textureCursor]
			textureCursor = textureCursor + 1
			visited = visited + 1
			if instance ~= nil and not seenTextures[instance] then
				seenTextures[instance] = true
				if matchesAnyClass(instance, TEXTURE_CLASSES) and not isInsideCharacter(instance, character) then
					local ok, wasNew = saveAndSet(instance, "Transparency", 1)
					if ok and wasNew then
						state.texturesDisabled = state.texturesDisabled + 1
					end
					hidden = hidden + 1
					if hidden >= limit then
						break
					end
				end
			end
			if visited >= #list then
				break
			end
		end
		return hidden
	end

	------------------------------------------------------------------
	-- Independent toggles: terrain, lighting and LOD
	------------------------------------------------------------------
	-- These options are not tied to a potato mode level. They keep their
	-- own saved values, so changing the potato level never drops them and
	-- turning an option off restores exactly what it changed.

	local options = {
		terrain = { entries = {} },
		lighting = { entries = {} },
	}

	local function optionSet(group, instance, prop, value)
		if instance == nil then
			return false
		end
		for _, entry in ipairs(group.entries) do
			if entry.instance == instance and entry.prop == prop then
				if entry.value == value then
					return true
				end
				local okWrite = pcall(function()
					instance[prop] = value
				end)
				if okWrite then
					entry.value = value
				end
				return okWrite
			end
		end
		local okRead, oldValue = pcall(function()
			return instance[prop]
		end)
		if not okRead then
			return false
		end
		local okWrite = pcall(function()
			instance[prop] = value
		end)
		if not okWrite then
			return false
		end
		table.insert(group.entries, {
			instance = instance,
			prop = prop,
			oldValue = oldValue,
			hadValue = oldValue ~= nil,
			value = value,
		})
		return true
	end

	local function optionRestore(group)
		for index = #group.entries, 1, -1 do
			local entry = group.entries[index]
			if entry.hadValue then
				pcall(function()
					entry.instance[entry.prop] = entry.oldValue
				end)
			end
		end
		group.entries = {}
	end

	local function terrainObject()
		local ok, terrain = pcall(function()
			if not Workspace then
				return nil
			end
			local direct = Workspace.Terrain
			if direct then
				return direct
			end
			if type(Workspace.FindFirstChildOfClass) == "function" then
				return Workspace:FindFirstChildOfClass("Terrain")
			end
			return nil
		end)
		if ok then
			return terrain
		end
		return nil
	end

	local function syncTerrain(settings)
		if settings and settings.TerrainOptimize == true then
			local terrain = terrainObject()
			if terrain then
				-- A different terrain object (for example after a place
				-- change) restores the old one before it is saved again.
				if #options.terrain.entries > 0 and options.terrain.entries[1].instance ~= terrain then
					optionRestore(options.terrain)
				end
				optionSet(options.terrain, terrain, "WaterWaveSize", 0)
				optionSet(options.terrain, terrain, "WaterWaveSpeed", 0)
				optionSet(options.terrain, terrain, "WaterTransparency", 1)
				optionSet(options.terrain, terrain, "Decoration", false)
			end
			state.terrainActive = #options.terrain.entries > 0
		elseif #options.terrain.entries > 0 then
			optionRestore(options.terrain)
			state.terrainActive = false
		end
	end

	local function syncLighting(settings)
		if settings and settings.LightingOptimize == true and Lighting then
			optionSet(options.lighting, Lighting, "EnvironmentDiffuseScale", 0)
			optionSet(options.lighting, Lighting, "EnvironmentSpecularScale", 0)
			optionSet(options.lighting, Lighting, "ShadowSoftness", 0)
			state.lightingActive = #options.lighting.entries > 0
		elseif #options.lighting.entries > 0 then
			optionRestore(options.lighting)
			state.lightingActive = false
		end
	end

	local function enumValue(enumName, valueName)
		local ok, value = pcall(function()
			local enumType = Enum and Enum[enumName]
			if enumType == nil then
				return nil
			end
			return enumType[valueName]
		end)
		if ok then
			return value
		end
		return nil
	end

	-- LOD pass: Model.LevelOfDetail and MeshPart.RenderFidelity are lowered
	-- while LodOptimize is on. The saved and seen tables have weak keys, so
	-- meshes that stream out or get destroyed are released automatically.
	local lodMarks = setmetatable({}, { __mode = "k" })
	local lodSeen = setmetatable({}, { __mode = "k" })
	local lodCursor = 1

	local function saveLod(instance, prop, newValue, kind)
		local marks = lodMarks[instance]
		if marks and marks[prop] then
			return false
		end
		local okRead, oldValue = pcall(function()
			return instance[prop]
		end)
		if not okRead then
			return false
		end
		local okWrite = pcall(function()
			instance[prop] = newValue
		end)
		if not okWrite then
			return false
		end
		if not marks then
			marks = {}
			lodMarks[instance] = marks
		end
		marks[prop] = { oldValue = oldValue, hadValue = oldValue ~= nil }
		if kind == "model" then
			state.modelsOptimized = state.modelsOptimized + 1
		else
			state.meshesOptimized = state.meshesOptimized + 1
		end
		return true
	end

	local function restoreLod()
		for instance, marks in pairs(lodMarks) do
			for prop, entry in pairs(marks) do
				if entry.hadValue then
					pcall(function()
						instance[prop] = entry.oldValue
					end)
				end
			end
		end
		lodMarks = setmetatable({}, { __mode = "k" })
		lodSeen = setmetatable({}, { __mode = "k" })
		lodCursor = 1
		state.modelsOptimized = 0
		state.meshesOptimized = 0
		state.lastLodScan = nil
	end

	local function scanLod(limit, modelDetail, meshFidelity)
		if not Workspace then
			return 0
		end
		local okList, list = pcall(function()
			return Workspace:GetDescendants()
		end)
		if not okList or type(list) ~= "table" or #list == 0 then
			return 0
		end
		if lodCursor > #list then
			lodCursor = 1
		end
		local character = ownCharacter()
		local changed = 0
		local visited = 0
		local maxVisited = 600
		while visited < maxVisited do
			if lodCursor > #list then
				lodCursor = 1
			end
			local instance = list[lodCursor]
			lodCursor = lodCursor + 1
			visited = visited + 1
			if instance ~= nil and not lodSeen[instance] then
				lodSeen[instance] = true
				local className = nil
				pcall(function()
					className = instance.ClassName
				end)
				if not isInsideCharacter(instance, character) and instance ~= character then
					if className == "Model" and modelDetail ~= nil then
						if saveLod(instance, "LevelOfDetail", modelDetail, "model") then
							changed = changed + 1
						end
					elseif className == "MeshPart" and meshFidelity ~= nil then
						if saveLod(instance, "RenderFidelity", meshFidelity, "mesh") then
							changed = changed + 1
						end
					end
				end
				if changed >= limit then
					break
				end
			end
			if visited >= #list then
				break
			end
		end
		return changed
	end

	local function syncLod(settings)
		if settings and settings.LodOptimize == true then
			local modelDetail = enumValue("ModelLevelOfDetail", "Low")
			local meshFidelity = enumValue("RenderFidelity", "Performance")
			state.lodSupported = modelDetail ~= nil or meshFidelity ~= nil
			if not state.lodSupported then
				state.lodActive = false
				return
			end
			state.lodActive = true
			local now = Util.now()
			if state.lodWasEnabled ~= true or state.lastLodScan == nil or now - state.lastLodScan >= 5 then
				state.lastLodScan = now
				scanLod(200, modelDetail, meshFidelity)
			end
			state.lodWasEnabled = true
		else
			if next(lodMarks) ~= nil then
				restoreLod()
			end
			state.lodWasEnabled = false
			state.lodActive = false
		end
	end

	------------------------------------------------------------------
	-- Graphics quality
	------------------------------------------------------------------

	local savedQuality = nil

	local function gameSettings()
		local ok, result = pcall(function()
			if type(UserSettings) ~= "function" then
				return nil
			end
			local userSettings = UserSettings()
			if not userSettings then
				return nil
			end
			return userSettings:GetService("UserGameSettings")
		end)
		if ok then
			return result
		end
		return nil
	end

	local function lowerQuality()
		local settingsObject = gameSettings()
		if not settingsObject then
			return false
		end
		local lowSetting = Enum and Enum.SavedQualitySetting and Enum.SavedQualitySetting.QualityLevel1
		if lowSetting == nil then
			return false
		end
		local ok = pcall(function()
			if savedQuality == nil then
				savedQuality = { object = settingsObject, value = settingsObject.SavedQualityLevel }
			end
			settingsObject.SavedQualityLevel = lowSetting
		end)
		return ok
	end

	local function restoreQuality()
		if savedQuality == nil then
			return
		end
		local record = savedQuality
		savedQuality = nil
		pcall(function()
			if record.object and record.value ~= nil then
				record.object.SavedQualityLevel = record.value
			end
		end)
	end

	------------------------------------------------------------------
	-- Level handling
	------------------------------------------------------------------

	local function restoreAll()
		-- The saved table has weak keys: entries for destroyed instances are
		-- already gone and every remaining original value is written back.
		for instance, marks in pairs(savedByInstance) do
			for prop, oldValue in pairs(marks) do
				if oldValue == NIL then
					oldValue = nil
				end
				if oldValue ~= nil then
					pcall(function()
						instance[prop] = oldValue
					end)
				end
			end
		end
		savedByInstance = setmetatable({}, { __mode = "k" })
		seenEffects = setmetatable({}, { __mode = "k" })
		seenTextures = setmetatable({}, { __mode = "k" })
		effectCursor = 1
		textureCursor = 1

		restoreQuality()

		if state.renderDisabled then
			pcall(function()
				if RunService and type(RunService.Set3dRenderingEnabled) == "function" then
					RunService:Set3dRenderingEnabled(true)
				end
			end)
			state.renderDisabled = false
		end

		state.effectsDisabled = 0
		state.texturesDisabled = 0
	end

	local function applyLevelOne()
		if Lighting then
			saveAndSet(Lighting, "GlobalShadows", false)
			saveAndSet(Lighting, "FogEnd", 100000)
		end
		scanEffects(80)
	end

	local function applyLevelTwo()
		attempt("quality", lowerQuality)
		scanTextures(150)
	end

	local function applyLevelThree()
		if RunService and type(RunService.Set3dRenderingEnabled) == "function" then
			local ok = pcall(function()
				RunService:Set3dRenderingEnabled(false)
			end)
			if ok then
				state.renderDisabled = true
			end
		end
	end

	-- Applies a potato mode level (0..3). Any previous level is restored
	-- first, so every original value is restored exactly before the new
	-- level saves what it needs.
	Optimizer.setLevel = function(level)
		level = math.floor(tonumber(level) or 0)
		level = Util.clamp(level, 0, 3)
		if state.appliedLevel == level then
			state.level = level
			return level
		end
		attempt("restore", restoreAll)
		state.level = level
		if level >= 1 then
			attempt("level 1", applyLevelOne)
		end
		if level >= 2 then
			attempt("level 2", applyLevelTwo)
		end
		if level >= 3 then
			attempt("level 3", applyLevelThree)
		end
		state.appliedLevel = level
		Ctx.state.optimizerLevel = level
		return level
	end

	------------------------------------------------------------------
	-- FPS cap
	------------------------------------------------------------------

	local function applyFpsCap(settings)
		local cap = math.floor(tonumber(settings.FpsCap) or 0)
		if cap < 0 then
			cap = 0
		end
		if cap > 240 then
			cap = 240
		end
		state.fpsCap = cap

		-- Remember the cap that was active before the first change so the
		-- restore puts the player's own setting back instead of 60.
		if state.previousFpsCap == nil then
			local okPrev, previous = pcall(function()
				return getfpscap()
			end)
			if okPrev and type(previous) == "number" and previous > 0 then
				state.previousFpsCap = previous
			end
		end

		-- The cap function is an executor extension. It is optional and
		-- every executor names it differently (or does not have it).
		if type(setfpscap) ~= "function" then
			state.fpsCapSupported = false
			return
		end
		state.fpsCapSupported = true
		if cap == state.fpsCapApplied then
			return
		end
		if cap > 0 then
			local ok = pcall(setfpscap, cap)
			if ok then
				state.fpsCapApplied = cap
			else
				state.fpsCapSupported = false
			end
		elseif state.fpsCapApplied > 0 then
			pcall(setfpscap, state.previousFpsCap or 60)
			state.fpsCapApplied = 0
			state.previousFpsCap = nil
		end
	end

	local function resetFpsCap()
		if state.fpsCapApplied > 0 and type(setfpscap) == "function" then
			pcall(setfpscap, state.previousFpsCap or 60)
		end
		state.fpsCapApplied = 0
		state.fpsCap = 0
		state.previousFpsCap = nil
	end

	------------------------------------------------------------------
	-- Multi instance sync
	------------------------------------------------------------------

	local SYNC_FOLDER = "AOTRSuite/sync"

	local function localPlayerName()
		local player = Util.refreshLocalPlayer()
		return player and tostring(player.Name) or "player"
	end

	local function jobKeyPart()
		local job = tostring(game.JobId or "job")
		job = job:gsub("[^%w%-_]", "")
		if job == "" then
			job = "job"
		end
		if #job > 16 then
			job = job:sub(1, 16)
		end
		return job
	end

	local function selfKey()
		local name = localPlayerName():gsub("[^%w%-_]", "")
		return jobKeyPart() .. "_" .. name
	end

	local function copyPeer(entry)
		return {
			player = tostring(entry.player or "?"),
			jobId = tostring(entry.jobId or ""),
			updatedAt = tonumber(entry.updatedAt) or 0,
			level = tonumber(entry.level) or 0,
			kills = tonumber(entry.kills) or 0,
			paused = entry.paused == true,
			panic = entry.panic == true,
		}
	end

	local function writeSyncFile(data)
		if not (Util.hasFileIO and type(writefile) == "function") then
			return
		end
		pcall(function()
			if Util.hasMakeFolder and type(makefolder) == "function" then
				pcall(makefolder, "AOTRSuite")
				pcall(makefolder, SYNC_FOLDER)
			end
			writefile(SYNC_FOLDER .. "/" .. selfKey() .. ".json", Util.jsonEncode(data) or "{}")
		end)
	end

	local function readSyncFiles()
		local peers = {}
		if not (Util.hasFileIO and Util.hasListFiles and type(listfiles) == "function") then
			return peers
		end
		local ok, list = pcall(listfiles, SYNC_FOLDER)
		if not ok or type(list) ~= "table" then
			return peers
		end
		local own = selfKey()
		local now = os.time()
		for _, path in ipairs(list) do
			if #peers >= 12 then
				break
			end
			if type(path) == "string" and path:match("%.json$") then
				local base = path:match("([^/\\]+)%.json$") or ""
				if base ~= own then
					local raw = Util.safe(readfile, path)
					local decoded = type(raw) == "string" and Util.jsonDecode(raw) or nil
					if type(decoded) == "table" and type(decoded.updatedAt) == "number"
						and now - decoded.updatedAt <= 90 then
						table.insert(peers, copyPeer(decoded))
					end
				end
			end
		end
		return peers
	end

	-- Publishes this instance and returns the known peers.
	Optimizer.syncStatus = function()
		local settings = currentSettings()
		local enabled = settings.MultiInstanceSync == true
		local stats = Ctx.Stats
		local kills = stats and stats.session and tonumber(stats.session.titansKilled) or 0
		local shared = type(Ctx.state) == "table" and Ctx.state or {}
		local data = {
			player = localPlayerName(),
			jobId = tostring(game.JobId or ""),
			updatedAt = os.time(),
			level = state.level,
			kills = kills,
			paused = shared.pausedByStealth == true,
			panic = shared.panic == true,
		}
		local peers = {}
		local store = Core.distributed("instances")
		local key = localPlayerName() .. ":" .. tostring(game.JobId or "job")

		if enabled then
			attempt("sync write", function()
				store[key] = data
			end)
			state.syncKey = key
			state.syncEnabled = true
			attempt("sync prune", function()
				local now = os.time()
				local keys = {}
				for entryKey in pairs(store) do
					table.insert(keys, entryKey)
				end
				for _, entryKey in ipairs(keys) do
					local entry = store[entryKey]
					if type(entry) ~= "table" or type(entry.updatedAt) ~= "number"
						or now - entry.updatedAt > 90 then
						store[entryKey] = nil
					elseif entryKey ~= key and #peers < 12 then
						table.insert(peers, copyPeer(entry))
					end
				end
			end)
			table.sort(peers, function(a, b)
				return a.updatedAt > b.updatedAt
			end)
			writeSyncFile(data)
			attempt("sync files", function()
				local ownName = data.player
				for _, entry in ipairs(readSyncFiles()) do
					if #peers >= 12 then
						break
					end
					if not (entry.player == ownName and entry.jobId == data.jobId) then
						table.insert(peers, entry)
					end
				end
			end)
		else
			if state.syncKey then
				store[state.syncKey] = nil
				state.syncKey = nil
			end
			if state.syncEnabled then
				pcall(function()
					if Util.hasDeleteFile and type(delfile) == "function" then
						delfile(SYNC_FOLDER .. "/" .. selfKey() .. ".json")
					end
				end)
			end
			state.syncEnabled = false
		end

		state.peers = peers
		Ctx.state.peers = peers
		return { peers = peers, self = data, enabled = enabled }
	end

	------------------------------------------------------------------
	-- Public control
	------------------------------------------------------------------

	-- Applies the config values. Safe to call as often as needed.
	Optimizer.apply = function()
		local settings = currentSettings()
		local wanted = math.floor(tonumber(settings.PotatoMode) or 0)
		wanted = Util.clamp(wanted, 0, 3)
		state.userLevel = wanted
		if settings.AutoPotato ~= true then
			state.autoBoosted = false
			state.lowFpsSince = nil
		end
		if settings.RamGuard ~= true then
			state.ramBoosted = false
			state.ramLimitMb = nil
		end
		if settings.AdaptiveQuality ~= true then
			state.adaptiveLevel = 0
			state.adaptiveSince = nil
		end
		local target = wanted
		if state.autoBoosted and wanted < 3 then
			target = 3
		end
		if state.ramBoosted then
			target = 3
		end
		if (tonumber(state.adaptiveLevel) or 0) > 0 then
			target = math.max(target, math.min(3, wanted + state.adaptiveLevel))
		end
		Optimizer.setLevel(target)
		applyFpsCap(settings)
		attempt("options apply", function()
			syncTerrain(settings)
			syncLighting(settings)
			syncLod(settings)
			local _, classesChanged = refreshEffectClasses(settings)
			if classesChanged and state.level >= 1 then
				scanEffects(80)
			end
		end)
	end

	-- Restores everything this module changed.
	Optimizer.restore = function()
		attempt("restore", restoreAll)
		attempt("options restore", function()
			optionRestore(options.terrain)
			optionRestore(options.lighting)
			restoreLod()
		end)
		state.terrainActive = false
		state.lightingActive = false
		state.lodActive = false
		state.lodWasEnabled = false
		state.lodSupported = nil
		state.level = 0
		state.appliedLevel = 0
		state.userLevel = 0
		state.autoBoosted = false
		state.lowFpsSince = nil
		state.ramBoosted = false
		state.ramMb = nil
		state.ramLimitMb = nil
		state.adaptiveLevel = 0
		state.adaptiveSince = nil
		state.fps = nil
		state.fpsWindowStart = nil
		disconnectFrameCounter()
		Ctx.state.optimizerLevel = 0
		resetFpsCap()
		if type(configUnsubscribe) == "function" then
			pcall(configUnsubscribe)
			configUnsubscribe = nil
		end
		if state.syncKey then
			local store = Core.distributed("instances")
			store[state.syncKey] = nil
			state.syncKey = nil
		end
		state.syncEnabled = false
		state.peers = {}
		Ctx.state.peers = {}
	end

	-- Reads the real physics FPS when the engine exposes it, otherwise
	-- measures the time between update ticks. Returns nil until a usable
	-- sample exists, so nothing reacts to a single noisy frame.
	local function sampleFps(now)
		local ok, value = pcall(function()
			if Workspace and type(Workspace.GetRealPhysicsFPS) == "function" then
				return Workspace:GetRealPhysicsFPS()
			end
			return nil
		end)
		local fps = nil
		if ok and type(value) == "number" and value > 0 then
			fps = value
		else
			-- Fallback: frames counted on Heartbeat divided by real time.
			-- The update tick itself is one second long and must never be
			-- mistaken for a frame time.
			if state.fpsWindowStart == nil then
				state.fpsWindowStart = now
				frameCounter = 0
				connectFrameCounter()
			elseif now - state.fpsWindowStart >= 0.25 then
				local frames = frameCounter
				local elapsed = now - state.fpsWindowStart
				frameCounter = 0
				state.fpsWindowStart = now
				if elapsed >= 0.25 and frames >= 1 then
					fps = frames / elapsed
				end
			end
		end
		if fps == nil then
			return nil
		end
		fps = Util.clamp(fps, 1, 240)
		if state.fps == nil then
			state.fps = fps
		else
			state.fps = state.fps + (fps - state.fps) * 0.35
		end
		state.fpsSamples = state.fpsSamples + 1
		state.stats.fpsSamples = state.fpsSamples
		return state.fps
	end

	-- Auto potato: raises the active level to 3 when the smoothed FPS stays
	-- under AutoPotatoFps for AutoPotatoHold seconds. The user level comes
	-- back after FPS recovers past the threshold plus a 5 FPS margin, so
	-- the boost does not flap on and off around the threshold.
	local function resolveTargetLevel(settings, wanted, now, fps)
		if settings.AutoPotato ~= true then
			state.autoBoosted = false
			state.lowFpsSince = nil
			return wanted
		end
		local threshold = Util.clamp(tonumber(settings.AutoPotatoFps) or 45, 20, 120)
		local hold = Util.clamp(tonumber(settings.AutoPotatoHold) or 4, 0, 60)
		if fps ~= nil then
			if state.autoBoosted then
				if fps >= threshold + 5 then
					state.autoBoosted = false
					state.lowFpsSince = nil
				end
			elseif fps < threshold then
				if state.lowFpsSince == nil then
					state.lowFpsSince = now
				end
				if now - state.lowFpsSince >= hold then
					state.autoBoosted = true
					state.lastAutoBoostAt = now
					state.autoPotatoCount = state.autoPotatoCount + 1
					state.stats.autoBoosts = state.autoPotatoCount
				end
			else
				state.lowFpsSince = nil
			end
		end
		if state.autoBoosted and wanted < 3 then
			return 3
		end
		return wanted
	end

	-- Adaptive quality: one step at a time up when FPS stays under the
	-- threshold and one step down at a time once FPS recovers past the
	-- threshold plus a 5 FPS margin, so the level does not flap.
	local function resolveAdaptive(settings, wanted, now, fps)
		if settings.AdaptiveQuality ~= true then
			state.adaptiveLevel = 0
			state.adaptiveSince = nil
			return 0
		end
		local threshold = Util.clamp(tonumber(settings.AdaptiveQualityFps) or 45, 20, 120)
		local hold = Util.clamp(tonumber(settings.AdaptiveQualityHold) or 3, 0, 60)
		local maxLevel = math.max(0, 3 - wanted)
		local level = Util.clamp(math.floor(tonumber(state.adaptiveLevel) or 0), 0, maxLevel)
		if maxLevel == 0 then
			state.adaptiveLevel = 0
			state.adaptiveSince = nil
			return 0
		end
		if fps ~= nil then
			local wantsUp = fps < threshold
			local wantsDown = fps >= threshold + 5
			if wantsUp and level < maxLevel then
				if state.adaptiveSince == nil then
					state.adaptiveSince = now
				end
				if now - state.adaptiveSince >= hold then
					level = level + 1
					state.adaptiveSince = nil
					state.adaptiveSteps = state.adaptiveSteps + 1
					state.lastAdaptiveAt = now
					state.stats.adaptiveSteps = state.adaptiveSteps
				end
			elseif wantsDown and level > 0 then
				if state.adaptiveSince == nil then
					state.adaptiveSince = now
				end
				if now - state.adaptiveSince >= hold then
					level = level - 1
					state.adaptiveSince = nil
					state.adaptiveSteps = state.adaptiveSteps + 1
					state.lastAdaptiveAt = now
					state.stats.adaptiveSteps = state.adaptiveSteps
				end
			else
				state.adaptiveSince = nil
			end
		end
		state.adaptiveLevel = level
		return level
	end

	-- Memory reading: collectgarbage("count") returns kilobytes, gcinfo is
	-- the older kilobytes function. Returns megabytes or nil.
	local function sampleMemory()
		local kb = nil
		if type(collectgarbage) == "function" then
			local ok, value = pcall(collectgarbage, "count")
			if ok and type(value) == "number" and value >= 0 then
				kb = value
			end
		elseif type(gcinfo) == "function" then
			local ok, value = pcall(gcinfo)
			if ok and type(value) == "number" and value >= 0 then
				kb = value
			end
		end
		if kb ~= nil then
			state.memoryKb = kb
			state.ramMb = kb / 1024
		end
		return state.ramMb
	end

	-- RAM guard: when memory goes over RamLimitMb the active level is
	-- raised to 3 and a cleanup is requested. The boost drops once memory
	-- falls below 85 percent of the limit so it does not flap.
	local function resolveRamGuard(settings, now)
		if settings.RamGuard ~= true then
			state.ramBoosted = false
			state.ramLimitMb = nil
			return false
		end
		local limit = Util.clamp(tonumber(settings.RamLimitMb) or 2000, 250, 16000)
		state.ramLimitMb = limit
		local mb = state.ramMb
		if mb == nil then
			mb = sampleMemory()
		end
		if mb ~= nil then
			if not state.ramBoosted and mb >= limit then
				state.ramBoosted = true
				state.ramBoostCount = state.ramBoostCount + 1
				state.stats.ramBoosts = state.ramBoostCount
				state.lastRamBoostAt = now
				if settings.MemoryCleanup == true then
					state.lastCleanupAt = now - 100000
				end
			elseif state.ramBoosted and mb <= limit * 0.85 then
				state.ramBoosted = false
			end
		end
		return state.ramBoosted
	end

	local function memoryCleanup(settings, now)
		if settings.MemoryCleanup ~= true then
			return
		end
		local interval = Util.clamp(tonumber(settings.MemoryCleanupInterval) or 120, 15, 900)
		if now - state.lastCleanupAt < interval then
			return
		end
		state.lastCleanupAt = now
		if type(collectgarbage) == "function" then
			pcall(collectgarbage, "collect")
			state.gcRuns = state.gcRuns + 1
			if settings.GcAggressive == true then
				-- A second full pass clears the weak tables the first pass
				-- exposed; cheap because most of the heap is already gone.
				pcall(collectgarbage, "collect")
				state.gcRuns = state.gcRuns + 1
			end
			state.stats.gcRuns = state.gcRuns
		end
		local kb = nil
		if type(collectgarbage) == "function" then
			local ok, value = pcall(collectgarbage, "count")
			if ok and type(value) == "number" then
				kb = value
			end
		elseif type(gcinfo) == "function" then
			local ok, value = pcall(gcinfo)
			if ok and type(value) == "number" then
				kb = value
			end
		end
		if kb ~= nil then
			state.memoryKb = kb
			state.ramMb = kb / 1024
		end
		state.cleanups = state.cleanups + 1
		state.stats.cleanups = state.cleanups
	end

	-- Runs every second from the main loop.
	Optimizer.update = function()
		local settings = currentSettings()
		local now = Util.now()

		local wanted = math.floor(tonumber(settings.PotatoMode) or 0)
		wanted = Util.clamp(wanted, 0, 3)
		state.userLevel = wanted

		local fps = nil
		attempt("fps sample", function()
			fps = sampleFps(now)
		end)
		local target = wanted
		attempt("auto potato", function()
			target = resolveTargetLevel(settings, wanted, now, fps)
		end)
		attempt("adaptive quality", function()
			local adaptiveTarget = math.min(3, wanted + resolveAdaptive(settings, wanted, now, fps))
			if adaptiveTarget > target then
				target = adaptiveTarget
			end
		end)
		attempt("memory sample", function()
			sampleMemory()
		end)
		attempt("ram guard", function()
			if resolveRamGuard(settings, now) then
				target = 3
			end
		end)
		if state.appliedLevel ~= target then
			attempt("apply", function()
				Optimizer.setLevel(target)
			end)
		end
		attempt("fps cap", function()
			applyFpsCap(settings)
		end)
		attempt("options", function()
			syncTerrain(settings)
			syncLighting(settings)
			syncLod(settings)
		end)

		local scanInterval = Util.clamp(tonumber(settings.OptimizerScanInterval) or 5, 1, 60)
		if state.level >= 1 and now - state.lastEffectScan >= scanInterval then
			state.lastEffectScan = now
			attempt("effect scan", function()
				scanEffects(80)
			end)
			if state.level >= 2 then
				attempt("texture scan", function()
					scanTextures(150)
				end)
			end
		end

		attempt("memory", function()
			memoryCleanup(settings, now)
		end)

		if settings.MultiInstanceSync == true or state.syncEnabled then
			attempt("sync", function()
				Optimizer.syncStatus()
			end)
		end
	end

	------------------------------------------------------------------
	-- Status
	------------------------------------------------------------------

	-- Detailed snapshot for the diagnostics tab, the HUD and tests.
	Optimizer.status = function()
		local peers = type(state.peers) == "table" and #state.peers or 0
		return {
			level = state.level,
			appliedLevel = state.appliedLevel,
			userLevel = state.userLevel,
			autoBoosted = state.autoBoosted,
			adaptiveLevel = state.adaptiveLevel,
			ramBoosted = state.ramBoosted,
			ramMb = state.ramMb,
			ramLimitMb = state.ramLimitMb,
			fps = state.fps,
			fpsCap = state.fpsCapApplied,
			fpsCapSupported = state.fpsCapSupported,
			effectsDisabled = state.effectsDisabled,
			texturesDisabled = state.texturesDisabled,
			modelsOptimized = state.modelsOptimized,
			meshesOptimized = state.meshesOptimized,
			terrainActive = state.terrainActive,
			lightingActive = state.lightingActive,
			lodActive = state.lodActive,
			lodSupported = state.lodSupported,
			cleanups = state.cleanups,
			gcRuns = state.gcRuns,
			memoryKb = state.memoryKb,
			peers = peers,
			lastError = state.lastError,
		}
	end

	Optimizer.statusText = function()
		local info = Optimizer.status()
		local lines = {
			string.format(
				"Potato level: %s (user %s, auto %s, adaptive +%s)",
				tostring(info.level),
				tostring(info.userLevel),
				info.autoBoosted and "on" or "off",
				tostring(info.adaptiveLevel or 0)
			),
			string.format(
				"RAM: %s / %s MB (guard %s), FPS: %s, cap: %s",
				info.ramMb and string.format("%.1f", info.ramMb) or "?",
				info.ramLimitMb and tostring(info.ramLimitMb) or "-",
				info.ramBoosted and "on" or "off",
				info.fps and string.format("%.0f", info.fps) or "?",
				tostring(info.fpsCap or 0)
			),
			string.format(
				"Effects: %s, textures: %s, LOD: %s/%s, terrain: %s, lighting: %s",
				tostring(info.effectsDisabled or 0),
				tostring(info.texturesDisabled or 0),
				tostring(info.modelsOptimized or 0),
				tostring(info.meshesOptimized or 0),
				info.terrainActive and "on" or "off",
				info.lightingActive and "on" or "off"
			),
			string.format("Cleanups: %s, GC runs: %s, peers: %s", tostring(info.cleanups or 0), tostring(info.gcRuns or 0), tostring(info.peers or 0)),
		}
		return table.concat(lines, "\n")
	end

	------------------------------------------------------------------
	-- React to config changes (toggles and presets in the interface)
	------------------------------------------------------------------

	if Ctx.Config and type(Ctx.Config.onChanged) == "function" then
		local ok, unsubscribe = pcall(Ctx.Config.onChanged, function()
			attempt("config apply", function()
				Optimizer.apply()
			end)
		end)
		if ok and type(unsubscribe) == "function" then
			configUnsubscribe = unsubscribe
		end
	end

	return Optimizer
end
