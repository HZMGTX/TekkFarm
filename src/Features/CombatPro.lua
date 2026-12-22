--[[
	AOTR Suite :: Features / CombatPro
	Extended combat engine that sits on top of Farm and Combat.

	Modes (settings.CombatEngine):
		Classic          - passive protections only, the classic modules move
		Nape Orbit       - circles the nape with a tilted, elevated ring
		Behind-Neck Lock - holds the point directly behind the nape
		Bezier Strike    - curved dash to the nape and back, cycling
		Hit and Run      - short strike on the nape, then retreats out
		Aerial Dive      - climbs high above the titan, then dives in

	Extras:
		smart multi-factor target scoring (TargetPriority = "Smart")
		velocity compensated nape prediction
		auto crit timing, auto dodge, anti ragdoll, fall protection and
		automatic blade swap requests
		combo rhythm chain (CombatCombo), predictive lunge dodge and parry
		(LungeDodge / AutoParry), target hysteresis (TargetHysteresis) and
		low health retreat (LowHpRetreat)

	The module never fires the normal slash itself, the classic Combat
	module keeps owning the swing loop. Everything risky is guarded and
	the module is a no-op when the engine is Classic.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local CombatPro = {}

	local VALID_MODE = {
		["Classic"] = true,
		["Nape Orbit"] = true,
		["Behind-Neck Lock"] = true,
		["Bezier Strike"] = true,
		["Hit and Run"] = true,
		["Aerial Dive"] = true,
	}

	CombatPro.modes = {
		"Classic",
		"Nape Orbit",
		"Behind-Neck Lock",
		"Bezier Strike",
		"Hit and Run",
		"Aerial Dive",
	}

	local state = {
		mode = "Classic",
		active = false,
		dodging = false,
		target = nil,
		targetName = nil,
		lastCrit = 0,
		crits = 0,
		dodges = 0,
		bladeSwaps = 0,
		phase = 0,
		orbitAngle = 0,
		orbitDir = (math.random(1, 2) == 1) and 1 or -1,
		strafeSign = (math.random(1, 2) == 1) and 1 or -1,
		lastAction = "idle",
		combos = 0,
		comboStep = 0,
		comboTarget = nil,
		lastComboAt = nil,
		parries = 0,
		threat = nil,
		retreating = false,
		retreats = 0,
		gasRefills = 0,
		staminaRefills = 0,
		dashes = 0,
		counters = 0,
		counterUntil = nil,
		counterTarget = nil,
		orbitFlips = 0,
		lastOrbitFlipAt = nil,
	}

	CombatPro.state = state

	local critLimiter = Core.rateLimiter(0.3)
	local bladeSwapLimiter = Core.rateLimiter(5)
	local ragdollLimiter = Core.rateLimiter(0.5)
	local smartPickLimiter = Core.rateLimiter(0.25)
	local dodgeScanLimiter = Core.rateLimiter(0.08)
	local parryLimiter = Core.rateLimiter(0.4)
	local gasLimiter = Core.rateLimiter(1)
	local staminaLimiter = Core.rateLimiter(0.25)
	local dashLimiter = Core.rateLimiter(0.6)

	local smartPick = nil
	local cachedDangerPos = nil
	local napeHistory = setmetatable({}, { __mode = "k" })

	------------------------------------------------------------------
	-- State helpers
	------------------------------------------------------------------

	local function normalizeMode(value)
		if type(value) == "string" and VALID_MODE[value] then
			return value
		end
		return "Classic"
	end

	-- Settings are read fresh every tick. A broken or empty config must
	-- never stop the engine with a nil index.
	local function getSettings()
		local ok, current = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(current) == "table" then
			return current
		end
		return {}
	end

	-- Clears every transient field so a pause, respawn or mode change never
	-- leaves an old target, combo or retreat flag behind.
	local function enterIdle(action)
		state.active = false
		state.dodging = false
		state.target = nil
		state.targetName = nil
		state.threat = nil
		state.retreating = false
		state.comboTarget = nil
		state.comboStep = 0
		state.counterUntil = nil
		state.counterTarget = nil
		smartPick = nil
		cachedDangerPos = nil
		state.lastAction = action or "idle"
	end

	-- True when the stealth module or the shared state asked to pause.
	local function isPaused()
		local shared = Ctx.state
		if type(shared) == "table" then
			if shared.panic == true or shared.pausedByStealth == true then
				return true
			end
		end
		local stealth = Ctx.Stealth
		if stealth and type(stealth.shouldPause) == "function" then
			local ok, paused = pcall(stealth.shouldPause)
			if ok and paused == true then
				return true
			end
		end
		return false
	end

	------------------------------------------------------------------
	-- Target selection
	------------------------------------------------------------------

	-- True when the entry is alive and allowed to be attacked.
	CombatPro.isUsable = function(entry)
		if type(entry) ~= "table" then
			return false
		end
		if not entry.model or not entry.model.Parent then
			return false
		end
		if not entry.nape or not entry.nape.Parent then
			return false
		end
		if entry.isImmune == true then
			return false
		end
		if entry.isArmored == true and entry.isProtectingBoats == true then
			return false
		end
		if Ctx.Targets then
			local okImmune, immune = pcall(Ctx.Targets.isImmune, entry.model)
			if okImmune and immune == true then
				return false
			end
			local okBoats, boats = pcall(Ctx.Targets.isProtectingBoats, entry.model)
			if okBoats and boats == true and entry.isArmored == true then
				return false
			end
			local okAlive, alive = pcall(Ctx.Targets.isAlive, entry)
			if okAlive and alive == false then
				return false
			end
		end
		return true
	end

	-- Multi-factor score, higher is better:
	-- bosses > abnormals > crawler/runner titans > lowest hp > nearest.
	CombatPro.score = function(entry, settings)
		if type(entry) ~= "table" then
			return -math.huge
		end
		if type(settings) ~= "table" then
			settings = getSettings()
		end

		local tier = 1
		if entry.isBoss == true then
			tier = 4
		elseif entry.isAbnormal == true then
			tier = 3
		elseif entry.isCrawler == true or entry.isRunner == true then
			tier = 2
		end

		local hp = tonumber(entry.hp) or 100
		if hp < 0 then
			hp = 0
		end
		local maxHp = 100
		local humanoid = entry.humanoid
		if humanoid then
			local ok, value = pcall(function()
				return humanoid.MaxHealth
			end)
			if ok and type(value) == "number" and value > 0 then
				maxHp = value
			end
		end
		local hpPercent = Util.clamp((hp / maxHp) * 100, 0, 100)

		local dist = tonumber(entry.dist) or 9999
		if dist < 0 then
			dist = 0
		end

		local score = tier * 1000000
		score = score - hpPercent * 500
		score = score - math.min(dist, 10000) * 0.005
		return score
	end

	-- Picks the next target for the given priority. All classic priorities
	-- are delegated to Targets.pick, "Smart" uses the multi-factor score.
	-- `currentEntry` and TargetHysteresis add stickiness: the current target
	-- is kept until a challenger beats it by the configured margin.
	-- TargetMaxDistance: 0 turns the limit off. Entries without a known
	-- distance are kept so a missing field never hides a titan. The value
	-- clamps like Targets.pick: 50 to 2000 studs.
	local function withinTargetRange(entry, settings)
		local maxDistance = tonumber(settings and settings.TargetMaxDistance) or 0
		if maxDistance ~= maxDistance or maxDistance <= 0 then
			return true
		end
		maxDistance = Util.clamp(maxDistance, 50, 2000)
		local distance = tonumber(entry and entry.dist)
		return distance == nil or distance <= maxDistance
	end

	CombatPro.selectTarget = function(list, settings, currentEntry)
		if type(list) ~= "table" or #list == 0 then
			return nil
		end
		if type(settings) ~= "table" then
			settings = getSettings()
		end

		local usable = {}
		for _, entry in ipairs(list) do
			if CombatPro.isUsable(entry) and withinTargetRange(entry, settings) then
				table.insert(usable, entry)
			end
		end
		if #usable == 0 then
			return nil
		end

		local best = nil
		local priority = settings.TargetPriority or "Closest"
		if priority == "Smart" then
			local bestScore = -math.huge
			for _, entry in ipairs(usable) do
				local score = CombatPro.score(entry, settings)
				if score > bestScore then
					best = entry
					bestScore = score
				end
			end
		else
			local ok, picked = false, nil
			if Ctx.Targets and type(Ctx.Targets.pick) == "function" then
				ok, picked = pcall(Ctx.Targets.pick, usable, priority)
			end
			if ok and picked and CombatPro.isUsable(picked) then
				best = picked
			else
				-- Unknown priority or a failing sort: fall back to score.
				local bestScore = -math.huge
				for _, entry in ipairs(usable) do
					local score = CombatPro.score(entry, settings)
					if score > bestScore then
						best = entry
						bestScore = score
					end
				end
			end
		end

		local hysteresis = Util.clamp(tonumber(settings.TargetHysteresis) or 0, 0, 200)
		if hysteresis > 0 and best ~= nil and type(currentEntry) == "table" and currentEntry ~= best then
			local inList = false
			for _, candidate in ipairs(usable) do
				if candidate == currentEntry then
					inList = true
					break
				end
			end
			if inList and CombatPro.isUsable(currentEntry) then
				-- The bonus is expressed in studs of the distance score, so
				-- a higher tier or a much lower HP target always wins.
				local margin = hysteresis * 0.005
				local currentScore = CombatPro.score(currentEntry, settings)
				local bestScore = CombatPro.score(best, settings)
				if bestScore - currentScore <= margin then
					return currentEntry
				end
			end
		end

		-- Finish target: never walk away from a target that is almost dead.
		local finishAt = Util.clamp(tonumber(settings.FinishTargetHp) or 0, 0, 60)
		if finishAt > 0 and type(currentEntry) == "table" and currentEntry ~= best and CombatPro.isUsable(currentEntry) then
			local inList = false
			for _, candidate in ipairs(usable) do
				if candidate == currentEntry then
					inList = true
					break
				end
			end
			if inList then
				local hp = tonumber(currentEntry.hp)
				local maxHp = 100
				if currentEntry.humanoid then
					pcall(function()
						local value = tonumber(currentEntry.humanoid.MaxHealth)
						if value and value > 0 then
							maxHp = value
						end
					end)
				end
				if hp then
					local hpPercent = Util.clamp((hp / maxHp) * 100, 0, 100)
					if hpPercent <= finishAt then
						return currentEntry
					end
				end
			end
		end
		return best
	end

	------------------------------------------------------------------
	-- Position helpers
	------------------------------------------------------------------

	-- True only for a vector value with finite numbers. Strings, numbers or
	-- tables without coordinates are rejected before any math is done. The
	-- kind check lives in Core.vec.isVector so live Roblox Vector3 values
	-- (type() returns "vector") and mock tables are both accepted.
	local function isVector(value)
		return Core.vec.isVector(value)
	end

	-- Reads AssemblyLinearVelocity / Velocity of a part without throwing on
	-- destroyed or mock instances. Returns nil when no speed is available.
	local function readVelocity(part)
		if not part then
			return nil
		end
		local ok, velocity = pcall(function()
			return part.AssemblyLinearVelocity or part.Velocity
		end)
		if ok and isVector(velocity) then
			return velocity
		end
		return nil
	end

	-- Nape position with latency compensation from the nape velocity. With
	-- PredictionAccel the change of velocity since the previous tick is used
	-- as a bounded acceleration term (0.5 * a * t^2).
	local function predictedNapePosition(nape, settings)
		local okPos, position = pcall(function()
			return nape.Position
		end)
		if not okPos or not isVector(position) then
			return nil
		end
		local now = Util.now()
		local velocity = readVelocity(nape)
		if settings.PredictionEnabled == false then
			if velocity ~= nil then
				napeHistory[nape] = { velocity = velocity, at = now }
			else
				napeHistory[nape] = nil
			end
			return position
		end
		if velocity == nil then
			napeHistory[nape] = nil
			return position
		end
		local lead = Util.clamp(tonumber(settings.PredictionLead) or 0.15, 0, 1)
		local offset = Core.vec.scale(velocity, lead)
		if settings.PredictionAccel == true then
			local previous = napeHistory[nape]
			local maxLead = Util.clamp(tonumber(settings.PredictionMaxLead) or 0.3, 0, 0.5)
			if previous and previous.velocity ~= nil and previous.at ~= nil and now > previous.at and (now - previous.at) <= 0.5 then
				local elapsed = math.max(now - previous.at, 0.008)
				local accel = Core.vec.scale(Core.vec.sub(velocity, previous.velocity), 1 / elapsed)
				accel = Core.vec.clampMagnitude(accel, 800)
				local horizon = math.min(lead, maxLead)
				offset = Core.vec.add(offset, Core.vec.scale(accel, 0.5 * horizon * horizon))
			end
		end
		napeHistory[nape] = { velocity = velocity, at = now }
		offset = Core.vec.clampMagnitude(offset, 60)
		local predicted = Core.vec.add(position, offset)
		if not Core.vec.isFinite(predicted) then
			return position
		end
		return predicted
	end

	-- Public preview used by the diagnostics tab and checks: returns the
	-- predicted nape position without waiting for a full update tick.
	CombatPro.predictNape = function(nape, settings)
		if type(settings) ~= "table" then
			settings = getSettings()
		end
		if not nape then
			return nil
		end
		return predictedNapePosition(nape, settings)
	end

	-- Point directly behind the nape. Uses the nape CFrame when available
	-- and the nape-to-body axis otherwise.
	local function behindNapePosition(entry, distance, elevation)
		local nape = entry and entry.nape
		local okNape, napePosition = pcall(function()
			return nape and nape.Position or nil
		end)
		if not okNape or not isVector(napePosition) then
			return nil
		end
		distance = tonumber(distance) or 3
		elevation = tonumber(elevation) or 0

		local computed = nil
		pcall(function()
			local cf = nape.CFrame
			if cf then
				local offset = cf * CFrame.new(0, elevation, -distance)
				if offset and offset.Position then
					computed = offset.Position
				end
			end
		end)
		if computed and Core.vec.isFinite(computed) then
			return computed
		end

		local base = napePosition
		local model = entry.model
		if model then
			local ok, reference = pcall(function()
				return model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
			end)
			if ok and reference and reference.Position then
				local away = Core.vec.unit(Core.vec.sub(napePosition, reference.Position))
				if Core.vec.magnitude(away) > 0.001 then
					base = Core.vec.add(base, Core.vec.scale(away, distance))
				end
			end
		end
		return Core.vec.add(base, Core.vec.new(0, elevation, 0))
	end

	-- Nearest threatening titan part within `range`, or nil.
	local function findDanger(list, rootPos, range, primaryEntry)
		local nearestPos, nearestDist = nil, math.huge

		local function consider(part)
			if not part then
				return
			end
			local okPos, position = pcall(function()
				return part.Position
			end)
			if not okPos or not isVector(position) then
				return
			end
			local distance = Core.vec.magnitude(Core.vec.sub(rootPos, position))
			if distance == distance and distance < nearestDist then
				nearestDist = distance
				nearestPos = position
			end
		end

		-- With AutoDodgeIgnoreTarget on, the titan the engine is attacking is
		-- not a danger source, so a dodge never pulls the player away from
		-- its own target.
		local ignoreTarget = false
		if primaryEntry ~= nil then
			local okSettings, current = pcall(getSettings)
			ignoreTarget = okSettings and type(current) == "table" and current.AutoDodgeIgnoreTarget == true
		end

		for _, entry in ipairs(list) do
			if entry and entry.model and entry.model.Parent and not (ignoreTarget and entry == primaryEntry) then
				local okAlive, alive = pcall(Ctx.Targets.isAlive, entry)
				if not okAlive or alive ~= false then
					consider(entry.nape)
					local okRoot, modelRoot = pcall(function()
						return entry.model:FindFirstChild("HumanoidRootPart")
					end)
					if okRoot then
						consider(modelRoot)
					end
					if entry ~= primaryEntry then
						local okChildren, children = pcall(function()
							return entry.model:GetChildren()
						end)
						if okChildren and children then
							local scanned = 0
							for _, child in ipairs(children) do
								local okPart, isPart = pcall(function()
									return child:IsA("BasePart")
								end)
								if okPart and isPart then
									consider(child)
									scanned = scanned + 1
									if scanned >= 12 then
										break
									end
								end
							end
						end
					end
				end
			end
		end

		if nearestPos and nearestDist <= range then
			return nearestPos
		end
		return nil
	end

	------------------------------------------------------------------
	-- Movement and protection helpers
	------------------------------------------------------------------

	local function setVelocity(root, velocity, speedCap)
		if not root or not Core.vec.isFinite(velocity) then
			return false
		end
		velocity = Core.vec.clampMagnitude(velocity, speedCap)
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

	local function limitFall(velocity)
		local y = velocity and velocity.Y or 0
		if y < -60 then
			return Core.vec.new(velocity.X or 0, -60, velocity.Z or 0)
		end
		return velocity
	end

	-- Clamps a falling character when the engine does not drive movement.
	local function protectFall(root)
		if not root then
			return
		end
		local ok, velocity = pcall(function()
			return root.AssemblyLinearVelocity or root.Velocity
		end)
		if not ok or velocity == nil then
			return
		end
		local y = velocity.Y
		if type(y) ~= "number" or y >= -60 then
			return
		end
		local clamped = Core.vec.new(velocity.X or 0, -60, velocity.Z or 0)
		local okSet = pcall(function()
			root.AssemblyLinearVelocity = clamped
		end)
		if not okSet then
			pcall(function()
				root.Velocity = clamped
			end)
		end
	end

	local function protectRagdoll(humanoid)
		if not humanoid or not ragdollLimiter() then
			return
		end
		pcall(function()
			if humanoid.PlatformStand == true then
				humanoid.PlatformStand = false
			end
		end)
		pcall(function()
			local stateType = Enum.HumanoidStateType
			if stateType and humanoid.GetState and humanoid.ChangeState then
				local current = humanoid:GetState()
				if current == stateType.Ragdoll
					or current == stateType.FallingDown
					or current == stateType.PlatformStanding then
					local target = stateType.GettingUp or stateType.Running
					if target then
						humanoid:ChangeState(target)
					end
				end
			end
		end)
	end

	------------------------------------------------------------------
	-- Gas guard and stamina helpers
	------------------------------------------------------------------

	local function numberAttribute(instance, names)
		if not instance then
			return nil, nil
		end
		for _, name in ipairs(names) do
			local ok, value = pcall(function()
				return instance:GetAttribute(name)
			end)
			if ok and type(value) == "number" and value == value then
				return value, name
			end
		end
		return nil, nil
	end

	-- Reads the gas level as a percentage. Character attributes win, the
	-- HUD gas gauge is the fallback. Returns nil when nothing is readable.
	local function gasPercent(character)
		if not character then
			return nil
		end
		local percent = numberAttribute(character, { "GasPercent", "GasPercentage" })
		if percent ~= nil then
			if percent <= 1 then
				percent = percent * 100
			end
			return Util.clamp(percent, 0, 100)
		end
		for _, name in ipairs({ "Gas", "GasAmount", "TitaniumGas", "GasLeft" }) do
			local ok, value = pcall(function()
				return character:GetAttribute(name)
			end)
			if ok and type(value) == "number" and value == value then
				local maximum = nil
				pcall(function()
					maximum = character:GetAttribute(name .. "Max")
				end)
				if type(maximum) ~= "number" or maximum <= 0 then
					pcall(function()
						maximum = character:GetAttribute("MaxGas")
					end)
				end
				if type(maximum) == "number" and maximum > 0 then
					return Util.clamp((value / maximum) * 100, 0, 100)
				end
				return Util.clamp(value, 0, 100)
			end
		end
		local gui = Ctx.GameUI
		if gui and type(gui.gas) == "function" then
			local ok, current, maximum = pcall(gui.gas)
			if ok and type(current) == "number" and current == current then
				if type(maximum) == "number" and maximum > 0 then
					return Util.clamp((current / maximum) * 100, 0, 100)
				end
				return Util.clamp(current, 0, 100)
			end
		end
		return nil
	end

	-- Refills the gas through the shared refill action when the gauge is at
	-- or below GasRefillPercent. Returns true when a refill was requested.
	local function manageGas(character, settings)
		if settings.GasGuard ~= true then
			return false
		end
		local percent = gasPercent(character)
		if percent == nil then
			return false
		end
		local threshold = Util.clamp(tonumber(settings.GasRefillPercent) or 20, 5, 60)
		if percent > threshold then
			return false
		end
		if not gasLimiter() then
			return false
		end
		local sent = false
		if Ctx.Remotes and type(Ctx.Remotes.refill) == "function" then
			sent = pcall(Ctx.Remotes.refill)
		else
			local ok, result = pcall(Core.refill)
			sent = ok and result ~= false
		end
		if not sent then
			return false
		end
		state.gasRefills = state.gasRefills + 1
		return true
	end

	-- Tops up stamina attributes and clears dash cooldown attributes when
	-- InfiniteStamina is on. Only numeric attributes are touched and every
	-- read and write is protected.
	local function staminaHelper(humanoid, root, character, settings)
		if settings.InfiniteStamina ~= true then
			return false
		end
		if not staminaLimiter() then
			return false
		end
		local holders = {}
		if humanoid then
			table.insert(holders, humanoid)
		end
		if character then
			table.insert(holders, character)
		end
		if root then
			table.insert(holders, root)
		end
		local touched = false
		for _, holder in ipairs(holders) do
			if type(holder.SetAttribute) == "function" then
				local value, name = numberAttribute(holder, { "Stamina", "CurrentStamina" })
				if value ~= nil and name ~= nil then
					local maximum = nil
					pcall(function()
						maximum = holder:GetAttribute(name == "Stamina" and "MaxStamina" or "StaminaMax")
					end)
					if type(maximum) ~= "number" or maximum <= value then
						maximum = math.max(value, 100)
					end
					local okSet = pcall(function()
						holder:SetAttribute(name, maximum)
					end)
					if okSet then
						touched = true
					end
				end
				local cooldown, cooldownName = numberAttribute(holder, { "DashCooldown", "DashCooldownUntil" })
				if cooldown ~= nil and cooldown ~= 0 and cooldownName ~= nil then
					local okSet = pcall(function()
						holder:SetAttribute(cooldownName, 0)
					end)
					if okSet then
						touched = true
					end
				end
			end
		end
		if touched then
			state.staminaRefills = state.staminaRefills + 1
		end
		return touched
	end

	local function requestBladeSwap()
		if not bladeSwapLimiter() then
			return
		end
		local ok, broken, sets = pcall(Core.bladeState)
		if ok and broken == true and type(sets) == "number" and sets > 0 then
			if Core.reloadBlades() then
				state.bladeSwaps = state.bladeSwaps + 1
			end
		end
	end

	-- Auto crit: registers an extra hitbox when the character is close
	-- enough that the hit lands inside the crit timing window.
	local function tryAutoCrit(rootPos, nape, settings, orbitVelocity)
		if settings.AutoCrit ~= true or not critLimiter() then
			return false
		end
		if not nape or not nape.Parent then
			return false
		end
		local predicted = predictedNapePosition(nape, settings)
		if not predicted then
			return false
		end
		local distance = Core.vec.magnitude(Core.vec.sub(rootPos, predicted))
		local window = Util.clamp(tonumber(settings.CritWindow) or 0.35, 0.1, 2)
		local reach = math.max(10, orbitVelocity * window)
		if distance > reach then
			return false
		end
		local critDamage = Util.clamp(tonumber(settings.CritDamage) or 500, 100, 5000)
		local ok, sent = pcall(Core.hitbox, nape, critDamage, 100)
		if ok and sent ~= false then
			state.lastCrit = Util.now()
			state.crits = state.crits + 1
			return true
		end
		return false
	end

	------------------------------------------------------------------
	-- Predictive lunge dodge, parry and combo rhythm
	------------------------------------------------------------------

	-- Closest approach between a moving titan part and the player within
	-- `horizon` seconds. Returns time, distance, predicted position, or nil
	-- when the part is not closing in or misses the window.
	CombatPro.predictIntercept = function(titanPos, titanVel, rootPos, rootVel, horizon)
		if not Core.vec.isFinite(titanPos) or not Core.vec.isFinite(rootPos) then
			return nil
		end
		if not Core.vec.isFinite(titanVel) then
			titanVel = Core.vec.zero()
		end
		if not Core.vec.isFinite(rootVel) then
			rootVel = Core.vec.zero()
		end
		horizon = Util.clamp(tonumber(horizon) or 0.6, 0.05, 3)
		local relPos = Core.vec.sub(rootPos, titanPos)
		local relVel = Core.vec.sub(titanVel, rootVel)
		local speedSq = Core.vec.dot(relVel, relVel)
		if speedSq < 0.0001 then
			return nil
		end
		local closing = Core.vec.dot(relPos, relVel)
		if closing <= 0 then
			return nil
		end
		local t = closing / speedSq
		if t < 0 then
			t = 0
		end
		if t > horizon then
			return nil
		end
		local predicted = Core.vec.add(titanPos, Core.vec.scale(titanVel, t))
		local playerAt = Core.vec.add(rootPos, Core.vec.scale(rootVel, t))
		local distance = Core.vec.distance(predicted, playerAt)
		return t, distance, predicted
	end

	-- Looks at the current nape and the other titans for a part that will
	-- reach the player inside ThreatHorizon. Builds a strafe vector away
	-- from the predicted impact. When AutoParry is on and the impact is
	-- inside ParryWindow, also registers a crit hitbox (a timed parry).
	local function computeLungeDodge(list, root, rootPos, nape, settings, params, entry)
		if settings.LungeDodge ~= true and settings.AutoParry ~= true then
			return nil
		end
		local horizon = Util.clamp(tonumber(settings.ThreatHorizon) or 0.6, 0.1, 2)
		local dodgeRange = Util.clamp(tonumber(settings.DodgeRange) or 28, 5, 120)
		local window = Util.clamp(tonumber(settings.ParryWindow) or 0.25, 0.05, 0.6)
		local rootVel = readVelocity(root)
		local bestTime, bestPos = nil, nil

		local function consider(part)
			if not part then
				return
			end
			local okPos, pos = pcall(function()
				return part.Position
			end)
			if not okPos or not isVector(pos) then
				return
			end
			local velocity = readVelocity(part)
			if velocity == nil then
				return
			end
			local t, distance, predicted = CombatPro.predictIntercept(pos, velocity, rootPos, rootVel, horizon)
			if t == nil or distance == nil or distance > dodgeRange then
				return
			end
			if bestTime == nil or t < bestTime then
				bestTime = t
				bestPos = predicted
			end
		end

		consider(nape)
		for _, other in ipairs(list) do
			if other and other ~= entry and other.model and other.model.Parent then
				consider(other.nape)
				local okRoot, modelRoot = pcall(function()
					return other.model:FindFirstChild("HumanoidRootPart")
				end)
				if okRoot then
					consider(modelRoot)
				end
			end
		end
		if bestTime == nil or bestPos == nil then
			return nil
		end

		local okNapePos, napePos = pcall(function()
			return nape.Position
		end)
		local away = Core.vec.flat(Core.vec.sub(rootPos, bestPos))
		if Core.vec.magnitude(away) < 0.01 and okNapePos then
			away = Core.vec.flat(Core.vec.sub(rootPos, napePos))
		end
		away = Core.vec.unit(away)
		local tangent = Core.vec.unit(Core.vec.tangent(away))

		local parried = false
		if settings.AutoParry == true and bestTime <= window and parryLimiter() then
			local okHit, sent = pcall(Core.hitbox, nape, 500, 100)
			if okHit and sent ~= false then
				parried = true
				state.parries = state.parries + 1
				if settings.CounterAttack == true then
					local counterWindow = Util.clamp(tonumber(settings.CounterWindow) or 0.45, 0.1, 1.5)
					state.counterUntil = Util.now() + counterWindow
					state.counterTarget = (entry and (entry.model or entry)) or nape
				end
			end
		end

		local strength = params.strafeSpeed * (parried and 1.4 or 1.0)
		local vector = Core.vec.add(
			Core.vec.scale(away, strength),
			Core.vec.scale(tangent, strength * 0.8 * state.strafeSign)
		)
		return {
			vector = vector,
			time = bestTime,
			parry = parried,
		}
	end

	-- One combo step. Returns true when at least one action was accepted
	-- by the remotes, so a missing remote never burns combo steps.
	local function sendComboStep(step, nape, center, entry)
		local sent = false
		local pattern = ((step - 1) % 3) + 1
		if pattern == 1 then
			local okSlash, accepted = pcall(Core.slash, true)
			if okSlash and accepted ~= false then
				sent = true
			end
			pcall(Core.slashRelease)
		elseif pattern == 2 then
			local settingsNow = getSettings()
			if type(settingsNow) == "table" and settingsNow.SpearBossOnly == true and not (type(entry) == "table" and entry.isBoss == true) then
				-- Spears stay reserved for bosses; use a slash step instead.
				local okSlash, accepted = pcall(Core.slash, true)
				if okSlash and accepted ~= false then
					sent = true
				end
				pcall(Core.slashRelease)
			else
				local okSpear, accepted = pcall(Core.spear, center)
				if okSpear and accepted ~= false then
					sent = true
				end
			end
		else
			local okSlash, accepted = pcall(Core.slash, true)
			if okSlash and accepted ~= false then
				sent = true
			end
			local okHit, hit = pcall(Core.hitbox, nape, 500, 100)
			if okHit and hit ~= false then
				sent = true
			end
			pcall(Core.slashRelease)
		end
		return sent
	end

	-- Combo rhythm: a repeating chain of slash, spear and power slash steps
	-- of ComboLength actions, paced by ComboInterval seconds.
	local function runCombo(nape, center, settings, entry)
		if settings.CombatCombo ~= true then
			state.comboStep = 0
			state.comboTarget = nil
			return
		end
		local length = Util.clamp(math.floor(tonumber(settings.ComboLength) or 4), 1, 8)
		local interval = Util.clamp(tonumber(settings.ComboInterval) or 0.35, 0.15, 2)
		local targetRef = (entry and (entry.model or entry)) or nil
		if state.comboTarget ~= targetRef then
			state.comboTarget = targetRef
			state.comboStep = 0
			state.lastComboAt = nil
		end
		local now = Util.now()
		if state.lastComboAt ~= nil and now - state.lastComboAt < interval then
			return
		end
		local nextStep = (state.comboStep % length) + 1
		if sendComboStep(nextStep, nape, center, entry) then
			state.lastComboAt = now
			if nextStep >= length then
				state.combos = state.combos + 1
				state.comboStep = 0
			else
				state.comboStep = nextStep
			end
		end
	end

	-- Counter attack: a follow up critical hitbox that is armed by a
	-- successful parry and must land inside CounterWindow on the same target.
	local function runCounter(nape, entry, settings)
		if settings.CounterAttack ~= true then
			state.counterUntil = nil
			state.counterTarget = nil
			return false
		end
		if state.counterUntil == nil or state.counterTarget == nil then
			return false
		end
		local targetRef = (entry and (entry.model or entry)) or nil
		if targetRef == nil or state.counterTarget ~= targetRef then
			state.counterUntil = nil
			state.counterTarget = nil
			return false
		end
		if Util.now() > state.counterUntil then
			state.counterUntil = nil
			state.counterTarget = nil
			return false
		end
		if not nape or not nape.Parent then
			return false
		end
		local damage = Util.clamp(math.floor(tonumber(settings.CounterDamage) or 600), 100, 5000)
		local okHit, sent = pcall(Core.hitbox, nape, damage, 100)
		if okHit and sent ~= false then
			state.counters = state.counters + 1
			state.counterUntil = nil
			state.counterTarget = nil
			state.lastAction = state.lastAction .. " +counter"
			return true
		end
		return false
	end

	------------------------------------------------------------------
	-- Mode movement patterns
	------------------------------------------------------------------

	-- Returns the desired position and updates the phase timers.
	local function desiredPosition(mode, entry, settings, center, orbitAngle, dt, params)
		local nape = entry.nape
		local radius = params.radius
		local elevation = params.elevation
		local pitch = params.pitch
		local orbitVelocity = params.orbitVelocity
		local angular = params.angular

		if mode == "Nape Orbit" then
			orbitAngle = orbitAngle + angular * state.orbitDir * dt
			local tilt = (pitch / 45) * radius
			local height = elevation + math.sin(orbitAngle) * tilt
			state.lastAction = "orbit"
			return Core.vec.orbit(center, orbitAngle, radius, height), orbitAngle
		end

		if mode == "Behind-Neck Lock" then
			local behind = math.max(3, radius * 0.6)
			local height = elevation * 0.35 + pitch * 0.05
			state.lastAction = "lock"
			return behindNapePosition(entry, behind, height) or center, orbitAngle
		end

		if mode == "Bezier Strike" then
			orbitAngle = orbitAngle + angular * 0.35 * state.orbitDir * dt
			local cycle = Util.clamp((radius * 2) / math.max(orbitVelocity, 1), 0.6, 4)
			local progress = (state.phase % cycle) / cycle
			local orbitPos = Core.vec.orbit(center, orbitAngle, radius, elevation + math.sin(orbitAngle) * (pitch / 45) * radius)
			local strikePos = behindNapePosition(entry, math.max(2.5, radius * 0.2), elevation * 0.25) or orbitPos
			local radial = Core.vec.unit(Core.vec.flat(Core.vec.sub(orbitPos, center)))
			local up = Core.vec.new(0, 1, 0)
			local control1 = Core.vec.add(
				Core.vec.add(orbitPos, Core.vec.scale(up, elevation + radius * 0.6)),
				Core.vec.scale(Core.vec.tangent(radial), radius * 0.5)
			)
			local control2 = Core.vec.add(strikePos, Core.vec.scale(up, math.max(3, elevation * 0.4)))
			local raw = (progress < 0.5) and (progress * 2) or ((1 - progress) * 2)
			local eased = raw * raw * (3 - 2 * raw)
			state.lastAction = (progress < 0.5) and "strike" or "return"
			return Core.vec.bezier(orbitPos, control1, control2, strikePos, eased), orbitAngle
		end

		if mode == "Hit and Run" then
			local cycle = Util.clamp((radius / math.max(orbitVelocity, 1)) * 3, 0.8, 3)
			local progress = (state.phase % cycle) / cycle
			if progress < 0.4 then
				state.lastAction = "strike"
				return behindNapePosition(entry, math.max(2, radius * 0.15), elevation * 0.2 + pitch * 0.04) or center, orbitAngle
			end
			orbitAngle = orbitAngle + angular * state.orbitDir * dt
			local outer = radius + 15
			state.lastAction = "retreat"
			return Core.vec.orbit(center, orbitAngle, outer, elevation + math.sin(orbitAngle) * (pitch / 45) * outer), orbitAngle
		end

		if mode == "Aerial Dive" then
			local cycle = Util.clamp(((elevation * 2) + radius) / math.max(orbitVelocity, 1) + 0.4, 0.8, 5)
			local progress = (state.phase % cycle) / cycle
			if progress < 0.6 then
				orbitAngle = orbitAngle + angular * 0.5 * state.orbitDir * dt
				local high = Core.vec.orbit(center, orbitAngle, math.max(4, radius * 0.3), elevation + radius * 0.5)
				state.lastAction = "climb"
				return high, orbitAngle
			end
			state.lastAction = "dive"
			return behindNapePosition(entry, math.max(2, radius * 0.12), elevation * 0.1) or center, orbitAngle
		end

		return center, orbitAngle
	end

	------------------------------------------------------------------
	-- Main update (Heartbeat)
	------------------------------------------------------------------

	CombatPro.update = function(dt)
		local settings = getSettings()
		dt = tonumber(dt) or 0.016
		if dt ~= dt or dt < 0 then
			dt = 0.016
		end
		if dt > 0.25 then
			dt = 0.25
		end

		local shared = type(Ctx.state) == "table" and Ctx.state or {}
		local mode = normalizeMode(settings.CombatEngine)
		state.mode = mode
		if shared.combatMode ~= mode then
			shared.combatMode = mode
		end

		-- Kaitun Loop runs the engine even when Auto Farm is off.
		if isPaused() or (settings.AutoFarm ~= true and settings.Kaitun ~= true) then
			enterIdle("idle")
			return
		end

		-- The raid solver owns movement and attacks are held while it kites
		-- an enraged boss, so the engine stands down instead of fighting it.
		if shared.raidEnraged == true then
			enterIdle("raid enrage")
			return
		end

		local okPlayer, character, root, humanoid = pcall(Core.player)
		if not okPlayer or not character or not root or not humanoid then
			enterIdle("idle")
			return
		end
		local okHealth, healthValue = pcall(function()
			return tonumber(humanoid.Health) or 0
		end)
		if not okHealth or healthValue <= 0 then
			enterIdle("dead")
			return
		end

		-- Passive helpers work in every engine mode.
		if settings.AntiRagdoll == true then
			protectRagdoll(humanoid)
		end
		if settings.AutoBladeSwap == true then
			requestBladeSwap()
		end
		local gasRefilled = manageGas(character, settings)
		staminaHelper(humanoid, root, character, settings)

		if mode == "Classic" then
			enterIdle("idle")
			if settings.FallProtection == true then
				protectFall(root)
			end
			return
		end

		----------------------------------------------------------------
		-- Target
		----------------------------------------------------------------

		local titans = nil
		local function ensureTitans()
			if titans == nil then
				if Ctx.Targets and type(Ctx.Targets.getTitans) == "function" then
					local ok, list = pcall(Ctx.Targets.getTitans)
					titans = (ok and type(list) == "table") and list or {}
				else
					titans = {}
				end
			end
			return titans
		end

		local entry = nil
		if settings.TargetPriority == "Smart" then
			local hysteresis = Util.clamp(tonumber(settings.TargetHysteresis) or 0, 0, 200)
			-- Finish target commit needs the current entry as well, so it works
			-- even when the hysteresis is off.
			local finishHp = Util.clamp(tonumber(settings.FinishTargetHp) or 0, 0, 60)
			local held = nil
			if hysteresis > 0 or finishHp > 0 then
				held = shared.target or state.target
			end
			if smartPickLimiter() or not smartPick or not CombatPro.isUsable(smartPick) or not withinTargetRange(smartPick, settings) then
				smartPick = CombatPro.selectTarget(ensureTitans(), settings, held)
			end
			entry = smartPick
		else
			local current = shared.target
			if CombatPro.isUsable(current) and withinTargetRange(current, settings) then
				entry = current
			else
				entry = CombatPro.selectTarget(ensureTitans(), settings)
			end
		end

		if not entry then
			enterIdle("no target")
			return
		end

		local nape = entry.nape
		local okNape, napePosition = pcall(function()
			return nape and nape.Position or nil
		end)
		if not nape or not nape.Parent or not okNape or not isVector(napePosition) then
			enterIdle("no nape")
			return
		end

		local okRootPos, rootPos = pcall(function()
			return root.Position
		end)
		if not okRootPos or not isVector(rootPos) then
			enterIdle("no position")
			return
		end

		state.target = entry
		state.targetName = entry.name or (entry.model and entry.model.Name) or "Titan"
		state.active = true

		----------------------------------------------------------------
		-- Low health retreat
		----------------------------------------------------------------

		local maxHealth = 100
		pcall(function()
			local value = tonumber(humanoid.MaxHealth)
			if value and value > 0 then
				maxHealth = value
			end
		end)
		local health = 0
		pcall(function()
			health = tonumber(humanoid.Health) or 0
		end)
		local healthPercent = Util.clamp((health / maxHealth) * 100, 0, 100)
		if settings.LowHpRetreat == true then
			local retreatAt = Util.clamp(tonumber(settings.RetreatHpPercent) or 30, 5, 90)
			local recoverAt = Util.clamp(tonumber(settings.RetreatRecoverPercent) or 55, retreatAt, 100)
			if not state.retreating and healthPercent <= retreatAt then
				state.retreating = true
				state.retreats = (state.retreats or 0) + 1
			elseif state.retreating and healthPercent >= recoverAt then
				state.retreating = false
			end
		else
			state.retreating = false
		end

		----------------------------------------------------------------
		-- Parameters
		----------------------------------------------------------------

		local params = {
			radius = Util.clamp(tonumber(settings.OrbitRadius) or 18, 5, 80),
			elevation = Util.clamp(tonumber(settings.OrbitElevation) or 12, 0, 120),
			pitch = Util.clamp(tonumber(settings.OrbitPitch) or 0, -45, 45),
			orbitVelocity = Util.clamp(tonumber(settings.OrbitVelocity) or 140, 40, 600),
			strafeSpeed = Util.clamp(tonumber(settings.StrafeSpeed) or 120, 20, 600),
		}
		params.angular = math.min(params.orbitVelocity / math.max(params.radius, 5), 4.5)
		local speedCap = Util.clamp(math.max(params.orbitVelocity * 2, params.strafeSpeed * 2, 160), 80, 1200)

		-- Orbit direction: fixed clockwise / counter-clockwise, or Auto with
		-- a timed flip so the ring does not stay predictable.
		local directionSetting = settings.OrbitDirection
		if directionSetting == "Clockwise" then
			state.orbitDir = 1
			state.lastOrbitFlipAt = nil
		elseif directionSetting == "Counter-Clockwise" then
			state.orbitDir = -1
			state.lastOrbitFlipAt = nil
		else
			local flipInterval = Util.clamp(tonumber(settings.OrbitFlipInterval) or 0, 0, 30)
			if flipInterval > 0 then
				local now = Util.now()
				if state.lastOrbitFlipAt == nil then
					state.lastOrbitFlipAt = now
				elseif now - state.lastOrbitFlipAt >= flipInterval then
					state.lastOrbitFlipAt = now
					state.orbitDir = -state.orbitDir
					state.orbitFlips = state.orbitFlips + 1
				end
			else
				state.lastOrbitFlipAt = nil
			end
		end

		state.phase = state.phase + dt
		local orbitAngle = state.orbitAngle or 0
		local center = predictedNapePosition(nape, settings) or napePosition

		local desired, newAngle = desiredPosition(mode, entry, settings, center, orbitAngle, dt, params)
		state.orbitAngle = newAngle
		if gasRefilled then
			state.lastAction = state.lastAction .. " +gas"
		end

		if not Core.vec.isFinite(desired) or not Core.vec.isFinite(rootPos) then
			state.lastAction = "invalid position"
			return
		end

		----------------------------------------------------------------
		-- Steering
		----------------------------------------------------------------

		local offset = Core.vec.sub(desired, rootPos)
		local steer = Core.vec.clampMagnitude(Core.vec.scale(offset, 8), speedCap)

		----------------------------------------------------------------
		-- Low health retreat overrides the pattern
		----------------------------------------------------------------

		if state.retreating == true then
			local away = Core.vec.flat(Core.vec.sub(rootPos, center))
			if Core.vec.magnitude(away) < 0.01 then
				away = Core.vec.flat(Core.vec.sub(rootPos, napePosition))
			end
			away = Core.vec.unit(away)
			steer = Core.vec.clampMagnitude(Core.vec.add(Core.vec.scale(away, speedCap), Core.vec.new(0, 14, 0)), speedCap)
			state.dodging = false
			state.threat = nil
			state.comboTarget = nil
			state.comboStep = 0
			state.lastAction = "retreat (low hp)"
			if settings.FallProtection == true then
				steer = limitFall(steer)
			end
			if not setVelocity(root, steer, speedCap) then
				state.lastAction = "retreat velocity failed"
			end
			return
		end

		----------------------------------------------------------------
		-- Auto dodge
		----------------------------------------------------------------

		local wasDodging = state.dodging == true
		local dodgeVector = nil
		if settings.AutoDodge == true then
			local range = Util.clamp(tonumber(settings.DodgeRange) or 28, 5, 120)
			if dodgeScanLimiter() then
				cachedDangerPos = findDanger(ensureTitans(), rootPos, range, entry)
			end
			local dangerPos = cachedDangerPos
			if dangerPos then
				local away = Core.vec.flat(Core.vec.sub(rootPos, dangerPos))
				if Core.vec.magnitude(away) < 0.01 then
					away = Core.vec.flat(Core.vec.sub(rootPos, napePosition))
				end
				away = Core.vec.unit(away)
				local tangent = Core.vec.unit(Core.vec.tangent(away))
				if Core.vec.magnitude(away) > 0.001 then
					state.dodging = true
					if not wasDodging then
						state.dodges = state.dodges + 1
					end
					dodgeVector = Core.vec.add(
						Core.vec.scale(away, params.strafeSpeed * 0.7),
						Core.vec.scale(tangent, params.strafeSpeed * state.strafeSign)
					)
				end
			else
				state.dodging = false
				if wasDodging then
					state.strafeSign = -state.strafeSign
				end
			end
		else
			state.dodging = false
			cachedDangerPos = nil
		end

		----------------------------------------------------------------
		-- Predictive lunge dodge and parry
		----------------------------------------------------------------

		local lunge = nil
		if settings.LungeDodge == true or settings.AutoParry == true then
			lunge = computeLungeDodge(ensureTitans(), root, rootPos, nape, settings, params, entry)
		end
		state.threat = lunge and lunge.time or nil
		if lunge then
			if state.dodging ~= true then
				state.dodges = state.dodges + 1
			end
			state.dodging = true
			dodgeVector = Core.vec.add(dodgeVector or Core.vec.zero(), lunge.vector)
			if lunge.parry then
				state.lastAction = state.lastAction .. " +parry"
			end
		end

		if dodgeVector then
			steer = Core.vec.clampMagnitude(Core.vec.add(steer, dodgeVector), speedCap + params.strafeSpeed)
		end

		-- Dash assist: an extra burst along the current steer direction while
		-- a dodge is active, paced by its own limiter.
		local dashBoost = 0
		if settings.DashAssist == true and (state.dodging == true or lunge ~= nil) and dashLimiter() then
			local boost = Util.clamp(tonumber(settings.DashBoost) or 200, 50, 600)
			local direction = Core.vec.unit(steer)
			if Core.vec.magnitude(direction) > 0.001 then
				steer = Core.vec.add(steer, Core.vec.scale(direction, boost))
				dashBoost = boost
				state.dashes = state.dashes + 1
				state.lastAction = state.lastAction .. " +dash"
			end
		end

		----------------------------------------------------------------
		-- Crit, counter, combo, fall protection, apply
		----------------------------------------------------------------

		local crit = tryAutoCrit(rootPos, nape, settings, params.orbitVelocity)
		if crit then
			state.lastAction = state.lastAction .. " +crit"
		end

		runCounter(nape, entry, settings)
		runCombo(nape, center, settings, entry)

		if settings.FallProtection == true then
			steer = limitFall(steer)
		end

		if not setVelocity(root, steer, speedCap + params.strafeSpeed + dashBoost) then
			state.lastAction = "velocity failed"
		end
	end

	-- True when the active engine moves the character itself. Farm reads
	-- this and only selects the target in that case.
	CombatPro.handlesMovement = function(settings)
		if type(settings) ~= "table" then
			local ok, current = pcall(function()
				return Ctx.Config.Get()
			end)
			settings = ok and current or nil
		end
		if type(settings) ~= "table" then
			return false
		end
		return normalizeMode(settings.CombatEngine) ~= "Classic"
	end

	CombatPro.currentMode = function()
		local settings = getSettings()
		if type(settings) == "table" and next(settings) ~= nil then
			return normalizeMode(settings.CombatEngine)
		end
		return state.mode
	end

	-- Compact snapshot for the HUD, the diagnostics tab and tests.
	CombatPro.status = function()
		return {
			mode = state.mode,
			active = state.active,
			comboStep = state.comboStep,
			combos = state.combos,
			parries = state.parries,
			threat = state.threat,
			retreating = state.retreating,
			retreats = state.retreats,
			dodging = state.dodging,
			target = state.targetName,
			gasRefills = state.gasRefills,
			staminaRefills = state.staminaRefills,
			dashes = state.dashes,
			counters = state.counters,
			orbitFlips = state.orbitFlips,
			orbitDir = state.orbitDir,
		}
	end

	return CombatPro
end
