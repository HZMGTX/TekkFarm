-- Agent 11 (Evolution Cycle 3) check runner for Watchdog and Diagnostics.
-- Covers loop history, health, restart backoff, auto and manual recovery,
-- supervisor lifecycle, error grouping, auto export, debug console,
-- remote logger filters and stats, inspector options and health summary.
-- Run: ./tools/luau/luau.exe tools/agent_checks/agent11_cycle3.lua

local passed, failed = 0, 0
local function check(name, condition, detail)
	if condition then
		passed = passed + 1
		print("  ok   " .. name)
	else
		failed = failed + 1
		print("  FAIL " .. name .. (detail and (" -> " .. tostring(detail)) or ""))
	end
end

local function newInstance(className, name)
	local instance = {
		ClassName = className,
		Name = name or className,
		Parent = nil,
		Children = {},
		Attributes = {},
	}
	instance.__typename = "Instance"
	function instance:AddChild(child)
		child.Parent = self
		table.insert(self.Children, child)
		return child
	end
	function instance:FindFirstChild(childName)
		for _, child in ipairs(self.Children) do
			if child.Name == childName then
				return child
			end
		end
		return nil
	end
	return instance
end

local services = {}
local function service(name)
	if not services[name] then
		services[name] = newInstance(name, name)
	end
	return services[name]
end

local taskQueues = {}
local taskWaits = 0
local waitLimit = 2
local taskGlobal = {
	wait = function()
		taskWaits = taskWaits + 1
		if taskWaits > waitLimit then
			error("__mock_stop__", 0)
		end
	end,
	spawn = function(fn, ...)
		local args = { ... }
		table.insert(taskQueues, function()
			fn(table.unpack(args))
		end)
	end,
	delay = function(_, fn, ...)
		local args = { ... }
		table.insert(taskQueues, function()
			fn(table.unpack(args))
		end)
	end,
	cancel = function() end,
}
local function runQueued()
	local problems = {}
	local queue = taskQueues
	taskQueues = {}
	for _, fn in ipairs(queue) do
		local ok, err = pcall(fn)
		if not ok and tostring(err) ~= "__mock_stop__" then
			table.insert(problems, tostring(err))
		end
	end
	return problems
end

local genv = {}
getgenv = function()
	return genv
end
typeof = function(value)
	if type(value) == "table" then
		local tag = rawget(value, "__typename")
		if tag then
			return tag
		end
	end
	return type(value)
end
task = taskGlobal
warn = function() end
local files = {}
writefile = function(path, content)
	files[path] = content
end
readfile = function(path)
	if files[path] == nil then
		error("missing " .. path)
	end
	return files[path]
end
isfile = function(path)
	return files[path] ~= nil
end
makefolder = function() end
listfiles = function()
	return {}
end
delfile = function(path)
	files[path] = nil
end

game = {
	GameId = 4658598196,
	PlaceId = 1,
	GetService = function(_, name)
		return service(name)
	end,
	HttpGet = function()
		return ""
	end,
}
workspace = service("Workspace")

local function loadModule(relative)
	local factory = require((relative:gsub("%.lua$", "")))
	setfenv(factory, getfenv(0))
	return factory
end

local baseCtx = { state = {} }
local Util = loadModule("../../src/Util.lua")(baseCtx)
baseCtx.Util = Util

--------------------------------------------------------------------------------
-- Watchdog: history, events, health, supervisor lifecycle
--------------------------------------------------------------------------------

local wdErrors = {}
local wdAlerts = {}
local wdSettings = { Watchdog = true, WatchdogTimeout = 2, WatchdogMaxRestarts = 0 }
local wdCtx = {
	state = { running = true },
	Util = Util,
	Config = { Get = function()
		return wdSettings
	end },
	Diagnostics = { error = function(message)
		table.insert(wdErrors, message)
	end },
	Webhook = { alert = function(kind, title, lines)
		table.insert(wdAlerts, { kind = kind, title = title, lines = lines })
	end },
}
local WD = loadModule("../../src/Watchdog.lua")(wdCtx)
wdCtx.Watchdog = WD
taskQueues = {}
taskWaits = 0
waitLimit = 100

