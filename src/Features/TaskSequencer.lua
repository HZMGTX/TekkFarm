--[[
	AOTR Suite :: Features / TaskSequencer
	Ordered task queue and auto execute persistence.

	The queue lives in Config.TaskQueue as a list of tokens, for example:

		Claim, Quests, Promo, Roll, Raids:10, Macro:route1, Hop

	Tasks run one after another, each with its own timeout. A task that
	fails or times out is recorded and the queue moves on, so one stuck
	step never blocks the rest of the chain. AutoExec stores the queue in
	the executor environment and asks the executor to run the suite again
	after a teleport or a server hop (queue_on_teleport).

	Conditional steps:
		If:<SettingName>      run the next step only when the setting is
		                      truthy (not nil and not false)
		IfNot:<SettingName>   run the next step only when the setting is
		                      falsy (nil or false)
	A failed condition skips exactly the step that follows it. Condition
	tokens are not counted as completed tasks. Setting names are matched
	exactly first, then case insensitively.

	Repeat blocks:
		Repeat:<count>:<Task>[:<arg>]  run one task count times (1..100)

	Parallel steps:
		Parallel:<Task>|<Task>|...     run up to 8 tasks at the same time

	Per step timeout:
		<Task>[:<arg>]@<seconds>       overrides the task timeout; the
		                               global TaskTimeoutScale (0.25..4)
		                               scales every timeout

	Templates, validation and library helpers:
		Sequencer.templates / Sequencer.applyTemplate / Sequencer.validate
		Sequencer.history / Sequencer.lastRunSummary

	Error handling and pacing options (read from Config, nil safe):
		TaskRetryLimit      0..10   retries for a failed or timed out task
		TaskRetryDelay      0..30   seconds to wait before a retry
		TaskTimeoutScale    0.25..4  multiplier for every task timeout
		TaskContinueOnError boolean  missing or true: keep going (old
		                    behavior); false: stop the queue after a task
		                    still fails after all retries
		TaskPersistProgress boolean  save queue progress for resume and
		                    include it in the auto exec teleport script
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core

	local Sequencer = {}

	local SUITE_URL = "https://raw.githubusercontent.com/HZMGTX/TekkFarm/main/dist/AOTR-standalone.lua"
	local MAX_ERRORS = 20

	local TASK_DEFS = {
		{ id = "Claim", label = "Claim rewards and dailies" },
		{ id = "Quests", label = "Claim quests (Economy)" },
		{ id = "Events", label = "Claim event rewards" },
		{ id = "Promo", label = "Redeem promo codes" },
		{ id = "Chests", label = "Open chests and crates" },
		{ id = "Salvage", label = "Salvage junk gear" },
		{ id = "Roll", label = "Auto roll / spin until stop filter" },
		{ id = "Craft", label = "Craft gear" },
		{ id = "Equip", label = "Equip best loadout" },
		{ id = "Raids", label = "Run raids", arg = "<count>" },
		{ id = "Missions", label = "Run missions", arg = "<count>" },
		{ id = "Macro", label = "Play a recorded macro", arg = "<name>" },
		{ id = "Hop", label = "Server hop" },
		{ id = "Reload", label = "Reload blades" },
		{ id = "Wait", label = "Wait", arg = "<seconds>" },
		{ id = "Repeat", label = "Repeat a task N times", arg = "<count>:<Task>" },
		{ id = "Parallel", label = "Run tasks at the same time", arg = "<Task>|<Task>" },
		{ id = "If", label = "Run the next step only when a setting is true", arg = "<SettingName>" },
		{ id = "IfNot", label = "Run the next step only when a setting is false", arg = "<SettingName>" },
		{ id = "Webhook", label = "Send a test webhook" },
		{ id = "Stop", label = "Stop the queue" },
	}

	Sequencer.availableTasks = TASK_DEFS

	-- Case insensitive lookup: "claim" and "CLAIM" both mean Claim.
	local TASK_LOOKUP = {}
	for _, def in ipairs(TASK_DEFS) do
		TASK_LOOKUP[string.lower(def.id)] = def.id
	end

	local state = {
		running = false,
		currentIndex = 0,
		currentTask = nil,
		currentLabel = nil,
		completed = 0,
		failed = 0,
		totalStarted = 0,
		taskStartedAt = 0,
		lastError = nil,
		lastResult = nil,
		errors = {},
		attempt = 1,
		retries = 0,
		skipped = 0,
		loopsDone = 0,
		history = {},
		historyLimit = 50,
		retryAt = 0,
		retryIndex = nil,
		runStartedAt = 0,
		lastFinishedAt = 0,
		checkpoint = nil,
	}
	Sequencer.state = state

	local runner = nil

	local function settings()
		local ok, value = pcall(Ctx.Config.Get)
		if ok and type(value) == "table" then
			return value
		end
		return {}
	end

	local function retryLimit()
		local value = tonumber(settings().TaskRetryLimit)
		if value == nil or value ~= value then
			return 0
		end
		return Util.clamp(math.floor(value), 0, 10)
	end

	-- A missing setting keeps the old behavior: keep going after an error.
	local function continueOnError()
		return settings().TaskContinueOnError ~= false
	end

	local function timeoutScale()
		local value = tonumber(settings().TaskTimeoutScale)
		if value == nil or value ~= value then
			return 1
		end
		return Util.clamp(value, 0.25, 4)
	end

	-- 0 (or nil) means unlimited loop passes for TaskLoop. Capped at 1000.
	local function loopLimit()
		local value = tonumber(settings().TaskLoopLimit)
		if value == nil or value ~= value then
			return 0
		end
		return math.floor(Util.clamp(value, 0, 1000))
	end

	local function retryDelay()
		local value = tonumber(settings().TaskRetryDelay)
		if value == nil or value ~= value then
			return 0
		end
		return Util.clamp(value, 0, 30)
	end

	local function persistEnabled()
		return settings().TaskPersistProgress == true
	end

	local function recordHistory(task, ok, detail)
		table.insert(state.history, {
			task = tostring(task or ""),
			ok = ok == true,
			at = os.time(),
			detail = detail ~= nil and tostring(detail) or nil,
		})
		while #state.history > state.historyLimit do
			table.remove(state.history, 1)
		end
	end

	local function recordStat(field, amount)
		if Ctx.Stats and type(Ctx.Stats.record) == "function" then
			pcall(Ctx.Stats.record, field, amount or 1)
		end
	end

	local function recordError(message)
		state.lastError = tostring(message)
		table.insert(state.errors, state.lastError)
		while #state.errors > MAX_ERRORS do
			table.remove(state.errors, 1)
		end
		Util.warn("sequencer:", state.lastError)
	end

	------------------------------------------------------------------
	-- Progress checkpoint
	------------------------------------------------------------------

	local function checkpointStore()
		return Core.distributed("taskCheckpoint")
	end

	local function clearCheckpoint()
		local shared = checkpointStore()
		for key in pairs(shared) do
			shared[key] = nil
		end
		state.checkpoint = nil
	end

	local function saveCheckpoint(queue)
		if not persistEnabled() then
			return false
		end
		queue = queue or Sequencer.getQueue()
		if type(queue) ~= "table" or #queue == 0 then
			return false
		end
		local shared = checkpointStore()
		shared.queue = Util.deepCopy(queue)
		shared.index = math.max(1, math.floor(tonumber(state.currentIndex) or 1))
		shared.completed = tonumber(state.completed) or 0
		shared.failed = tonumber(state.failed) or 0
		shared.skipped = tonumber(state.skipped) or 0
		shared.retries = tonumber(state.retries) or 0
		shared.attempt = tonumber(state.attempt) or 1
		shared.savedAt = os.time()
		shared.active = true
		state.checkpoint = Sequencer.checkpoint()
		return true
	end

	Sequencer.checkpoint = function()
		local shared = checkpointStore()
		if shared.active ~= true or type(shared.queue) ~= "table" or #shared.queue == 0 then
			return nil
		end
		return {
			queue = Util.deepCopy(shared.queue),
			index = math.max(1, math.floor(tonumber(shared.index) or 1)),
			completed = tonumber(shared.completed) or 0,
			failed = tonumber(shared.failed) or 0,
			skipped = tonumber(shared.skipped) or 0,
			retries = tonumber(shared.retries) or 0,
			attempt = tonumber(shared.attempt) or 1,
			savedAt = tonumber(shared.savedAt) or 0,
		}
	end

	Sequencer.clearCheckpoint = function()
		clearCheckpoint()
		return true
	end

	Sequencer.history = function(limit)
		limit = math.floor(tonumber(limit) or 20)
		if limit < 1 then
			limit = 1
		end
		local out = {}
		for index = #state.history, 1, -1 do
			if #out >= limit then
				break
			end
			local entry = state.history[index]
			table.insert(out, {
				task = entry.task,
				ok = entry.ok,
				at = entry.at,
				detail = entry.detail,
			})
		end
		return out
	end

	Sequencer.lastRunSummary = function()
		local started = tonumber(state.runStartedAt) or 0
		local finished = tonumber(state.lastFinishedAt) or 0
		return {
			completed = tonumber(state.completed) or 0,
			failed = tonumber(state.failed) or 0,
			skipped = tonumber(state.skipped) or 0,
			retries = tonumber(state.retries) or 0,
			errors = #state.errors,
			lastError = state.lastError,
			lastResult = state.lastResult,
			startedAt = started,
			finishedAt = finished,
			duration = (started > 0 and finished > 0 and finished >= started) and (finished - started) or 0,
		}
	end

	------------------------------------------------------------------
	-- Queue management
	------------------------------------------------------------------

	local function cleanList(list)
		local cleaned = {}
		if type(list) ~= "table" then
			return cleaned
		end
		for _, item in ipairs(list) do
			local text = tostring(item or ""):match("^%s*(.-)%s*$")
			if text ~= "" then
				table.insert(cleaned, text)
			end
		end
		return cleaned
	end

	Sequencer.getQueue = function()
		local queue = settings().TaskQueue
		if type(queue) ~= "table" then
			return {}
		end
		return cleanList(queue)
	end

	Sequencer.setQueue = function(list)
		local cleaned = cleanList(list)
		Ctx.Config.Set("TaskQueue", cleaned)
		return cleaned
	end

	Sequencer.addTask = function(task)
		local text = tostring(task or ""):match("^%s*(.-)%s*$")
		if text == "" then
			return false
		end
		local queue = Sequencer.getQueue()
		table.insert(queue, text)
		Sequencer.setQueue(queue)
		return true
	end

	Sequencer.removeTask = function(index)
		index = tonumber(index)
		if not index then
			return false
		end
		local queue = Sequencer.getQueue()
		index = math.floor(index)
		if index < 1 or index > #queue then
			return false
		end
		table.remove(queue, index)
		Sequencer.setQueue(queue)
		return true
	end

	Sequencer.moveTask = function(index, delta)
		index = tonumber(index)
		delta = tonumber(delta)
		if not index or not delta then
			return false
		end
		local queue = Sequencer.getQueue()
		index = math.floor(index)
		local target = index + math.floor(delta)
		if index < 1 or index > #queue or target < 1 or target > #queue or target == index then
			return false
		end
		queue[index], queue[target] = queue[target], queue[index]
		Sequencer.setQueue(queue)
		return true
	end

	------------------------------------------------------------------
	-- Templates
	------------------------------------------------------------------

	local TEMPLATES = {
		{
			name = "Daily Routine",
			description = "Claim everything, redeem codes, open chests and clean the bag.",
			queue = { "Claim", "Quests", "Events", "Promo", "Chests", "Salvage", "Equip" },
		},
		{
			name = "Raid Grind",
			description = "Run a short raid chain, then claim the rewards.",
			queue = { "Raids:3", "Claim", "Quests" },
		},
		{
			name = "Roll Session",
			description = "Roll until the stop filter, then clean up and equip.",
			queue = { "Roll", "Salvage", "Craft", "Equip" },
		},
		{
			name = "AFK Loop",
			description = "Short idle loop with periodic claims and reloads.",
			queue = { "Wait:10", "Claim", "Repeat:3:Reload", "Equip" },
		},
	}

	Sequencer.templates = function()
		local out = {}
		for _, template in ipairs(TEMPLATES) do
			table.insert(out, {
				name = template.name,
				description = template.description,
				queue = Util.deepCopy(template.queue),
			})
		end
		return out
	end

	Sequencer.applyTemplate = function(name)
		local wanted = string.lower(tostring(name or ""):match("^%s*(.-)%s*$"))
		for _, template in ipairs(TEMPLATES) do
			if string.lower(template.name) == wanted then
				Sequencer.setQueue(template.queue)
				return true, template.name
			end
		end
		return false, "template not found: " .. tostring(name)
	end

	------------------------------------------------------------------
	-- Token parsing
	------------------------------------------------------------------

	local MAX_PARALLEL_STEPS = 8

	local function splitParallel(arg)
		local parts = {}
		for piece in string.gmatch(tostring(arg or ""), "([^|]+)") do
			local text = piece:match("^%s*(.-)%s*$")
			if text ~= "" then
				table.insert(parts, text)
			end
		end
		return parts
	end

	-- Returns canonical name, argument and an optional explicit timeout from
	-- the trailing @<seconds> suffix (for example Wait:2@5).
	local function parseToken(token)
		if type(token) ~= "string" then
			return nil, ""
		end
		local text = token:match("^%s*(.-)%s*$")
		if text == "" then
			return nil, ""
		end
		local explicitTimeout = nil
		local stripped, timeoutText = text:match("^(.-)%s*@%s*(%d+%.?%d*)$")
		if stripped and stripped ~= "" then
			text = stripped:match("^%s*(.-)%s*$")
			explicitTimeout = tonumber(timeoutText)
		end
		local head, rest = text:match("^([^:]+):%s*(.-)$")
		if not head then
			head = text
			rest = ""
		end
		head = head:match("^%s*(.-)%s*$")
		local canonical = TASK_LOOKUP[string.lower(head)]
		return canonical, (rest or ""):match("^%s*(.-)%s*$") or "", explicitTimeout
	end

	------------------------------------------------------------------
	-- Conditional steps
	------------------------------------------------------------------
	-- If:<SettingName> and IfNot:<SettingName> gate the step that follows
	-- them. Chained conditions all have to hold; a failed condition skips
	-- the rest of the chain and the step it gates.

	local function parseCondition(token)
		if type(token) ~= "string" then
			return nil, false
		end
		local text = token:match("^%s*(.-)%s*$")
		local head, rest = text:match("^([^:]+):%s*(.-)$")
		if not head then
			return nil, false
		end
		local lowered = string.lower(head:match("^%s*(.-)%s*$"))
		if lowered ~= "if" and lowered ~= "ifnot" then
			return nil, false
		end
		local name = (rest or ""):match("^%s*(.-)%s*$")
		return name, lowered == "ifnot"
	end

	local function settingValue(name)
		local current = settings()
		if type(name) ~= "string" or name == "" then
			return nil
		end
		local value = current[name]
		if value ~= nil then
			return value
		end
		local lowered = string.lower(name)
		for key, candidate in pairs(current) do
			if type(key) == "string" and string.lower(key) == lowered then
				return candidate
			end
		end
		return nil
	end

	local function conditionHolds(name, negate)
		local value = settingValue(name)
		local truthy = value ~= nil and value ~= false
		if negate then
			return not truthy
		end
		return truthy
	end

	------------------------------------------------------------------
	-- Queue validation
	------------------------------------------------------------------

	local function validateToken(token, depth, problems, line)
		depth = depth or 0
		local canonical, arg, explicitTimeout = parseToken(token)
		if not canonical then
			table.insert(problems, tostring(line) .. ": unknown task '" .. tostring(token) .. "'")
			return
		end
		if explicitTimeout ~= nil and (explicitTimeout <= 0 or explicitTimeout > 99999) then
			table.insert(problems, tostring(line) .. ": invalid timeout on '" .. tostring(token) .. "'")
		end
		if canonical == "Macro" then
			if arg == "" then
				table.insert(problems, tostring(line) .. ": Macro needs a macro name")
			end
		elseif canonical == "Wait" then
			if arg ~= "" and tonumber(arg) == nil then
				table.insert(problems, tostring(line) .. ": Wait needs a number of seconds")
			end
		elseif canonical == "Repeat" then
			if depth > 0 then
				table.insert(problems, tostring(line) .. ": Repeat cannot be nested")
				return
			end
			local countText, inner = tostring(arg):match("^%s*(%d+)%s*:%s*(.-)%s*$")
			local count = tonumber(countText)
			if not count or count < 1 then
				table.insert(problems, tostring(line) .. ": Repeat needs <count>:<Task>")
				return
			end
			local innerCanonical = parseToken(inner)
			if not innerCanonical then
				table.insert(problems, tostring(line) .. ": Repeat target is not a task: " .. tostring(inner))
				return
			end
			if innerCanonical == "Repeat" or innerCanonical == "Stop" then
				table.insert(problems, tostring(line) .. ": Repeat cannot wrap " .. innerCanonical)
				return
			end
			validateToken(inner, depth + 1, problems, line)
		elseif canonical == "Parallel" then
			if depth > 0 then
				table.insert(problems, tostring(line) .. ": Parallel cannot be nested")
				return
			end
			local parts = splitParallel(arg)
			if #parts == 0 then
				table.insert(problems, tostring(line) .. ": Parallel needs tasks separated by |")
				return
			end
			if #parts > MAX_PARALLEL_STEPS then
				table.insert(problems, tostring(line) .. ": Parallel supports at most " .. tostring(MAX_PARALLEL_STEPS) .. " tasks")
			end
			for _, part in ipairs(parts) do
				local partCanonical = parseToken(part)
				if not partCanonical then
					table.insert(problems, tostring(line) .. ": Parallel part is not a task: " .. tostring(part))
				elseif partCanonical == "Parallel" or partCanonical == "Stop" then
					table.insert(problems, tostring(line) .. ": Parallel cannot contain " .. partCanonical)
				else
					validateToken(part, depth + 1, problems, line)
				end
			end
		end
	end

	-- Returns the list of problems and the number of steps in the queue.
	-- An empty problem list means the queue can run.
	Sequencer.validate = function(queue)
		local cleaned = cleanList(queue or Sequencer.getQueue())
		local problems = {}
		if #cleaned == 0 then
			table.insert(problems, "the queue is empty")
			return problems, 0
		end
		local index = 1
		while index <= #cleaned do
			local token = cleaned[index]
			if parseCondition(token) ~= nil then
				-- A chain of conditions gates the first task after the chain.
				-- Every condition in the chain has to name a known setting.
				local probe = index
				while probe <= #cleaned do
					local conditionName = parseCondition(cleaned[probe])
					if conditionName == nil then
						break
					end
					if conditionName == "" then
						table.insert(problems, tostring(probe) .. ": condition needs a setting name")
					elseif settingValue(conditionName) == nil then
						table.insert(problems, tostring(probe) .. ": unknown condition setting '" .. tostring(conditionName) .. "'")
					end
					probe = probe + 1
				end
				if probe > #cleaned then
					table.insert(problems, tostring(index) .. ": condition without a task after it")
				end
				index = probe
			else
				validateToken(token, 0, problems, index)
				index = index + 1
			end
		end
		return problems, #cleaned
	end

	------------------------------------------------------------------
	-- AutoExec
	------------------------------------------------------------------

	local function serializeStringList(list)
		local parts = {}
		for _, item in ipairs(list) do
			table.insert(parts, string.format("%q", tostring(item)))
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end

	Sequencer.buildAutoExecCode = function(queue)
		queue = queue or Sequencer.getQueue()
		local lines = {
			string.format("getgenv().AOTRPendingTasks = %s", serializeStringList(queue)),
		}
		if persistEnabled() then
			local saved = Sequencer.checkpoint()
			if saved then
				table.insert(lines, string.format(
					"getgenv().AOTRTaskCheckpoint = {queue=%s,index=%d,completed=%d,failed=%d,skipped=%d,retries=%d,attempt=%d,savedAt=%d}",
					serializeStringList(saved.queue),
					math.floor(saved.index),
					math.floor(saved.completed),
					math.floor(saved.failed),
					math.floor(saved.skipped),
					math.floor(saved.retries),
					math.floor(saved.attempt),
					math.floor(saved.savedAt)
				))
			end
		end
		table.insert(lines, string.format("pcall(function() loadstring(game:HttpGet(%q))() end)", SUITE_URL))
		return table.concat(lines, "\n")
	end

	Sequencer.applyAutoExec = function()
		if settings().AutoExec ~= true then
			return false
		end
		local queue = Sequencer.getQueue()
		if #queue == 0 then
			return false
		end
		local genv = (getgenv and getgenv()) or _G
		genv.AOTRPendingTasks = Util.deepCopy(queue)
		local shared = Core.distributed("pending")
		shared.tasks = Util.deepCopy(queue)
		shared.updatedAt = os.time()
		if type(queue_on_teleport) == "function" then
			local ok = pcall(queue_on_teleport, Sequencer.buildAutoExecCode(queue))
			if ok then
				Util.log("auto exec queued for the next teleport, tasks:", tostring(#queue))
				return true
			end
		end
		return false
	end

	------------------------------------------------------------------
	-- Task runners
	------------------------------------------------------------------

	local function oneShot(fn, timeout)
		local ran = false
		local lastResult = nil
		return {
			timeout = timeout or 60,
			poll = function()
				if ran then
					return "done", lastResult
				end
				ran = true
				local ok, result = pcall(fn)
				if not ok then
					return "error", tostring(result)
				end
				lastResult = result
				return "done", lastResult
			end,
		}
	end

	local function runClaim()
		local current = settings()
		local total = 0
		local claim = Ctx.Claim
		if not claim then
			error("Claim module is not available")
		end
		if type(claim.dailyReward) == "function" then
			total = total + (tonumber(claim.dailyReward()) or 0)
		end
		if current.ClaimAchievements == true and type(claim.achievements) == "function" then
			total = total + (tonumber(claim.achievements()) or 0)
		end
		if current.ClaimQuests == true and type(claim.quests) == "function" then
			total = total + (tonumber(claim.quests()) or 0)
			if current.ClaimBattlePass ~= false and type(claim.battlePass) == "function" then
				total = total + (tonumber(claim.battlePass()) or 0)
			end
		end
		return total
	end

	local function runEconomy(kind)
		local economy = Ctx.Economy
		if not economy or type(economy.runOnce) ~= "function" then
			error("Economy module is not available")
		end
		return economy.runOnce(kind)
	end

	local function makeRollRunner()
		-- Negative infinity lets the first poll fire right away even when
		-- the session clock is still below the poll interval.
		local lastPoll = -math.huge
		return {
			timeout = 300,
			poll = function(now)
				local economy = Ctx.Economy
				if not economy then
					return "error", "Economy module is not available"
				end
				local economyState = economy.state
				local stopReason = economyState and economyState.stopReason
				if stopReason ~= nil and stopReason ~= "" then
					return "done", tostring(stopReason)
				end
				local limit = tonumber(settings().RollMaxSpins) or 50
				local rolls = economyState and tonumber(economyState.rolls)
				if rolls and rolls >= limit then
					return "done", "spin limit reached"
				end
				if now - lastPoll >= 1.5 then
					lastPoll = now
					if type(economy.runOnce) == "function" then
						local ok, err = pcall(economy.runOnce, "roll")
						if not ok then
							return "error", tostring(err)
						end
					else
						return "error", "Economy.runOnce is not available"
					end
				end
				return "running"
			end,
		}
	end

	local function makeRaidRunner(canonical, arg)
		local count = math.floor(tonumber(arg) or 1)
		if count < 1 then
			count = 1
		end
		if count > 999 then
			count = 999
		end
		local started = false
		local previousAutoStart = nil
		local previousType = nil
		local startMissions = 0
		return {
			timeout = count * 300 + 60,
			poll = function()
				local current = settings()
				local stats = Ctx.Stats
				if not started then
					started = true
					previousAutoStart = current.AutoStart
					previousType = current.AutoStartType
					startMissions = (stats and stats.session and stats.session.missions) or 0
					current.AutoStart = true
					current.AutoStartType = canonical == "Raids" and "Raids" or "Missions"
					if type(Ctx.Config.notifyChanged) == "function" then
						Ctx.Config.notifyChanged()
					end
				end
				local missions = (stats and stats.session and stats.session.missions) or 0
				if missions >= startMissions + count then
					return "done"
				end
				return "running"
			end,
			cleanup = function()
				if not started then
					return
				end
				local current = settings()
				if previousAutoStart ~= nil then
					current.AutoStart = previousAutoStart
				end
				if previousType ~= nil then
					current.AutoStartType = previousType
				end
				if type(Ctx.Config.notifyChanged) == "function" then
					Ctx.Config.notifyChanged()
				end
			end,
		}
	end

	local function makeMacroRunner(arg)
		local rawName = tostring(arg or ""):match("^%s*(.-)%s*$")
		local name = Util.sanitizeName(rawName)
		local started = false
		return {
			timeout = 180,
			poll = function()
				local macro = Ctx.MacroRecorder
				if not macro or type(macro.play) ~= "function" then
					return "error", "MacroRecorder is not available"
				end
				if not started then
					if rawName == "" then
						return "error", "macro name is missing"
					end
					local ok, result = pcall(macro.play, name, 1)
					if not ok or result == false then
						return "error", "could not play macro: " .. name
					end
					started = true
					return "running"
				end
				if not (macro.state and macro.state.playing) then
					return "done"
				end
				return "running"
			end,
			cleanup = function()
				if started then
					local macro = Ctx.MacroRecorder
					if macro and macro.state and macro.state.playing and type(macro.stop) == "function" then
						pcall(macro.stop)
					end
				end
			end,
		}
	end

	local function makeHopRunner()
		local lastAttempt = -math.huge
		return {
			timeout = 30,
			poll = function(now)
				local afk = Ctx.AfkLoop
				if not afk or type(afk.hop) ~= "function" then
					return "error", "AfkLoop is not available"
				end
				if lastAttempt == 0 or now - lastAttempt >= 3 then
					lastAttempt = now
					local ok, result = pcall(afk.hop, "sequencer")
					if ok and result == true then
						return "done"
					end
				end
				return "running"
			end,
		}
	end

	local function makeWaitRunner(arg)
		local seconds = tonumber(arg) or 1
		if seconds < 0 then
			seconds = 0
		end
		if seconds > 3600 then
			seconds = 3600
		end
		local startedAt = os.clock()
		return {
			timeout = seconds + 10,
			poll = function(now)
				if now - startedAt >= seconds then
					return "done"
				end
				return "running"
			end,
		}
	end

	local makeRepeatRunner, makeParallelRunner

	local function createRunner(canonical, arg, explicitTimeout)
		local built = nil
		if canonical == "Claim" then
			built = oneShot(runClaim, 60)
		elseif canonical == "Quests" then
			built = oneShot(function()
				return runEconomy("quests")
			end, 90)
		elseif canonical == "Events" then
			built = oneShot(function()
				return runEconomy("events")
			end, 90)
		elseif canonical == "Promo" then
			built = oneShot(function()
				return runEconomy("promo")
			end, 90)
		elseif canonical == "Chests" then
			built = oneShot(function()
				return runEconomy("chests")
			end, 90)
		elseif canonical == "Salvage" then
			built = oneShot(function()
				return runEconomy("salvage")
			end, 90)
		elseif canonical == "Craft" then
			built = oneShot(function()
				return runEconomy("craft")
			end, 90)
		elseif canonical == "Equip" then
			built = oneShot(function()
				return runEconomy("equip")
			end, 90)
		elseif canonical == "Roll" then
			built = makeRollRunner()
		elseif canonical == "Raids" or canonical == "Missions" then
			built = makeRaidRunner(canonical, arg)
		elseif canonical == "Macro" then
			built = makeMacroRunner(arg)
		elseif canonical == "Hop" then
			built = makeHopRunner()
		elseif canonical == "Reload" then
			built = oneShot(function()
				if not Ctx.Reload or type(Ctx.Reload.perform) ~= "function" then
					error("Reload module is not available")
				end
				return Ctx.Reload.perform()
			end, 30)
		elseif canonical == "Wait" then
			built = makeWaitRunner(arg)
		elseif canonical == "Webhook" then
			built = oneShot(function()
				if not Ctx.Webhook or type(Ctx.Webhook.test) ~= "function" then
					error("Webhook module is not available")
				end
				return Ctx.Webhook.test()
			end, 30)
		elseif canonical == "Repeat" then
			built = makeRepeatRunner(arg)
		elseif canonical == "Parallel" then
			built = makeParallelRunner(arg)
		elseif canonical == "Stop" then
			built = {
				timeout = 5,
				stopQueue = true,
				poll = function()
					return "done"
				end,
			}
		end
		if built ~= nil and explicitTimeout ~= nil then
			explicitTimeout = tonumber(explicitTimeout)
			if explicitTimeout and explicitTimeout > 0 then
				built.timeout = Util.clamp(explicitTimeout, 0.1, 99999)
			end
		end
		return built
	end

	-- Repeat:<count>:<Task>[:<arg>] runs one task count times (1..100).
	-- Each repetition gets a fresh runner and its own timeout.
	makeRepeatRunner = function(arg)
		local function invalid(message)
			return {
				timeout = 5,
				poll = function()
					return "error", message
				end,
			}
		end
		local countText, innerToken = tostring(arg or ""):match("^%s*(%d+)%s*:%s*(.-)%s*$")
		local count = tonumber(countText)
		if not count or count < 1 then
			return invalid("Repeat needs <count>:<Task>")
		end
		count = math.floor(count)
		if count > 100 then
			count = 100
		end
		innerToken = tostring(innerToken or ""):match("^%s*(.-)%s*$") or ""
		if innerToken == "" then
			return invalid("Repeat needs <count>:<Task>")
		end
		local innerCanonical, innerArg = parseToken(innerToken)
		if not innerCanonical then
			return invalid("Repeat target is not a task: " .. innerToken)
		end
		if innerCanonical == "Repeat" or innerCanonical == "Stop" then
			return invalid("Repeat cannot wrap " .. innerCanonical)
		end
		local first = createRunner(innerCanonical, innerArg)
		if not first then
			return invalid("Repeat target is not a task: " .. innerToken)
		end
		local wrapper = {
			inner = first,
			innerStartedAt = os.clock(),
			runs = 0,
			timeout = ((tonumber(first.timeout) or 120) * count) + 5,
		}
		wrapper.cleanup = function()
			local inner = wrapper.inner
			wrapper.inner = nil
			if inner and type(inner.cleanup) == "function" then
				pcall(inner.cleanup)
			end
		end
		wrapper.poll = function(now)
			local inner = wrapper.inner
			if not inner then
				return "done", "repeated " .. tostring(wrapper.runs) .. " times"
			end
			local limit = (tonumber(inner.timeout) or 120) * timeoutScale()
			if now - wrapper.innerStartedAt >= limit then
				return "error", "repeat step timeout after " .. tostring(math.floor(limit)) .. "s"
			end
			local ok, status, detail = pcall(inner.poll, now)
			if not ok then
				return "error", tostring(status)
			end
			if status == "done" then
				if type(inner.cleanup) == "function" then
					pcall(inner.cleanup)
				end
				wrapper.runs = wrapper.runs + 1
				if wrapper.runs >= count then
					wrapper.inner = nil
					return "done", "repeated " .. tostring(count) .. " times"
				end
				local nextRunner = createRunner(innerCanonical, innerArg)
				if not nextRunner then
					wrapper.inner = nil
					return "error", "Repeat target is not a task: " .. tostring(innerToken)
				end
				wrapper.inner = nextRunner
				wrapper.innerStartedAt = now
				return "running"
			end
			if status == "error" then
				return "error", detail or "task error"
			end
			return "running"
		end
		return wrapper
	end

	-- Parallel:<Task>|<Task>|... runs up to 8 tasks at the same time. The
	-- step finishes when every part finished and fails as soon as a part
	-- fails or passes its own timeout.
	makeParallelRunner = function(arg)
		local function invalid(message)
			return {
				timeout = 5,
				poll = function()
					return "error", message
				end,
			}
		end
		local parts = splitParallel(arg)
		if #parts == 0 then
			return invalid("Parallel needs tasks separated by |")
		end
		if #parts > MAX_PARALLEL_STEPS then
			parts = { table.unpack(parts, 1, MAX_PARALLEL_STEPS) }
		end
		local items = {}
		local startedAt = os.clock()
		local maxTimeout = 0
		for _, part in ipairs(parts) do
			local canonical, partArg = parseToken(part)
			if not canonical then
				return invalid("Parallel part is not a task: " .. tostring(part))
			end
			if canonical == "Parallel" or canonical == "Stop" then
				return invalid("Parallel cannot contain " .. canonical)
			end
			local runnerForPart = createRunner(canonical, partArg)
			if not runnerForPart then
				return invalid("Parallel part is not a task: " .. tostring(part))
			end
			local partTimeout = tonumber(runnerForPart.timeout) or 120
			if partTimeout > maxTimeout then
				maxTimeout = partTimeout
			end
			table.insert(items, {
				token = part,
				runner = runnerForPart,
				done = false,
				timeout = partTimeout,
			})
		end
		local wrapper = {
			items = items,
			timeout = maxTimeout * 1.5 + 5,
		}
		wrapper.cleanup = function()
			for _, item in ipairs(wrapper.items) do
				if not item.done and item.runner and type(item.runner.cleanup) == "function" then
					pcall(item.runner.cleanup)
				end
				item.runner = nil
			end
		end
		wrapper.poll = function(now)
			local pending = 0
			for _, item in ipairs(wrapper.items) do
				if not item.done then
					local runnerForPart = item.runner
					if not runnerForPart then
						item.done = true
					else
						local limit = item.timeout * timeoutScale()
						if now - startedAt >= limit then
							return "error", "parallel step timeout after " .. tostring(math.floor(limit)) .. "s: " .. tostring(item.token)
						end
						local ok, status, detail = pcall(runnerForPart.poll, now)
						if not ok then
							return "error", tostring(status)
						end
						if status == "done" then
							if type(runnerForPart.cleanup) == "function" then
								pcall(runnerForPart.cleanup)
							end
							item.done = true
							item.runner = nil
						elseif status == "error" then
							return "error", detail or "task error"
						else
							pending = pending + 1
						end
					end
				end
			end
			if pending == 0 then
				return "done", "parallel complete"
			end
			return "running"
		end
		return wrapper
	end

	------------------------------------------------------------------
	-- Execution
	------------------------------------------------------------------

	local function finishQueue()
		state.running = false
		state.currentIndex = 0
		state.currentTask = nil
		state.currentLabel = nil
		state.retryAt = 0
		state.retryIndex = nil
		state.lastFinishedAt = os.time()
		runner = nil
		clearCheckpoint()
	end

	-- Advances to the next runnable step. Conditional tokens are evaluated
	-- inline: a passing condition moves on, a failing one skips the rest of
	-- its condition chain and the step the chain gates. retryIndex is the
	-- index whose attempt counter has to be kept (used when a failed task
	-- is retried).
	local function beginTask(index, retryIndex)
		local guard = 0
		while guard < 1000 do
			guard = guard + 1
			local queue = Sequencer.getQueue()
			if index > #queue then
				local current = settings()
				if current.TaskLoop == true and #queue > 0 then
					local limit = loopLimit()
					if limit > 0 and (tonumber(state.loopsDone) or 0) >= limit then
						state.lastResult = "loop limit reached"
						finishQueue()
						return
					end
					state.loopsDone = (tonumber(state.loopsDone) or 0) + 1
					index = 1
				else
					finishQueue()
					return
				end
			end
			local token = queue[index]
			local conditionName, negate = parseCondition(token)
			if conditionName ~= nil then
				if conditionHolds(conditionName, negate) then
					index = index + 1
				else
					-- Chained conditions gate one task and all must hold. A failed
					-- condition skips the rest of the chain and that task.
					local taskIndex = index
					while taskIndex <= #queue and parseCondition(queue[taskIndex]) ~= nil do
						taskIndex = taskIndex + 1
					end
					local skipped = queue[taskIndex]
					if skipped ~= nil then
						state.skipped = (tonumber(state.skipped) or 0) + 1
						Util.log("sequencer: skipped by condition:", tostring(skipped))
					end
					index = taskIndex + 1
				end
			else
				local canonical, arg, explicitTimeout = parseToken(token)
				local nextRunner = canonical and createRunner(canonical, arg, explicitTimeout) or nil
				if nextRunner then
					if retryIndex == nil or index ~= retryIndex then
						state.attempt = 1
					end
					state.currentIndex = index
					state.currentTask = token
					state.currentLabel = canonical .. (arg ~= "" and (":" .. arg) or "")
					state.taskStartedAt = os.clock()
					state.retryAt = 0
					state.retryIndex = nil
					runner = nextRunner
					saveCheckpoint(queue)
					return
				end
				recordError(tostring(token) .. ": unknown task")
				recordHistory(token, false, "unknown task")
				state.failed = state.failed + 1
				if not continueOnError() then
					Sequencer.stop(true)
					state.lastResult = "stopped after error"
					return
				end
				index = index + 1
			end
		end
		-- The guard stops a pathological queue (for example TaskLoop with
		-- only failing conditions) from spinning inside one update.
		finishQueue()
	end

	Sequencer.start = function()
		local queue = Sequencer.getQueue()
		if #queue == 0 then
			state.lastError = "the task queue is empty"
			return false
		end
		local problems = Sequencer.validate(queue)
		if #problems > 0 then
			state.lastError = "invalid queue: " .. table.concat(problems, "; ")
			return false
		end
		if state.running then
			Sequencer.stop(true)
		end
		state.running = true
		state.currentIndex = 0
		state.currentTask = nil
		state.currentLabel = nil
		state.completed = 0
		state.failed = 0
		state.errors = {}
		state.lastError = nil
		state.lastResult = nil
		state.attempt = 1
		state.retries = 0
		state.skipped = 0
		state.loopsDone = 0
		state.retryAt = 0
		state.retryIndex = nil
		state.runStartedAt = os.time()
		state.lastFinishedAt = 0
		state.totalStarted = state.totalStarted + 1
		clearCheckpoint()
		if settings().AutoExec == true then
			pcall(Sequencer.applyAutoExec)
		end
		recordStat("taskRuns", 1)
		beginTask(1)
		return state.running
	end

	-- Stops the queue. A user stop keeps the progress checkpoint (when
	-- TaskPersistProgress is on) so resumeCheckpoint can continue later;
	-- internal stops caused by errors or Stop pass skipCheckpoint = true.
	function Sequencer.stop(skipCheckpoint)
		if runner and type(runner.cleanup) == "function" then
			pcall(runner.cleanup)
		end
		runner = nil
		local wasRunning = state.running == true
		local keepIndex = math.max(1, tonumber(state.currentIndex) or 0)
		state.running = false
		state.retryAt = 0
		state.retryIndex = nil
		if wasRunning then
			state.lastFinishedAt = os.time()
			if skipCheckpoint ~= true then
				state.currentIndex = keepIndex
				saveCheckpoint()
			end
		end
		state.currentIndex = 0
		state.currentTask = nil
		state.currentLabel = nil
		state.attempt = 1
	end

	local function finishTask(ok, reason, detail)
		local finished = runner
		local failedTask = state.currentTask
		runner = nil
		if finished and type(finished.cleanup) == "function" then
			pcall(finished.cleanup)
		end
		if ok then
			state.completed = state.completed + 1
			if detail ~= nil then
				state.lastResult = tostring(detail)
			end
			recordHistory(failedTask, true, detail)
		else
			-- Retry a failed or timed out task while attempts remain.
			local limit = retryLimit()
			local attempt = tonumber(state.attempt) or 1
			if state.running and attempt <= limit then
				state.attempt = attempt + 1
				state.retries = (tonumber(state.retries) or 0) + 1
				state.lastResult = "retrying " .. tostring(failedTask) .. " (" .. tostring(state.attempt) .. "/" .. tostring(limit + 1) .. ")"
				Util.warn("sequencer: retrying", tostring(failedTask), "after", tostring(reason or "failed"))
				local retryIndex = state.currentIndex
				local delay = retryDelay()
				if delay > 0 then
					state.retryAt = os.clock() + delay
					state.retryIndex = retryIndex
					return
				end
				beginTask(retryIndex, retryIndex)
				if runner ~= nil then
					return
				end
			end
			state.failed = state.failed + 1
			recordError(tostring(failedTask) .. ": " .. tostring(reason or "failed"))
			recordHistory(failedTask, false, reason or "failed")
			if not continueOnError() then
				Sequencer.stop(true)
				state.lastResult = "stopped after error: " .. tostring(reason or "failed")
				return
			end
		end
		if not state.running then
			return
		end
		if finished and finished.stopQueue then
			Sequencer.stop(true)
			state.lastResult = "stopped by the queue"
			return
		end
		beginTask(state.currentIndex + 1)
	end

	Sequencer.update = function(dt)
		if not state.running then
			return
		end
		local now = os.clock()
		if state.retryAt and state.retryAt > 0 then
			if now < state.retryAt then
				return
			end
			local retryIndex = state.retryIndex or state.currentIndex
			state.retryAt = 0
			state.retryIndex = nil
			beginTask(retryIndex, retryIndex)
			return
		end
		local active = runner
		if not active then
			return
		end
		local ok, status, detail = pcall(active.poll, now)
		if not ok then
			finishTask(false, tostring(status))
			return
		end
		if status == "done" then
			finishTask(true, nil, detail)
			return
		end
		if status == "error" then
			finishTask(false, detail or "task error")
			return
		end
		local timeout = (tonumber(active.timeout) or 120) * timeoutScale()
		if now - state.taskStartedAt >= timeout then
			finishTask(false, "timeout after " .. tostring(math.floor(timeout)) .. "s")
		end
	end

	-- Continues a persisted run from the saved step (TaskPersistProgress).
	Sequencer.resumeCheckpoint = function()
		if state.running then
			Sequencer.stop(true)
		end
		local saved = Sequencer.checkpoint()
		if not saved then
			return false, "no checkpoint"
		end
		Sequencer.setQueue(saved.queue)
		state.running = true
		state.currentIndex = 0
		state.currentTask = nil
		state.currentLabel = nil
		state.completed = saved.completed
		state.failed = saved.failed
		state.skipped = saved.skipped
		state.retries = saved.retries
		state.attempt = saved.attempt
		state.errors = {}
		state.lastError = nil
		state.lastResult = nil
		state.retryAt = 0
		state.retryIndex = nil
		state.runStartedAt = os.time()
		state.lastFinishedAt = 0
		state.totalStarted = state.totalStarted + 1
		recordStat("taskRuns", 1)
		beginTask(math.max(1, math.floor(tonumber(saved.index) or 1)))
		return state.running
	end

	------------------------------------------------------------------
	-- Restore a queue that was left for auto exec
	------------------------------------------------------------------

	do
		local genv = (getgenv and getgenv()) or _G
		local pending = genv.AOTRPendingTasks
		if type(pending) == "table" then
			local current = settings().TaskQueue
			if type(current) ~= "table" or #current == 0 then
				local restored = cleanList(pending)
				if #restored > 0 then
					pcall(Ctx.Config.Set, "TaskQueue", restored)
					Util.log("restored pending tasks:", tostring(#restored))
				end
			end
			genv.AOTRPendingTasks = nil
		end
		-- A teleport checkpoint written by the auto exec script is restored
		-- so resumeCheckpoint can continue the queue where it stopped.
		local savedBoot = genv.AOTRTaskCheckpoint
		genv.AOTRTaskCheckpoint = nil
		if type(savedBoot) == "table" and type(savedBoot.queue) == "table" then
			local queue = cleanList(savedBoot.queue)
			if #queue > 0 then
				local current = cleanList(settings().TaskQueue)
				local sameQueue = #current == 0 or table.concat(current, "\n") == table.concat(queue, "\n")
				if sameQueue then
					if #current == 0 then
						pcall(Ctx.Config.Set, "TaskQueue", queue)
					end
					local shared = checkpointStore()
					shared.queue = queue
					shared.index = math.max(1, math.floor(tonumber(savedBoot.index) or 1))
					shared.completed = tonumber(savedBoot.completed) or 0
					shared.failed = tonumber(savedBoot.failed) or 0
					shared.skipped = tonumber(savedBoot.skipped) or 0
					shared.retries = tonumber(savedBoot.retries) or 0
					shared.attempt = tonumber(savedBoot.attempt) or 1
					shared.savedAt = tonumber(savedBoot.savedAt) or os.time()
					shared.active = true
					state.checkpoint = Sequencer.checkpoint()
					Util.log("restored task checkpoint at step", tostring(shared.index))
				end
			end
		end
	end

	return Sequencer
end
