-- Evolution Cycle 4 check runner: TaskSequencer (condition chains,
-- validation, start refusal, TaskLoopLimit), MacroRecorder (duplicate
-- guard, MacroLoopDelay), Optimizer (OptimizerScanInterval), Watchdog
-- (WatchdogErrorLimit, delayed backoff restart) and Visuals
-- (EspTracerBossesOnly).
-- Run: ./tools/luau/luau.exe tools/agent_checks/cycle4_macros.lua

local checks = 0
local failures = 0
local function check(name, condition, detail)
	checks = checks + 1
	if condition then
		print("  ok   " .. name)
	else
		failures = failures + 1
		print("  FAIL " .. name .. (detail ~= nil and (" -> " .. tostring(detail)) or ""))
	end
end

local mock = require("../robloxmock")()
if mock.Enum.HighlightDepthMode == nil then
	mock.Enum.HighlightDepthMode = { AlwaysOnTop = 1, Occluded = 2 }
end
game = mock.game
workspace = mock.Workspace
Instance = mock.Instance
Enum = mock.Enum
UDim = mock.UDim
UDim2 = mock.UDim2
Vector2 = mock.Vector2
Vector3 = mock.Vector3
CFrame = mock.CFrame
Color3 = mock.Color3
task = mock.task
warn = function(...) end
local function mockTypeof(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end
typeof = mockTypeof
local genv = { AOTRDistributed = {} }
getgenv = function()
	return genv
end
gethui = function()
	return mock.CoreGui
end

local files = {}
writefile = function(path, content)
	files[path] = content
end
readfile = function(path)
	if files[path] == nil then
		error("file not found: " .. path)
	end
	return files[path]
end
isfile = function(path)
	return files[path] ~= nil
end
delfile = function(path)
	files[path] = nil
end
makefolder = function() end
listfiles = function(folder)
	local out = {}
	for path in pairs(files) do
		if path:sub(1, #folder + 1) == folder .. "/" then
			table.insert(out, path)
		end
	end
	return out
end

local function loadModule(relativePath)
	local factory = require((relativePath:gsub("%.lua$", "")))
	setfenv(factory, getfenv(0))
	return factory
end

local function busyWait(seconds)
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
	end
end

local function New(className, name)
	local instance = Instance.new(className)
	if name then
		instance.Name = name
	end
	return instance
end

--------------------------------------------------------------------------------
-- TaskSequencer and MacroRecorder context
--------------------------------------------------------------------------------

local ctx = { state = {} }
ctx.Util = loadModule("../../src/Util.lua")(ctx)
ctx.Core = loadModule("../../src/Core.lua")(ctx)

local data = {
	TaskQueue = {},
	AutoFarm = false,
	MacroLoop = false,
	MacroSpeed = 1,
	MacroSmooth = false,
	MacroSmoothTime = 0.25,
	MacroPlaybackMode = "Forward",
	MacroCheckpoint = false,
	MacroRecordKeys = true,
	MacroRecordActionsOnly = false,
	MacroWaypointSpacing = 1.5,
	MacroLoopDelay = 0,
	TaskTimeoutScale = 1,
	TaskRetryDelay = 0,
	TaskPersistProgress = false,
	TaskRetryLimit = 0,
	TaskContinueOnError = true,
	TaskLoop = false,
	TaskLoopLimit = 0,
	AutoExec = false,
	ActiveMacro = "",
	RollMaxSpins = 5,
}
ctx.Config = {
	Get = function()
		return data
	end,
	Set = function(key, value)
		data[key] = value
	end,
	notifyChanged = function() end,
}
local posted = {}
ctx.Remotes = {
	post = function(...)
		table.insert(posted, { ... })
		return true
	end,
	onAction = function(listener)
		ctx.Remotes.listener = listener
		return function()
			ctx.Remotes.listener = nil
		end
	end,
}
ctx.Stats = {
	record = function() end,
}
local claims = 0
ctx.Claim = {
	dailyReward = function()
		claims = claims + 1
		return 1
	end,
	achievements = function()
		return 1
	end,
	quests = function()
		return 1
	end,
	battlePass = function()
		return 1
	end,
}

local Macro = loadModule("../../src/Features/MacroRecorder.lua")(ctx)
ctx.MacroRecorder = Macro
local Sequencer = loadModule("../../src/Features/TaskSequencer.lua")(ctx)
ctx.TaskSequencer = Sequencer

local function runQueue(iterations)
	for _ = 1, iterations or 30 do
		if not Sequencer.state.running then
			break
		end
		Sequencer.update(0.25)
	end
end

--------------------------------------------------------------------------------
-- TaskSequencer: condition chains, validation and start refusal
--------------------------------------------------------------------------------

print("== TaskSequencer: condition chains and validation ==")
local chainProblems = Sequencer.validate({ "If:AutoFarm", "IfNot:MacroLoop", "Wait:0" })
check("a condition chain that gates a task is valid", #chainProblems == 0, table.concat(chainProblems, "; "))
local trailingText = table.concat(Sequencer.validate({ "If:AutoFarm", "If:MacroLoop" }), "; ")
check("a condition chain with no task after it is reported", trailingText:find("condition without a task", 1, true) ~= nil, trailingText)
local unknownText = table.concat(Sequencer.validate({ "If:AutoFarmm", "Wait:0" }), "; ")
check("validate reports an unknown condition setting", unknownText:find("unknown condition setting 'AutoFarmm'", 1, true) ~= nil, unknownText)
local unknownInChain = table.concat(Sequencer.validate({ "If:AutoFarm", "IfNot:BogusSetting", "Wait:0" }), "; ")
check("validate checks every condition in a chain", unknownInChain:find("unknown condition setting 'BogusSetting'", 1, true) ~= nil, unknownInChain)
local emptyText = table.concat(Sequencer.validate({ "If:", "Wait:0" }), "; ")
check("validate reports an empty condition setting name", emptyText:find("condition needs a setting name", 1, true) ~= nil, emptyText)

Sequencer.setQueue({ "If:AutoFarmm", "Wait:0" })
local refusedChain = Sequencer.start()
check(
	"start refuses a queue with an unknown condition setting",
	refusedChain == false and Sequencer.state.running == false
		and tostring(Sequencer.state.lastError):find("unknown condition setting 'AutoFarmm'", 1, true) ~= nil,
	tostring(Sequencer.state.lastError)
)
Sequencer.setQueue({ "Claim", "If:MacroLoop" })
local refusedTrailing = Sequencer.start()
check(
	"start refuses a queue that ends with a condition",
	refusedTrailing == false and Sequencer.state.running == false and tostring(Sequencer.state.lastError):find("condition without a task", 1, true) ~= nil,
	tostring(Sequencer.state.lastError)
)

data.AutoFarm = true
data.MacroLoop = false
claims = 0
Sequencer.setQueue({ "If:AutoFarm", "If:MacroLoop", "Claim", "Wait:0" })
check("a chain that fails at the second condition still starts", Sequencer.start() == true)
runQueue(10)
check(
	"a failed condition in a chain skips the rest of the chain and the gated task",
	claims == 0 and Sequencer.state.skipped == 1 and Sequencer.state.completed == 1 and Sequencer.state.failed == 0 and Sequencer.state.running == false,
	string.format("claims=%s skipped=%s completed=%s failed=%s", tostring(claims), tostring(Sequencer.state.skipped), tostring(Sequencer.state.completed), tostring(Sequencer.state.failed))
)

claims = 0
Sequencer.setQueue({ "IfNot:AutoFarm", "If:AutoFarm", "Claim", "Wait:0" })
Sequencer.start()
runQueue(10)
check(
	"a chain that fails at the first condition skips every later condition and the gated task",
	claims == 0 and Sequencer.state.skipped == 1 and Sequencer.state.completed == 1 and Sequencer.state.failed == 0 and Sequencer.state.running == false,
	string.format("claims=%s skipped=%s completed=%s failed=%s", tostring(claims), tostring(Sequencer.state.skipped), tostring(Sequencer.state.completed), tostring(Sequencer.state.failed))
)

claims = 0
Sequencer.setQueue({ "If:AutoFarm", "IfNot:MacroLoop", "Claim", "Wait:0" })
Sequencer.start()
runQueue(10)
check(
	"a chain where every condition holds runs the gated task",
	claims == 1 and Sequencer.state.skipped == 0 and Sequencer.state.completed == 2 and Sequencer.state.failed == 0 and Sequencer.state.running == false,
	string.format("claims=%s skipped=%s completed=%s failed=%s", tostring(claims), tostring(Sequencer.state.skipped), tostring(Sequencer.state.completed), tostring(Sequencer.state.failed))
)

print("== TaskSequencer: TaskLoopLimit ==")
data.TaskLoop = true
data.TaskLoopLimit = 2
Sequencer.setQueue({ "Wait:0" })
check("a looping queue with a loop limit starts", Sequencer.start() == true)
runQueue(40)
check(
	"TaskLoopLimit stops the loop after the given number of passes",
	Sequencer.state.running == false and Sequencer.state.completed == 3 and Sequencer.state.loopsDone == 2 and Sequencer.state.lastResult == "loop limit reached",
	string.format("running=%s completed=%s loops=%s result=%s", tostring(Sequencer.state.running), tostring(Sequencer.state.completed), tostring(Sequencer.state.loopsDone), tostring(Sequencer.state.lastResult))
)
data.TaskLoopLimit = 0
Sequencer.setQueue({ "Wait:0" })
Sequencer.start()
for _ = 1, 8 do
	Sequencer.update(0.25)
end
check(
	"TaskLoopLimit 0 keeps looping",
	Sequencer.state.running == true and Sequencer.state.loopsDone >= 5,
	tostring(Sequencer.state.loopsDone) .. "/" .. tostring(Sequencer.state.running)
)
Sequencer.stop(true)
data.TaskLoop = false

--------------------------------------------------------------------------------
-- MacroRecorder: duplicate guard and MacroLoopDelay
--------------------------------------------------------------------------------

print("== MacroRecorder: duplicate guard and MacroLoopDelay ==")
local macroStore = ctx.Core.distributed("macros")
macroStore["short one"] = {
	name = "short one",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0, kind = "remote", args = { "Attacks", "A1" } },
	},
}
macroStore["short two"] = {
	name = "short two",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0, kind = "remote", args = { "Attacks", "B1" } },
	},
}
local dupExisting, dupMessage = Macro.duplicate("short one", "short two")
local shortTwo = macroStore["short two"]
check(
	"duplicate refuses to overwrite an existing macro",
	dupExisting == false and type(dupMessage) == "string" and dupMessage:find("already exists", 1, true) ~= nil
		and shortTwo ~= nil and #shortTwo.actions == 1 and shortTwo.actions[1].args[2] == "B1",
	tostring(dupMessage)
)
local dupFresh = Macro.duplicate("short one", "short copy")
check(
	"duplicate still copies to a new name",
	dupFresh == true and Macro.info("short copy") ~= nil,
	tostring(dupFresh)
)

