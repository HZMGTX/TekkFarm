--[[
	AOTR Suite :: Features / RaidSolver
	Boss mechanic state machine and raid automation for every mode.

	The solver reads the live game interface and the titan models, then
	runs a small state machine on top of the existing Farm and Combat
	modules:

		Idle     - nothing to do
		Evade    - a danger zone / AoE telegraph is under the player
		Dodge    - a projectile is on a collision course
		Supply   - the blades broke and a refill run is needed
		Engage   - fighting the boss, its weak point or the minions

	Mode detection covers Aberrant, Armored, Colossal and Attack Titan
	raids, Guard / Escort defense, Wave / Endless survival runs, Story
	and Side missions, plain missions, the lobby and the rewards screen.

	Everything works through interfaces the game already exposes:
	keyword searches on the PlayerGui interface, titan attributes and
	the verified combat remotes used by the rest of the suite. 	When
	nothing is detected every handler is a quiet no-op.

	Extra features:
		RaidEnrageGuard  - kite a boss under RaidEnrageHp and share the
		                   flag through Ctx.state.raidEnraged
		RaidPhaseAlerts  - announce boss / hardened / enrage / mode changes
		RaidSupplyMemory - cache supply stations and route to the nearest
		RaidEvacHold     - keep the escape direction after a zone is gone
		RaidStageMachine - stage-by-stage state machine per game mode
		RaidBossProfiles - Armored / Colossal / Attack Titan / Aberrant rules,
		                   burst windows, telegraph dodges and aberrant chase
		RaidSmartEvac    - pick the escape direction out of every danger zone
		RaidLeadDodge    - closest approach projectile dodge inside a lead window
		RaidEscortDefense- intercept titans before they reach the escort target
		RaidWaveTracker  - wave number tracker for Wave / Endless survival
		RaidMechanicTimers - boss phase durations and hardened warning
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local RaidSolver = {}
	local vec = Core.vec

	local Workspace = game:GetService("Workspace")

	------------------------------------------------------------------
	-- State
	------------------------------------------------------------------

	local state = {
		mode = "Unknown",
		phase = "Idle",
		boss = nil,
		bossName = nil,
		hardened = false,
		minions = 0,
		hazards = 0,
		weakPoints = 0,
		evacuating = false,
		dodging = false,
		supplying = false,
		lastModeAt = -1e9,
		lastScanAt = -1e9,
		lastAnalysisAt = -1e9,
		lastEnrageAt = -1e9,
		lastEnrageLogAt = -1e9,
		lastEvacAt = -1e9,
		lastEvacDirection = nil,
		enraged = false,
		bossHpPercent = nil,
		supplyStation = nil,
		supplyRouteActive = false,
		lastAlertAt = {},
		lastAlert = nil,
		phaseAlerts = 0,
		phaseSeen = { mode = nil, boss = nil, hardened = nil, enraged = nil },
		lastWeakPointHitAt = -1e9,
		lastBossSlashAt = -1e9,
		lastMinionSlashAt = -1e9,
		lastSupplyAt = -1e9,
		analysis = nil,
		stage = "boot",
		bossKind = "Unknown",
		modeStage = "off",
		modeStageIndex = 0,
		lastStageLabel = nil,
		stageChangedAt = -1e9,
		stageHistory = {},
		wave = nil,
		bestWave = 0,
		waveHistory = {},
		burstUntil = -1e9,
		burstWindows = 0,
		telegraph = nil,
		telegraphAt = -1e9,
		lastDodge = nil,
		lastEvacClearance = nil,
		stickyPick = nil,
		escortTarget = nil,
		escortThreat = nil,
		escortActive = false,
		lastAberrantChaseAt = -1e9,
		timerAlerts = 0,
		timers = {
			engagedAt = -1e9,
			hardenedAt = -1e9,
			enragedAt = -1e9,
			hardenedWarned = false,
			lastHardenedDuration = nil,
			lastEnrageDuration = nil,
			lastHardenedWarnAt = -1e9,
		},
		actions = {
			evades = 0,
			dodges = 0,
			bossSlashes = 0,
			minionSlashes = 0,
			weakPointHits = 0,
			supplies = 0,
			enrageRetreats = 0,
			supplyRoutes = 0,
			smartEvades = 0,
			leadDodges = 0,
			telegraphDodges = 0,
			burstSlashes = 0,
			escortIntercepts = 0,
			aberrantChases = 0,
			stageChanges = 0,
			waveChanges = 0,
		},
	}

	RaidSolver.state = state
	RaidSolver.availableModes = {
		"Lobby",
		"Mission",
		"Raid",
		"Escort",
		"Wave",
		"Story",
		"Rewards",
		"Unknown",
	}

	local updateStageMachine = nil
	local updateTimers = nil

	------------------------------------------------------------------
	-- Keyword tables
	------------------------------------------------------------------

	local WAVE_KEYWORDS = { "wave", "endless", "survival" }
	local ESCORT_KEYWORDS = { "escort", "protect", "defend", "guard", "boat" }
	local RAID_KEYWORDS = { "aberrant", "armored", "colossal", "attack titan", "attacktitan", "raid boss", "raid" }
	local STORY_KEYWORDS = { "story", "side mission", "side quest", "side story" }

	local DANGER_KEYWORDS = {
		"danger",
		"aoe",
		"telegraph",
		"redzone",
		"red zone",
		"warning",
		"hazard",
		"explosion",
		"blast",
		"strike zone",
		"attackzone",
	}
	local DANGER_ATTRIBUTES = { "Danger", "IsDanger", "AoE", "AOE", "Hazard", "Telegraph", "DangerZone", "Explosion" }
	local PROJECTILE_KEYWORDS = {
		"boulder",
		"rock",
		"projectile",
		"thrown",
		"cannonball",
		"debris",
		"meteor",
		"thrownpart",
	}
	local PROJECTILE_ATTRIBUTES = { "Projectile", "IsProjectile", "Boulder", "Thrown" }

	local WEAK_POINT_NAMES = {
		"weakpoint",
		"weak_point",
		"weak point",
		"core",
		"core_1",
		"core_2",
		"leg_l",
		"leg_r",
		"arm_l",
		"arm_r",
		"knee_l",
		"knee_r",
		"ankle_l",
		"ankle_r",
		"shoulder_l",
		"shoulder_r",
	}

	local SUPPLY_KEYWORDS = {
		"supply station",
		"supplystation",
		"supply",
		"resupply",
		"refill station",
		"refillstation",
		"refill",
		"ammo station",
		"blade station",
		"blades station",
	}
	local SUPPLY_ATTRIBUTES = { "Supply", "SupplyStation", "Refill", "RefillStation", "Resupply" }
	local SUPPLY_SCAN_INTERVAL = 5
	local supplyCache = {}
	local supplyCacheAt = -1e9
	local escortCache = { at = -1e9, part = nil }
	local ESCORT_CACHE_SECONDS = 2

	------------------------------------------------------------------
	-- Small helpers
	------------------------------------------------------------------

	local function lower(value)
		return string.lower(tostring(value or ""))
	end

	local function clampNumber(value, fallback, minimum, maximum)
		local number = tonumber(value)
		if number == nil then
			number = fallback
		end
		if number < minimum then
			return minimum
		end
		if number > maximum then
			return maximum
		end
		return number
	end

	-- Reading the config never throws, a missing table reads as empty.
	local function getSettings()
		local ok, settings = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(settings) == "table" then
			return settings
		end
		return {}
	end

	local function isBasePart(instance)
		if not instance then
			return false
		end
		local ok, result = pcall(instance.IsA, instance, "BasePart")
		return ok and result == true
	end

	local function isDescendantOf(instance, ancestor)
		if not instance or not ancestor then
			return false
		end
		if instance == ancestor then
			return true
		end
		local ok, result = pcall(instance.IsDescendantOf, instance, ancestor)
		return ok and result == true
	end

	local function readPosition(instance)
		if not instance then
			return nil
		end
		local ok, position = pcall(function()
			return instance.Position
		end)
		if ok and position ~= nil then
			return position
		end
		-- Models have no Position field; their pivot gives the center.
		local okPivot, pivot = pcall(function()
			if type(instance.GetPivot) == "function" then
				return instance:GetPivot()
			end
			return nil
		end)
		if okPivot and pivot then
			local okPos, pivotPosition = pcall(function()
				return pivot.Position
			end)
			if okPos and pivotPosition ~= nil then
				return pivotPosition
			end
		end
		return nil
	end

	local function readVelocity(instance)
		if not instance then
			return nil
		end
		local ok, velocity = pcall(function()
			return instance.AssemblyLinearVelocity
		end)
		if ok and velocity ~= nil then
			return velocity
		end
		ok, velocity = pcall(function()
			return instance.Velocity
		end)
		if ok and velocity ~= nil then
			return velocity
		end
		return nil
	end

	local function readSize(instance)
		local ok, size = pcall(function()
			return instance.Size
		end)
		if ok and size ~= nil then
			return vec.magnitude(size)
		end
		return 0
	end

	local function dot(a, b)
		local ax = (a and (a.X or a.x)) or 0
		local ay = (a and (a.Y or a.y)) or 0
		local az = (a and (a.Z or a.z)) or 0
		local bx = (b and (b.X or b.x)) or 0
		local by = (b and (b.Y or b.y)) or 0
		local bz = (b and (b.Z or b.z)) or 0
		return ax * bx + ay * by + az * bz
	end

	local function attributeIsTrue(instance, names)
		if not instance then
			return false
		end
		for _, name in ipairs(names) do
			local ok, value = pcall(instance.GetAttribute, instance, name)
			if ok and value == true then
				return true
			end
		end
		return false
	end

	local function matchesAny(text, keywords)
		for _, keyword in ipairs(keywords) do
			if string.find(text, keyword, 1, true) then
				return keyword
			end
		end
		return nil
	end

	local function textsContain(texts, keywords)
		for _, text in ipairs(texts) do
			local hit = matchesAny(text, keywords)
			if hit then
				return true, hit
			end
		end
		return false, nil
	end

	-- Writes a velocity to the character root without ever throwing.
	local function setVelocity(root, velocity)
		if not root or not vec.isFinite(velocity) then
			return false
		end
		local ok = pcall(function()
			root.AssemblyLinearVelocity = velocity
		end)
		if not ok then
			ok = pcall(function()
				root.Velocity = velocity
			end)
		end
		return ok
	end

	------------------------------------------------------------------
	-- Visible interface text (one pass, shared by mode detection)
	------------------------------------------------------------------

	local function visibleTexts()
		local texts = {}
		local ok, entries = pcall(function()
			return Ctx.GameUI.collectText(Ctx.GameUI.interface())
		end)
		if not ok or type(entries) ~= "table" then
			return texts
		end
		local count = 0
		for _, entry in ipairs(entries) do
			count = count + 1
			if count > 250 then
				break
			end
			if entry and type(entry.text) == "string" and entry.text ~= "" then
				texts[#texts + 1] = lower(entry.text)
			end
		end
		return texts
	end

	------------------------------------------------------------------
	-- Weak points and limbs
	------------------------------------------------------------------

	-- Returns the BaseParts of a titan that can be hit while it is
	-- hardened: weak points, cores and the armoured limbs.
	RaidSolver.findWeakPoints = function(model)
		local results = {}
		if not model then
			return results
		end
		if type(Ctx.Targets.findWeakPoints) == "function" then
			local ok, list = pcall(Ctx.Targets.findWeakPoints, model)
			if ok and type(list) == "table" then
				local seenParts = {}
				for _, part in ipairs(list) do
					if isBasePart(part) and not seenParts[part] then
						seenParts[part] = true
						table.insert(results, part)
					end
				end
				if #results > 0 then
					return results
				end
			end
		end
		local ok, descendants = pcall(function()
			return model:GetDescendants()
		end)
		if not ok or type(descendants) ~= "table" then
			return results
		end
		local seen = {}
		local checked = 0
		for _, node in ipairs(descendants) do
			checked = checked + 1
			if checked > 500 then
				break
			end
			if not seen[node] and isBasePart(node) then
				local name = lower(node.Name)
				local matched = false
				for _, candidate in ipairs(WEAK_POINT_NAMES) do
					if name == candidate then
						matched = true
						break
					end
				end
				if not matched and (string.find(name, "weakpoint", 1, true) or string.find(name, "weak_point", 1, true)) then
					matched = true
				end
				if matched then
					seen[node] = true
					table.insert(results, node)
				end
			end
		end
		return results
	end

	------------------------------------------------------------------
	-- Hazard scan
	------------------------------------------------------------------

	-- Finds danger zones and incoming projectiles around the player.
	RaidSolver.findHazards = function()
		local hazards = {}
		local character, root = Core.player()
		if not root then
			return hazards
		end
		local rootPosition = readPosition(root)
		if rootPosition == nil then
			return hazards
		end

		local settings = getSettings()
		local radius = math.max(10, tonumber(settings.RaidDangerRadius) or 45)
		-- The Colossal profile widens the scan reach around the player.
		local reachScale = 1
		if settings.RaidBossProfiles == true and state.bossKind == "Colossal" then
			reachScale = clampNumber(settings.RaidColossalRadius, 1.3, 1, 2)
		end
		local zoneReach = radius * 1.5 * reachScale
		local projectileReach = radius * 2.5

		local ok, descendants = pcall(function()
			return Workspace:GetDescendants()
		end)
		if not ok or type(descendants) ~= "table" then
			return hazards
		end

		local checked = 0
		for _, node in ipairs(descendants) do
			checked = checked + 1
			if checked > 1500 then
				break
			end
			if isBasePart(node) and not isDescendantOf(node, character) then
				local name = lower(node.Name)
				local isProjectile = matchesAny(name, PROJECTILE_KEYWORDS) ~= nil
				local isZone = matchesAny(name, DANGER_KEYWORDS) ~= nil
				if not isProjectile and not isZone then
					isProjectile = attributeIsTrue(node, PROJECTILE_ATTRIBUTES)
					if not isProjectile then
						isZone = attributeIsTrue(node, DANGER_ATTRIBUTES)
					end
				end

				if isProjectile or isZone then
					local position = readPosition(node)
					if position ~= nil then
						local distance = vec.magnitude(vec.sub(rootPosition, position))
						if isProjectile then
							local velocity = readVelocity(node)
							local speed = velocity and vec.magnitude(velocity) or 0
							if speed >= 4 and distance <= projectileReach and distance > 0.1 then
								local directionToPlayer = vec.unit(vec.sub(rootPosition, position))
								local heading = vec.unit(velocity)
								local approach = dot(directionToPlayer, heading)
								local timeToImpact = distance / speed
								if approach >= 0.25 and timeToImpact <= 2 then
									table.insert(hazards, {
										kind = "projectile",
										part = node,
										name = node.Name,
										position = position,
										velocity = velocity,
										distance = distance,
										time = timeToImpact,
									})
								end
							end
						end
						if isZone and not isProjectile then
							local halfSize = math.min(60, readSize(node) * 0.5)
							if distance <= zoneReach + halfSize then
								table.insert(hazards, {
									kind = "zone",
									part = node,
									name = node.Name,
									position = position,
									distance = distance,
									radius = halfSize,
								})
							end
						end
					end
				end
			end
			if #hazards >= 24 then
				break
			end
		end

		return hazards
	end

	------------------------------------------------------------------
	-- Boss kind, wave number and telegraph detection
	------------------------------------------------------------------

	local function bossKindFromName(value)
		local text = lower(value)
		if text == "" then
			return nil
		end
		if string.find(text, "colossal", 1, true) then
			return "Colossal"
		end
		if string.find(text, "armored", 1, true) or string.find(text, "armoured", 1, true) then
			return "Armored"
		end
		if string.find(text, "attack titan", 1, true) or string.find(text, "attacktitan", 1, true) then
			return "Attack Titan"
		end
		if string.find(text, "aberrant", 1, true) then
			return "Aberrant"
		end
		return nil
	end

	local BOSS_KIND_ATTRIBUTES = { "BossKind", "Kind", "TitanType", "BossType" }

	-- Classifies the active boss from its attributes, its name or the
	-- visible interface text. Returns "Unknown" when nothing matches.
	RaidSolver.detectBossKind = function(entry, texts)
		if entry then
			local model = entry.model
			if model then
				for _, attribute in ipairs(BOSS_KIND_ATTRIBUTES) do
					local ok, value = pcall(function()
						return model:GetAttribute(attribute)
					end)
					if ok and value ~= nil then
						local kind = bossKindFromName(value)
						if kind ~= nil then
							return kind
						end
					end
				end
				local kind = bossKindFromName(model.Name)
				if kind ~= nil then
					return kind
				end
			end
			local kind = bossKindFromName(entry.name)
			if kind ~= nil then
				return kind
			end
		end
		if type(texts) == "table" then
			for _, text in ipairs(texts) do
				local kind = bossKindFromName(text)
				if kind ~= nil then
					return kind
				end
			end
		end
		return "Unknown"
	end

	-- Wave number from the interface text: "Wave 3", "Wave: 3" or "3/10 Waves".
	local function parseWave(texts)
		local best = nil
		if type(texts) ~= "table" then
			return nil
		end
		for _, text in ipairs(texts) do
			local number = tonumber(string.match(text, "wave%s*:?%s*(%d+)"))
			if number == nil then
				number = tonumber(string.match(text, "(%d+)%s*/%s*%d+%s*waves?"))
			end
			if number ~= nil and number > 0 and (best == nil or number > best) then
				best = number
			end
		end
		return best
	end

	local TELEGRAPH_GRAB = { "grab", "grabbed", "grasp", "clutch", "crush" }
	local TELEGRAPH_DASH = { "dash", "charge", "rush", "sprint", "stomp", "slam" }

	-- Attack Titan grab / dash telegraph from interface text or hazard names.
	local function detectTelegraph(texts, hazards)
		if type(texts) == "table" then
			for _, text in ipairs(texts) do
				if matchesAny(text, TELEGRAPH_GRAB) ~= nil then
					return "grab"
				end
				if matchesAny(text, TELEGRAPH_DASH) ~= nil then
					return "dash"
				end
			end
		end
		if type(hazards) == "table" then
			for _, hazard in ipairs(hazards) do
				local name = lower(hazard and hazard.name)
				if matchesAny(name, TELEGRAPH_GRAB) ~= nil then
					return "grab"
				end
				if matchesAny(name, TELEGRAPH_DASH) ~= nil then
					return "dash"
				end
			end
		end
		return nil
	end

	-- Position of a boss: its nape first, then its model or pivot.
	local function bossPosition(entry)
		if not entry then
			return nil
		end
		local position = readPosition(entry.nape)
		if position == nil and entry.model then
			position = readPosition(entry.model)
		end
		return position
	end

	------------------------------------------------------------------
	-- Boss health, enrage and supply memory
	------------------------------------------------------------------

	-- Current health of a boss as a percentage (0..100), or nil when the
	-- health cannot be read right now.
	local function bossHpPercent(entry)
		if not entry then
			return nil
		end
		local hp = nil
		local maxHp = nil
		local humanoid = entry.humanoid
		if humanoid then
			local okHp, health = pcall(function()
				return humanoid.Health
			end)
			if okHp then
				hp = tonumber(health)
			end
			local okMax, maximum = pcall(function()
				return humanoid.MaxHealth
			end)
			if okMax and tonumber(maximum) ~= nil and tonumber(maximum) > 0 then
				maxHp = tonumber(maximum)
			end
		end
		if hp == nil then
			hp = tonumber(entry.hp)
		end
		if hp == nil then
			return nil
		end
		if maxHp == nil then
			maxHp = 100
		end
		local percent = (hp / maxHp) * 100
		if percent < 0 then
			percent = 0
		elseif percent > 100 then
			percent = 100
		end
		return percent
	end

	local function isSupplyStation(node)
		if not node then
			return false
		end
		if matchesAny(lower(node.Name), SUPPLY_KEYWORDS) ~= nil then
			return true
		end
		return attributeIsTrue(node, SUPPLY_ATTRIBUTES)
	end

	-- Lists supply stations in the workspace. The result is cached for a
	-- few seconds and stale parts are dropped without a full rescan.
	RaidSolver.findSupplyStations = function(force)
		local now = Core.now()
		if force ~= true and supplyCacheAt > 0 and now - supplyCacheAt < SUPPLY_SCAN_INTERVAL then
			for index = #supplyCache, 1, -1 do
				local station = supplyCache[index]
				if not station.part or not station.part.Parent then
					table.remove(supplyCache, index)
				end
			end
			return supplyCache
		end
		supplyCacheAt = now
		local stations = {}
		local ok, descendants = pcall(function()
			return Workspace:GetDescendants()
		end)
		if not ok or type(descendants) ~= "table" then
			supplyCache = stations
			return supplyCache
		end
		local checked = 0
		for _, node in ipairs(descendants) do
			checked = checked + 1
			if checked > 1200 then
				break
			end
			if isBasePart(node) and isSupplyStation(node) then
				local position = readPosition(node)
				if position ~= nil then
					stations[#stations + 1] = { part = node, name = node.Name, position = position }
				end
			end
		end
		supplyCache = stations
		return supplyCache
	end

	-- Best valid supply station to a position, or nil. The optional
	-- preference "Safest" scores stations by distance from the boss
	-- instead of distance from the player.
	RaidSolver.nearestSupply = function(position, preference, bossPos)
		if position == nil then
			return nil, nil
		end
		local safest = preference == "Safest" and bossPos ~= nil
		local best, bestDistance, bestScore = nil, math.huge, -math.huge
		for _, station in ipairs(RaidSolver.findSupplyStations(false)) do
			if station.part and station.part.Parent then
				local stationPosition = readPosition(station.part) or station.position
				if stationPosition ~= nil then
					local distance = vec.magnitude(vec.sub(position, stationPosition))
					if safest then
						local bossDistance = vec.flatDistance(stationPosition, bossPos)
						local score = bossDistance - distance * 0.05
						if score > bestScore then
							best, bestDistance, bestScore = station, distance, score
						end
					elseif distance < bestDistance then
						best, bestDistance = station, distance
					end
				end
			end
		end
		if best then
			return best, bestDistance
		end
		return nil, nil
	end

	------------------------------------------------------------------
	-- Escort objectives
	------------------------------------------------------------------

	local ESCORT_NAMES = { "boat", "ship", "wagon", "cart", "escort", "objective", "protected", "vip", "caravan" }
	local ESCORT_ATTRIBUTES = { "EscortTarget", "Escort", "Objective", "Protected", "Defend" }

	local function isEscortTarget(node)
		if not node then
			return false
		end
		if attributeIsTrue(node, ESCORT_ATTRIBUTES) then
			return true
		end
		local name = lower(node.Name)
		for _, keyword in ipairs(ESCORT_NAMES) do
			if string.find(name, keyword, 1, true) then
				return true
			end
		end
		return false
	end

	-- Finds the escort objective part, cached for a couple of seconds.
	-- Stale parts are dropped without a full rescan.
	RaidSolver.findEscortTarget = function(force)
		local now = Core.now()
		if force ~= true and escortCache.at > 0 and now - escortCache.at < ESCORT_CACHE_SECONDS then
			local part = escortCache.part
			if part and part.Parent then
				local position = readPosition(part)
				if position ~= nil then
					return { part = part, name = part.Name, position = position }
				end
			end
			escortCache.part = nil
		end
		escortCache.at = now
		escortCache.part = nil
		local ok, descendants = pcall(function()
			return Workspace:GetDescendants()
		end)
		if not ok or type(descendants) ~= "table" then
			return nil
		end
		local checked = 0
		for _, node in ipairs(descendants) do
			checked = checked + 1
			if checked > 1200 then
				break
			end
			if isBasePart(node) and isEscortTarget(node) then
				local position = readPosition(node)
				if position ~= nil then
					escortCache.part = node
					return { part = node, name = node.Name, position = position }
				end
			end
		end
		return nil
	end

	------------------------------------------------------------------
	-- Phase change alerts
	------------------------------------------------------------------

	local function pushAlert(kind, title, lines, now)
		local settings = Ctx.Config.Get() or {}
		local cooldown = clampNumber(settings.RaidPhaseAlertCooldown, 15, 3, 300)
		local last = state.lastAlertAt[kind]
		if last ~= nil and now - last < cooldown then
			return false
		end
		state.lastAlertAt[kind] = now
		state.lastAlert = { kind = kind, title = title, at = now }
		state.phaseAlerts = state.phaseAlerts + 1
		local message = tostring(title)
		if type(lines) == "table" and lines[1] ~= nil then
			message = message .. ": " .. tostring(lines[1])
		end
		pcall(function()
			if Ctx.Diagnostics and type(Ctx.Diagnostics.log) == "function" then
				Ctx.Diagnostics.log("INFO", "raid: " .. message)
			end
		end)
		pcall(function()
			if Ctx.Diagnostics and type(Ctx.Diagnostics.toast) == "function" then
				Ctx.Diagnostics.toast("AOTR Raid", message, 4)
			end
		end)
		pcall(function()
			if Ctx.Webhook and type(Ctx.Webhook.alert) == "function" then
				Ctx.Webhook.alert("RaidPhase", title, lines or {})
			end
		end)
		return true
	end

	-- Compares a fresh snapshot with the last seen raid state. The seen
	-- state is always updated, so switching alerts on later never fires
	-- old transitions. Only real changes alert, rate limited per kind.
	local function trackTransitions(snapshot)
		local settings = Ctx.Config.Get() or {}
		local seen = state.phaseSeen
		if type(seen) ~= "table" then
			seen = { mode = nil, boss = nil, hardened = nil, enraged = nil }
			state.phaseSeen = seen
		end
		local enabled = settings.RaidPhaseAlerts == true
		local now = Core.now()
		local bossName = snapshot.boss and (snapshot.boss.name or (snapshot.boss.model and snapshot.boss.model.Name)) or nil
		local mode = snapshot.mode
		local hardened = snapshot.hardened == true
		local enraged = snapshot.enraged == true

		local function isCombatMode(value)
			return value == "Raid" or value == "Escort" or value == "Wave" or value == "Story" or value == "Mission"
		end

		if seen.mode == nil and seen.boss == nil then
			seen.mode, seen.boss, seen.hardened, seen.enraged = mode, bossName, hardened, enraged
			return
		end

		if enabled then
			if bossName ~= nil and bossName ~= seen.boss then
				pushAlert("boss", "Boss engaged", { "Boss: " .. tostring(bossName), "Mode: " .. tostring(mode) }, now)
			elseif seen.boss ~= nil and bossName == nil then
				pushAlert("boss", "Boss down", { "Mode: " .. tostring(mode) }, now)
			end
			if bossName ~= nil and hardened ~= seen.hardened then
				if hardened then
					pushAlert("hardened", "Boss hardened", { "Weak points exposed: " .. tostring(snapshot.weakPoints or 0) }, now)
				else
					pushAlert("hardened", "Boss armor broken", { "The nape is exposed again." }, now)
				end
			end
			if bossName ~= nil and enraged ~= seen.enraged then
				if enraged then
					local hpPercent = snapshot.bossHpPercent
					local hpText = hpPercent and string.format("%.0f%%", hpPercent) or "low"
					pushAlert("enrage", "Boss enraged", { "Boss HP: " .. hpText, "Keeping distance." }, now)
				else
					pushAlert("enrage", "Boss enrage ended", { "Boss: " .. tostring(bossName) }, now)
				end
			end
			if mode ~= seen.mode and (isCombatMode(mode) or isCombatMode(seen.mode)) then
				pushAlert("mode", "Raid mode changed", { "Mode: " .. tostring(seen.mode) .. " -> " .. tostring(mode) }, now)
			end
		end

		seen.mode, seen.boss, seen.hardened, seen.enraged = mode, bossName, hardened, enraged
	end

	------------------------------------------------------------------
	-- Mode detection
	------------------------------------------------------------------

	-- Classifies the current session from the real game interface and
	-- the loaded titans. The result is cached for one second.
	RaidSolver.detectMode = function(force)
		local now = Core.now()
		if not force and now - state.lastModeAt < 1 then
			return state.mode
		end
		state.lastModeAt = now

		local mode = "Unknown"

		local okRewards, rewardsVisible = pcall(function()
			return Ctx.GameUI.rewardsVisible()
		end)
		if okRewards and rewardsVisible == true then
			state.mode = "Rewards"
			return state.mode
		end

		local okTitans, titans = pcall(function()
			return Ctx.Targets.getTitans()
		end)
		if not okTitans or type(titans) ~= "table" then
			titans = {}
		end

		local okInMission, inMission = pcall(function()
			return Ctx.Safety.inMission()
		end)
		if not okInMission then
			inMission = false
		end

		local isTitleVisible = false
		pcall(function()
			local title = Ctx.GameUI.titleScreen()
			isTitleVisible = title ~= nil and title.Visible == true
		end)

		if isTitleVisible or (not inMission and #titans == 0) then
			state.mode = "Lobby"
			return state.mode
		end

		local texts = visibleTexts()
		state.lastTexts = texts
		state.lastTextsAt = now
		local titanTexts = {}
		local hasBoss = false
		local protectsBoats = false
		for _, entry in ipairs(titans) do
			if entry then
				local combined = lower(entry.name) .. " " .. lower(entry.model and entry.model.Name or "")
				titanTexts[#titanTexts + 1] = combined
				if entry.isBoss then
					hasBoss = true
				end
				if entry.isProtectingBoats then
					protectsBoats = true
				end
			end
		end

		local allTexts = {}
		for _, text in ipairs(texts) do
			allTexts[#allTexts + 1] = text
		end
		for _, text in ipairs(titanTexts) do
			allTexts[#allTexts + 1] = text
		end

		if textsContain(allTexts, WAVE_KEYWORDS) then
			mode = "Wave"
		elseif textsContain(allTexts, ESCORT_KEYWORDS) or protectsBoats then
			mode = "Escort"
		elseif textsContain(allTexts, RAID_KEYWORDS) or hasBoss then
			mode = "Raid"
		elseif textsContain(texts, STORY_KEYWORDS) then
			mode = "Story"
		elseif inMission or #titans > 0 then
			mode = "Mission"
		end

		state.mode = mode
		return state.mode
	end

	------------------------------------------------------------------
	-- Analysis snapshot
	------------------------------------------------------------------

	local function isUsable(entry)
		if not entry then
			return false
		end
		if entry.isArmored and entry.isProtectingBoats then
			return false
		end
		return true
	end

	local function isHardened(entry)
		if not entry or not entry.model then
			return false
		end
		if type(Ctx.Targets.isImmune) == "function" then
			local ok, immune = pcall(Ctx.Targets.isImmune, entry.model)
			if ok then
				return immune == true
			end
		end
		return entry.isImmune == true
	end

	-- Collects the current boss, minions, hazards and weak points.
	RaidSolver.analyze = function(force)
		local now = Core.now()
		if not force and state.analysis and now - state.lastAnalysisAt < 0.2 then
			return state.analysis
		end
		state.lastAnalysisAt = now

		local ok, titans = pcall(function()
			return Ctx.Targets.getTitans()
		end)
		if not ok or type(titans) ~= "table" then
			titans = {}
		end

		local bosses = {}
		local minions = {}
		for _, entry in ipairs(titans) do
			local alive = true
			if type(Ctx.Targets.isAlive) == "function" then
				local okAlive, result = pcall(Ctx.Targets.isAlive, entry)
				if okAlive then
					alive = result == true
				end
			end
			if alive and entry then
				if entry.isBoss then
					bosses[#bosses + 1] = entry
				else
					minions[#minions + 1] = entry
				end
			end
		end

		local function byDistance(a, b)
			return (tonumber(a.dist) or 9999) < (tonumber(b.dist) or 9999)
		end
		table.sort(bosses, byDistance)
		table.sort(minions, byDistance)

		local boss = nil
		for _, entry in ipairs(bosses) do
			if isUsable(entry) then
				boss = entry
				break
			end
		end
		if not boss and bosses[1] and not isUsable(bosses[1]) then
			boss = nil
		end

		local okHazards, hazards = pcall(RaidSolver.findHazards)
		if not okHazards or type(hazards) ~= "table" then
			hazards = {}
		end
		local weakPoints = 0
		local hardened = false
		if boss then
			hardened = isHardened(boss)
			weakPoints = #RaidSolver.findWeakPoints(boss.model)
		elseif bosses[1] then
			hardened = isHardened(bosses[1])
			weakPoints = #RaidSolver.findWeakPoints(bosses[1].model)
		end

		local mode = RaidSolver.detectMode()
		local settings = getSettings()
		local hpPercent = bossHpPercent(boss)
		local enrageThreshold = clampNumber(settings.RaidEnrageHp, 30, 5, 95)
		local enraged = settings.RaidEnrageGuard == true and boss ~= nil and hpPercent ~= nil
			and hpPercent > 0 and hpPercent <= enrageThreshold

		-- Optional text based scans share one interface read per tick.
		local wantsTexts = settings.RaidBossProfiles == true or settings.RaidStageMachine == true or settings.RaidWaveTracker == true
		local texts = nil
		if wantsTexts then
			if type(state.lastTexts) == "table" and now - (state.lastTextsAt or -1e9) < 1.5 then
				texts = state.lastTexts
			else
				texts = visibleTexts()
				state.lastTexts = texts
				state.lastTextsAt = now
			end
		end

		-- Boss kind profile (Armored, Colossal, Attack Titan, Aberrant).
		local profileBoss = boss or bosses[1]
		local bossKind = RaidSolver.detectBossKind(profileBoss, wantsTexts and texts or nil)
		state.bossKind = bossKind

		-- Attack Titan grab / dash telegraph.
		local telegraph = nil
		if settings.RaidBossProfiles == true and bossKind == "Attack Titan" then
			telegraph = detectTelegraph(texts, hazards)
		end
		if telegraph ~= nil and telegraph ~= state.telegraph then
			state.telegraphAt = now
		end
		state.telegraph = telegraph

		-- Wave tracker (Wave / Endless survival runs).
		if settings.RaidWaveTracker == true and wantsTexts then
			local wave = parseWave(texts)
			if mode == "Wave" or wave ~= nil then
				if wave ~= nil and wave ~= state.wave then
					local previousWave = state.wave
					state.wave = wave
					if wave > (tonumber(state.bestWave) or 0) then
						state.bestWave = wave
					end
					if previousWave ~= nil then
						state.actions.waveChanges = state.actions.waveChanges + 1
						table.insert(state.waveHistory, { from = previousWave, to = wave, at = now })
						while #state.waveHistory > 20 do
							table.remove(state.waveHistory, 1)
						end
						pcall(function()
							if Ctx.Diagnostics and type(Ctx.Diagnostics.log) == "function" then
								Ctx.Diagnostics.log("INFO", "raid: wave " .. tostring(wave) .. " started")
							end
						end)
					end
				elseif wave == nil and mode ~= "Wave" then
					state.wave = nil
				end
			end
		end

		state.mode = mode
		state.boss = boss
		state.bossName = boss and boss.name or nil
		state.hardened = hardened
		state.minions = #minions
		state.hazards = #hazards
		state.weakPoints = weakPoints
		state.bossHpPercent = hpPercent
		state.enraged = enraged
		Ctx.state.raidEnraged = enraged

		local snapshot = {
			mode = mode,
			bosses = bosses,
			boss = boss,
			minions = minions,
			minionCount = #minions,
			hazards = hazards,
			hazardCount = #hazards,
			weakPoints = weakPoints,
			hardened = hardened,
			bossHpPercent = hpPercent,
			enraged = enraged,
			bossKind = bossKind,
			telegraph = telegraph,
			wave = state.wave,
			timestamp = now,
		}
		state.analysis = snapshot
		updateTimers(settings, snapshot, now)
		updateStageMachine(snapshot, settings, mode, now)
		if snapshot.hardened ~= true then
			state.burstUntil = -1e9
		end
		trackTransitions(snapshot)
		return snapshot
	end

	------------------------------------------------------------------
	-- Target preference
	------------------------------------------------------------------

	-- Picks the next target for the solver: minions in a wave when there
	-- are enough of them, the boss next (its weak point while hardened),
	-- otherwise the closest usable titan.
	local function pickTargetCore(list, settings)
		local bosses = {}
		local minions = {}
		for _, entry in ipairs(list) do
			if entry then
				local alive = true
				if type(Ctx.Targets.isAlive) == "function" then
					local okAlive, result = pcall(Ctx.Targets.isAlive, entry)
					if okAlive then
						alive = result == true
					end
				end
				if alive then
					if entry.isBoss then
						bosses[#bosses + 1] = entry
					else
						minions[#minions + 1] = entry
					end
				end
			end
		end
		local function byDistance(a, b)
			return (tonumber(a.dist) or 9999) < (tonumber(b.dist) or 9999)
		end
		table.sort(bosses, byDistance)
		table.sort(minions, byDistance)

		local threshold = math.max(1, tonumber(settings.RaidMinionThreshold) or 3)
		local radius = math.max(1, tonumber(settings.RaidMinionRadius) or 120)
		if settings.RaidMinionClear ~= false and #minions >= threshold then
			for _, minion in ipairs(minions) do
				if isUsable(minion) and (tonumber(minion.dist) or 9999) <= radius then
					return minion, "minion"
				end
			end
		end

		for _, boss in ipairs(bosses) do
			if isUsable(boss) then
				if isHardened(boss) then
					if settings.RaidWeakPointFirst ~= false and #RaidSolver.findWeakPoints(boss.model) > 0 then
						return boss, "weakpoint"
					end
				else
					return boss, "boss"
				end
			end
		end

		for _, minion in ipairs(minions) do
			if isUsable(minion) then
				return minion, "minion"
			end
		end

		return nil, "none"
	end

	-- Target stick time: when RaidTargetStick is above zero the last pick
	-- is kept for that many seconds while it is still listed, alive and
	-- usable, so small distance changes do not flip the target.
	RaidSolver.pickTarget = function(list, settings)
		settings = settings or Ctx.Config.Get()
		if type(settings) ~= "table" then
			settings = {}
		end
		if type(list) ~= "table" then
			state.stickyPick = nil
			return nil, "none"
		end
		local now = Core.now()
		local stickSeconds = clampNumber(settings.RaidTargetStick, 0, 0, 15)
		local sticky = state.stickyPick
		if stickSeconds > 0 and type(sticky) == "table" and sticky.entry ~= nil and now - (tonumber(sticky.at) or -1e9) <= stickSeconds then
			local entry = sticky.entry
			local listed = false
			for _, candidate in ipairs(list) do
				if candidate == entry then
					listed = true
					break
				end
			end
			local alive = true
			if listed and type(Ctx.Targets.isAlive) == "function" then
				local okAlive, result = pcall(Ctx.Targets.isAlive, entry)
				if okAlive then
					alive = result == true
				end
			end
			if listed and alive and isUsable(entry) then
				return entry, sticky.role
			end
		end
		local picked, role = pickTargetCore(list, settings)
		if picked == nil then
			state.stickyPick = nil
		elseif stickSeconds > 0 then
			if type(sticky) ~= "table" or sticky.entry ~= picked then
				state.stickyPick = { entry = picked, role = role, at = now }
			end
		else
			state.stickyPick = nil
		end
		return picked, role
	end

	------------------------------------------------------------------
	-- Movement vectors
	------------------------------------------------------------------

	-- Direction away from a danger zone. When the player stands exactly
	-- on the center the direction away from the current target is used.
	local function evacuationVector(rootPosition, hazard, speed)
		local away = vec.flat(vec.sub(rootPosition, hazard.position))
		if vec.magnitude(away) < 1 then
			local target = Ctx.state.target
			if target and target.nape then
				local napePosition = readPosition(target.nape)
				if napePosition ~= nil then
					away = vec.flat(vec.sub(rootPosition, napePosition))
				end
			end
		end
		if vec.magnitude(away) < 1 then
			away = Vector3.new(1, 0, 0)
		end
		local direction = vec.unit(away)
		return vec.scale(direction, speed), direction
	end

	-- Side step perpendicular to the incoming projectile velocity.
	local function dodgeVector(rootPosition, hazard, speed)
		local incoming = vec.unit(vec.flat(hazard.velocity))
		local offset = vec.unit(vec.flat(vec.sub(rootPosition, hazard.position)))
		if vec.magnitude(incoming) < 0.5 then
			incoming = Vector3.new(0, 0, 1)
		end
		local side
		if vec.magnitude(offset) < 0.5 then
			side = vec.unit(vec.tangent(incoming))
		else
			local along = dot(offset, incoming)
			side = vec.unit(vec.sub(offset, vec.scale(incoming, along)))
			if vec.magnitude(side) < 0.2 then
				side = vec.unit(vec.tangent(incoming))
			end
		end
		if vec.magnitude(side) < 0.2 then
			side = Vector3.new(1, 0, 0)
		end
		return vec.scale(side, speed), side
	end

	-- Smart evacuation: picks the escape direction that leaves every
	-- active danger zone fastest. Candidates come from the zones (away
	-- and the two tangents) plus a ring of eight compass directions. Each
	-- candidate is scored by the worst clearance after one short step,
	-- with a small bias away from the nearest zone.
	RaidSolver.bestEvacDirection = function(rootPosition, hazards, speed, settings)
		if rootPosition == nil then
			return nil, nil, 0
		end
		speed = math.max(50, tonumber(speed) or 220)
		settings = type(settings) == "table" and settings or getSettings()
		local zones = {}
		for _, hazard in ipairs(hazards or {}) do
			if hazard and hazard.kind == "zone" and hazard.position ~= nil then
				zones[#zones + 1] = hazard
			end
		end
		if #zones == 0 then
			return nil, nil, 0
		end
		local margin = 6
		local candidates = {}
		local nearest = zones[1]
		local nearestDistance = vec.flatDistance(rootPosition, nearest.position)
		for index = 2, #zones do
			local zoneDistance = vec.flatDistance(rootPosition, zones[index].position)
			if zoneDistance < nearestDistance then
				nearest, nearestDistance = zones[index], zoneDistance
			end
		end
		for _, zone in ipairs(zones) do
			local away = vec.unit(vec.flat(vec.sub(rootPosition, zone.position)))
			if vec.magnitude(away) > 0.5 then
				candidates[#candidates + 1] = away
				local tangent = vec.unit(vec.tangent(away))
				candidates[#candidates + 1] = tangent
				candidates[#candidates + 1] = vec.scale(tangent, -1)
			end
		end
		for index = 0, 7 do
			local angle = (index / 8) * math.pi * 2
			candidates[#candidates + 1] = Vector3.new(math.cos(angle), 0, math.sin(angle))
		end
		local step = math.max(10, speed * 0.12)
		local bestSide, bestScore, bestClearance = nil, -math.huge, 0
		for _, direction in ipairs(candidates) do
			local probe = vec.add(rootPosition, vec.scale(direction, step))
			local worst = math.huge
			for _, zone in ipairs(zones) do
				local halfSize = tonumber(zone.radius) or 0
				local clearance = vec.flatDistance(probe, zone.position) - (halfSize + margin)
				if clearance < worst then
					worst = clearance
				end
			end
			local awayBias = vec.flatDistance(probe, nearest.position) - nearestDistance
			local score = worst * 4 + awayBias * 0.25
			if score > bestScore then
				bestSide, bestScore, bestClearance = direction, score, worst
			end
		end
		if bestSide == nil then
			return nil, nil, 0
		end
		return vec.scale(bestSide, speed), bestSide, bestClearance
	end

	-- Lead time dodge: finds the closest approach point of the projectile
	-- relative to the moving player inside the lead window, then steps
	-- sideways away from that path. Returns velocity, direction and a
	-- small info table (time, clearance).
	RaidSolver.leadDodgeVector = function(rootPosition, rootVelocity, hazard, speed, leadTime)
		speed = math.max(50, tonumber(speed) or 180)
		leadTime = clampNumber(leadTime, 0.4, 0.05, 2)
		if rootPosition == nil or not hazard or hazard.position == nil then
			return nil, nil, nil
		end
		local projectileVelocity = hazard.velocity or Vector3.new(0, 0, 0)
		local playerVelocity = rootVelocity or Vector3.new(0, 0, 0)
		local relativePosition = vec.sub(rootPosition, hazard.position)
		local relativeVelocity = vec.sub(projectileVelocity, playerVelocity)
		local relSpeedSq = dot(relativeVelocity, relativeVelocity)
		local time = 0
		if relSpeedSq > 1e-6 then
			time = -dot(relativePosition, relativeVelocity) / relSpeedSq
			if time < 0 then
				time = 0
			elseif time > leadTime then
				time = leadTime
			end
		end
		local closest = vec.flat(vec.add(relativePosition, vec.scale(relativeVelocity, time)))
		local clearance = vec.magnitude(closest)
		local incoming = vec.unit(vec.flat(projectileVelocity))
		if vec.magnitude(incoming) < 0.5 then
			incoming = vec.unit(vec.flat(relativeVelocity))
		end
		if vec.magnitude(incoming) < 0.5 then
			incoming = Vector3.new(0, 0, 1)
		end
		local side = nil
		if clearance > 0.5 then
			side = vec.unit(closest)
		end
		if side == nil then
			side = vec.unit(vec.tangent(incoming))
		end
		-- Drop the component along the projectile path so the dodge is
		-- lateral, away from the line the projectile will travel.
		local along = dot(side, incoming)
		side = vec.unit(vec.sub(side, vec.scale(incoming, along)))
		if vec.magnitude(side) < 0.2 then
			side = vec.unit(vec.tangent(incoming))
		end
		if vec.magnitude(side) < 0.2 then
			side = Vector3.new(1, 0, 0)
		end
		local info = { time = time, clearance = clearance, closest = closest, side = side }
		return vec.scale(side, speed), side, info
	end

	------------------------------------------------------------------
	-- Weak point and limb hits
	------------------------------------------------------------------

	-- Weak point priority: Core First puts cores ahead of limbs, Limbs
	-- First does the opposite, Default keeps the discovery order.
	local function weakPointRank(part, order)
		local name = lower(part and part.Name)
		local isCore = string.find(name, "core", 1, true) ~= nil or string.find(name, "weak", 1, true) ~= nil
		local isLimb = string.find(name, "leg", 1, true) ~= nil or string.find(name, "arm", 1, true) ~= nil
			or string.find(name, "knee", 1, true) ~= nil or string.find(name, "ankle", 1, true) ~= nil
			or string.find(name, "shoulder", 1, true) ~= nil
		if order == "Core First" then
			if isCore then
				return 1
			end
			if isLimb then
				return 2
			end
			return 3
		elseif order == "Limbs First" then
			if isLimb then
				return 1
			end
			if isCore then
				return 2
			end
			return 3
		end
		return 1
	end

	local function orderedWeakPoints(points, order)
		if order ~= "Core First" and order ~= "Limbs First" then
			return points
		end
		local ranked = {}
		for index, part in ipairs(points) do
			ranked[#ranked + 1] = { part = part, index = index, rank = weakPointRank(part, order) }
		end
		table.sort(ranked, function(a, b)
			if a.rank ~= b.rank then
				return a.rank < b.rank
			end
			return a.index < b.index
		end)
		local sorted = {}
		for _, row in ipairs(ranked) do
			sorted[#sorted + 1] = row.part
		end
		return sorted
	end

	RaidSolver.orderedWeakPoints = function(points, order)
		if type(points) ~= "table" then
			return {}
		end
		return orderedWeakPoints(points, order)
	end

	local function hitWeakPoints(boss, settings, now)
		if not boss or not boss.model then
			return false
		end
		if now - state.lastWeakPointHitAt < 0.4 then
			return false
		end
		local points = RaidSolver.findWeakPoints(boss.model)
		state.weakPoints = #points
		if #points == 0 then
			return false
		end
		state.lastWeakPointHitAt = now
		points = orderedWeakPoints(points, settings.RaidWeakPointOrder)
		local weakPointDamage = clampNumber(settings.RaidWeakPointDamage, 500, 50, 5000)

		local _, root = Core.player()
		local rootPosition = readPosition(root)
		local range = math.max(1, math.min(tonumber(settings.HitDistance) or 300, 500))
		local hits = 0
		for _, part in ipairs(points) do
			if part ~= boss.nape then
				local position = readPosition(part)
				local distance = 0
				if rootPosition ~= nil and position ~= nil then
					distance = vec.magnitude(vec.sub(rootPosition, position))
				end
				if distance <= range then
					local ok, registered = pcall(Core.hitbox, part, weakPointDamage, 100)
					if ok and registered then
						hits = hits + 1
					end
					if hits >= 4 then
						break
					end
				end
			end
		end
		if hits > 0 then
			state.actions.weakPointHits = state.actions.weakPointHits + hits
			-- Boss profile: a weak point hit opens a short burst window
			-- where the exposed nape can be slashed even while armored.
			if settings.RaidBossProfiles == true then
				local window = clampNumber(settings.RaidBurstWindow, 4, 1, 10)
				state.burstUntil = now + window
				state.burstWindows = state.burstWindows + 1
			end
			return true
		end
		return false
	end

	------------------------------------------------------------------
	-- Stage machine and mechanic timers
	------------------------------------------------------------------

	local MODE_STAGES = {
		Raid = { "approach", "armor", "minions", "burst", "enrage", "clear" },
		Escort = { "defend", "intercept", "armor", "burst", "enrage", "clear" },
		Wave = { "prep", "wave", "boss", "enrage", "clear" },
		Story = { "explore", "engage", "boss", "enrage", "clear" },
		Mission = { "explore", "engage", "boss", "enrage", "clear" },
		Lobby = { "lobby" },
		Rewards = { "rewards" },
		Unknown = { "unknown" },
	}

	local function stageIndexFor(mode, name)
		local stages = MODE_STAGES[mode] or MODE_STAGES.Unknown
		for index, stageName in ipairs(stages) do
			if stageName == name then
				return index
			end
		end
		return 1
	end

	local function computeStage(snapshot, settings, mode, now)
		local boss = snapshot.boss
		local enraged = snapshot.enraged == true and boss ~= nil
		local hardened = boss ~= nil and snapshot.hardened == true
		local minionCount = tonumber(snapshot.minionCount) or 0
		local minionThreshold = math.max(1, tonumber(settings.RaidMinionThreshold) or 3)
		local minionsActive = settings.RaidMinionClear ~= false and minionCount >= minionThreshold
		local burstActive = settings.RaidBossProfiles == true and now < (state.burstUntil or -1e9)
		if mode == "Lobby" then
			return "lobby", "lobby"
		elseif mode == "Rewards" then
			return "rewards", "rewards"
		elseif mode == "Unknown" then
			return "unknown", "unknown"
		end
		if mode == "Wave" then
			if enraged then
				return "enrage", "enrage"
			elseif boss ~= nil then
				return "boss", "boss"
			elseif state.wave ~= nil then
				return "wave", "wave " .. tostring(state.wave)
			end
			return "prep", "prep"
		end
		if mode == "Escort" then
			if enraged then
				return "enrage", "enrage"
			elseif state.escortActive == true then
				return "intercept", "intercept " .. tostring(state.escortThreat or "threat")
			elseif hardened and burstActive then
				return "burst", "burst window"
			elseif hardened then
				return "armor", "armor break"
			elseif boss ~= nil then
				return "burst", "exposed"
			elseif minionCount > 0 then
				return "defend", "defend"
			end
			return "clear", "clear"
		end
		if mode == "Raid" then
			if enraged then
				return "enrage", "enrage"
			elseif hardened and burstActive then
				return "burst", "burst window"
			elseif hardened then
				return "armor", "armor break"
			elseif minionsActive then
				return "minions", "clear minions"
			elseif boss ~= nil then
				return "burst", "exposed"
			elseif minionCount > 0 then
				return "approach", "approach"
			end
			return "clear", "clear"
		end
		if enraged then
			return "enrage", "enrage"
		elseif boss ~= nil then
			return "boss", "boss"
		elseif minionCount > 0 then
			return "engage", "engage"
		end
		return "explore", "explore"
	end

	updateStageMachine = function(snapshot, settings, mode, now)
		if settings.RaidStageMachine ~= true then
			if state.modeStage ~= "off" then
				state.modeStage = "off"
				state.modeStageIndex = 0
				state.lastStageLabel = nil
			end
			return
		end
		local stage, label = computeStage(snapshot, settings, mode, now)
		local index = stageIndexFor(mode, stage)
		if state.modeStage ~= stage then
			local previous = state.modeStage
			state.modeStage = stage
			state.modeStageIndex = index
			state.lastStageLabel = label
			state.stageChangedAt = now
			if previous ~= nil and previous ~= "off" then
				state.actions.stageChanges = state.actions.stageChanges + 1
				table.insert(state.stageHistory, { from = previous, to = stage, mode = mode, label = label, at = now })
				while #state.stageHistory > 20 do
					table.remove(state.stageHistory, 1)
				end
				pcall(function()
					if Ctx.Diagnostics and type(Ctx.Diagnostics.log) == "function" then
						Ctx.Diagnostics.log("INFO", "raid: stage " .. tostring(previous) .. " -> " .. tostring(stage) .. " (" .. tostring(mode) .. ")")
					end
				end)
				if settings.RaidStageAlerts == true then
					pushAlert("stage", "Raid stage changed", { "Stage: " .. tostring(label), "Mode: " .. tostring(mode), "From: " .. tostring(previous) }, now)
				end
			end
		else
			state.lastStageLabel = label
			state.modeStageIndex = index
		end
	end

	updateTimers = function(settings, snapshot, now)
		local timers = state.timers
		if settings.RaidMechanicTimers ~= true then
			if timers.engagedAt > -1e8 or timers.hardenedAt > -1e8 or timers.enragedAt > -1e8 then
				timers.engagedAt = -1e9
				timers.hardenedAt = -1e9
				timers.enragedAt = -1e9
				timers.hardenedWarned = false
			end
			return
		end
		local boss = snapshot.boss
		local hardened = boss ~= nil and snapshot.hardened == true
		local enraged = boss ~= nil and snapshot.enraged == true
		if boss == nil then
			timers.engagedAt = -1e9
			timers.hardenedAt = -1e9
			timers.enragedAt = -1e9
			timers.hardenedWarned = false
			return
		end
		if timers.engagedAt <= -1e8 then
			timers.engagedAt = now
		end
		if hardened then
			if timers.hardenedAt <= -1e8 then
				timers.hardenedAt = now
				timers.hardenedWarned = false
			else
				local warnAfter = clampNumber(settings.RaidHardenedWarn, 12, 3, 60)
				if timers.hardenedWarned ~= true and now - timers.hardenedAt >= warnAfter then
					timers.hardenedWarned = true
					timers.lastHardenedWarnAt = now
					state.timerAlerts = state.timerAlerts + 1
					pcall(function()
						if Ctx.Diagnostics and type(Ctx.Diagnostics.log) == "function" then
							Ctx.Diagnostics.log("INFO", string.format("raid: armor still hardened after %.0fs", now - timers.hardenedAt))
						end
					end)
				end
			end
		elseif timers.hardenedAt > -1e8 then
			timers.lastHardenedDuration = now - timers.hardenedAt
			timers.hardenedAt = -1e9
			timers.hardenedWarned = false
		end
		if enraged then
			if timers.enragedAt <= -1e8 then
				timers.enragedAt = now
			end
		elseif timers.enragedAt > -1e8 then
			timers.lastEnrageDuration = now - timers.enragedAt
			timers.enragedAt = -1e9
		end
	end

	-- Current stage of the enabled stage machine, plus the transition log.
	RaidSolver.stage = function()
		return state.modeStage, state.modeStageIndex, state.lastStageLabel
	end

	RaidSolver.stageHistory = function()
		local out = {}
		for index, entry in ipairs(state.stageHistory) do
			out[index] = entry
		end
		return out
	end

	RaidSolver.timers = function()
		local timers = state.timers
		local now = Core.now()
		return {
			engagedFor = timers.engagedAt > -1e8 and (now - timers.engagedAt) or 0,
			hardenedFor = timers.hardenedAt > -1e8 and (now - timers.hardenedAt) or 0,
			enragedFor = timers.enragedAt > -1e8 and (now - timers.enragedAt) or 0,
			lastHardenedDuration = timers.lastHardenedDuration,
			lastEnrageDuration = timers.lastEnrageDuration,
			hardenedWarned = timers.hardenedWarned == true,
		}
	end

	------------------------------------------------------------------
	-- Main update (Heartbeat)
	------------------------------------------------------------------

	-- Drops the per-mission snapshot and every reference to a live titan,
	-- so a finished raid or a respawn never leaves stale entries behind.
	local function resetTransient()
		state.boss = nil
		state.bossName = nil
		state.analysis = nil
		state.minions = 0
		state.hazards = 0
		state.weakPoints = 0
		state.hardened = false
		state.evacuating = false
		state.dodging = false
		state.supplying = false
		state.supplyStation = nil
		state.supplyRouteActive = false
		state.enraged = false
		state.bossHpPercent = nil
		state.lastEvacDirection = nil
		state.lastEvacAt = -1e9
		state.lastSupplyAt = -1e9
		state.lastAberrantChaseAt = -1e9
		state.burstUntil = -1e9
		state.telegraph = nil
		state.lastDodge = nil
		state.lastEvacClearance = nil
		state.stickyPick = nil
		state.escortActive = false
		state.escortThreat = nil
		state.escortTarget = nil
		state.bossKind = "Unknown"
		state.modeStage = "off"
		state.modeStageIndex = 0
		state.lastStageLabel = nil
		state.stageHistory = {}
		state.wave = nil
		state.waveHistory = {}
		state.bestWave = 0
		state.lastTexts = nil
		state.lastTextsAt = -1e9
		supplyCache = {}
		supplyCacheAt = -1e9
		escortCache.at = -1e9
		escortCache.part = nil
		local timers = state.timers
		timers.engagedAt = -1e9
		timers.hardenedAt = -1e9
		timers.enragedAt = -1e9
		timers.hardenedWarned = false
	end

	local function goIdle()
		state.phase = "Idle"
		state.evacuating = false
		state.dodging = false
		state.supplying = false
		state.supplyRouteActive = false
		state.enraged = false
		state.lastEvacDirection = nil
		Ctx.state.raidEnraged = false
		Ctx.state.raidState = "Idle"
	end

	RaidSolver.update = function(dt)
		state.stage = "disabled"
		local settings = getSettings()
		if settings.RaidSolver ~= true or settings.AutoFarm ~= true then
			if state.phase ~= "Idle" or state.boss ~= nil or state.analysis ~= nil then
				resetTransient()
				goIdle()
			end
			Ctx.state.raidEnraged = false
			return
		end
		state.stage = "paused"
		if Ctx.state.panic == true or Ctx.state.pausedByStealth == true then
			goIdle()
			return
		end
		if Ctx.Stealth and type(Ctx.Stealth.shouldPause) == "function" then
			local okPause, paused = pcall(Ctx.Stealth.shouldPause)
			if okPause and paused == true then
				goIdle()
				return
			end
		end

		state.stage = "no character"
		local _, root, humanoid = Core.player()
		if not root or not humanoid then
			goIdle()
			return
		end
		local okDead, dead = pcall(function()
			return humanoid.Health <= 0
		end)
		if okDead and dead then
			goIdle()
			return
		end

		state.stage = "throttled"
		local now = Core.now()
		local scanInterval = clampNumber(settings.RaidScanInterval, 0.2, 0.05, 1)
		if now - state.lastScanAt < scanInterval then
			return
		end
		state.lastScanAt = now
		state.stage = "scanning"

		local snapshot = RaidSolver.analyze(true)
		Ctx.state.raidEnraged = snapshot.enraged == true
		local rootPosition = readPosition(root)
		if rootPosition == nil then
			goIdle()
			return
		end
		state.stage = "acting"

		-- Hazards first: an active danger zone or incoming projectile
		-- always wins over attacking.
		local nearestZone = nil
		local nearestProjectile = nil
		for _, hazard in ipairs(snapshot.hazards or {}) do
			if hazard.kind == "zone" then
				if not nearestZone or hazard.distance < nearestZone.distance then
					nearestZone = hazard
				end
			elseif hazard.kind == "projectile" then
				if not nearestProjectile or hazard.distance < nearestProjectile.distance then
					nearestProjectile = hazard
				end
			end
		end

		if nearestZone and settings.RaidEvac ~= false then
			local speed = math.max(50, tonumber(settings.RaidEvacSpeed) or 220)
			local velocity, direction, clearance = nil, nil, nil
			local usedSmart = false
			if settings.RaidSmartEvac == true then
				local okSmart, smartVelocity, smartDirection, smartClearance = pcall(RaidSolver.bestEvacDirection, rootPosition, snapshot.hazards, speed, settings)
				if okSmart and smartVelocity ~= nil then
					velocity, direction, clearance = smartVelocity, smartDirection, smartClearance
					usedSmart = true
				end
			end
			if velocity == nil then
				velocity, direction = evacuationVector(rootPosition, nearestZone, speed)
			end
			setVelocity(root, velocity)
			if direction ~= nil then
				state.lastEvacDirection = direction
				state.lastEvacAt = now
			end
			state.lastEvacClearance = clearance
			if state.phase ~= "Evade" then
				state.actions.evades = state.actions.evades + 1
				if usedSmart then
					state.actions.smartEvades = state.actions.smartEvades + 1
				end
			end
			state.phase = "Evade"
			state.evacuating = true
			state.dodging = false
			state.supplying = false
			Ctx.state.raidState = "Evade"
			state.stage = "evading"
			return
		end

		if nearestProjectile and settings.RaidDodge ~= false then
			local speed = math.max(50, tonumber(settings.RaidDodgeSpeed) or 180)
			local velocity = nil
			local usedLead = false
			if settings.RaidLeadDodge == true then
				local okLead, leadVelocity, leadDirection, info = pcall(
					RaidSolver.leadDodgeVector,
					rootPosition,
					readVelocity(root),
					nearestProjectile,
					speed,
					settings.RaidLeadTime
				)
				if okLead and leadVelocity ~= nil then
					velocity = leadVelocity
					usedLead = true
					state.lastDodge = {
						time = info and info.time or 0,
						clearance = info and info.clearance or 0,
						side = leadDirection,
						at = now,
					}
				end
			end
			if velocity == nil then
				velocity = dodgeVector(rootPosition, nearestProjectile, speed)
			end
			setVelocity(root, velocity)
			if state.phase ~= "Dodge" then
				state.actions.dodges = state.actions.dodges + 1
				if usedLead then
					state.actions.leadDodges = state.actions.leadDodges + 1
				end
			end
			state.phase = "Dodge"
			state.dodging = true
			state.evacuating = false
			state.supplying = false
			Ctx.state.raidState = "Dodge"
			state.stage = usedLead and "lead dodging" or "dodging"
			return
		end

		-- Attack Titan profile: sidestep a grab or dash telegraph.
		if snapshot.telegraph ~= nil and settings.RaidBossProfiles == true and settings.RaidDodge ~= false then
			local origin = bossPosition(snapshot.boss) or rootPosition
			local away = vec.flat(vec.sub(rootPosition, origin))
			if vec.magnitude(away) < 0.5 then
				away = Vector3.new(0, 0, 1)
			end
			local side = vec.unit(vec.tangent(vec.unit(away)))
			if vec.magnitude(side) < 0.2 then
				side = Vector3.new(1, 0, 0)
			end
			local currentVelocity = readVelocity(root)
			if currentVelocity ~= nil and dot(vec.flat(currentVelocity), side) < 0 then
				side = vec.scale(side, -1)
			end
			local speed = math.max(50, tonumber(settings.RaidDodgeSpeed) or 180)
			if snapshot.telegraph == "grab" then
				speed = speed * 1.4
			else
				speed = speed * 1.25
			end
			setVelocity(root, vec.scale(side, speed))
			if state.phase ~= "Dodge" then
				state.actions.telegraphDodges = state.actions.telegraphDodges + 1
			end
			state.phase = "Dodge"
			state.dodging = true
			state.evacuating = false
			state.supplying = false
			Ctx.state.raidState = "Dodge"
			state.stage = "telegraph " .. tostring(snapshot.telegraph)
			return
		end

		-- Hold the escape direction for a moment after the zone is gone,
		-- so the character does not step straight back into the blast.
		local evacHold = clampNumber(settings.RaidEvacHold, 0, 0, 5)
		if evacHold > 0 and state.lastEvacDirection ~= nil and now - (state.lastEvacAt or -1e9) < evacHold then
			local speed = math.max(50, tonumber(settings.RaidEvacSpeed) or 220) * 0.6
			setVelocity(root, vec.scale(state.lastEvacDirection, speed))
			state.phase = "Evade"
			state.evacuating = true
			state.dodging = false
			state.supplying = false
			Ctx.state.raidState = "Evade"
			state.stage = "evac hold"
			return
		end

		state.evacuating = false
		state.dodging = false
		state.escortActive = false
		state.escortThreat = nil

		local boss = snapshot.boss
		local enraged = snapshot.enraged == true and boss ~= nil
		Ctx.state.raidEnraged = enraged

		-- Enrage guard: a boss under the configured HP threshold is kited
		-- instead of attacked. CombatPro and the UI can read the shared
		-- Ctx.state.raidEnraged flag.
		if enraged then
			local napePosition = readPosition(boss.nape)
			if napePosition == nil and boss.model then
				napePosition = readPosition(boss.model)
			end
			if napePosition == nil then
				napePosition = rootPosition
			end
			local away = vec.flat(vec.sub(rootPosition, napePosition))
			if vec.magnitude(away) < 0.5 then
				away = Vector3.new(1, 0, 0)
			end
			local direction = vec.unit(away)
			local keepDistance = clampNumber(settings.RaidEnrageDistance, 36, 10, 120)
			local distance = vec.flatDistance(rootPosition, napePosition)
			local baseSpeed = math.max(60, tonumber(settings.RaidEvacSpeed) or 220)
			if distance <= keepDistance then
				local push = baseSpeed * (0.6 + 0.4 * math.min(1, ((keepDistance - distance) / math.max(1, keepDistance)) + 0.25))
				setVelocity(root, vec.scale(direction, push))
			else
				-- Already at range: keep drifting outwards so the farm
				-- does not carry the character back into the enrage ring.
				setVelocity(root, vec.scale(direction, 0.15 * baseSpeed))
			end
			if state.phase ~= "Enrage" then
				state.actions.enrageRetreats = state.actions.enrageRetreats + 1
			end
			if now - (state.lastEnrageLogAt or -1e9) >= 10 then
				state.lastEnrageLogAt = now
				pcall(function()
					if Ctx.Diagnostics and type(Ctx.Diagnostics.log) == "function" then
						Ctx.Diagnostics.log("INFO", string.format("raid: enrage guard active at %.0f%% boss HP", tonumber(snapshot.bossHpPercent) or 0))
					end
				end)
			end
			state.lastEnrageAt = now
			state.phase = "Enrage"
			state.evacuating = false
			state.dodging = false
			state.supplying = false
			Ctx.state.raidState = "Enrage"
			state.stage = "enrage kiting"
			return
		end

		-- Escort defense: stand between a threat titan and the objective,
		-- 35 percent of the way out from the objective.
		if settings.RaidEscortDefense == true then
			local okTarget, target = pcall(RaidSolver.findEscortTarget, false)
			if okTarget and target then
				state.escortTarget = target.name
				local escortRadius = clampNumber(settings.RaidEscortRadius, 120, 30, 400)
				local bestThreat, bestDistance, bestThreatPosition = nil, math.huge, nil
				local threats = {}
				for _, entry in ipairs(snapshot.bosses or {}) do
					threats[#threats + 1] = entry
				end
				for _, entry in ipairs(snapshot.minions or {}) do
					threats[#threats + 1] = entry
				end
				for _, entry in ipairs(threats) do
					if isUsable(entry) then
						local threatPosition = bossPosition(entry)
						if threatPosition ~= nil then
							local threatDistance = vec.flatDistance(threatPosition, target.position)
							if threatDistance <= escortRadius and threatDistance < bestDistance then
								bestThreat, bestDistance, bestThreatPosition = entry, threatDistance, threatPosition
							end
						end
					end
				end
				if bestThreat ~= nil and bestThreatPosition ~= nil then
					state.escortActive = true
					state.escortThreat = bestThreat.name
					local line = vec.flat(vec.sub(bestThreatPosition, target.position))
					local interceptPosition = vec.add(target.position, vec.scale(line, 0.35))
					local towards = vec.flat(vec.sub(interceptPosition, rootPosition))
					if vec.magnitude(towards) > 4 then
						local speed = math.max(60, tonumber(settings.RaidEvacSpeed) or 220)
						setVelocity(root, vec.scale(vec.unit(towards), speed))
						if state.phase ~= "Defend" then
							state.actions.escortIntercepts = state.actions.escortIntercepts + 1
						end
						state.phase = "Defend"
						state.evacuating = false
						state.dodging = false
						state.supplying = false
						Ctx.state.raidState = "Defend"
						state.stage = "escort intercept"
						return
					end
				end
			else
				state.escortTarget = nil
			end
		end

		-- Blades broke: route to a supply station when the reload flow
		-- says so, but only if no hazard is active right now.
		if settings.RaidAutoSupply ~= false and settings.AutoReload == true
			and Ctx.Reload and type(Ctx.Reload.isBroken) == "function"
			and type(Ctx.Reload.perform) == "function" then
			local okBroken, broken = pcall(Ctx.Reload.isBroken)
			if okBroken and broken == true then
				local supplyCooldown = clampNumber(settings.RaidSupplyCooldown, 5, 0, 300)
				if state.lastSupplyAt == nil then
					state.lastSupplyAt = -1e9
				end
				if now - state.lastSupplyAt >= supplyCooldown then
					local station = nil
					local stationDistance = nil
					if settings.RaidSupplyMemory == true then
						local okStation, found, distance = pcall(RaidSolver.nearestSupply, rootPosition, settings.RaidSupplyChoice, bossPosition(boss))
						if okStation and found then
							station, stationDistance = found, distance
						end
					end
					local nearRange = clampNumber(settings.RaidSupplyRange, 10, 4, 80)
					if station and stationDistance ~= nil and stationDistance > nearRange then
						local stationPosition = readPosition(station.part) or station.position
						if stationPosition ~= nil then
							local towards = vec.flat(vec.sub(stationPosition, rootPosition))
							if vec.magnitude(towards) > 0.5 then
								local speed = math.max(60, tonumber(settings.RaidEvacSpeed) or 220)
								setVelocity(root, vec.scale(vec.unit(towards), speed))
							end
						end
						state.supplyStation = station.name
						state.supplying = true
						state.phase = "Supply"
						Ctx.state.raidState = "Supply"
						state.stage = "routing to supply"
						if state.supplyRouteActive ~= true then
							state.supplyRouteActive = true
							state.actions.supplyRoutes = state.actions.supplyRoutes + 1
						end
						return
					end
					state.supplyRouteActive = false
					state.lastSupplyAt = now
					local okPerform, performed = pcall(Ctx.Reload.perform)
					if okPerform and performed then
						if station then
							state.supplyStation = station.name
						end
						state.actions.supplies = state.actions.supplies + 1
						state.supplying = true
						state.phase = "Supply"
						Ctx.state.raidState = "Supply"
						state.stage = "supplying"
						return
					end
				end
			end
		end
		state.supplying = false
		state.supplyRouteActive = false

		-- Aberrant profile: close the distance when the nape is out of reach.
		if settings.RaidBossProfiles == true and state.bossKind == "Aberrant" and boss ~= nil and snapshot.hardened ~= true then
			local targetPosition = bossPosition(boss)
			if targetPosition ~= nil then
				local chaseRange = clampNumber(settings.RaidAberrantRange, 25, 5, 80)
				local distance = vec.flatDistance(rootPosition, targetPosition)
				if distance > chaseRange then
					local towards = vec.flat(vec.sub(targetPosition, rootPosition))
					if vec.magnitude(towards) > 0.5 then
						local speed = math.max(60, tonumber(settings.RaidEvacSpeed) or 220)
						setVelocity(root, vec.scale(vec.unit(towards), speed))
						if now - (state.lastAberrantChaseAt or -1e9) > 0.6 then
							state.lastAberrantChaseAt = now
							state.actions.aberrantChases = state.actions.aberrantChases + 1
						end
						state.phase = "Engage"
						state.evacuating = false
						state.dodging = false
						state.supplying = false
						Ctx.state.raidState = "Engage"
						state.stage = "aberrant chase"
						return
					end
				end
			end
		end

		-- Boss work.
		local engaged = false
		if boss then
			local burstActive = settings.RaidBossProfiles == true and now < (state.burstUntil or -1e9)
			if snapshot.hardened == true and not burstActive then
				if settings.RaidWeakPointFirst ~= false then
					if hitWeakPoints(boss, settings, now) then
						engaged = true
					end
				end
			else
				if now - state.lastBossSlashAt >= 0.4 then
					state.lastBossSlashAt = now
					local slashed = false
					if Ctx.Combat and type(Ctx.Combat.slash) == "function" then
						local okSlash, result = pcall(Ctx.Combat.slash, boss, settings)
						slashed = okSlash and result == true
					end
					if slashed then
						state.actions.bossSlashes = state.actions.bossSlashes + 1
						if snapshot.hardened == true and burstActive then
							state.actions.burstSlashes = state.actions.burstSlashes + 1
						end
					end
					engaged = true
				end
			end
		end

		-- Minion wave clearing, runs next to the boss work.
		local threshold = math.max(1, tonumber(settings.RaidMinionThreshold) or 3)
		if settings.RaidMinionClear ~= false and snapshot.minionCount >= threshold then
			local preferred = RaidSolver.pickTarget(snapshot.minions, settings)
			local minion = preferred
			if minion and now - state.lastMinionSlashAt >= 0.5 then
				state.lastMinionSlashAt = now
				local slashed = false
				if Ctx.Combat and type(Ctx.Combat.slash) == "function" then
					local okSlash, result = pcall(Ctx.Combat.slash, minion, settings)
					slashed = okSlash and result == true
				end
				if slashed then
					state.actions.minionSlashes = state.actions.minionSlashes + 1
				end
				engaged = true
			end
		end

		if engaged or boss then
			state.phase = "Engage"
		else
			state.phase = "Idle"
		end
		state.stage = engaged and "engaged" or "idle"
		Ctx.state.raidState = state.phase
	end

	return RaidSolver
end
