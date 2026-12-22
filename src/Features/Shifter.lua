--[[
	AOTR Suite :: Features / Shifter
	Titan Shifter automation: transform / eject cycling, skill rotation
	with a custom priority queue, skill tree unlocking, stat distribution
	presets, mastery retries and awakening / resonance triggers.

	Every game interaction goes through the verified tool pattern
	(abilitySlot / Cooldown / localEvent, same as Combat.useSkills) or a
	visible GUI button found by keyword through Ctx.GameUI. Nothing is
	sent to the server that the game does not already expose, and any
	missing panel or button simply makes the step a no-op.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core
	local Shifter = {}

	------------------------------------------------------------------
	-- State
	------------------------------------------------------------------

	local state = {
		transformed = false,
		hpPercent = 100,
		skillsUsed = 0,
		lastSkill = nil,
		lastCastAt = 0,
		lastTransformAt = 0,
		lastEjectAt = 0,
		lastSkillTreeAt = 0,
		lastStatAt = 0,
		lastAwakenAt = 0,
		lastResonanceAt = 0,
		lastMasteryAt = 0,
		skillTreeClicks = 0,
		statClicks = 0,
		presetStats = nil,
		available = {
			transform = false,
			eject = false,
			skillTree = false,
			awaken = false,
			resonance = false,
		},
		-- Gauge prediction bookkeeping (nil until a gauge readout exists).
		gauge = nil,
		gaugeRate = 0,
		gaugeEta = nil,
		gaugeReady = false,
		lastGaugeAt = 0,
		-- Awakened skill burst bookkeeping.
		bursts = 0,
		lastBurstAt = 0,
		lastBurstSkills = {},
		ejectsByHp = 0,
		lastError = nil,
		-- Re-shift cycle bookkeeping.
		wasTransformed = false,
		reshiftAt = nil,
		cycles = 0,
		cycleAttempts = 0,
		cycleCapped = false,
		-- Opener sequence bookkeeping.
		openerCasts = 0,
		lastOpenerAt = 0,
		lastOpenerSkills = {},
		-- Boss phase reserve bookkeeping.
		bossHpPercent = nil,
		bossPhaseModel = nil,
		bossPhaseDone = false,
		bossSaveActive = false,
		phaseBursts = 0,
		lastPhaseBurstAt = 0,
		lastPhaseBurstSkills = {},
		-- Smart boss lock bookkeeping.
		lockedBossName = nil,
		lockedBossHp = nil,
		-- Awakening / resonance combo bookkeeping.
		combos = 0,
		lastComboAt = 0,
		lastAwakenClickAt = nil,
		comboArmed = false,
		-- Mastery retry cap bookkeeping.
		masteryCapped = false,
		-- Skill tree planner bookkeeping.
		treePlan = nil,
		lastTreePlan = {},
		-- Stat plan name currently in use.
		statPlan = nil,
	}

	Shifter.state = state

	-- Per skill cooldown bookkeeping, keyed by the queue entry name.
	Shifter.skills = {}

	local DEFAULT_SKILL_COOLDOWN = 2

	------------------------------------------------------------------
	-- Stat presets
	------------------------------------------------------------------

	local PRESETS = {
		["Full DMG"] = { "Damage", "Strength", "Attack" },
		["Balanced"] = { "Damage", "Health", "Speed" },
		["Crit/Speed"] = { "Crit", "Critical", "Speed", "Agility" },
		["Tank"] = { "Health", "Defense", "Damage Reduction", "Armor" },
		["Speed"] = { "Speed", "Agility", "Skill Cooldown", "Cooldown" },
	}
	Shifter.PRESETS = PRESETS

	------------------------------------------------------------------
	-- Keyword lists (verified generic labels, matched as substrings)
	------------------------------------------------------------------

	local TRANSFORM_KEYWORDS = {
		"Transform Into Titan",
		"Become Titan",
		"Titanize",
		"Transform",
		"Shift Into",
	}

	local EJECT_KEYWORDS = {
		"Detransform",
		"Exit Titan",
		"Leave Titan",
		"Untransform",
		"Eject",
	}

	local SKILL_TREE_OPEN = { "Skill Tree", "SkillTree", "Talents", "Skills" }
	local SKILL_TREE_PANEL = { "skill", "talent" }
	local SKILL_TREE_ACTIONS = { "Unlock", "Upgrade", "Learn", "Level Up", "Activate" }
	local STAT_PANEL = { "stat", "attribute", "character" }
	local STAT_ACTION = { "+", "upgrade", "add", "confirm", "increase", "apply" }
	local AWAKEN_KEYWORDS = { "Awakening", "Awaken", "Ascension", "Ascend" }
	local RESONANCE_KEYWORDS = { "Resonance", "Resonate", "Resonating" }
	local RETRY_KEYWORDS = { "Retry", "Try Again", "Restart" }

	local TRANSFORM_ATTRIBUTES = {
		"TitanForm",
		"ShifterActive",
		"IsTitan",
		"Transformed",
		"Shifting",
		"Titanized",
	}

	local TRANSFORM_CHILDREN = {
		"titanform",
		"shifteractive",
		"istitan",
		"transformed",
		"titanized",
	}

	-- Optional gauge readout the game may expose on the character. Values are
	-- percent (0..100) for attributes, and value / MaxValue for NumberValues.
	local GAUGE_ATTRIBUTES = { "TitanGauge", "ShifterGauge", "Gauge", "TitanMeter", "ShiftGauge" }
	local GAUGE_CHILDREN = { "titangauge", "shiftergauge", "gauge", "titanmeter", "shiftgauge" }

	local DEFAULT_GAUGE_AT = 100
	local DEFAULT_TRANSFORM_LEAD = 1
	local DEFAULT_EJECT_HP = 0

	------------------------------------------------------------------
	-- Small helpers
	------------------------------------------------------------------

	local function settings()
		return Ctx.Config.Get()
	end

	local function record(name, amount)
		amount = amount or 1
		local stats = Ctx.Stats
		if not stats then
			return
		end
		if type(stats.record) == "function" then
			pcall(stats.record, name, amount)
			return
		end
		if type(stats.session) == "table" then
			stats.session[name] = (stats.session[name] or 0) + amount
		end
	end

	local function paused()
		return Ctx.state.panic == true or Ctx.state.pausedByStealth == true
	end

	-- Accepts either a list table or a comma / newline separated string,
	-- trims every entry, drops empty entries and duplicates.
	local function listOf(value)
		local out = {}
		local seen = {}
		local function addText(text)
			for piece in string.gmatch(tostring(text), "[^,\r\n]+") do
				local name = piece:match("^%s*(.-)%s*$")
				if name ~= "" and not seen[name] then
					seen[name] = true
					table.insert(out, name)
				end
			end
		end
		if type(value) == "string" then
			addText(value)
		elseif type(value) == "table" then
			for _, entry in ipairs(value) do
				if type(entry) == "string" then
					addText(entry)
				end
			end
		end
		return out
	end

	local function labelOf(object)
		local text = ""
		pcall(function()
			if object:IsA("TextLabel") or object:IsA("TextButton") then
				text = object.Text or ""
			end
		end)
		return string.lower(tostring(text) .. " " .. tostring(object.Name))
	end

	local function findClickables(root, keywords)
		local ok, matches = pcall(function()
			return Ctx.GameUI.findClickables(root or Ctx.GameUI.interface(), keywords, true)
		end)
		if ok and type(matches) == "table" then
			return matches
		end
		return {}
	end

	local function firstClickable(keywords, root)
		for _, button in ipairs(findClickables(root, keywords)) do
			if button and button.Active ~= false and button.Selectable ~= false then
				return button
			end
		end
		return nil
	end

	local function clickKeywords(keywords, root)
		local button = firstClickable(keywords, root)
		if not button then
			return false
		end
		local ok, clicked = pcall(Util.click, button)
		return ok and clicked == true
	end

	local function hasVisible(keywords, root)
		return firstClickable(keywords, root) ~= nil
	end

	-- Visible panel frame whose name matches one of the keywords.
	local function findPanel(nameKeywords)
		local root = Ctx.GameUI.interface()
		if not root then
			return nil
		end
		local ok, found = pcall(function()
			return Util.findDeep(root, function(node)
				if node.Visible == false then
					return false
				end
				local isContainer = node:IsA("Frame") or node:IsA("ScrollingFrame") or node:IsA("CanvasGroup")
				if not isContainer then
					return false
				end
				local lower = string.lower(tostring(node.Name))
				for _, keyword in ipairs(nameKeywords) do
					if string.find(lower, keyword, 1, true) then
						return true
					end
				end
				return false
			end, 10)
		end)
		if ok then
			return found
		end
		return nil
	end

	local function healthPercent()
		local _, _, humanoid = Core.player()
		if not humanoid then
			return state.transformed and (state.hpPercent or 100) or 100
		end
		local maxHealth = humanoid.MaxHealth
		if type(maxHealth) ~= "number" or maxHealth <= 0 then
			return 100
		end
		local health = tonumber(humanoid.Health) or maxHealth
		return Util.clamp((health / maxHealth) * 100, 0, 100)
	end

	------------------------------------------------------------------
	-- Shifter gauge (optional readout) and rate prediction
	------------------------------------------------------------------

	-- Returns the gauge percent (0..100) when the game exposes one, or nil.
	local function readGaugePercent()
		local character = Core.player()
		if not character then
			return nil
		end
		local value = nil
		pcall(function()
			for _, name in ipairs(GAUGE_ATTRIBUTES) do
				local attribute = character:GetAttribute(name)
				if type(attribute) == "number" and attribute == attribute then
					value = attribute
					return
				end
			end
		end)
				if value == nil then
			pcall(function()
				for _, child in ipairs(character:GetChildren()) do
					if child:IsA("NumberValue") and type(child.Value) == "number" then
						local lower = string.lower(tostring(child.Name))
						for _, keyword in ipairs(GAUGE_CHILDREN) do
							if string.find(lower, keyword, 1, true) then
								local maximum = tonumber(child.MaxValue)
								if maximum and maximum > 0 then
									value = (child.Value / maximum) * 100
								else
									value = child.Value
								end
								return
							end
						end
					end
				end
			end)
		end
		if type(value) ~= "number" or value ~= value then
			return nil
		end
		return Util.clamp(value, 0, 100)
	end

	Shifter.readGauge = function()
		return readGaugePercent()
	end

	local function resetGauge()
		state.gauge = nil
		state.gaugeRate = 0
		state.gaugeEta = nil
		state.gaugeReady = false
		state.lastGaugeAt = 0
	end

	-- Samples the gauge and tracks its gain rate (percent per second).
	-- Returns the estimated seconds until the gauge reaches the threshold,
	-- 0 when it is already there, and nil when rate or gauge is unknown.
	local function updateGauge(now, threshold)
		local gauge = readGaugePercent()
		if gauge == nil then
			resetGauge()
			return nil
		end
		local previousAt = tonumber(state.lastGaugeAt) or 0
		local previousGauge = state.gauge
		local elapsed = now - previousAt
		if previousGauge ~= nil and previousAt > 0 and elapsed >= 0.05 then
			local delta = gauge - previousGauge
			if delta > 0 then
				state.gaugeRate = delta / elapsed
			elseif delta < 0 then
				state.gaugeRate = 0
			else
				state.gaugeRate = 0
			end
		end
		state.gauge = gauge
		state.lastGaugeAt = now
		local rate = tonumber(state.gaugeRate) or 0
		if gauge >= threshold then
			state.gaugeEta = 0
		elseif rate > 0.001 then
			state.gaugeEta = (threshold - gauge) / rate
		else
			state.gaugeEta = nil
		end
		state.gaugeReady = false
		return state.gaugeEta
	end

	------------------------------------------------------------------
	-- Shifter form detection
	------------------------------------------------------------------

	Shifter.isTransformed = function()
		local character = Core.player()
		if not character then
			return false
		end
		local ok, result = pcall(function()
			for _, name in ipairs(TRANSFORM_ATTRIBUTES) do
				local value = character:GetAttribute(name)
				if value == true then
					return true
				end
				if type(value) == "number" and value > 0
					and (name == "ShifterActive" or name == "TitanForm" or name == "Shifting") then
					return true
				end
			end
			for _, child in ipairs(character:GetChildren()) do
				if child:IsA("BoolValue") and child.Value == true then
					local lower = string.lower(tostring(child.Name))
					for _, keyword in ipairs(TRANSFORM_CHILDREN) do
						if string.find(lower, keyword, 1, true) then
							return true
						end
					end
				end
			end
			return false
		end)
		return ok and result == true
	end

	------------------------------------------------------------------
	-- Transform / eject
	------------------------------------------------------------------

	local transformLimiter = Core.rateLimiter(2)
	local ejectLimiter = Core.rateLimiter(2)

	local function tryTransform(current, reason, thresholdMet)
		if current.ShifterAuto ~= true or paused() then
			return false
		end
		if Shifter.isTransformed() then
			return false
		end
		state.hpPercent = healthPercent()
		if not thresholdMet then
			local threshold = tonumber(current.ShifterTransformAt) or 65
			if state.hpPercent > threshold then
				return false
			end
		end
		if not transformLimiter() then
			return false
		end
		local clicked = clickKeywords(TRANSFORM_KEYWORDS)
		if clicked then
			state.lastTransformAt = Util.now()
			if reason == "gauge" then
				Util.log("shifter: gauge transform requested", string.format("gauge=%.0f%%", tonumber(state.gauge) or 0))
			else
				Util.log("shifter: transform requested at", string.format("%.0f%%", state.hpPercent), "health")
			end
		end
		return clicked
	end

	Shifter.transform = function()
		return tryTransform(settings(), "health", false) == true
	end

	Shifter.eject = function()
		local current = settings()
		if current.ShifterAutoEject ~= true or paused() then
			return false
		end
		if not Shifter.isTransformed() then
			return false
		end
		state.hpPercent = healthPercent()
		local threshold = tonumber(current.ShifterEjectAt) or 25
		local hpThreshold = Util.clamp(tonumber(current.ShifterEjectHp) or DEFAULT_EJECT_HP, 0, 100)
		local byHealth = hpThreshold > 0 and state.hpPercent <= hpThreshold
		local broken = Core.bladeState()
		if state.hpPercent > threshold and not broken and not byHealth then
			return false
		end
		if not ejectLimiter() then
			return false
		end
		local clicked = clickKeywords(EJECT_KEYWORDS)
		if clicked then
			state.lastEjectAt = Util.now()
			local reason = "gauge limit"
			if byHealth then
				reason = "health limit"
			elseif broken then
				reason = "blades broken"
			end
			-- The health counter follows the reason, so both always agree.
			if reason == "health limit" then
				state.ejectsByHp = (state.ejectsByHp or 0) + 1
			end
			Util.log("shifter: eject requested at", string.format("%.0f%%", state.hpPercent), reason)
		end
		return clicked == true
	end

	------------------------------------------------------------------
	-- Skill rotation
	------------------------------------------------------------------

	local function queueOf(current)
		return listOf(current.ShifterSkillQueue)
	end

	local function openerOf(current)
		return listOf(current.ShifterOpener)
	end

	local function ensureSkill(name)
		if type(Shifter.skills[name]) ~= "table" then
			Shifter.skills[name] = {
				cooldown = DEFAULT_SKILL_COOLDOWN,
				lastUsed = 0,
				readyAt = 0,
				source = "unknown",
			}
		end
		return Shifter.skills[name]
	end

	local function syncSkills(current)
		local queue = queueOf(current)
		local wanted = {}
		for _, name in ipairs(queue) do
			wanted[name] = true
			ensureSkill(name)
		end
		-- Opener skills keep their cooldown record too, so the same skill is
		-- never fired twice by the opener and the normal rotation.
		for _, name in ipairs(openerOf(current)) do
			wanted[name] = true
			ensureSkill(name)
		end
		-- Drop cooldown records of skills that left the queue, so the table
		-- never grows without bound when the user edits the rotation.
		for name in pairs(Shifter.skills) do
			if not wanted[name] then
				Shifter.skills[name] = nil
			end
		end
		return queue
	end

	-- Finds an ability tool for a skill name in the backpack or the character.
	local function findTool(player, character, skillName)
		if not player then
			return nil
		end
		local wanted = string.lower(skillName)
		local containers = {}
		local backpack = player:FindFirstChildOfClass("Backpack")
		if backpack then
			table.insert(containers, backpack)
		end
		if character then
			table.insert(containers, character)
		end
		local fallback = nil
		local abilityTools = 0
		for _, container in ipairs(containers) do
			local ok, children = pcall(function()
				return container:GetChildren()
			end)
			if ok and type(children) == "table" then
				for _, tool in ipairs(children) do
					if tool:IsA("Tool") then
						local slot = tool:FindFirstChild("abilitySlot")
						if slot then
							abilityTools = abilityTools + 1
							local lower = string.lower(tostring(tool.Name))
							if string.find(lower, wanted, 1, true) or string.find(wanted, lower, 1, true) then
								return tool
							end
							if not fallback then
								fallback = tool
							end
						end
					end
				end
			end
		end
		-- Only fall back to an unnamed tool when there is exactly one, so
		-- a queue of several skills never fires the same tool repeatedly.
		if abilityTools == 1 then
			return fallback
		end
		return nil
	end

	local function toolCooldown(tool)
		local ok, cooldown = pcall(function()
			local value = tool:FindFirstChild("Cooldown") or tool:FindFirstChild("cooldown")
			if value and value:IsA("NumberValue") and type(value.Value) == "number" then
				return math.max(0.1, value.Value)
			end
			return nil
		end)
		if ok and type(cooldown) == "number" then
			return cooldown
		end
		return nil
	end

	local function fireTool(tool)
		local ok, fired = pcall(function()
			local event = tool:FindFirstChild("localEvent")
			if event and event:IsA("BindableEvent") then
				event:Fire()
				return true
			end
			return false
		end)
		return ok and fired == true
	end

	-- Casts one named skill when it is ready. Returns true when it fired.
	local function castSkill(current, name, now, allowTools, player, character)
		local entry = Shifter.skills[name]
		if type(entry) ~= "table" or now < (entry.readyAt or 0) then
			return false
		end
		if allowTools and player then
			local tool = findTool(player, character, name)
			if tool and fireTool(tool) then
				local cooldown = toolCooldown(tool) or DEFAULT_SKILL_COOLDOWN
				entry.cooldown = cooldown
				entry.lastUsed = now
				entry.readyAt = now + cooldown
				entry.source = "tool"
				state.lastCastAt = now
				state.skillsUsed = state.skillsUsed + 1
				state.lastSkill = name
				record("skillsUsed", 1)
				return true
			end
		end
		-- UI fallback: click a visible button labelled with the skill name.
		if firstClickable({ name }) then
			if clickKeywords({ name }) then
				local cooldown = DEFAULT_SKILL_COOLDOWN
				entry.cooldown = cooldown
				entry.lastUsed = now
				entry.readyAt = now + cooldown
				entry.source = "ui"
				state.lastCastAt = now
				state.skillsUsed = state.skillsUsed + 1
				state.lastSkill = name
				record("skillsUsed", 1)
				return true
			end
		end
		-- Nothing found for this skill: retry shortly, keep the queue moving.
		entry.source = "unavailable"
		entry.readyAt = now + 1
		return false
	end

	-- Casts one ready skill from the queue. Returns the skill name or nil.
	local function castNextSkill(current, transformed)
		local allowTools = current.ShifterAuto == true and current.AutoUseSkills ~= true
		local queue = syncSkills(current)
		local player = Util.refreshLocalPlayer()
		local character = Core.player()
		local now = Util.now()
		if now - state.lastCastAt < 0.3 then
			return nil
		end
		for _, name in ipairs(queue) do
			if castSkill(current, name, now, allowTools, player, character) then
				return name
			end
		end
		return nil
	end

	-- Casts every ready skill from the priority queue in order.
	local function castAllReady(current, now)
		local queue = syncSkills(current)
		local allowTools = current.ShifterAuto == true and current.AutoUseSkills ~= true
		local player = Util.refreshLocalPlayer()
		local character = Core.player()
		local cast = {}
		for _, name in ipairs(queue) do
			if castSkill(current, name, now, allowTools, player, character) then
				table.insert(cast, name)
			end
		end
		return cast
	end

	-- Awakened burst: fires every ready skill in priority order right after
	-- an awakening or resonance trigger, respecting each skill cooldown.
	Shifter.burst = function(reason)
		local current = settings()
		if current.ShifterBurstOnAwaken ~= true or paused() then
			return {}
		end
		local now = Util.now()
		local cast = castAllReady(current, now)
		if #cast > 0 then
			state.bursts = (state.bursts or 0) + 1
			state.lastBurstAt = now
			state.lastBurstSkills = cast
			state.lastCastAt = now
			Util.log("shifter: awakened burst (" .. tostring(reason or "trigger") .. "):", table.concat(cast, ", "))
		end
		return cast
	end

	-- Opener sequence: fires the configured skills in order right after a
	-- fresh transform, before the normal rotation takes over.
	Shifter.opener = function()
		local current = settings()
		if paused() then
			return {}
		end
		local names = openerOf(current)
		if #names == 0 then
			return {}
		end
		local now = Util.now()
		local allowTools = current.ShifterAuto == true and current.AutoUseSkills ~= true
		local player = Util.refreshLocalPlayer()
		local character = Core.player()
		local cast = {}
		for _, name in ipairs(names) do
			ensureSkill(name)
			if castSkill(current, name, now, allowTools, player, character) then
				table.insert(cast, name)
			end
		end
		if #cast > 0 then
			state.openerCasts = (state.openerCasts or 0) + 1
			state.lastOpenerAt = now
			state.lastOpenerSkills = cast
			state.lastCastAt = now
			Util.log("shifter: opener sequence:", table.concat(cast, ", "))
		end
		return cast
	end

	Shifter.availableSkills = function()
		local current = settings()
		syncSkills(current)
		local list = {}
		local now = Util.now()
		for _, name in ipairs(queueOf(current)) do
			local entry = Shifter.skills[name] or {}
			table.insert(list, {
				name = name,
				ready = now >= (entry.readyAt or 0),
				cooldown = entry.cooldown or DEFAULT_SKILL_COOLDOWN,
				readyAt = entry.readyAt or 0,
				source = entry.source or "unknown",
			})
		end
		return list
	end

	------------------------------------------------------------------
	-- Target preference (boss lock while transformed)
	------------------------------------------------------------------

	local function hpPercentOf(entry)
		if type(entry) ~= "table" then
			return nil
		end
		local humanoid = entry.humanoid
		if not humanoid and entry.model then
			pcall(function()
				humanoid = entry.model:FindFirstChildOfClass("Humanoid")
			end)
		end
		local health = nil
		local maxHealth = nil
		if humanoid then
			health = tonumber(humanoid.Health)
			maxHealth = tonumber(humanoid.MaxHealth)
		end
		if health == nil then
			health = tonumber(entry.hp)
		end
		if health == nil or maxHealth == nil or maxHealth <= 0 then
			return nil
		end
		return Util.clamp((health / maxHealth) * 100, 0, 100)
	end

	local function eligibleBosses(list, current)
		local candidates = {}
		if type(list) ~= "table" then
			return candidates
		end
		local range = Util.clamp(tonumber(current.ShifterBossLockRange) or 0, 0, 5000)
		for _, entry in ipairs(list) do
			if entry and entry.isBoss and not entry.isImmune then
				local alive = true
				if Ctx.Targets and type(Ctx.Targets.isAlive) == "function" then
					alive = Ctx.Targets.isAlive(entry)
				end
				if alive then
					local distance = tonumber(entry.dist)
					if range <= 0 or distance == nil or distance <= range then
						table.insert(candidates, entry)
					end
				end
			end
		end
		return candidates
	end

	Shifter.preferredTarget = function(list)
		local current = settings()
		if current.ShifterBossLock == false then
			state.lockedBossName = nil
			state.lockedBossHp = nil
			return nil
		end
		local candidates = eligibleBosses(list, current)
		if #candidates == 0 then
			state.lockedBossName = nil
			state.lockedBossHp = nil
			return nil
		end
		local best = candidates[1]
		if current.ShifterBossScore ~= true then
			state.lockedBossName = best.name
			state.lockedBossHp = hpPercentOf(best)
			return best
		end
		-- Smart lock scoring: the boss with the lowest health percent wins,
		-- and the closer boss breaks a tie.
		local bestHp = hpPercentOf(best) or 100
		local bestDistance = tonumber(best.dist) or math.huge
		for index = 2, #candidates do
			local entry = candidates[index]
			local hp = hpPercentOf(entry) or 100
			local distance = tonumber(entry.dist) or math.huge
			if hp < bestHp - 0.01 or (math.abs(hp - bestHp) <= 0.01 and distance < bestDistance) then
				best = entry
				bestHp = hp
				bestDistance = distance
			end
		end
		state.lockedBossName = best.name
		state.lockedBossHp = hpPercentOf(best)
		return best
	end

	local function publishBossTarget(active)
		if not active then
			if Ctx.state.shifterTarget ~= nil then
				Ctx.state.shifterTarget = nil
			end
			return
		end
		local list = {}
		if Ctx.Targets and type(Ctx.Targets.getTitans) == "function" then
			local ok, titans = pcall(Ctx.Targets.getTitans)
			if ok and type(titans) == "table" then
				list = titans
			end
		end
		Ctx.state.shifterTarget = Shifter.preferredTarget(list)
	end

	------------------------------------------------------------------
	-- Skill tree unlocking
	------------------------------------------------------------------

	local function pathOrder(current)
		local priority = current.PathPriority or "Middle"
		local keys = { "Left", "Middle", "Right" }
		local order = {}
		if priority == "Left" or priority == "Right" or priority == "Middle" then
			table.insert(order, priority)
		end
		for _, key in ipairs(keys) do
			if key ~= priority then
				table.insert(order, key)
			end
		end
		return order
	end

	-- Click order for the skill tree planner. Every plan spends at most the
	-- configured budget of clicks per pass.
	local function treeSteps(current, maxClicks)
		local order = pathOrder(current)
		local plan = tostring(current.ShifterTreePlan or "Path Priority")
		local steps = {}
		if plan == "Round Robin" then
			while #steps < maxClicks do
				for _, side in ipairs(order) do
					if #steps < maxClicks then
						table.insert(steps, side)
					end
				end
			end
		elseif plan == "Even Split" then
			local base = math.floor(maxClicks / 3)
			local remainder = maxClicks % 3
			for index, side in ipairs(order) do
				local count = base + ((index <= remainder) and 1 or 0)
				for _ = 1, count do
					table.insert(steps, side)
				end
			end
		else
			-- Path Priority and Focus First both walk the priority order;
			-- Focus First keeps all clicks on the first path that has a
				-- clickable node, the others only move on when it runs dry.
			for _, side in ipairs(order) do
				for _ = 1, maxClicks do
					table.insert(steps, side)
				end
			end
		end
		return steps
	end

	local function findTreeNode(panel, nodeName)
		local candidates = findClickables(panel, { nodeName })
		local fallback = nil
		for _, button in ipairs(candidates) do
			if button.Active ~= false then
				local label = labelOf(button)
				local maxed = string.find(label, "maxed", 1, true) ~= nil
					or string.find(label, "(max)", 1, true) ~= nil
					or string.find(label, "locked", 1, true) ~= nil
				if not maxed then
					for _, action in ipairs(SKILL_TREE_ACTIONS) do
						if string.find(label, string.lower(action), 1, true) then
							return button
						end
					end
					if not fallback then
						fallback = button
					end
				end
			end
		end
		return fallback
	end

	local function skillTreePass(current)
		local now = Util.now()
		local panel = findPanel(SKILL_TREE_PANEL)
		if not panel then
			state.available.skillTree = false
			if now - state.lastSkillTreeAt >= 4 then
				state.lastSkillTreeAt = now
				clickKeywords(SKILL_TREE_OPEN)
			end
			return
		end
		state.available.skillTree = true
		if now - state.lastSkillTreeAt < 2.5 then
			return
		end
		state.lastSkillTreeAt = now

		local maxClicks = Util.clamp(math.floor(tonumber(current.ShifterTreeMaxClicks) or 4), 1, 12)
		local steps = treeSteps(current, maxClicks)
		local clicked = 0
		local clickedSides = {}
		for _, side in ipairs(steps) do
			if clicked >= maxClicks then
				break
			end
			local nodeName = current[side .. "Path"]
			if type(nodeName) == "string" and nodeName ~= "" then
				local best = findTreeNode(panel, nodeName)
				if best then
					if Util.click(best) then
						clicked = clicked + 1
						table.insert(clickedSides, side)
						if clicked < maxClicks then
							task.wait(0.12)
						end
					end
				end
			end
		end

		-- After picking nodes, press the panel's own unlock button if it
		-- names a selected path. Generic Upgrade buttons are ignored.
		if clicked > 0 and clicked < maxClicks then
			local actions = findClickables(panel, SKILL_TREE_ACTIONS)
			for _, button in ipairs(actions) do
				if clicked >= maxClicks then
					break
				end
				local label = labelOf(button)
				if button.Active ~= false then
					for _, side in ipairs(clickedSides) do
						local nodeName = current[side .. "Path"]
						if type(nodeName) == "string" and string.find(label, string.lower(nodeName), 1, true) then
							if Util.click(button) then
								clicked = clicked + 1
							end
							break
						end
					end
				end
			end
		end

		state.treePlan = tostring(current.ShifterTreePlan or "Path Priority")
		state.lastTreePlan = clickedSides
		if clicked > 0 then
			state.skillTreeClicks = state.skillTreeClicks + clicked
			record("skillPointsSpent", clicked)
		end
	end

	------------------------------------------------------------------
	-- Stat distribution
	------------------------------------------------------------------

	Shifter.applyPreset = function(name)
		local stats = PRESETS[name]
		if not stats then
			return nil
		end
		local current = settings()
		current.StatPreset = name
		state.presetStats = stats
		if type(Ctx.Config.notifyChanged) == "function" then
			pcall(Ctx.Config.notifyChanged)
		end
		return stats
	end

	-- Custom stat list wins over the preset table when it is not empty.
	local function statPlan(current)
		local custom = listOf(current.ShifterCustomStats)
		if #custom > 0 then
			return custom, "Custom"
		end
		local name = tostring(current.StatPreset or "Balanced")
		local stats = PRESETS[name]
		if not stats then
			return PRESETS.Balanced, "Balanced"
		end
		return stats, name
	end
	Shifter.statPlan = statPlan

	local function statPass(current)
		local now = Util.now()
		if now - state.lastStatAt < 2 then
			return
		end
		local stats, planName = statPlan(current)
		state.presetStats = stats
		state.statPlan = planName
		local panel = findPanel(STAT_PANEL)
		if not panel then
			state.statPanelFound = false
			return
		end
		state.statPanelFound = true
		state.lastStatAt = now
		local maxClicks = Util.clamp(math.floor(tonumber(current.ShifterStatClicks) or 3), 1, 10)

		local clicked = 0
		for _, statName in ipairs(stats) do
			local candidates = findClickables(panel, { statName })
			local best = nil
			for _, button in ipairs(candidates) do
				if button.Active ~= false then
					local label = labelOf(button)
					local maxed = string.find(label, "maxed", 1, true) ~= nil
						or string.find(label, "(max)", 1, true) ~= nil
					if not maxed then
						for _, action in ipairs(STAT_ACTION) do
							if string.find(label, action, 1, true) then
								best = button
								break
							end
						end
					end
					if best then
						break
					end
				end
			end
			if best and clicked < maxClicks then
				if Util.click(best) then
					clicked = clicked + 1
					if clicked < maxClicks then
						task.wait(0.1)
					end
				end
			end
			if clicked >= maxClicks then
				break
			end
		end
		if clicked > 0 then
			state.statClicks = state.statClicks + clicked
			record("statPointsSpent", clicked)
		end
	end

	------------------------------------------------------------------
	-- Mastery farming (rewards retry loop)
	------------------------------------------------------------------

	local function masteryPass()
		local now = Util.now()
		local current = settings()
		local delay = Util.clamp(tonumber(current.ShifterMasteryDelay) or 3, 1, 30)
		if now - state.lastMasteryAt < delay then
			return
		end
		local rewards = Ctx.GameUI.rewards()
		if not rewards or rewards.Visible ~= true then
			return
		end
		local limit = math.floor(tonumber(current.ShifterMasteryRetryLimit) or 0)
		if limit > 0 and (state.masteryRetries or 0) >= limit then
			state.masteryCapped = true
			return
		end
		state.lastMasteryAt = now
		local retry = Ctx.GameUI.retryButton()
		if not retry then
			retry = firstClickable(RETRY_KEYWORDS, rewards)
		end
		if not retry then
			return
		end
		local title = retry:FindFirstChild("Title")
		if title and type(title.Text) == "string" and string.find(string.lower(title.Text), "starting", 1, true) then
			return
		end
		if Util.click(retry) then
			state.masteryRetries = (state.masteryRetries or 0) + 1
			if limit > 0 and state.masteryRetries >= limit then
				state.masteryCapped = true
			end
		end
	end

	------------------------------------------------------------------
	-- Awakening / resonance
	------------------------------------------------------------------

	local function triggerPasses(current)
		local now = Util.now()
		local comboMode = current.ShifterComboTrigger == true
			and current.AutoAwakening == true
			and current.AutoResonance == true

		if current.AutoAwakening == true then
			state.available.awaken = hasVisible(AWAKEN_KEYWORDS)
			if state.available.awaken and now - state.lastAwakenAt >= 5 then
				state.lastAwakenAt = now
				if clickKeywords(AWAKEN_KEYWORDS) then
					state.awakenings = (state.awakenings or 0) + 1
					state.lastAwakenClickAt = now
					if not comboMode then
						Shifter.burst("awakening")
					end
				end
			end
		else
			state.available.awaken = false
		end

		local window = Util.clamp(tonumber(current.ShifterComboWindow) or 8, 1, 30)
		local awakenRecent = state.lastAwakenClickAt ~= nil and (now - state.lastAwakenClickAt) <= window
		state.comboArmed = comboMode and awakenRecent

		if current.AutoResonance == true then
			state.available.resonance = hasVisible(RESONANCE_KEYWORDS)
			local allowed = true
			if comboMode then
				-- Combo trigger holds resonance until an awakening just fired.
				allowed = awakenRecent
			end
			if state.available.resonance and allowed and now - state.lastResonanceAt >= 5 then
				state.lastResonanceAt = now
				if clickKeywords(RESONANCE_KEYWORDS) then
					state.resonances = (state.resonances or 0) + 1
					if comboMode then
						state.combos = (state.combos or 0) + 1
						state.lastComboAt = now
						Shifter.burst("combo")
					else
						Shifter.burst("resonance")
					end
				end
			end
		else
			state.available.resonance = false
		end
	end

	------------------------------------------------------------------
	-- Main update (called every second by main.lua)
	------------------------------------------------------------------

	local function updateInternal()
		local current = settings()
		local now = Util.now()

		local wasTransformed = state.transformed == true
		state.transformed = Shifter.isTransformed()
		state.hpPercent = healthPercent()

		if paused() then
			publishBossTarget(false)
			state.available.transform = false
			state.available.eject = false
			state.available.skillTree = false
			state.available.awaken = false
			state.available.resonance = false
			state.gaugeReady = false
			state.reshiftAt = nil
			state.bossSaveActive = false
			state.bossPhaseDone = false
			state.bossPhaseModel = nil
			state.bossHpPercent = nil
			state.comboArmed = false
			state.wasTransformed = state.transformed
			return
		end

		syncSkills(current)

		-- Re-shift cycle: a falling edge after an eject schedules the next
		-- transform, a rising edge cancels any pending cycle.
		if wasTransformed and not state.transformed then
			if current.ShifterCycle == true and current.ShifterAuto == true then
				local delay = Util.clamp(tonumber(current.ShifterCycleDelay) or 6, 1, 60)
				state.reshiftAt = now + delay
				state.cycleAttempts = 0
				state.cycleCapped = false
				Util.log("shifter: ejected, re-shift cycle in", string.format("%.0fs", delay))
			else
				state.reshiftAt = nil
			end
		elseif state.transformed then
			state.reshiftAt = nil
		end
		if current.ShifterCycle ~= true or current.ShifterAuto ~= true then
			state.reshiftAt = nil
			state.cycleAttempts = 0
			state.cycleCapped = false
		end

		-- Shifter form automation.
		local transformClicked = false
		if current.ShifterAuto == true or current.ShifterAutoEject == true then
			state.available.transform = hasVisible(TRANSFORM_KEYWORDS)
			state.available.eject = hasVisible(EJECT_KEYWORDS)
			transformClicked = Shifter.transform() == true
		else
			state.available.transform = false
			state.available.eject = false
		end
		if current.ShifterAutoEject == true then
			Shifter.eject()
		end

		-- Gauge prediction: transform on a full gauge, or early when the
		-- gauge is predicted to reach the threshold within the lead window.
		if current.ShifterAuto == true and current.ShifterGaugePredict == true and not state.transformed then
			local threshold = Util.clamp(tonumber(current.ShifterGaugeAt) or DEFAULT_GAUGE_AT, 1, 100)
			local lead = Util.clamp(tonumber(current.ShifterTransformLead) or DEFAULT_TRANSFORM_LEAD, 0, 10)
			local eta = updateGauge(now, threshold)
			state.gaugeReady = eta ~= nil and eta <= lead
			if state.gaugeReady and not transformClicked then
				tryTransform(current, "gauge", true)
			end
		elseif state.gauge ~= nil or state.lastGaugeAt ~= 0 then
			resetGauge()
		end

		-- Re-shift cycle trigger once the delay has passed. Only real
		-- transform click attempts count against ShifterCycleMaxAttempts.
		if state.reshiftAt ~= nil and not state.transformed and state.cycleCapped ~= true then
			if now >= state.reshiftAt then
				local maxAttempts = math.floor(Util.clamp(tonumber(current.ShifterCycleMaxAttempts) or 0, 0, 50))
				if maxAttempts > 0 and (state.cycleAttempts or 0) >= maxAttempts then
					state.cycleCapped = true
					state.reshiftAt = nil
					Util.log("shifter: re-shift cycle stopped at attempt limit", tostring(maxAttempts))
				else
					local beforeTransformAt = state.lastTransformAt
					local clicked = tryTransform(current, "cycle", true)
					local attempted = clicked == true or state.lastTransformAt ~= beforeTransformAt
					if clicked then
						state.cycles = (state.cycles or 0) + 1
						state.reshiftAt = nil
					end
					if attempted then
						state.cycleAttempts = (state.cycleAttempts or 0) + 1
						if maxAttempts > 0 and state.cycleAttempts >= maxAttempts then
							state.cycleCapped = true
							state.reshiftAt = nil
						end
					end
				end
			end
		end

		-- Boss lock target publishing and phase reserve handling.
		local bossTarget = nil
		if current.ShifterBossLock ~= false and state.transformed then
			publishBossTarget(true)
			bossTarget = Ctx.state.shifterTarget
		else
			publishBossTarget(false)
		end

		local savingForPhase = false
		if current.ShifterSaveForBoss == true and state.transformed and bossTarget ~= nil then
			local threshold = Util.clamp(tonumber(current.ShifterBossPhaseHp) or 50, 5, 95)
			local bossKey = bossTarget.model or bossTarget
			if state.bossPhaseModel ~= bossKey then
				state.bossPhaseModel = bossKey
				state.bossPhaseDone = false
			end
			local bossHp = hpPercentOf(bossTarget)
			state.bossHpPercent = bossHp
			if bossHp ~= nil and not state.bossPhaseDone then
				if bossHp <= threshold then
					-- The phase started: release every ready skill at once.
					local cast = castAllReady(current, now)
					state.bossPhaseDone = true
					state.phaseBursts = (state.phaseBursts or 0) + 1
					state.lastPhaseBurstAt = now
					state.lastPhaseBurstSkills = cast
					if #cast > 0 then
						state.lastCastAt = now
						Util.log("shifter: boss phase burst at", string.format("%.0f%%", bossHp), "boss health:", table.concat(cast, ", "))
					end
				else
					-- Boss is still above the phase line: hold the skills.
					savingForPhase = true
				end
			end
		else
			state.bossPhaseModel = nil
			state.bossPhaseDone = false
			state.bossHpPercent = nil
		end
		state.bossSaveActive = savingForPhase

		-- Opener sequence right after a fresh transform.
		local rising = state.transformed and not wasTransformed
		if rising and not savingForPhase and (current.ShifterAuto == true or current.AutoUseSkills == true) then
			Shifter.opener()
		end

		-- Skill rotation queue (held while saving skills for the boss phase).
		if (current.ShifterAuto == true or current.AutoUseSkills == true) and not savingForPhase then
			castNextSkill(current, state.transformed)
		end

		-- Progression automation.
		if current.AutoSkillTree == true then
			skillTreePass(current)
		else
			state.available.skillTree = false
		end
		if current.AutoStatDistribute == true then
			statPass(current)
		end
		if current.MasteryFarm == true then
			masteryPass()
		elseif state.masteryCapped then
			-- Turning mastery farming off resets the retry cap for the next run.
			state.masteryRetries = 0
			state.masteryCapped = false
			state.lastMasteryAt = 0
		end
		triggerPasses(current)
		state.wasTransformed = state.transformed
	end

	Shifter.update = function()
		local ok, err = pcall(updateInternal)
		if not ok then
			state.lastError = tostring(err)
		else
			state.lastError = nil
		end
	end

	-- Compact status snapshot for the hub, diagnostics and checks.
	Shifter.status = function()
		return {
			transformed = state.transformed == true,
			hpPercent = state.hpPercent,
			cycles = state.cycles or 0,
			cycleAttempts = state.cycleAttempts or 0,
			cycleCapped = state.cycleCapped == true,
			reshiftAt = state.reshiftAt,
			openerCasts = state.openerCasts or 0,
			lastOpenerSkills = state.lastOpenerSkills,
			bossHpPercent = state.bossHpPercent,
			savingForPhase = state.bossSaveActive == true,
			phaseBursts = state.phaseBursts or 0,
			lastPhaseBurstSkills = state.lastPhaseBurstSkills,
			lockedBossName = state.lockedBossName,
			lockedBossHp = state.lockedBossHp,
			combos = state.combos or 0,
			comboArmed = state.comboArmed == true,
			masteryRetries = state.masteryRetries or 0,
			masteryCapped = state.masteryCapped == true,
			treePlan = state.treePlan,
			lastTreePlan = state.lastTreePlan,
			statPlan = state.statPlan,
			lastError = state.lastError,
		}
	end

	-- Resets the mastery retry counter and cap (used by the hub and checks).
	Shifter.resetMastery = function()
		state.masteryRetries = 0
		state.masteryCapped = false
		state.lastMasteryAt = 0
		return true
	end

	return Shifter
end
