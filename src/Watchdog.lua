--[[
	AOTR Suite :: Watchdog
	Supervised background loops with self healing.

	Every task loop of the suite is started through Watchdog.spawn:

		Watchdog.spawn("slow", 1, function() ... end)

	Each loop runs in its own thread with a generation token and a
	heartbeat timestamp. A failing iteration is caught, counted and
	reported once every ten seconds, and the loop keeps running. When the
	Watchdog setting is on, a single supervisor thread checks every second
	whether a loop stopped beating for longer than WatchdogTimeout and
	starts a fresh generation of that loop when it did.

	Cycle 3 additions:
		- per loop event history and a global event ring (Watchdog.history,
		  Watchdog.events)
		- live health report and one line summary (Watchdog.health,
		  Watchdog.summary)
		- optional exponential restart backoff (WatchdogBackoff,
		  WatchdogBackoffMax)
		- optional automatic recovery of disabled loops (WatchdogAutoRecover,
		  WatchdogRecoverDelay) and manual Watchdog.recover()
		- supervisor lifecycle fix: the supervisor stops when no loop needs
		  supervision and a stopAll() invalidates the running supervisor

	The wait of each iteration is kept outside of the protected call so a
	runtime level interrupt (the "__mock_stop__" error of the test harness)
	always stops the loop instead of being swallowed.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Watchdog = {}

	local EVENT_CAPACITY = 100
	local HISTORY_PER_LOOP = 20
	local REPORT_INTERVAL = 10
	local ALERT_INTERVAL = 15
	local SUPERVISOR_ERROR_INTERVAL = 10
	local MAX_RESTARTS = 50

	local function newRing(capacity)
		local items = {}
		return {
			push = function(value)
				table.insert(items, value)
				if #items > capacity then
					table.remove(items, 1)
				end
			end,
			list = function()
				local copy = {}
				for index, value in ipairs(items) do
					copy[index] = value
				end
				return copy
			end,
			count = function()
				return #items
			end,
			clear = function()
				items = {}
			end,
		}
	end

	local state = {
		loops = {},
		order = {},
		restarts = 0,
		disabled = 0,
		recoveries = 0,
		supervisor = false,
		lastAlertAt = nil,
		lastSupervisorErrorAt = nil,
		events = newRing(EVENT_CAPACITY),
	}
	Watchdog.state = state

	local supervisorStarted = false
	local supervisorToken = 0

	local function now()
		return os.clock()
	end

	local function isRunning()
		return Ctx.state == nil or Ctx.state.running ~= false
	end

	local function report(message)
		local diagnostics = Ctx.Diagnostics
		if diagnostics and type(diagnostics.error) == "function" then
			pcall(diagnostics.error, message)
		else
			Util.warn(message)
		end
	end

	-- Settings are read fresh on every supervisor tick and every time a
	-- stalled loop is handled; a missing config never breaks the watchdog.
	local function getSettings()
		local ok, settings = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(settings) == "table" then
			return settings
		end
		return nil
	end

	-- 0 (or nil) means unlimited restarts. Values above 50 are capped.
	local function restartLimit(settings)
		if type(settings) ~= "table" then
			return 0
		end
		local limit = math.floor(tonumber(settings.WatchdogMaxRestarts) or 0)
		if limit ~= limit or limit < 0 then
			return 0
		end
		if limit > MAX_RESTARTS then
			limit = MAX_RESTARTS
		end
		return limit
	end

	-- 0 (or nil) means no error limit. A loop with this many errors in a
	-- row is disabled. Values above 100 are capped.
	local function errorLimit(settings)
		if type(settings) ~= "table" then
			return 0
		end
		local limit = math.floor(tonumber(settings.WatchdogErrorLimit) or 0)
		if limit ~= limit or limit <= 0 then
			return 0
		end
		if limit > 100 then
			limit = 100
		end
		return limit
	end

	local function pushEvent(kind, loopName, detail)
		state.events.push({
			at = now(),
			kind = tostring(kind),
			loop = loopName ~= nil and tostring(loopName) or nil,
			detail = detail ~= nil and tostring(detail) or nil,
		})
	end

	local function note(loop, kind, detail)
		local entry = {
			at = now(),
			kind = tostring(kind),
			loop = loop and loop.name or nil,
			detail = detail ~= nil and tostring(detail) or nil,
		}
		if loop then
			loop.history = loop.history or {}
			table.insert(loop.history, entry)
			if #loop.history > HISTORY_PER_LOOP then
				table.remove(loop.history, 1)
			end
		end
		state.events.push(entry)
	end

	local function newestFirst(items, limit)
		limit = math.floor(tonumber(limit) or 20)
		if limit ~= limit or limit < 1 then
			limit = 1
		end
		local out = {}
		for index = #items, 1, -1 do
			if #out >= limit then
				break
			end
			local entry = items[index]
			table.insert(out, {
				at = entry.at,
				kind = entry.kind,
				loop = entry.loop,
				detail = entry.detail,
			})
		end
		return out
	end

	local function alertStall(loop, current)
		local settings = getSettings()
		if settings == nil or settings.WatchdogStallAlerts ~= true then
			return false
		end
		if state.lastAlertAt ~= nil and current - state.lastAlertAt < ALERT_INTERVAL then
			return false
		end
		local webhook = Ctx.Webhook
		if type(webhook) ~= "table" or type(webhook.alert) ~= "function" then
			return false
		end
		state.lastAlertAt = current
		return pcall(webhook.alert, "Watchdog", "Stalled loop restarted", {
			"Loop: " .. tostring(loop.name),
			"Restarts: " .. tostring(loop.restarts),
		})
	end

	local function startLoop(loop)
		loop.generation = (loop.generation or 0) + 1
		local generation = loop.generation
		loop.alive = true
		loop.running = false
		loop.lastBeat = now()
		task.spawn(function()
			while true do
				if loop.stopped or loop.disabled or loop.generation ~= generation or not isRunning() then
					if loop.generation == generation then
						loop.alive = false
					end
					return
				end
				loop.lastBeat = now()
				loop.running = true
				local startedAt = now()
				local ok, err = pcall(loop.fn)
				local finishedAt = now()
				loop.running = false
				loop.lastRun = finishedAt
				loop.lastDuration = finishedAt - startedAt
				loop.runs = loop.runs + 1
				loop.lastBeat = finishedAt
				if ok then
					loop.consecutiveErrors = 0
					loop.lastSuccessAt = finishedAt
				else
					local message = tostring(err)
					if message == "__mock_stop__" then
						-- Never swallow the harness stop signal.
						error(err, 0)
					end
					loop.errors = loop.errors + 1
					loop.consecutiveErrors = (loop.consecutiveErrors or 0) + 1
					loop.lastError = message
					loop.lastErrorAt = finishedAt
					note(loop, "error", message)
					if finishedAt - (loop.lastReportAt or -math.huge) >= REPORT_INTERVAL then
						loop.lastReportAt = finishedAt
						report("loop " .. loop.name .. ": " .. message)
					end
				end
				task.wait(loop.interval)
			end
		end)
	end

	-- One supervisor pass. Exported so the tests and a manual UI check can
	-- run the same logic the supervisor thread runs.
	Watchdog.supervise = function()
		local result = { restarted = {}, disabled = {}, recovered = {} }
		local settings = getSettings()
		local enabled = settings == nil or settings.Watchdog ~= false
		if not enabled then
			return result
		end
		local timeout = 5
		if settings and type(settings.WatchdogTimeout) == "number" then
			timeout = math.clamp(settings.WatchdogTimeout, 2, 60)
		end
		local limit = restartLimit(settings)
		local errLimit = errorLimit(settings)
		local backoff = settings ~= nil and settings.WatchdogBackoff == true
		local backoffMax = 30
		if settings and type(settings.WatchdogBackoffMax) == "number" then
			backoffMax = math.clamp(settings.WatchdogBackoffMax, 2, 120)
		end
		local autoRecover = settings ~= nil and settings.WatchdogAutoRecover == true
		local recoverDelay = 60
		if settings and type(settings.WatchdogRecoverDelay) == "number" then
			recoverDelay = math.clamp(settings.WatchdogRecoverDelay, 5, 600)
		end
		local current = now()
		local restarted = {}
		for _, name in ipairs(state.order) do
			local loop = state.loops[name]
			if loop then
				if loop.disabled then
					if autoRecover and loop.disabledAt ~= nil and (current - loop.disabledAt) >= recoverDelay then
						loop.disabled = false
						loop.stopped = false
						loop.restarts = 0
						loop.stalled = false
						loop.disabledAt = nil
						loop.nextRestartAt = nil
						loop.recoverCount = (loop.recoverCount or 0) + 1
						loop.recoveredAt = current
						state.disabled = math.max(0, state.disabled - 1)
						state.recoveries = state.recoveries + 1
						note(loop, "recover", "auto")
						report("watchdog recovered loop " .. loop.name .. " after the restart limit")
						startLoop(loop)
						table.insert(result.recovered, loop.name)
					end
				elseif not loop.stopped and loop.generation > 0 then
					local lastSign = loop.lastBeat
					if lastSign == nil then
						lastSign = loop.createdAt
					end
					-- A loop with a long interval gets a little extra room so
					-- it is not treated as stalled while it is only sleeping.
					local effectiveTimeout = math.max(timeout, (tonumber(loop.interval) or 0) * 2 + 1)
					local stalled = lastSign ~= nil and (current - lastSign) > effectiveTimeout
					local consecutiveErrors = tonumber(loop.consecutiveErrors) or 0
					if errLimit > 0 and consecutiveErrors >= errLimit then
						-- Error limit reached: the loop fails over and over, so it
						-- is disabled with the same bookkeeping as the restart
						-- limit instead of being restarted forever.
						loop.disabled = true
						loop.stopped = true
						loop.alive = false
						loop.stalled = true
						loop.disabledAt = current
						loop.nextRestartAt = nil
						loop.generation = loop.generation + 1
						loop.lastRestartAt = current
						state.disabled = state.disabled + 1
						note(loop, "disable", "after " .. tostring(consecutiveErrors) .. " errors in a row")
						report("watchdog disabled loop " .. loop.name .. " after " .. tostring(consecutiveErrors) .. " errors in a row")
						table.insert(result.disabled, loop.name)
					elseif loop.nextRestartAt ~= nil then
						-- A delayed restart is pending. It runs once when the
						-- backoff expires; a loop that beats again before that
						-- cancels the pending restart.
						if not stalled then
							loop.nextRestartAt = nil
						elseif current >= loop.nextRestartAt then
							loop.restarts = loop.restarts + 1
							loop.stalled = true
							loop.lastRestartAt = current
							loop.nextRestartAt = nil
							state.restarts = state.restarts + 1
							if current - (loop.lastReportAt or -math.huge) >= REPORT_INTERVAL then
								loop.lastReportAt = current
								report("watchdog restarted stalled loop " .. loop.name)
							end
							note(loop, "restart", "attempt " .. tostring(loop.restarts))
							loop.started = true
							startLoop(loop)
							table.insert(restarted, loop)
							table.insert(result.restarted, loop.name)
						end
					elseif stalled then
						if limit > 0 and loop.restarts >= limit then
							-- Restart limit reached: stop supervising this loop
							-- instead of restarting it forever.
							loop.disabled = true
							loop.stopped = true
							loop.alive = false
							loop.stalled = true
							loop.disabledAt = current
							loop.nextRestartAt = nil
							loop.generation = loop.generation + 1
							loop.lastRestartAt = current
							state.disabled = state.disabled + 1
							note(loop, "disable", "after " .. tostring(loop.restarts) .. " restarts")
							report("watchdog disabled loop " .. loop.name .. " after " .. tostring(loop.restarts) .. " restarts")
							table.insert(result.disabled, loop.name)
						else
							local nextRestart = loop.restarts + 1
							local delay = 0
							if backoff and nextRestart >= 2 then
								local exponent = math.min(nextRestart - 2, 6)
								delay = math.min(backoffMax, 2 ^ exponent)
							end
							if delay > 0 then
								-- Backoff: schedule the restart and start the loop again
								-- when the delay ends.
								loop.stalled = true
								loop.nextRestartAt = current + delay
								note(loop, "backoff", "restart " .. tostring(nextRestart) .. " in " .. tostring(delay) .. " s")
							else
								loop.restarts = nextRestart
								loop.stalled = true
								loop.lastRestartAt = current
								state.restarts = state.restarts + 1
								loop.nextRestartAt = nil
								if current - (loop.lastReportAt or -math.huge) >= REPORT_INTERVAL then
									loop.lastReportAt = current
									report("watchdog restarted stalled loop " .. loop.name)
								end
								note(loop, "restart", "attempt " .. tostring(loop.restarts))
								loop.started = true
								startLoop(loop)
								table.insert(restarted, loop)
								table.insert(result.restarted, loop.name)
							end
						end
					end
				end
			end
		end
		for _, loop in ipairs(restarted) do
			alertStall(loop, current)
		end
		return result
	end

	local function hasWork(settings)
		local autoRecover = settings ~= nil and settings.WatchdogAutoRecover == true
		for _, name in ipairs(state.order) do
			local loop = state.loops[name]
			if loop then
				if loop.disabled then
					if autoRecover then
						return true
					end
				elseif not loop.stopped and loop.generation > 0 then
					return true
				end
			end
		end
		return false
	end

	local function ensureSupervisor()
		if supervisorStarted then
			return
		end
		supervisorStarted = true
		state.supervisor = true
		supervisorToken = supervisorToken + 1
		local token = supervisorToken
		task.spawn(function()
			while token == supervisorToken and isRunning() do
				task.wait(1)
				if token ~= supervisorToken or not isRunning() then
					break
				end
				local ok, err = pcall(Watchdog.supervise)
				if not ok then
					local message = tostring(err)
					if message == "__mock_stop__" then
						error(err, 0)
					end
					local current = now()
					if current - (state.lastSupervisorErrorAt or -math.huge) >= SUPERVISOR_ERROR_INTERVAL then
						state.lastSupervisorErrorAt = current
						report("watchdog supervisor: " .. message)
					end
				end
				if not hasWork(getSettings()) then
					break
				end
			end
			if token == supervisorToken then
				-- The suite stopped, or no loop needs supervision anymore.
				supervisorStarted = false
				state.supervisor = false
			end
		end)
	end

	local function recoverLoop(loop, reason)
		local wasDisabled = loop.disabled == true
		if wasDisabled then
			loop.disabled = false
			state.disabled = math.max(0, state.disabled - 1)
		end
		loop.stopped = false
		loop.restarts = 0
		loop.stalled = false
		loop.disabledAt = nil
		loop.nextRestartAt = nil
		loop.recoverCount = (loop.recoverCount or 0) + 1
		loop.recoveredAt = now()
		state.recoveries = state.recoveries + 1
		note(loop, "recover", reason or "manual")
		startLoop(loop)
	end

	state.order = {}

	-- Starts (or replaces) a supervised loop. Returns the loop name.
	Watchdog.spawn = function(name, interval, fn)
		if type(fn) ~= "function" then
			return nil
		end
		interval = tonumber(interval) or 1
		if interval ~= interval then
			interval = 1
		end
		interval = math.clamp(interval, 0, 3600)
		name = tostring(name or ("loop" .. tostring(#state.order + 1)))

		local loop = state.loops[name]
		if loop then
			-- Replace: invalidate the old generation first.
			local wasDisabled = loop.disabled == true
			loop.generation = loop.generation + 1
			loop.fn = fn
			loop.interval = interval
			loop.stopped = false
			loop.stalled = false
			loop.disabled = false
			loop.disabledAt = nil
			loop.nextRestartAt = nil
			loop.alive = false
			loop.running = false
			loop.createdAt = now()
			loop.lastBeat = nil
			if wasDisabled then
				-- An explicit respawn gives a disabled loop a fresh budget.
				loop.restarts = 0
				state.disabled = math.max(0, state.disabled - 1)
				note(loop, "enable", "respawn")
			else
				note(loop, "respawn", "interval " .. tostring(interval))
			end
			startLoop(loop)
			ensureSupervisor()
			return name
		end

		loop = {
			name = name,
			interval = interval,
			fn = fn,
			runs = 0,
			errors = 0,
			restarts = 0,
			recoverCount = 0,
			alive = false,
			running = false,
			stopped = false,
			stalled = false,
			disabled = false,
			generation = 0,
			createdAt = now(),
			lastBeat = nil,
			lastRun = 0,
			lastDuration = 0,
			lastError = nil,
			lastErrorAt = nil,
			lastSuccessAt = nil,
			consecutiveErrors = 0,
			lastRestartAt = nil,
			lastReportAt = nil,
			disabledAt = nil,
			nextRestartAt = nil,
			recoveredAt = nil,
			history = {},
		}
		state.loops[name] = loop
		table.insert(state.order, name)
		note(loop, "spawn", "interval " .. tostring(interval))
		startLoop(loop)
		ensureSupervisor()
		return name
	end

	Watchdog.stop = function(name)
		local loop = state.loops[name]
		if not loop then
			return false
		end
		if not loop.stopped then
			note(loop, "stop")
		end
		loop.stopped = true
		loop.alive = false
		loop.generation = loop.generation + 1
		return true
	end

	Watchdog.stopAll = function()
		for _, name in ipairs(state.order) do
			local loop = state.loops[name]
			if loop then
				loop.stopped = true
				loop.alive = false
				loop.generation = loop.generation + 1
			end
		end
		-- Stop the supervisor thread as well, so no idle thread stays behind
		-- after the suite has stopped.
		if supervisorStarted or state.supervisor then
			supervisorStarted = false
			state.supervisor = false
			supervisorToken = supervisorToken + 1
		end
		pushEvent("stopAll", nil, tostring(#state.order) .. " loops")
	end

	-- Restarts disabled or dead loops on demand. Returns the count and the
	-- list of loop names that were started again. A loop stopped on purpose
	-- with Watchdog.stop() stays stopped.
	Watchdog.recover = function(name)
		local names = {}
		if name ~= nil then
			local loop = state.loops[tostring(name)]
			if loop and (loop.disabled or (not loop.stopped and not loop.alive)) then
				recoverLoop(loop, "manual")
				ensureSupervisor()
				table.insert(names, loop.name)
			end
		else
			for _, loopName in ipairs(state.order) do
				local loop = state.loops[loopName]
				if loop and (loop.disabled or (not loop.stopped and not loop.alive)) then
					recoverLoop(loop, "manual")
					table.insert(names, loop.name)
				end
			end
			if #names > 0 then
				ensureSupervisor()
			end
		end
		return #names, names
	end

	Watchdog.isAlive = function(name)
		local loop = state.loops[name]
		return loop ~= nil and loop.alive == true and loop.stopped ~= true and loop.disabled ~= true
	end

	Watchdog.running = function()
		return supervisorStarted == true and state.supervisor == true
	end

	-- Newest first copy of the recorded events of one loop.
	Watchdog.history = function(name, limit)
		local loop = state.loops[tostring(name or "")]
		if not loop or type(loop.history) ~= "table" then
			return {}
		end
		return newestFirst(loop.history, limit)
	end

	-- Newest first copy of the global watchdog event ring.
	Watchdog.events = function(limit)
		return newestFirst(state.events.list(), limit)
	end

	Watchdog.health = function()
		local settings = getSettings()
		local timeout = 5
		if settings and type(settings.WatchdogTimeout) == "number" then
			timeout = math.clamp(settings.WatchdogTimeout, 2, 60)
		end
		local current = now()
		local out = {
			total = 0,
			alive = 0,
			stalled = 0,
			disabled = 0,
			backoff = 0,
			erroring = 0,
			stopped = 0,
			restarts = state.restarts,
			recoveries = state.recoveries,
			healthy = true,
			loops = {},
		}
		for _, name in ipairs(state.order) do
			local loop = state.loops[name]
			if loop then
				out.total = out.total + 1
				local alive = loop.alive == true and loop.stopped ~= true and loop.disabled ~= true
				local lastSign = loop.lastBeat or loop.createdAt
				local effectiveTimeout = math.max(timeout, (tonumber(loop.interval) or 0) * 2 + 1)
				local stalled = alive and lastSign ~= nil and (current - lastSign) > effectiveTimeout
				local inBackoff = alive and loop.nextRestartAt ~= nil and current < loop.nextRestartAt
				local erroring = alive and (loop.consecutiveErrors or 0) >= 3
				local status = "ok"
				if loop.disabled then
					status = "disabled"
					out.disabled = out.disabled + 1
				elseif not alive then
					if loop.stopped then
						status = "stopped"
						out.stopped = out.stopped + 1
					else
						status = "dead"
					end
				elseif stalled then
					out.stalled = out.stalled + 1
					if inBackoff then
						status = "backoff"
						out.backoff = out.backoff + 1
					else
						status = "stalled"
					end
				elseif erroring then
					status = "erroring"
					out.erroring = out.erroring + 1
				end
				if alive then
					out.alive = out.alive + 1
				end
				table.insert(out.loops, {
					name = loop.name,
					status = status,
					alive = alive,
					errors = loop.errors,
					consecutiveErrors = loop.consecutiveErrors or 0,
					restarts = loop.restarts,
					recoveries = loop.recoverCount or 0,
					lastBeatAgo = lastSign and (current - lastSign) or nil,
				})
			end
		end
		out.healthy = out.disabled == 0 and out.stalled == 0 and out.erroring == 0
		return out
	end

	Watchdog.summary = function()
		local health = Watchdog.health()
		return string.format(
			"watchdog: %d/%d loops alive, %d stalled, %d disabled, %d erroring, %d restarts, %d recoveries",
			health.alive,
			health.total,
			health.stalled,
			health.disabled,
			health.erroring,
			health.restarts,
			health.recoveries
		)
	end

	Watchdog.stats = function()
		local out = {}
		local current = now()
		for _, name in ipairs(state.order) do
			local loop = state.loops[name]
			if loop then
				table.insert(out, {
					name = loop.name,
					interval = loop.interval,
					runs = loop.runs,
					errors = loop.errors,
					restarts = loop.restarts,
					recoveries = loop.recoverCount or 0,
					consecutiveErrors = loop.consecutiveErrors or 0,
					lastRunAgo = loop.lastBeat and (current - loop.lastBeat) or -1,
					lastDuration = loop.lastDuration,
					alive = loop.alive == true and loop.stopped ~= true and loop.disabled ~= true,
					stalled = loop.stalled == true,
					disabled = loop.disabled == true,
					lastRestartAt = loop.lastRestartAt,
					lastError = loop.lastError,
					historyCount = type(loop.history) == "table" and #loop.history or 0,
				})
			end
		end
		return out
	end

	return Watchdog
end