WD.spawn("alpha", 1, function() end)
check("spawn starts the supervisor", WD.running() == true and WD.state.supervisor == true)
check("spawn marks the loop alive", WD.isAlive("alpha") == true)
local alphaHistory = WD.history("alpha", 5)
check(
	"loop history records the spawn newest first",
	#alphaHistory == 1 and alphaHistory[1].kind == "spawn" and alphaHistory[1].loop == "alpha" and alphaHistory[1].detail == "interval 1",
	tostring(alphaHistory[1] and alphaHistory[1].kind)
)
local spawnEvents = WD.events(10)
check("global events include the spawn", #spawnEvents >= 1 and spawnEvents[1].kind == "spawn" and spawnEvents[1].loop == "alpha")
WD.spawn("beta", 1, function() end)
check("events are newest first", WD.events(1)[1].loop == "beta" and WD.events(1)[1].kind == "spawn")
WD.spawn("alpha", 2, function() end)
local replacedHistory = WD.history("alpha", 5)
check("respawning a loop records a respawn event", replacedHistory[1].kind == "respawn" and replacedHistory[1].detail == "interval 2", tostring(replacedHistory[1].kind))
local healthOk = WD.health()
check(
	"health reports every alive loop",
	healthOk.total == 2 and healthOk.alive == 2 and healthOk.disabled == 0 and healthOk.stalled == 0 and healthOk.healthy == true,
	tostring(healthOk.alive) .. "/" .. tostring(healthOk.total)
)
check(
	"health lists per loop status",
	type(healthOk.loops) == "table" and #healthOk.loops == 2 and healthOk.loops[1].name == "alpha" and healthOk.loops[1].status == "ok"
)
local summaryOk = WD.summary()
check(
	"summary line carries the loop counts",
	type(summaryOk) == "string" and summaryOk:find("watchdog: 2/2 loops alive", 1, true) ~= nil and summaryOk:find("0 stalled", 1, true) ~= nil and summaryOk:find("0 disabled", 1, true) ~= nil,
	summaryOk
)
local alphaStats = nil
for _, entry in ipairs(WD.stats()) do
	if entry.name == "alpha" then
		alphaStats = entry
	end
end
check("stats expose the history count and recoveries", alphaStats ~= nil and alphaStats.historyCount >= 2 and alphaStats.recoveries == 0)
check("stopping an unknown loop returns false", WD.stop("doesNotExist") == false)
check("stop returns true and records the stop", WD.stop("alpha") == true and WD.isAlive("alpha") == false)
check("history records the stop", WD.history("alpha", 1)[1].kind == "stop")
local healthAfterStop = WD.health()
check("health counts stopped loops separately", healthAfterStop.alive == 1 and healthAfterStop.stopped == 1 and healthAfterStop.healthy == true)
check("history limit is honoured", #WD.history("alpha", 1) == 1)
check("history of an unknown loop is empty", #WD.history("nope", 5) == 0)
for index = 1, 25 do
	WD.spawn("alpha", 1, function() end)
end
check("loop history is capped", #WD.history("alpha", 100) == 20, tostring(#WD.history("alpha", 100)))
WD.stopAll()
check("stopAll stops the supervisor thread", WD.running() == false and WD.state.supervisor == false)
check("stopAll stops every loop", WD.isAlive("beta") == false and WD.isAlive("alpha") == false)
check("stopAll records an event", WD.events(1)[1].kind == "stopAll")
WD.spawn("again", 1, function() end)
check("spawn after stopAll re-arms the supervisor", WD.running() == true and WD.isAlive("again") == true)
WD.stopAll()
check("supervisor stops again after the second stopAll", WD.running() == false)
taskQueues = {}

--------------------------------------------------------------------------------
-- Watchdog: error counting and consecutive errors
--------------------------------------------------------------------------------

local wdErrMessages = {}
local wdErrCtx = {
	state = { running = true },
	Util = Util,
	Config = { Get = function()
		return { Watchdog = true, WatchdogTimeout = 2 }
	end },
	Diagnostics = { error = function(message)
		table.insert(wdErrMessages, message)
	end },
}
local WDErr = loadModule("../../src/Watchdog.lua")(wdErrCtx)
taskQueues = {}
taskWaits = 0
waitLimit = 0
local attempts = 0
WDErr.spawn("flaky", 1, function()
	attempts = attempts + 1
	if attempts == 1 then
		error("flaky failure")
	end
end)
local flakyThread = taskQueues[1]
taskQueues = {}
local flakyLoop = WDErr.state.loops.flaky
taskQueues = { flakyThread }
local errProblems = runQueued()
check("a failing loop iteration does not crash the runner", #errProblems == 0, table.concat(errProblems, " | "))
check(
	"loop errors and consecutive errors are counted",
	flakyLoop.runs == 1 and flakyLoop.errors == 1 and flakyLoop.consecutiveErrors == 1 and type(flakyLoop.lastError) == "string"
		and flakyLoop.lastError:find("flaky failure", 1, true) ~= nil,
	tostring(flakyLoop.lastError)
)
local errorHistory = WDErr.history("flaky", 1)[1]
check(
	"loop history records the error",
	errorHistory.kind == "error" and type(errorHistory.detail) == "string" and errorHistory.detail:find("flaky failure", 1, true) ~= nil,
	tostring(errorHistory.detail)
)
check("the loop error is reported", #wdErrMessages == 1 and wdErrMessages[1]:find("flaky failure", 1, true) ~= nil, wdErrMessages[1])
flakyLoop.consecutiveErrors = 3
local erroringHealth = WDErr.health()
check("health flags a loop with repeated errors", erroringHealth.erroring == 1 and erroringHealth.healthy == false and erroringHealth.loops[1].status == "erroring")
taskQueues = { flakyThread }
runQueued()
check("a successful run resets consecutive errors", flakyLoop.runs == 2 and flakyLoop.consecutiveErrors == 0 and flakyLoop.lastSuccessAt ~= nil)
check("health recovers after the successful run", WDErr.health().healthy == true and WDErr.health().erroring == 0)
WDErr.stopAll()
taskQueues = {}

--------------------------------------------------------------------------------
-- Watchdog: restart backoff, disable, auto recover, manual recover, alerts
--------------------------------------------------------------------------------

local backoffErrors = {}
local wdBackoffSettings = { Watchdog = true, WatchdogTimeout = 2, WatchdogMaxRestarts = 0, WatchdogBackoff = true, WatchdogBackoffMax = 10 }
local WD2 = loadModule("../../src/Watchdog.lua")({
	state = { running = true },
	Util = Util,
	Config = { Get = function()
		return wdBackoffSettings
	end },
	Diagnostics = { error = function(message)
		table.insert(backoffErrors, message)
	end },
})
taskQueues = {}
taskWaits = 0
waitLimit = 100
WD2.spawn("back", 1, function() end)
local backLoop = WD2.state.loops.back
backLoop.lastBeat = os.clock() - 50
backLoop.restarts = 4
local backResult = WD2.supervise()
check(
	"restart backoff schedules the next restart instead of restarting at once",
	backLoop.restarts == 4 and backLoop.stalled == true and backLoop.alive == true and #backResult.restarted == 0
		and type(backLoop.nextRestartAt) == "number" and backLoop.nextRestartAt > os.clock(),
	tostring(backLoop.restarts) .. "/" .. tostring(backLoop.nextRestartAt)
)
check(
	"backoff history is recorded",
	WD2.history("back", 1)[1].kind == "backoff" and string.find(tostring(WD2.history("back", 1)[1].detail), "restart 5", 1, true) ~= nil,
	tostring(WD2.history("back", 1)[1].detail)
)
backLoop.lastBeat = os.clock() - 50
local backoffHealth = WD2.health()
check(
	"health reports a stalled loop in backoff",
	backoffHealth.stalled == 1 and backoffHealth.backoff == 1 and backoffHealth.loops[1].status == "backoff",
	tostring(backoffHealth.loops[1].status)
)
local backResult2 = WD2.supervise()
check("backoff holds the restart while the delay runs", backLoop.restarts == 4 and #backResult2.restarted == 0 and backLoop.nextRestartAt ~= nil, tostring(backLoop.restarts))
backLoop.nextRestartAt = os.clock() - 1
local backResult3 = WD2.supervise()
check(
	"the loop is restarted when the backoff expires",
	backLoop.restarts == 5 and #backResult3.restarted == 1 and backResult3.restarted[1] == "back" and backLoop.nextRestartAt == nil and backLoop.alive == true,
	tostring(backLoop.restarts)
)
check("restart history is recorded when the restart happens", WD2.history("back", 1)[1].kind == "restart" and WD2.history("back", 1)[1].detail == "attempt 5")
wdBackoffSettings.WatchdogBackoff = false
backLoop.lastBeat = os.clock() - 50
local backResult4 = WD2.supervise()
check("with backoff off the next restart is immediate", backLoop.restarts == 6 and backLoop.nextRestartAt == nil and #backResult4.restarted == 1)
WD2.stopAll()
taskQueues = {}

local recoverErrors = {}
local recoverAlerts = {}
local wdRecoverSettings = {
	Watchdog = true,
	WatchdogTimeout = 2,
	WatchdogMaxRestarts = 1,
	WatchdogAutoRecover = true,
	WatchdogRecoverDelay = 5,
	WatchdogStallAlerts = true,
}
local WD3 = loadModule("../../src/Watchdog.lua")({
	state = { running = true },
	Util = Util,
	Config = { Get = function()
		return wdRecoverSettings
	end },
	Diagnostics = { error = function(message)
		table.insert(recoverErrors, message)
	end },
	Webhook = { alert = function(kind, title, lines)
		table.insert(recoverAlerts, { kind = kind, title = title, lines = lines })
	end },
})
taskQueues = {}
taskWaits = 0
waitLimit = 100
WD3.spawn("auto", 1, function() end)
WD3.spawn("manual", 1, function() end)
WD3.spawn("byHand", 1, function() end)
local autoLoop = WD3.state.loops.auto
local manualLoop = WD3.state.loops.manual
autoLoop.restarts = 1
autoLoop.lastBeat = os.clock() - 50
manualLoop.restarts = 1
manualLoop.lastBeat = os.clock() - 50
local disableResult = WD3.supervise()
check(
	"loops at the restart limit are disabled",
	autoLoop.disabled == true and autoLoop.stopped == true and autoLoop.disabledAt ~= nil and manualLoop.disabled == true
		and WD3.isAlive("auto") == false and #disableResult.disabled == 2,
	tostring(#disableResult.disabled)
)
check("disabled loops are counted", WD3.state.disabled == 2 and WD3.health().disabled == 2)
check("disable is recorded in the loop history", WD3.history("auto", 1)[1].kind == "disable" and WD3.history("auto", 1)[1].detail == "after 1 restarts")
check("disable is reported", table.concat(recoverErrors, " | "):find("watchdog disabled loop auto after 1 restarts", 1, true) ~= nil)
check("disabled loops do not send a stall alert", #recoverAlerts == 0)
local recoveredCount, recoveredNames = WD3.recover("manual")
check(
	"manual recover restarts one disabled loop",
	recoveredCount == 1 and recoveredNames[1] == "manual" and manualLoop.disabled == false and manualLoop.stopped == false
		and manualLoop.alive == true and manualLoop.restarts == 0 and WD3.isAlive("manual") == true,
	tostring(recoveredCount)
)
check("manual recover is counted and recorded", WD3.state.recoveries == 1 and manualLoop.recoverCount == 1 and WD3.state.disabled == 1)
check("manual recover history says manual", WD3.history("manual", 1)[1].kind == "recover" and WD3.history("manual", 1)[1].detail == "manual")
check("recover on an unknown loop does nothing", WD3.recover("nope") == 0)
WD3.stop("byHand")
check("recover keeps an intentionally stopped loop stopped", WD3.recover("byHand") == 0 and WD3.isAlive("byHand") == false and WD3.state.loops.byHand.stopped == true)
autoLoop.disabledAt = os.clock() - 10
local autoResult = WD3.supervise()
check(
	"auto recover re-enables a disabled loop after the delay",
	#autoResult.recovered == 1 and autoResult.recovered[1] == "auto" and autoLoop.disabled == false and autoLoop.stopped == false
		and autoLoop.alive == true and autoLoop.restarts == 0 and autoLoop.recoverCount == 1 and autoLoop.disabledAt == nil,
	tostring(#autoResult.recovered)
)
check("auto recover is counted and recorded", WD3.state.disabled == 0 and WD3.state.recoveries == 2 and WD3.history("auto", 1)[1].kind == "recover" and WD3.history("auto", 1)[1].detail == "auto")
check("auto recover is reported", table.concat(recoverErrors, " | "):find("watchdog recovered loop auto after the restart limit", 1, true) ~= nil)
check("a recovered loop is alive in health", WD3.health().alive == 2 and WD3.health().disabled == 0 and WD3.health().stopped == 1)
manualLoop.restarts = 1
manualLoop.lastBeat = os.clock() - 50
WD3.supervise()
check("the manual loop is disabled again before recover all", manualLoop.disabled == true)
local recoverAllCount, recoverAllNames = WD3.recover()
check("recover without a name restarts every disabled loop only", recoverAllCount == 1 and recoverAllNames[1] == "manual" and WD3.state.recoveries == 3 and WD3.isAlive("byHand") == false)
WD3.spawn("alertLoop", 1, function() end)
local alertLoop = WD3.state.loops.alertLoop
alertLoop.lastBeat = os.clock() - 50
local alertResult = WD3.supervise()
check("a stalled loop under the limit is restarted and alerted", alertLoop.restarts == 1 and #alertResult.restarted == 1 and #recoverAlerts == 1 and recoverAlerts[1].kind == "Watchdog" and tostring(recoverAlerts[1].lines[1]):find("alertLoop", 1, true) ~= nil, tostring(#recoverAlerts))
wdRecoverSettings.Watchdog = false
local quietBefore = alertLoop.restarts
alertLoop.lastBeat = os.clock() - 50
local quietResult = WD3.supervise()
check("the Watchdog setting off stops supervision", alertLoop.restarts == quietBefore and #quietResult.restarted == 0 and #quietResult.disabled == 0 and #quietResult.recovered == 0)
wdRecoverSettings.Watchdog = true
WD3.stopAll()
check("stopAll turns the supervisor off for good", WD3.running() == false and WD3.state.supervisor == false)
check("recover after stopAll does nothing for stopped loops", WD3.recover() == 0)
taskQueues = {}

--------------------------------------------------------------------------------
-- Watchdog: works without Diagnostics or Config
--------------------------------------------------------------------------------

taskQueues = {}
waitLimit = 100
local WD0 = loadModule("../../src/Watchdog.lua")({ state = { running = true }, Util = Util })
WD0.spawn("solo", 1, function() end)
check("the watchdog works without a config or diagnostics module", WD0.isAlive("solo") == true and WD0.running() == true)
WD0.state.loops.solo.lastBeat = os.clock() - 50
local soloResult = WD0.supervise()
check("supervise uses safe defaults without a config", #soloResult.restarted == 1 and WD0.state.loops.solo.restarts == 1)
check("health and summary work without a config", WD0.health().total == 1 and WD0.summary():find("watchdog: 1/1 loops alive", 1, true) ~= nil, WD0.summary())
WD0.stopAll()
taskQueues = {}

--------------------------------------------------------------------------------
-- Diagnostics: error grouping, auto export, health
--------------------------------------------------------------------------------

local diagSettings = {}
local diagCtx = { Util = Util }
diagCtx.Config = { Get = function()
	return diagSettings
end }
local DG = loadModule("../../src/Diagnostics.lua")(diagCtx)
diagCtx.Diagnostics = DG

local remoteEntries = {
	{ at = Util.now(), kind = "post", ok = true, feature = "Attacks", action = "Slash", summary = "Attacks.Slash(true)" },
	{ at = Util.now(), kind = "post", ok = false, feature = "Hitboxes", action = "Register", summary = "Hitboxes.Register(nil)" },
	{ at = Util.now(), kind = "get", ok = true, feature = "Profile", action = "Fetch", summary = "Profile.Fetch()" },
}
local historyClears = 0
diagCtx.Remotes = {
	history = function(limit)
		local out = {}
		for index = 1, #remoteEntries do
			if limit and #out >= limit then
				break
			end
			table.insert(out, remoteEntries[index])
		end
		return out
	end,
	clearHistory = function()
		historyClears = historyClears + 1
	end,
}

DG.clear(true)
local initialHealth = DG.health()
check(
	"clean diagnostics health is healthy",
	initialHealth.healthy == true and initialHealth.errors == 0 and initialHealth.uniqueErrors == 0 and initialHealth.crashCount == 0
		and initialHealth.bufferCapacity == 200 and initialHealth.remote.total == 3,
	tostring(initialHealth.remote.total)
)
local initialSummary = DG.summary()
check(
	"diagnostics summary carries health and remote counts",
	initialSummary:find("diagnostics: healthy", 1, true) ~= nil and initialSummary:find("remote 3 calls (1 failed)", 1, true) ~= nil,
	initialSummary
)
check("clear resets the remote history", historyClears >= 1)

local groups = DG.errorGroups()
check("errorGroups is empty after a clear", #groups == 0)
DG.error("dup")
DG.error("dup")
DG.error("dup")
DG.error("other")
check("raw errors are still counted individually", #DG.state.errors == 4 and DG.state.crashCount == 4)
groups = DG.errorGroups()
check(
	"error groups count repeats and sort by count",
	#groups == 2 and groups[1].message == "dup" and groups[1].count == 3 and groups[2].message == "other" and groups[2].count == 1,
	tostring(#groups)
)
local rawReport = DG.report()
local _, rawDupCount = string.gsub(rawReport, "%- dup", "")
check("the default report keeps one line per error", rawDupCount == 3 and rawReport:find("- other", 1, true) ~= nil, tostring(rawDupCount))
diagSettings.DiagnosticsGroupErrors = true
local groupedReport = DG.report()
local _, groupedDupCount = string.gsub(groupedReport, "%- dup", "")
check(
	"the grouped report folds repeats into one line",
	groupedDupCount == 1 and groupedReport:find("- dup (x3)", 1, true) ~= nil and groupedReport:find("- other", 1, true) ~= nil,
	tostring(groupedDupCount)
)
check("grouping does not change the raw error list", #DG.state.errors == 4)
diagSettings.DiagnosticsGroupErrors = false

DG.clear(true)
diagSettings.DiagnosticsAutoExport = true
diagSettings.DiagnosticsAutoExportAfter = 2
DG.error("auto boom")
check("one error does not trigger an auto export", DG.state.autoExports == 0 and DG.state.lastExportPath == nil)
DG.error("auto boom")
local autoPath = DG.state.lastExportPath
check(
	"a repeated error triggers one automatic export",
	DG.state.autoExports == 1 and type(autoPath) == "string" and autoPath:find("AOTRSuite/logs/report-", 1, true) == 1
		and files[autoPath] ~= nil and files[autoPath]:find("auto boom", 1, true) ~= nil,
	tostring(autoPath)
)
DG.error("auto boom")
DG.error("auto boom")
check("the group is exported only once", DG.state.autoExports == 1)
DG.error("another error")
DG.error("another error")
check("a second group gets its own export", DG.state.autoExports == 2 and DG.state.lastExportPath ~= autoPath)
local savedWritefile = writefile
writefile = nil
DG.error("no file boom")
DG.error("no file boom")
check("a failed auto export is not counted", DG.state.autoExports == 2)
writefile = savedWritefile
DG.error("no file boom")
check("a failed auto export is retried on the next repeat", DG.state.autoExports == 3 and type(DG.state.lastExportPath) == "string" and files[DG.state.lastExportPath] ~= nil)
diagSettings.DiagnosticsAutoExport = false
diagSettings.DiagnosticsAutoExportAfter = 3
DG.clear(true)
check("clear resets the error groups and crash counter", #DG.state.errors == 0 and #DG.errorGroups() == 0 and DG.state.crashCount == 0 and DG.health().healthy == true)

for index = 1, 105 do
	DG.error("unique error " .. tostring(index))
end
check("error groups are capped like the raw error list", #DG.errorGroups() == 100 and #DG.state.errors == 100 and DG.state.crashCount == 105, tostring(#DG.errorGroups()))
check("the oldest group is evicted first", DG.errorGroups()[1].message:find("unique error", 1, true) ~= nil)
DG.clear(true)

--------------------------------------------------------------------------------
-- Diagnostics: remote logger filters and statistics
--------------------------------------------------------------------------------

local allRemote = DG.remoteLog(10)
check(
	"remoteLog formats the newest calls first",
	#allRemote == 3 and allRemote[1]:find("post ok Attacks.Slash(true)", 1, true) ~= nil and allRemote[2]:find("fail Hitboxes.Register(nil)", 1, true) ~= nil,
	tostring(allRemote[1])
)
check("remoteLog honours the limit", #DG.remoteLog(2) == 2 and #DG.remoteLog(1) == 1)
local slashLines = DG.remoteLog(10, "slash")
check("remoteLog filters by text", #slashLines == 1 and slashLines[1]:find("Attacks.Slash", 1, true) ~= nil, tostring(#slashLines))
local getLines = DG.remoteLog(10, { kind = "get" })
check("remoteLog filters by kind", #getLines == 1 and getLines[1]:find("Profile.Fetch", 1, true) ~= nil, tostring(#getLines))
local failedLines = DG.remoteLog(10, { ok = false })
check("remoteLog filters by result", #failedLines == 1 and failedLines[1]:find("Register", 1, true) ~= nil, tostring(#failedLines))
local combinedLines = DG.remoteLog(10, { kind = "post", ok = true, contains = "attacks" })
check("remoteLog combines filter fields", #combinedLines == 1 and combinedLines[1]:find("Slash", 1, true) ~= nil, tostring(#combinedLines))
diagSettings.RemoteLogFilter = "fetch"
local settingLines = DG.remoteLog(10)
check("the RemoteLogFilter setting filters the view", #settingLines == 1 and settingLines[1]:find("Fetch", 1, true) ~= nil, tostring(#settingLines))
diagSettings.RemoteLogFilter = ""
check("an empty filter shows everything again", #DG.remoteLog(10) == 3)
local remoteStats = DG.remoteStats()
check(
	"remoteStats counts calls, results and kinds",
	remoteStats.total == 3 and remoteStats.ok == 2 and remoteStats.failed == 1 and remoteStats.kinds.post == 2 and remoteStats.kinds.get == 1,
	tostring(remoteStats.total) .. "/" .. tostring(remoteStats.ok) .. "/" .. tostring(remoteStats.failed)
)
check(
	"remoteStats ranks the top actions",
	#remoteStats.top == 3 and remoteStats.top[1].action == "Fetch" and remoteStats.top[1].count == 1 and remoteStats.top[3].action == "Slash",
	remoteStats.top[1] and remoteStats.top[1].action
)
local savedHistory = diagCtx.Remotes.history
diagCtx.Remotes.history = function()
	return "broken"
end
check("remoteLog and remoteStats survive a broken history", #DG.remoteLog(5) == 0 and DG.remoteStats().total == 0)
diagCtx.Remotes.history = savedHistory

--------------------------------------------------------------------------------
-- Diagnostics: log filtering and buffer sync
--------------------------------------------------------------------------------

DG.clear(true)
DG.log("INFO", "info line alpha")
DG.log("WARN", "warn line beta")
DG.log("ERROR", "error line gamma")
local warnLines = DG.recentLogs(10, "WARN")
local errorLines = DG.recentLogs(10, "ERROR")
check("recentLogs filters by level", #warnLines == 1 and warnLines[1]:find("WARN warn line beta", 1, true) ~= nil and #errorLines == 1 and errorLines[1]:find("error line gamma", 1, true) ~= nil, tostring(#warnLines) .. "/" .. tostring(#errorLines))
local textLines = DG.recentLogs(10, "alpha")
check("recentLogs filters by text", #textLines == 1 and textLines[1]:find("info line alpha", 1, true) ~= nil)
local allLines = DG.recentLogs(10, "ALL")
check("recentLogs with ALL keeps every line", #allLines == 3 and allLines[3]:find("error line gamma", 1, true) ~= nil)
check("recentLogs still honours the limit with a filter", #DG.recentLogs(1) == 1 and #DG.recentLogs(10, "zzz") == 0)
diagSettings.DiagnosticsBuffer = 120
DG.log("INFO", "sync line")
check("DiagnosticsBuffer still resizes the log ring", DG.state.bufferCapacity == 120)
diagSettings.DiagnosticsBuffer = nil
DG.setBuffer(200)

--------------------------------------------------------------------------------
-- Diagnostics: debug console
--------------------------------------------------------------------------------

diagSettings.DebugConsole = false
local offOk, offText = DG.command("help")
check("the debug console is closed while DebugConsole is off", offOk == false and tostring(offText):find("off", 1, true) ~= nil, tostring(offText))
diagSettings.DebugConsole = true
local helpOk, helpText = DG.command("help")
check("console help lists the commands", helpOk == true and helpText:find("debug console commands", 1, true) ~= nil and helpText:find("get <Setting>", 1, true) ~= nil)
check("an empty console line is rejected", DG.command("   ") == false)
local unknownOk, unknownText = DG.command("bogus")
check("an unknown console command fails cleanly", unknownOk == false and unknownText:find("unknown command: bogus", 1, true) ~= nil, unknownText)
local getOk, getText = DG.command("get DebugConsole")
check("console get reads a config value", getOk == true and getText == "DebugConsole = true", tostring(getText))
local badGetOk, badGetText = DG.command("get NoSuchSetting")
check("console get rejects unknown settings", badGetOk == false and badGetText:find("unknown setting", 1, true) ~= nil)
check("console get without a key shows usage", DG.command("get") == false)
diagSettings.SampleList = { "a", "b" }
local listOk, listText = DG.command("get SampleList")
check("console get prints list values", listOk == true and listText:find("SampleList = {", 1, true) ~= nil, tostring(listText))
local reportOk, reportText = DG.command("report")
check("console report prints the report", reportOk == true and reportText:find("POST remote:", 1, true) ~= nil and reportText:find("uptime:", 1, true) ~= nil)
diagCtx.Watchdog = {
	state = { total = 2 },
	summary = function()
		return "watchdog: 1/2 loops alive, 1 stalled, 0 disabled"
	end,
}
local healthOk, healthText = DG.command("health")
check("console health combines diagnostics and watchdog", healthOk == true and healthText:find("diagnostics:", 1, true) ~= nil and healthText:find("watchdog: 1/2 loops alive", 1, true) ~= nil, tostring(healthText))
local wdOk, wdText = DG.command("watchdog")
check("console watchdog prints the watchdog summary", wdOk == true and wdText == "watchdog: 1/2 loops alive, 1 stalled, 0 disabled")
diagCtx.Stats = {
	state = { kills = 5 },
	snapshot = function()
		return { kills = 5, gold = 10 }
	end,
}
local statsOk, statsText = DG.command("stats")
check("console stats prints the session snapshot", statsOk == true and statsText:find("kills=5", 1, true) ~= nil and statsText:find("gold=10", 1, true) ~= nil, tostring(statsText))
local modulesOk, modulesText = DG.command("modules")
check("console modules lists inspectable modules", modulesOk == true and modulesText:find("Stats", 1, true) ~= nil and modulesText:find("Watchdog", 1, true) ~= nil and modulesText:find("Admin", 1, true) == nil, tostring(modulesText))
local inspectOk, inspectText = DG.command("inspect Stats")
check("console inspect shows one module", inspectOk == true and inspectText:find("Stats:", 1, true) ~= nil and inspectText:find("kills=5", 1, true) ~= nil, tostring(inspectText))
local missingInspectOk, missingInspectText = DG.command("inspect Nope")
check("console inspect rejects unknown modules", missingInspectOk == false and missingInspectText:find("no inspectable state", 1, true) ~= nil)
local inspectAllOk, inspectAllText = DG.command("inspect")
check("console inspect without a name works", inspectAllOk == true and inspectAllText:find("health: watchdog", 1, true) ~= nil, tostring(inspectAllText))
local logsOk, logsText = DG.command("logs 5 WARN")
check("console logs filters by level and count", logsOk == true and logsText:find("warn line beta", 1, true) ~= nil and logsText:find("info line alpha", 1, true) == nil, tostring(logsText))
local logsCountOk, logsCountText = DG.command("logs 2")
local _, logsCountLines = string.gsub(logsCountText, "\n", "")
check("console logs honours the count", logsCountOk == true and logsCountLines == 1, tostring(logsCountLines))
local remoteOk, remoteText = DG.command("remote 2")
check("console remote prints the remote log", remoteOk == true and remoteText:find("Attacks.Slash", 1, true) ~= nil and remoteText:find("Profile.Fetch", 1, true) == nil, tostring(remoteText))
DG.error("console err")
local errorsOk, errorsText = DG.command("errors")
check("console errors lists groups", errorsOk == true and errorsText:find("- console err", 1, true) ~= nil, tostring(errorsText))
local bufferOk, bufferText = DG.command("buffer 500")
check("console buffer resizes the log ring", bufferOk == true and bufferText:find("500 lines", 1, true) ~= nil and DG.state.bufferCapacity == 500, tostring(bufferText))
check("console buffer rejects a missing size", DG.command("buffer") == false)
DG.log("INFO", "line to clear")
local clearOk, clearText = DG.command("clear")
check("console clear keeps errors", clearOk == true and #DG.recentLogs(5) == 0 and #DG.state.errors == 1 and clearText:find("errors kept", 1, true) ~= nil, tostring(clearText))
local clearAllOk = DG.command("clear all")
check("console clear all removes errors and crashes", clearAllOk == true and #DG.state.errors == 0 and DG.state.crashCount == 0 and #DG.errorGroups() == 0)
local noErrorsOk, noErrorsText = DG.command("errors")
check("console errors reports none after clear all", noErrorsOk == true and noErrorsText == "(no errors)")
local consoleExportOk, consoleExportText = DG.command("export")
check("console export writes a report file", consoleExportOk == true and consoleExportText:find("report saved:", 1, true) ~= nil and type(DG.state.lastExportPath) == "string" and files[DG.state.lastExportPath] ~= nil, tostring(consoleExportText))
for index = 1, 55 do
	DG.command("modules")
end
check("console command history is capped", #DG.state.commandHistory == 50 and DG.state.commandHistory[50] == "modules", tostring(#DG.state.commandHistory))

--------------------------------------------------------------------------------
-- Diagnostics: inspector options
--------------------------------------------------------------------------------

local oddText = DG.inspect({ Stats = { state = { a = 1 } }, Config = { state = 5 }, Farm = 7 })
check(
	"inspect tolerates odd contexts and skips non tables",
	type(oddText) == "string" and oddText:find("Stats:", 1, true) ~= nil and oddText:find("Config:", 1, true) == nil and oddText:find("Farm:", 1, true) == nil,
	tostring(oddText)
)
local liveInspect = DG.inspect(diagCtx)
check("inspect adds the watchdog health line", liveInspect:find("health: watchdog: 1/2 loops alive", 1, true) ~= nil and liveInspect:find("Stats:", 1, true) ~= nil, tostring(liveInspect))
local filterCtx = { Stats = { state = { kills = 7 } }, Farm = { state = { target = "x" } } }
local nameFiltered = DG.inspect(filterCtx, { filter = "stats" })
check("inspect filter by module name", nameFiltered:find("Stats:", 1, true) ~= nil and nameFiltered:find("Farm:", 1, true) == nil, tostring(nameFiltered))
local textFiltered = DG.inspect(filterCtx, { filter = "kills" })
check("inspect filter by state text", textFiltered:find("Stats:", 1, true) ~= nil and textFiltered:find("Farm:", 1, true) == nil, tostring(textFiltered))
check("inspect filter with no match is empty", DG.inspect(filterCtx, { filter = "zzz" }) == "")
local many = {}
local manyNames = {}
for index = 1, 12 do
	local name = "M" .. tostring(index)
	many[name] = { state = { x = index } }
	table.insert(manyNames, name)
end
local capped = DG.inspect(many, { modules = manyNames, maxLines = 5 })
local _, cappedBreaks = string.gsub(capped, "\n", "")
check("inspect honours maxLines and marks the cut", capped:find("... (truncated)", 1, true) ~= nil and cappedBreaks <= 5, tostring(cappedBreaks))
diagSettings.InspectMaxLines = 10
local settingCapped = DG.inspect(many, { modules = manyNames })
local _, settingBreaks = string.gsub(settingCapped, "\n", "")
check("inspect honours the InspectMaxLines setting", settingCapped:find("... (truncated)", 1, true) ~= nil and settingBreaks <= 10, tostring(settingBreaks))
diagSettings.InspectMaxLines = 80
local roomy = DG.inspect(many, { modules = manyNames })
check("inspect shows everything under the default cap", roomy:find("M12:", 1, true) ~= nil and roomy:find("... (truncated)", 1, true) == nil)

--------------------------------------------------------------------------------
-- Diagnostics: final health summary
--------------------------------------------------------------------------------

DG.clear(true)
local finalHealth = DG.health()
check(
	"clean health after the console run",
	finalHealth.healthy == true and finalHealth.errors == 0 and finalHealth.uniqueErrors == 0 and finalHealth.crashCount == 0
		and type(finalHealth.uptime) == "number" and finalHealth.remote.total == 3,
	tostring(finalHealth.errors)
)
check("summary reports healthy again", DG.summary():find("diagnostics: healthy", 1, true) ~= nil)

print(("agent11_cycle3 checks: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
	error("agent11_cycle3 checks failed", 0)
end
