--[[
	AOTR Suite :: Diagnostics
	Collects what happened during the boot so the user can see it.

	Some executors swallow print output, so the report is shown inside the
	interface, written to a log file and pushed to the screen as a toast.

	A small ring buffer keeps the most recent log lines for the in-UI
	console, and the remote call history recorded by the Remotes module is
	exposed through `remoteLog` for the remote logger view.

	Cycle 3 additions:
		- error grouping and optional grouped report (Diagnostics.errorGroups,
		  DiagnosticsGroupErrors)
		- optional automatic report export when the same error repeats
		  (DiagnosticsAutoExport, DiagnosticsAutoExportAfter)
		- debug console command evaluation (Diagnostics.command, DebugConsole)
		- remote logger filter, stats and top actions (RemoteLogFilter)
		- richer state inspector with health line, filter and line cap
		  (InspectMaxLines)
		- session health summary (Diagnostics.health, Diagnostics.summary)
]]

return function(Ctx)
	local Util = Ctx.Util
	local Diagnostics = {}

	Diagnostics.state = {
		source = nil,
		loader = nil,
		interface = nil,
		remotes = false,
		postRemote = false,
		getRemote = false,
		gameId = nil,
		placeId = nil,
		player = nil,
		executor = nil,
		version = nil,
		startedAt = Util.now(),
		errors = {},
		errorGroups = {},
		crashCount = 0,
		autoExports = 0,
		lastExportPath = nil,
		commandHistory = {},
	}

	local LOG_CAPACITY = 200
	local BUFFER_MIN = 100
	local BUFFER_MAX = 2000
	local ERROR_CAPACITY = 100
	local COMMAND_HISTORY_CAPACITY = 50

	local logs = nil
	local groupByMessage = {}

	-- Builds a fresh ring with the given capacity and copies the newest
	-- entries of the previous ring into it, oldest first.
	local function buildLogs(capacity, previous)
		local ring
		if Ctx.Core and type(Ctx.Core.ring) == "function" then
			ring = Ctx.Core.ring(capacity)
		end
		if type(ring) ~= "table" or type(ring.push) ~= "function" or type(ring.list) ~= "function" then
			local items = {}
			ring = {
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
				clear = function()
					items = {}
				end,
				count = function()
					return #items
				end,
			}
		end
		if type(previous) == "table" then
			local startIndex = #previous - capacity + 1
			if startIndex < 1 then
				startIndex = 1
			end
			for index = startIndex, #previous do
				ring.push(previous[index])
			end
		end
		return ring
	end

	local function clampBuffer(value)
		local capacity = math.floor(tonumber(value) or LOG_CAPACITY)
		if capacity ~= capacity or capacity < BUFFER_MIN then
			capacity = BUFFER_MIN
		elseif capacity > BUFFER_MAX then
			capacity = BUFFER_MAX
		end
		return capacity
	end

	logs = buildLogs(LOG_CAPACITY, nil)

	Diagnostics.logs = logs
	Diagnostics.state.bufferCapacity = LOG_CAPACITY

	-- Reads one key from the live config, with a fallback when the config
	-- or the key is missing. Never throws.
	local function configValue(key, fallback)
		local ok, value = pcall(function()
			return Ctx.Config.Get()[key]
		end)
		if ok and value ~= nil then
			return value
		end
		return fallback
	end

	-- Resizes the in-UI log ring while keeping the newest lines.
	Diagnostics.setBuffer = function(capacity)
		local wanted = clampBuffer(capacity)
		if wanted == Diagnostics.state.bufferCapacity then
			return wanted
		end
		local previous = logs.list()
		logs = buildLogs(wanted, previous)
		Diagnostics.logs = logs
		Diagnostics.state.bufferCapacity = wanted
		return wanted
	end

	-- Applies the DiagnosticsBuffer setting when it is present.
	local function syncBuffer()
		local ok, settings = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(settings) == "table" and settings.DiagnosticsBuffer ~= nil then
			local wanted = clampBuffer(settings.DiagnosticsBuffer)
			if wanted ~= Diagnostics.state.bufferCapacity then
				Diagnostics.setBuffer(wanted)
			end
		end
	end

	local function debugEnabled()
		local ok, enabled = pcall(function()
			return Ctx.Config.Get().DebugLogging == true
		end)
		return ok and enabled == true
	end

	Diagnostics.set = function(key, value)
		Diagnostics.state[key] = value
		return value
	end

	-- Timestamped entry in the in-memory log ring.
	Diagnostics.log = function(level, message)
		syncBuffer()
		if message == nil then
			message = level
			level = "INFO"
		end
		level = string.upper(tostring(level or "INFO"))
		local stamp = Util.formatDuration(math.max(0, Util.now() - Diagnostics.state.startedAt))
		local line = string.format("[%s] %s %s", stamp, level, tostring(message))
		logs.push(line)
		if level == "ERROR" then
			Util.warn(tostring(message))
		elseif level == "WARN" then
			if debugEnabled() then
				Util.warn(tostring(message))
			end
		elseif debugEnabled() then
			Util.log(tostring(message))
		end
		return line
	end

	-- Records an error in the raw error list, in the grouped list and in
	-- the log ring. When automatic export is enabled, a group that reaches
	-- its repeat threshold writes one report file.
	local function maybeAutoExport(group)
		if configValue("DiagnosticsAutoExport", false) ~= true then
			return
		end
		if group.exported == true then
			return
		end
		local threshold = math.floor(tonumber(configValue("DiagnosticsAutoExportAfter", 3)) or 3)
		if threshold ~= threshold or threshold < 2 then
			threshold = 2
		elseif threshold > 50 then
			threshold = 50
		end
		if group.count < threshold then
			return
		end
		if type(Diagnostics.export) ~= "function" then
			return
		end
		group.exported = true
		local okExport, path = pcall(Diagnostics.export)
		if okExport and type(path) == "string" and path ~= "" then
			Diagnostics.state.autoExports = Diagnostics.state.autoExports + 1
			Diagnostics.state.lastExportPath = path
		else
			-- Try again on the next repeat when the export did not work.
			group.exported = false
		end
	end

	Diagnostics.error = function(message)
		message = tostring(message)
		local state = Diagnostics.state
		local current = Util.now()
		table.insert(state.errors, message)
		if #state.errors > ERROR_CAPACITY then
			table.remove(state.errors, 1)
		end
		state.crashCount = state.crashCount + 1
		local group = groupByMessage[message]
		if group then
			group.count = group.count + 1
			group.lastAt = current
		else
			group = {
				message = message,
				count = 1,
				firstAt = current,
				lastAt = current,
				exported = false,
			}
			groupByMessage[message] = group
			table.insert(state.errorGroups, group)
			if #state.errorGroups > ERROR_CAPACITY then
				local removed = table.remove(state.errorGroups, 1)
				if removed then
					groupByMessage[removed.message] = nil
				end
			end
		end
		Diagnostics.log("ERROR", message)
		-- The auto export is best effort and must never throw from error().
		pcall(maybeAutoExport, group)
		return message
	end

	-- Copies of the grouped errors, most frequent first.
	Diagnostics.errorGroups = function()
		local out = {}
		for _, group in ipairs(Diagnostics.state.errorGroups) do
			table.insert(out, {
				message = group.message,
				count = group.count,
				firstAt = group.firstAt,
				lastAt = group.lastAt,
				exported = group.exported == true,
			})
		end
		table.sort(out, function(a, b)
			if a.count == b.count then
				return (a.firstAt or 0) < (b.firstAt or 0)
			end
			return a.count > b.count
		end)
		return out
	end

	local function matchesLogFilter(line, filter)
		if filter == nil then
			return true
		end
		local text = tostring(filter)
		if text == "" then
			return true
		end
		local upper = string.upper(text)
		if upper == "ALL" then
			return true
		end
		if upper == "INFO" or upper == "WARN" or upper == "ERROR" or upper == "DEBUG" then
			return string.find(line, " " .. upper .. " ", 1, true) ~= nil
		end
		return string.find(string.lower(line), string.lower(text), 1, true) ~= nil
	end

	-- Newest last, so the console can print the list in order. An optional
	-- filter keeps only lines of one level (INFO, WARN, ERROR) or lines
	-- that contain the given text.
	Diagnostics.recentLogs = function(limit, filter)
		limit = tonumber(limit) or 40
		if limit < 1 then
			return {}
		end
		local all = logs.list()
		local out = {}
		for index = #all, 1, -1 do
			if #out >= limit then
				break
			end
			if matchesLogFilter(all[index], filter) then
				table.insert(out, 1, all[index])
			end
		end
		return out
	end

	-- Newest first, formatted lines from the remote call history. The
	-- optional filter is either a text substring or a table with the
	-- fields kind ("get"/"post"), ok (boolean) and contains (text). When
	-- no filter is passed, the RemoteLogFilter setting is applied.
	Diagnostics.remoteLog = function(limit, filter)
		limit = tonumber(limit) or 20
		if limit < 1 then
			return {}
		end
		local remotes = Ctx.Remotes
		if not remotes or type(remotes.history) ~= "function" then
			return {}
		end
		local filterTable = type(filter) == "table" and filter or nil
		local filterText = nil
		if filterTable then
			if filterTable.contains ~= nil then
				local value = tostring(filterTable.contains)
				if value ~= "" then
					filterText = string.lower(value)
				end
			end
		elseif type(filter) == "string" then
			if filter ~= "" then
				filterText = string.lower(filter)
			end
		elseif filter == nil then
			local wanted = configValue("RemoteLogFilter", "")
			if type(wanted) == "string" and wanted ~= "" then
				filterText = string.lower(wanted)
			end
		end
		local kindWanted = nil
		if filterTable and filterTable.kind ~= nil then
			kindWanted = string.lower(tostring(filterTable.kind))
		end
		local okWanted = nil
		if filterTable and filterTable.ok ~= nil then
			okWanted = filterTable.ok == true
		end
		local filtered = filterText ~= nil or kindWanted ~= nil or okWanted ~= nil
		local fetch = limit
		if filtered then
			fetch = math.max(limit * 5, 200)
		end
		local ok, entries = pcall(remotes.history, fetch)
		if not ok or type(entries) ~= "table" then
			return {}
		end
		local out = {}
		for _, entry in ipairs(entries) do
			if #out >= limit then
				break
			end
			if type(entry) == "table" then
				local kind = tostring(entry.kind or "?")
				local stamp = Util.formatDuration(math.max(0, Util.now() - (tonumber(entry.at) or Util.now())))
				local line = string.format("-%s %s %s %s", stamp, kind, entry.ok == true and "ok" or "fail", tostring(entry.summary or ""))
				local include = true
				if kindWanted ~= nil and string.lower(kind) ~= kindWanted then
					include = false
				end
				if include and okWanted ~= nil and (entry.ok == true) ~= okWanted then
					include = false
				end
				if include and filterText ~= nil and string.find(string.lower(line), filterText, 1, true) == nil then
					include = false
				end
				if include then
					table.insert(out, line)
				end
			end
		end
		return out
	end

	-- Summary of the recorded remote call history: totals, per kind counts
	-- and the five most frequent actions.
	Diagnostics.remoteStats = function()
		local out = { total = 0, ok = 0, failed = 0, kinds = {}, top = {}, tracked = 0 }
		local remotes = Ctx.Remotes
		if not remotes or type(remotes.history) ~= "function" then
			return out
		end
		local ok, entries = pcall(remotes.history, 500)
		if not ok or type(entries) ~= "table" then
			return out
		end
		local counts = {}
		for _, entry in ipairs(entries) do
			if type(entry) == "table" then
				out.tracked = out.tracked + 1
				if entry.ok == true then
					out.ok = out.ok + 1
				else
					out.failed = out.failed + 1
				end
				local kind = tostring(entry.kind or "?")
				out.kinds[kind] = (out.kinds[kind] or 0) + 1
				local action = entry.action
				if action == nil then
					action = string.match(tostring(entry.summary or ""), "^([%w_]+)%.")
				end
				action = tostring(action or entry.summary or "?")
				counts[action] = (counts[action] or 0) + 1
			end
		end
		out.total = out.tracked
		for action, count in pairs(counts) do
			table.insert(out.top, { action = action, count = count })
		end
		table.sort(out.top, function(a, b)
			if a.count == b.count then
				return a.action < b.action
			end
			return a.count > b.count
		end)
		while #out.top > 5 do
			table.remove(out.top)
		end
		return out
	end

	-- Clears the log ring and the remote history. Errors are kept unless
	-- `includeErrors` is true.
	Diagnostics.clear = function(includeErrors)
		logs.clear()
		local remotes = Ctx.Remotes
		if remotes and type(remotes.clearHistory) == "function" then
			pcall(remotes.clearHistory)
		end
		if includeErrors then
			Diagnostics.state.errors = {}
			Diagnostics.state.errorGroups = {}
			Diagnostics.state.crashCount = 0
			groupByMessage = {}
		end
		return true
	end

	------------------------------------------------------------------
	-- State inspector
	------------------------------------------------------------------

	local INSPECT_MODULES = {
		"Core",
		"Config",
		"Remotes",
		"Targets",
		"Stats",
		"Safety",
		"Farm",
		"Combat",
		"Reload",
		"CombatPro",
		"RaidSolver",
		"Shifter",
		"Economy",
		"AfkLoop",
		"MacroRecorder",
		"TaskSequencer",
		"Stealth",
		"Panic",
		"Optimizer",
		"Watchdog",
		"Visuals",
		"Telemetry",
	}

	local function formatValue(value, depth)
		local kind = type(value)
		if kind == "number" then
			if value ~= value then
				return "nan"
			end
			return tostring(math.floor(value * 100 + 0.5) / 100)
		elseif kind == "boolean" or kind == "nil" then
			return tostring(value)
		elseif kind == "string" then
			if #value > 32 then
				return string.format("%q", value:sub(1, 32) .. "...")
			end
			return string.format("%q", value)
		elseif kind == "table" then
			if depth <= 0 then
				return "{...}"
			end
			local parts = {}
			local count = 0
			for key, item in pairs(value) do
				count = count + 1
				if count > 6 then
					table.insert(parts, "...")
					break
				end
				if type(item) ~= "function" then
					table.insert(parts, tostring(key) .. "=" .. formatValue(item, depth - 1))
				end
			end
			return "{" .. table.concat(parts, ", ") .. "}"
		end
		return "<" .. kind .. ">"
	end

	-- Multi line snapshot of the live module states. Options:
	--   maxLines  line cap (default InspectMaxLines, then 80)
	--   filter    only modules whose name or text contains this text
	--   modules   explicit module name list
	Diagnostics.inspect = function(context, options)
		context = context or Ctx
		options = type(options) == "table" and options or {}
		local maxLines = math.floor(tonumber(options.maxLines) or tonumber(configValue("InspectMaxLines", 80)) or 80)
		if maxLines ~= maxLines or maxLines < 5 then
			maxLines = 5
		elseif maxLines > 500 then
			maxLines = 500
		end
		local filter = options.filter
		if filter ~= nil then
			filter = string.lower(tostring(filter))
			if filter == "" then
				filter = nil
			end
		end
		local moduleNames = options.modules
		if type(moduleNames) ~= "table" then
			moduleNames = INSPECT_MODULES
		end
		local lines = {}
		-- Watchdog health comes first when the context has one.
		local okWatchdog, watchdog = pcall(function()
			return context.Watchdog
		end)
		if okWatchdog and type(watchdog) == "table" and type(watchdog.summary) == "function" then
			local okSummary, summary = pcall(watchdog.summary)
			if okSummary and type(summary) == "string" and summary ~= "" then
				if filter == nil or string.find(string.lower(summary), filter, 1, true) ~= nil then
					table.insert(lines, "health: " .. summary)
				end
			end
		end
		for _, name in ipairs(moduleNames) do
			if #lines >= maxLines then
				table.insert(lines, "... (truncated)")
				break
			end
			local ok, module = pcall(function()
				return context[name]
			end)
			if ok and type(module) == "table" then
				local okState, state = pcall(function()
					return module.state
				end)
				if not okState then
					state = nil
				end
				if type(state) ~= "table" then
					local okSession, session = pcall(function()
						return module.session
					end)
					state = (okSession and type(session) == "table") and session or nil
				end
				if type(state) == "table" then
					local okText, text = pcall(function()
						return formatValue(state, 1)
					end)
					if okText then
						local line = name .. ": " .. tostring(text)
						local include = true
						if filter ~= nil then
							include = string.find(string.lower(tostring(name)), filter, 1, true) ~= nil
								or string.find(string.lower(line), filter, 1, true) ~= nil
						end
						if include then
							table.insert(lines, line)
						end
					end
				end
			end
		end
		return table.concat(lines, "\n")
	end

	------------------------------------------------------------------
	-- Executor detection
	------------------------------------------------------------------

	Diagnostics.detectExecutor = function()
		local names = {}
		local function check(flag, label)
			local ok, value = pcall(function()
				return flag and true or false
			end)
			if ok and value then
				table.insert(names, label)
			end
		end
		check(syn, "Synapse")
		check(fluxus, "Fluxus")
		check(krnl, "Krnl")
		check(delta, "Delta")
		if getexecutorname then
			local ok, name = pcall(getexecutorname)
			if ok and type(name) == "string" and name ~= "" then
				table.insert(names, name)
			end
		end
		if identifier then
			local ok, name = pcall(identifier)
			if ok and type(name) == "string" and name ~= "" then
				table.insert(names, name)
			end
		end
		return table.concat(names, ", ")
	end

	------------------------------------------------------------------
	-- Report
	------------------------------------------------------------------

	Diagnostics.report = function()
		local state = Diagnostics.state
		local lines = {}
		local function add(label, value)
			table.insert(lines, string.format("%s: %s", label, tostring(value)))
		end

		add("executor", state.executor ~= "" and state.executor or "unknown")
		add("game id", state.gameId or "?")
		add("place id", state.placeId or "?")
		add("player", state.player or "?")
		add("source", state.source or "?")
		add("interface", state.interface or "?")
		add("POST remote", state.postRemote and "found" or "missing")
		add("GET remote", state.getRemote and "found" or "missing")
		add("config profile", state.profile or "?")
		add("version", state.version or "?")
		add("uptime", Util.formatDuration(math.max(0, Util.now() - state.startedAt)))

		if #state.errors > 0 then
			table.insert(lines, "")
			table.insert(lines, "errors:")
			if configValue("DiagnosticsGroupErrors", false) == true then
				for _, group in ipairs(Diagnostics.errorGroups()) do
					local suffix = group.count > 1 and (" (x" .. tostring(group.count) .. ")") or ""
					table.insert(lines, "- " .. group.message .. suffix)
				end
			else
				for _, message in ipairs(state.errors) do
					table.insert(lines, "- " .. message)
				end
			end
		end

		return table.concat(lines, "\n")
	end

	------------------------------------------------------------------
	-- Health summary
	------------------------------------------------------------------

	Diagnostics.health = function()
		local state = Diagnostics.state
		local remote = Diagnostics.remoteStats()
		return {
			healthy = #state.errors == 0,
			errors = #state.errors,
			uniqueErrors = #state.errorGroups,
			crashCount = state.crashCount,
			autoExports = state.autoExports,
			lastExportPath = state.lastExportPath,
			bufferUsed = logs.count(),
			bufferCapacity = state.bufferCapacity,
			uptime = math.max(0, Util.now() - state.startedAt),
			remote = remote,
		}
	end

	Diagnostics.summary = function()
		local health = Diagnostics.health()
		return string.format(
			"diagnostics: %s | errors %d (%d unique) | buffer %d/%d | remote %d calls (%d failed) | uptime %s",
			health.healthy and "healthy" or "errors",
			health.errors,
			health.uniqueErrors,
			health.bufferUsed,
			health.bufferCapacity,
			health.remote.total,
			health.remote.failed,
			Util.formatDuration(health.uptime)
		)
	end

	------------------------------------------------------------------
	-- Debug console
	------------------------------------------------------------------

	local CONSOLE_HELP = table.concat({
		"debug console commands:",
		"  help                 this list",
		"  report               full diagnostics report",
		"  health               diagnostics and watchdog health lines",
		"  inspect [module]     state inspector (optionally one module)",
		"  logs [n] [filter]    recent log lines (n default 10)",
		"  errors               grouped error list",
		"  remote [n]           recent remote calls (RemoteLogFilter applies)",
		"  modules              modules with inspectable state",
		"  get <Setting>        read one config value",
		"  stats                session statistics snapshot",
		"  buffer <n>           resize the log ring (100 to 2000)",
		"  clear [all]          clear the log and remote history",
		"  export               write the report file",
		"  watchdog             watchdog health summary",
	}, "\n")

	local function consoleModules(context)
		local names = {}
		for _, name in ipairs(INSPECT_MODULES) do
			local ok, module = pcall(function()
				return context[name]
			end)
			if ok and type(module) == "table" then
				table.insert(names, name)
			end
		end
		return names
	end

	local function consoleFormat(value)
		if type(value) == "table" then
			return formatValue(value, 1)
		end
		return tostring(value)
	end

	-- Runs one read only debug console command and returns ok, text. The
	-- console is enabled with the DebugConsole setting.
	Diagnostics.command = function(text)
		local trimmed = string.match(tostring(text or ""), "^%s*(.-)%s*$")
		if trimmed == "" then
			return false, "type a command, try: help"
		end
		if configValue("DebugConsole", false) ~= true then
			return false, "the debug console is off (turn on DebugConsole)"
		end
		local state = Diagnostics.state
		table.insert(state.commandHistory, trimmed)
		while #state.commandHistory > COMMAND_HISTORY_CAPACITY do
			table.remove(state.commandHistory, 1)
		end
		local name, rest = string.match(trimmed, "^(%S+)%s*(.-)$")
		name = string.lower(tostring(name or ""))
		rest = tostring(rest or "")
		if name == "help" then
			return true, CONSOLE_HELP
		elseif name == "report" then
			return true, Diagnostics.report()
		elseif name == "health" or name == "summary" then
			local lines = { Diagnostics.summary() }
			local watchdog = Ctx.Watchdog
			if type(watchdog) == "table" and type(watchdog.summary) == "function" then
				local okSummary, summary = pcall(watchdog.summary)
				if okSummary and type(summary) == "string" and summary ~= "" then
					table.insert(lines, summary)
				end
			end
			return true, table.concat(lines, "\n")
		elseif name == "watchdog" then
			local watchdog = Ctx.Watchdog
			if type(watchdog) ~= "table" or type(watchdog.summary) ~= "function" then
				return false, "the watchdog is not available"
			end
			local okSummary, summary = pcall(watchdog.summary)
			if not okSummary then
				return false, "the watchdog summary failed: " .. tostring(summary)
			end
			return true, tostring(summary)
		elseif name == "inspect" then
			if rest == "" then
				local text = Diagnostics.inspect(Ctx)
				return true, text ~= "" and text or "(no state)"
			end
			local moduleName = string.match(rest, "^(%S+)")
			local text = Diagnostics.inspect(Ctx, { filter = moduleName })
			if text == "" then
				return false, "no inspectable state for: " .. tostring(moduleName)
			end
			return true, text
		elseif name == "logs" then
			local count, filter = string.match(rest, "^(%d+)%s*(.-)$")
			count = tonumber(count) or 10
			if filter == "" then
				filter = nil
			end
			local entries = Diagnostics.recentLogs(count, filter)
			return true, #entries > 0 and table.concat(entries, "\n") or "(no log lines)"
		elseif name == "errors" then
			local groups = Diagnostics.errorGroups()
			if #groups == 0 then
				return true, "(no errors)"
			end
			local lines = {}
			for _, group in ipairs(groups) do
				local suffix = group.count > 1 and (" (x" .. tostring(group.count) .. ")") or ""
				table.insert(lines, "- " .. group.message .. suffix)
			end
			return true, table.concat(lines, "\n")
		elseif name == "remote" then
			local count = tonumber(string.match(rest, "^(%d+)")) or 10
			local entries = Diagnostics.remoteLog(count)
			return true, #entries > 0 and table.concat(entries, "\n") or "(no remote calls)"
		elseif name == "modules" then
			local names = consoleModules(Ctx)
			return true, #names > 0 and table.concat(names, ", ") or "(no modules)"
		elseif name == "get" then
			local key = string.match(rest, "^(%S+)")
			if not key then
				return false, "usage: get <Setting>"
			end
			local config = Ctx.Config
			if type(config) ~= "table" or type(config.Get) ~= "function" then
				return false, "the config is not available"
			end
			local okGet, settings = pcall(config.Get)
			if not okGet or type(settings) ~= "table" then
				return false, "the config could not be read"
			end
			if type(config.DEFAULTS) == "table" and config.DEFAULTS[key] == nil then
				return false, "unknown setting: " .. tostring(key)
			end
			if settings[key] == nil then
				return false, "unknown setting: " .. tostring(key)
			end
			return true, key .. " = " .. consoleFormat(settings[key])
		elseif name == "stats" then
			local stats = Ctx.Stats
			if type(stats) ~= "table" then
				return false, "the stats module is not available"
			end
			local snapshot = nil
			if type(stats.snapshot) == "function" then
				local okSnap, value = pcall(stats.snapshot)
				if okSnap then
					snapshot = value
				end
			end
			if snapshot == nil then
				snapshot = stats.session or stats.state
			end
			if type(snapshot) ~= "table" then
				return false, "no statistics are collected yet"
			end
			return true, formatValue(snapshot, 1)
		elseif name == "buffer" then
			local size = tonumber(string.match(rest, "^(%d+)"))
			if not size then
				return false, "usage: buffer <lines>"
			end
			local applied = Diagnostics.setBuffer(size)
			return true, "log buffer: " .. tostring(applied) .. " lines"
		elseif name == "clear" then
			local lowered = string.lower(rest)
			local includeErrors = lowered == "all" or lowered == "errors"
			Diagnostics.clear(includeErrors)
			return true, includeErrors and "console and errors cleared" or "console cleared (errors kept)"
		elseif name == "export" then
			local path = Diagnostics.export()
			if type(path) == "string" and path ~= "" then
				return true, "report saved: " .. path
			end
			return false, "the report could not be exported"
		end
		return false, "unknown command: " .. tostring(name) .. " (try help)"
	end

	------------------------------------------------------------------
	-- Output channels
	------------------------------------------------------------------

	-- The toast is the most visible channel, it shows up on the screen
	-- even when the console stays empty.
	Diagnostics.toast = function(title, content, duration)
		pcall(function()
			game:GetService("StarterGui"):SetCore("SendNotification", {
				Title = tostring(title),
				Text = tostring(content),
				Duration = duration or 6,
			})
		end)
	end

	-- Writes the report next to the executor files when it is possible.
	Diagnostics.writeLog = function()
		if type(writefile) ~= "function" then
			return false
		end
		local ok = pcall(function()
			local recent = Diagnostics.recentLogs(40)
			local text = Diagnostics.report()
			if #recent > 0 then
				text = text .. "\n\nrecent log:\n" .. table.concat(recent, "\n")
			end
			writefile("AOTR_boot_log.txt", text)
		end)
		return ok
	end

	-- Writes the full report and the recent log into AOTRSuite/logs with a
	-- timestamp in the name, so repeated exports never overwrite each other.
	Diagnostics.export = function()
		if type(writefile) ~= "function" then
			return false
		end
		local okDate, stamp = pcall(function()
			return os.date("%Y%m%d-%H%M%S")
		end)
		if not okDate or type(stamp) ~= "string" or stamp == "" then
			stamp = tostring(math.floor(Util.now()))
		end
		if type(makefolder) == "function" then
			pcall(makefolder, "AOTRSuite")
			pcall(makefolder, "AOTRSuite/logs")
		end
		local path = "AOTRSuite/logs/report-" .. stamp .. ".txt"
		if type(isfile) == "function" then
			local suffix = 2
			while suffix <= 100 do
				local okExists, exists = pcall(isfile, path)
				if not okExists or exists ~= true then
					break
				end
				path = "AOTRSuite/logs/report-" .. stamp .. "-" .. tostring(suffix) .. ".txt"
				suffix = suffix + 1
			end
		end
		local recent = Diagnostics.recentLogs(80)
		local text = Diagnostics.report()
		if #recent > 0 then
			text = text .. "\n\nrecent log:\n" .. table.concat(recent, "\n")
		end
		local ok = pcall(writefile, path, text)
		if not ok then
			return false
		end
		Diagnostics.state.lastExportPath = path
		return path
	end

	-- Prints and shows the report in every channel at once.
	Diagnostics.publish = function(title, content)
		Util.log(title)
		Util.log(content)
		logs.push(string.format("[%s] INFO %s", Util.formatDuration(math.max(0, Util.now() - Diagnostics.state.startedAt)), tostring(title)))
		Diagnostics.toast(title, content, 8)
		Diagnostics.writeLog()
	end

	return Diagnostics
end