data.MacroLoopDelay = 0.3
data.MacroSpeed = 1
data.MacroCheckpoint = false
posted = {}
check("a looping macro with a loop delay starts", Macro.play("short one", 2) == true)
Macro.update(0.1)
for _ = 1, 3 do
	Macro.update(0.1)
end
check(
	"the loop delay holds the next pass in real time",
	#posted == 1 and Macro.state.playing == true and Macro.state.loopsDone == 1 and Macro.state.elapsed == 0,
	string.format("posted=%s playing=%s loops=%s elapsed=%s", tostring(#posted), tostring(Macro.state.playing), tostring(Macro.state.loopsDone), tostring(Macro.state.elapsed))
)
busyWait(0.35)
Macro.update(0.1)
check(
	"the next pass runs after the loop delay",
	#posted == 2 and Macro.state.playing == false and Macro.state.loopsDone == 2 and Macro.state.lastResult == "completed",
	string.format("posted=%s playing=%s loops=%s result=%s", tostring(#posted), tostring(Macro.state.playing), tostring(Macro.state.loopsDone), tostring(Macro.state.lastResult))
)

data.MacroCheckpoint = true
posted = {}
Macro.play("short one", 3)
Macro.update(0.1)
local pauseCheckpoint = Macro.checkpoint()
check(
	"the checkpoint stays at zero during a loop delay",
	pauseCheckpoint ~= nil and pauseCheckpoint.elapsed == 0 and pauseCheckpoint.index == 1 and #posted == 1 and Macro.state.elapsed == 0,
	pauseCheckpoint and string.format("elapsed=%s index=%s posted=%s", tostring(pauseCheckpoint.elapsed), tostring(pauseCheckpoint.index), tostring(#posted))
)
Macro.stop()
Macro.clearCheckpoint()
data.MacroCheckpoint = false

data.MacroLoopDelay = 0
posted = {}
Macro.play("short one", 2)
Macro.update(0.1)
Macro.update(0.1)
check(
	"loop delay 0 runs loops without a pause",
	#posted == 2 and Macro.state.playing == false,
	tostring(#posted) .. "/" .. tostring(Macro.state.playing)
)
Macro.stop()

--------------------------------------------------------------------------------
-- Optimizer: OptimizerScanInterval
--------------------------------------------------------------------------------

print("== Optimizer: OptimizerScanInterval ==")
local octx = { state = {} }
octx.Util = loadModule("../../src/Util")(octx)
octx.Core = loadModule("../../src/Core")(octx)
octx.Config = loadModule("../../src/Config")(octx)
octx.Config.AutoLoad()
octx.Stats = loadModule("../../src/Stats")(octx)
octx.Diagnostics = {
	error = function(_, message)
		error("optimizer diagnostics error: " .. tostring(message), 0)
	end,
}
octx.Config.Data.PotatoMode = 1
octx.Config.Data.MemoryCleanup = false
octx.Config.Data.MultiInstanceSync = false
octx.Config.Data.OptimizerScanInterval = 30
local Optimizer = loadModule("../../src/Features/Optimizer")(octx)
octx.Optimizer = Optimizer
Optimizer.apply()
local scanEmitter = Instance.new("ParticleEmitter", "ScanEmitter")
scanEmitter.Enabled = true
scanEmitter.Parent = workspace
Optimizer.state.lastEffectScan = octx.Util.now()
Optimizer.update()
check("the effect scan waits for OptimizerScanInterval", scanEmitter.Enabled == true, tostring(scanEmitter.Enabled))
Optimizer.state.lastEffectScan = octx.Util.now() - 31
Optimizer.update()
check("the effect scan runs once OptimizerScanInterval has passed", scanEmitter.Enabled == false, tostring(scanEmitter.Enabled))
octx.Config.Data.OptimizerScanInterval = 5
Optimizer.state.lastEffectScan = octx.Util.now()
local laterEmitter = Instance.new("ParticleEmitter", "LaterEmitter")
laterEmitter.Enabled = true
laterEmitter.Parent = workspace
Optimizer.update()
check("the default 5 second interval still scans after 5 seconds", laterEmitter.Enabled == true, tostring(laterEmitter.Enabled))
Optimizer.state.lastEffectScan = octx.Util.now() - 6
Optimizer.update()
check("the 5 second interval scans once 5 seconds have passed", laterEmitter.Enabled == false, tostring(laterEmitter.Enabled))
Optimizer.setLevel(0)

--------------------------------------------------------------------------------
-- Watchdog: WatchdogErrorLimit and delayed backoff restart
--------------------------------------------------------------------------------

print("== Watchdog: WatchdogErrorLimit and delayed backoff ==")
local wctx = { state = { running = true } }
wctx.Util = ctx.Util
local wdata = {
	Watchdog = true,
	WatchdogTimeout = 2,
	WatchdogMaxRestarts = 0,
	WatchdogBackoff = false,
	WatchdogBackoffMax = 10,
	WatchdogAutoRecover = false,
	WatchdogErrorLimit = 0,
}
wctx.Config = {
	Get = function()
		return wdata
	end,
}
local wdErrors = {}
wctx.Diagnostics = {
	error = function(message)
		table.insert(wdErrors, tostring(message))
	end,
}
local Watchdog = loadModule("../../src/Watchdog.lua")(wctx)
Watchdog.spawn("alpha", 1, function() end)
local alpha = Watchdog.state.loops.alpha
alpha.consecutiveErrors = 4
Watchdog.supervise()
check("no error limit: an erroring loop keeps running", alpha.disabled ~= true and alpha.alive == true and Watchdog.state.disabled == 0, tostring(alpha.disabled))
wdata.WatchdogErrorLimit = 3
local errorResult = Watchdog.supervise()
check(
	"WatchdogErrorLimit disables a loop that keeps erroring",
	alpha.disabled == true and alpha.stopped == true and alpha.alive == false and alpha.stalled == true and type(alpha.disabledAt) == "number"
		and alpha.nextRestartAt == nil and Watchdog.state.disabled == 1 and #errorResult.disabled == 1 and errorResult.disabled[1] == "alpha",
	tostring(alpha.disabled) .. "/" .. tostring(alpha.alive) .. "/" .. tostring(#errorResult.disabled)
)
local disableEntry = Watchdog.history("alpha", 1)[1]
check(
	"the error limit disable is recorded in history",
	disableEntry ~= nil and disableEntry.kind == "disable" and tostring(disableEntry.detail):find("4 errors in a row", 1, true) ~= nil,
	disableEntry and tostring(disableEntry.detail)
)
check(
	"the error limit disable is reported",
	#wdErrors >= 1 and tostring(wdErrors[#wdErrors]):find("disabled loop alpha", 1, true) ~= nil,
	tostring(wdErrors[#wdErrors])
)

Watchdog.spawn("beta", 1, function() end)
local beta = Watchdog.state.loops.beta
beta.restarts = 2
wdata.WatchdogBackoff = true
beta.lastBeat = os.clock() - 50
local scheduleResult = Watchdog.supervise()
check(
	"restart backoff schedules the restart and does not start the loop at once",
	beta.restarts == 2 and type(beta.nextRestartAt) == "number" and beta.nextRestartAt > os.clock() and #scheduleResult.restarted == 0 and beta.alive == true,
	tostring(beta.restarts) .. "/" .. tostring(beta.nextRestartAt)
)
beta.lastBeat = os.clock()
local cancelResult = Watchdog.supervise()
check(
	"a loop that beats again cancels the pending backoff restart",
	beta.nextRestartAt == nil and beta.restarts == 2 and #cancelResult.restarted == 0 and beta.alive == true,
	tostring(beta.nextRestartAt)
)
beta.lastBeat = os.clock() - 50
local scheduleAgain = Watchdog.supervise()
check(
	"the backoff is scheduled again on the next stall",
	beta.nextRestartAt ~= nil and beta.restarts == 2 and #scheduleAgain.restarted == 0,
	tostring(beta.nextRestartAt)
)
beta.nextRestartAt = os.clock() - 1
beta.lastBeat = os.clock() - 50
local fireResult = Watchdog.supervise()
check(
	"the delayed restart runs when the backoff expires",
	beta.restarts == 3 and #fireResult.restarted == 1 and fireResult.restarted[1] == "beta" and beta.nextRestartAt == nil and beta.alive == true,
	tostring(beta.restarts) .. "/" .. tostring(#fireResult.restarted)
)

--------------------------------------------------------------------------------
-- Visuals: EspTracerBossesOnly
--------------------------------------------------------------------------------

print("== Visuals: EspTracerBossesOnly ==")
local vsettings = {
	TitanEsp = true,
	EspNapes = true,
	EspBosses = true,
	EspStations = false,
	EspDrops = false,
	EspPlayers = false,
	EspDangerZones = true,
	EspTracers = false,
	EspTracerBossesOnly = false,
	EspCurrentTarget = false,
	WaypointBeacon = false,
	EspMaxDistance = 0,
	EspDistanceLabels = false,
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
}
local vctx = { state = { running = true } }
vctx.Util = loadModule("../../src/Util")(vctx)
vctx.Core = loadModule("../../src/Core")(vctx)
vctx.Config = {
	Get = function()
		return vsettings
	end,
	Set = function(key, value)
		vsettings[key] = value
	end,
}
local titanList = {}
vctx.Targets = {
	getTitans = function()
		return titanList
	end,
}
vctx.Reload = {
	stations = function()
		return {}
	end,
}
local V = loadModule("../../src/Visuals")(vctx)
vctx.Visuals = V
local camera = mock.Workspace.CurrentCamera
local originalW2V = camera.WorldToViewportPoint
camera.WorldToViewportPoint = function()
	return Vector3.new(960, 540, 10), true
end

local function makeTitan(name, position, extra)
	local model = New("Model", name)
	local hitboxes = New("Folder", "Hitboxes")
	local hit = New("Folder", "Hit")
	local nape = New("BasePart", "Nape")
	nape.Position = position
	nape.Parent = hit
	hit.Parent = hitboxes
	hitboxes.Parent = model
	local humanoid = New("Humanoid", "Humanoid")
	humanoid.Health = 80
	humanoid.MaxHealth = 100
	humanoid.Parent = model
	local rootPart = New("BasePart", "HumanoidRootPart")
	rootPart.Position = position
	rootPart.Parent = model
	model.Parent = mock.Workspace
	local entry = {
		model = model,
		name = name,
		nape = nape,
		humanoid = humanoid,
		dist = math.sqrt(position.X * position.X + position.Y * position.Y + position.Z * position.Z),
	}
	if type(extra) == "table" then
		for key, value in pairs(extra) do
			entry[key] = value
		end
	end
	table.insert(titanList, entry)
	return entry
end

local normalEntry = makeTitan("Cycle4Normal", Vector3.new(10, 5, 0), {})
local bossEntry = makeTitan("Cycle4Boss", Vector3.new(14, 5, 0), { isBoss = true })
vsettings.EspTracers = true
V.update()
check("tracers are drawn for every titan by default", V.state.tracers == 2, tostring(V.state.tracers))
vsettings.EspTracerBossesOnly = true
V.update()
check("EspTracerBossesOnly keeps only the boss tracer", V.state.tracers == 1, tostring(V.state.tracers))
vsettings.EspTracerBossesOnly = false
V.update()
check("turning EspTracerBossesOnly off brings the normal tracer back", V.state.tracers == 2, tostring(V.state.tracers))
vsettings.EspTracers = false
V.update()
check("turning tracers off clears them", V.state.tracers == 0, tostring(V.state.tracers))
camera.WorldToViewportPoint = originalW2V
if normalEntry.model then
	normalEntry.model:Destroy()
end
if bossEntry.model then
	bossEntry.model:Destroy()
end

print((failures == 0 and ("all " .. tostring(checks) .. " checks passed") or (tostring(failures) .. " of " .. tostring(checks) .. " checks failed")))
if failures > 0 then
	error("cycle4 macros checks failed", 0)
end
