-- Agent 6 local checks: MacroRecorder + TaskSequencer.
local failures = 0
local function check(name, condition, detail)
	if condition then
		print("  ok   " .. name)
	else
		failures = failures + 1
		print("  FAIL " .. name .. (detail and (" -> " .. tostring(detail)) or ""))
	end
end

local mock = require("../robloxmock")()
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

local ctx = { state = {} }
ctx.Util = loadModule("../../src/Util.lua")(ctx)
ctx.Core = loadModule("../../src/Core.lua")(ctx)

local data = { TaskQueue = {}, ClaimAchievements = true, ClaimQuests = true, ClaimBattlePass = true, MacroLoop = false, AutoExec = false, TaskLoop = false, ActiveMacro = "", RollMaxSpins = 5 }
ctx.Config = {
	Get = function()
		return data
	end,
	Set = function(key, value)
		data[key] = value
	end,
	notifyChanged = function() end,
}
local recorded = {}
ctx.Remotes = {
	post = function(...)
		table.insert(recorded, table.pack(...))
		return true
	end,
	onAction = function(listener)
		ctx.Remotes.listener = listener
		return function()
			ctx.Remotes.listener = nil
		end
	end,
}
local stats = { record = function(field, amount)
	ctx.recordedStats = ctx.recordedStats or {}
	ctx.recordedStats[field] = (ctx.recordedStats[field] or 0) + (amount or 1)
end }
ctx.Stats = stats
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

print("== MacroRecorder ==")
check("start recording", Macro.startRecording("route one") == true)
local _, root = ctx.Core.player()
root.Position = Vector3.new(1, 2, 3)
Macro.addWaypoint()
ctx.Remotes.post("Attacks", "Slash", true)
if ctx.Remotes.listener then
	ctx.Remotes.listener("post", "Attacks", "Slash", true)
	ctx.Remotes.listener("post", "Hitboxes", "Register", root, 10, 20)
	ctx.Remotes.listener("post", "S_Equipment", "Spears", "Fire", Vector3.new(4, 5, 6))
end
Macro.addKey("Space")
check("actions recorded", #Macro.actions >= 2, #Macro.actions)
check("hitbox with instance skipped", #Macro.actions == 4, #Macro.actions)
local saveOk = Macro.stopRecording()
check("stop recording saves", saveOk == true)
check("macro saved to memory", genv.AOTRDistributed.macros["route one"] ~= nil)
check("list has the macro", Macro.list()[1] == "route one", Macro.list()[1])
check("recorded without onAction hook still stores waypoints", type(genv.AOTRDistributed.macros["route one"].actions[1].pos) == "table")

recorded = {}
check("play starts", Macro.play("route one", 1) == true)
for _ = 1, 40 do
	Macro.update(0.1)
end
check("playback finished", Macro.state.playing == false)
check("remote actions replayed", #recorded == 2, #recorded)
check("vector argument restored", recorded[2] ~= nil and recorded[2][4] ~= nil and recorded[2][4].X == 4, recorded[2] and recorded[2][4] and recorded[2][4].X)
check("macro run counted", (ctx.recordedStats or {}).macroRuns == 1)
check("missing macro rejected", Macro.play("nope", 1) == false)
check("delete removes macro", Macro.delete("route one") == true and Macro.list()[1] == nil)

print("== TaskSequencer ==")
Sequencer.setQueue({ "Wait:0", "Claim", "Stop", "Claim" })
check("queue stored", #Sequencer.getQueue() == 4)
check("start queue", Sequencer.start() == true)
for _ = 1, 12 do
	Sequencer.update(0.25)
end
check("stop task stops queue", Sequencer.state.running == false)
check("tasks before stop completed", Sequencer.state.completed == 3, Sequencer.state.completed)
check("stop skipped trailing task", claims == 1, claims)

Sequencer.setQueue({ "BogusTask", "Wait:0" })
local bogusStarted = Sequencer.start()
for _ = 1, 6 do
	Sequencer.update(0.25)
end
check(
	"a queue with an unknown task is refused before it starts",
	bogusStarted == false and Sequencer.state.running == false and Sequencer.state.completed == 3
		and type(Sequencer.state.lastError) == "string" and Sequencer.state.lastError:find("unknown task 'BogusTask'", 1, true) ~= nil,
	tostring(Sequencer.state.lastError)
)

Sequencer.setQueue({})
check("add task", Sequencer.addTask("Wait:1") == true)
check("add second task", Sequencer.addTask("Claim") == true)
check("move task down", Sequencer.moveTask(1, 1) == true and Sequencer.getQueue()[1] == "Claim")
check("remove task", Sequencer.removeTask(1) == true and #Sequencer.getQueue() == 1)
Sequencer.setQueue({})

local code = Sequencer.buildAutoExecCode({ "Claim", "Raids:3" })
check("auto exec code restores tasks", code:find("AOTRPendingTasks", 1, true) ~= nil and code:find("Raids:3", 1, true) ~= nil)
check("auto exec code loads the suite", code:find("AOTR-standalone.lua", 1, true) ~= nil)

data.TaskQueue = { "Claim" }
data.AutoExec = true
genv.AOTRPendingTasks = nil
check("apply auto exec without queue_on_teleport reports false", Sequencer.applyAutoExec() == false and type(genv.AOTRPendingTasks) == "table")
local queuedCode = nil
queue_on_teleport = function(code)
	queuedCode = code
end
check("apply auto exec queues the teleport script", Sequencer.applyAutoExec() == true and type(queuedCode) == "string" and queuedCode:find("Claim", 1, true) ~= nil)
queue_on_teleport = nil

print("== Macro speed & smoothing ==")
data.MacroSmooth = false
data.MacroSmoothTime = 0.25
data.MacroSpeed = 2
genv.AOTRDistributed.macros["timed"] = {
	name = "timed",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0, kind = "remote", args = { "Attacks", "Slash", true } },
		{ t = 0.5, kind = "key", key = "Space" },
		{ t = 1.0, kind = "remote", args = { "Attacks", "M1" } },
	},
}
recorded = {}
check("timed macro loads", Macro.play("timed", 1) == true)
for _ = 1, 5 do
	Macro.update(0.1)
end
check("speed 2 finishes a 1s macro in 5 ticks", Macro.state.playing == false and #recorded == 2, tostring(#recorded))

data.MacroSpeed = 1
recorded = {}
Macro.play("timed", 1)
for _ = 1, 5 do
	Macro.update(0.1)
end
check("speed 1 is still running after 5 ticks", Macro.state.playing == true and #recorded == 1, tostring(#recorded))
for _ = 1, 10 do
	Macro.update(0.1)
end
check("speed 1 finishes later", Macro.state.playing == false and #recorded == 2, tostring(#recorded))

data.MacroSpeed = 99
genv.AOTRDistributed.macros["clamp"] = {
	name = "clamp",
	version = 1,
	savedAt = os.time(),
	actions = { { t = 0.45, kind = "remote", args = { "Attacks", "M1" } } },
}
recorded = {}
Macro.play("clamp", 1)
Macro.update(0.1)
check("MacroSpeed is clamped to 4", #recorded == 0 and Macro.state.playing == true, tostring(#recorded))
Macro.update(0.1)
check("clamped speed finishes the action on the next tick", #recorded == 1 and Macro.state.playing == false)

data.MacroSpeed = "fast"
recorded = {}
Macro.play("clamp", 1)
for _ = 1, 4 do
	Macro.update(0.1)
end
check("invalid MacroSpeed falls back to 1", Macro.state.playing == true and #recorded == 0, tostring(Macro.state.elapsed))
Macro.update(0.1)
check("fallback speed finishes at normal rate", Macro.state.playing == false and #recorded == 1)

data.MacroSpeed = 1
data.MacroSmooth = true
data.MacroSmoothTime = 0.4
genv.AOTRDistributed.macros["smooth route"] = {
	name = "smooth route",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0.0, kind = "waypoint", pos = { x = 10, y = 0, z = 0 } },
		{ t = 0.4, kind = "waypoint", pos = { x = 20, y = 0, z = 0 } },
	},
}
root.CFrame = CFrame.new(0, 0, 0)
recorded = {}
Macro.play("smooth route", 1)
Macro.update(0.1)
local smoothX1 = root.CFrame.Position.X
check("smooth glide moves part of the way on the first tick", smoothX1 > 1 and smoothX1 < 9, smoothX1)
Macro.update(0.1)
local smoothX2 = root.CFrame.Position.X
check("smooth glide keeps moving toward the waypoint", smoothX2 > smoothX1 and smoothX2 < 10, tostring(smoothX1) .. " -> " .. tostring(smoothX2))
Macro.update(0.1)
Macro.update(0.1)
local smoothEnd = root.CFrame.Position.X
check("smooth macro finishes with a glide, not a direct jump", Macro.state.playing == false and smoothEnd > 9 and smoothEnd < 20, tostring(smoothEnd))

data.MacroSmooth = false
root.CFrame = CFrame.new(0, 0, 0)
Macro.play("smooth route", 1)
Macro.update(0.1)
local directX = root.CFrame.Position.X
check("smooth off keeps the direct waypoint jump", directX == 10, tostring(directX))
Macro.stop()
Macro.delete("timed")
Macro.delete("clamp")
Macro.delete("smooth route")

Macro.startRecording("empty route")
local emptySaved = Macro.stopRecording()
check("empty recording is rejected and state is cleared", emptySaved == false and Macro.state.currentMacro == nil and Macro.state.recording == false)

print("== Sequencer retry, conditions & error policy ==")
data.AutoExec = false
data.TaskLoop = false
data.TaskRetryLimit = nil
data.TaskContinueOnError = nil
data.AutoFarm = true

local reloadCalls = 0
ctx.Reload = {
	perform = function()
		reloadCalls = reloadCalls + 1
		if reloadCalls < 3 then
			error("temporary reload failure")
		end
		return true
	end,
}
data.TaskRetryLimit = 2
Sequencer.setQueue({ "Reload" })
check("retry queue starts", Sequencer.start() == true)
for _ = 1, 6 do
	Sequencer.update(0.25)
end
check(
	"failed task is retried until it succeeds",
	Sequencer.state.completed == 1 and Sequencer.state.failed == 0 and reloadCalls == 3 and Sequencer.state.retries == 2 and Sequencer.state.running == false,
	string.format("completed=%s failed=%s calls=%s retries=%s", tostring(Sequencer.state.completed), tostring(Sequencer.state.failed), tostring(reloadCalls), tostring(Sequencer.state.retries))
)

local failingCalls = 0
ctx.Reload = {
	perform = function()
		failingCalls = failingCalls + 1
		error("permanent reload failure")
	end,
}
data.TaskRetryLimit = 1
data.TaskContinueOnError = nil
Sequencer.setQueue({ "Reload", "Wait:0" })
Sequencer.start()
for _ = 1, 6 do
	Sequencer.update(0.25)
end
check(
	"exhausted retries count as one failure and the queue continues by default",
	Sequencer.state.failed == 1 and Sequencer.state.completed == 1 and failingCalls == 2 and #Sequencer.state.errors == 1,
	string.format("failed=%s completed=%s calls=%s errors=%s", tostring(Sequencer.state.failed), tostring(Sequencer.state.completed), tostring(failingCalls), tostring(#Sequencer.state.errors))
)

data.TaskRetryLimit = 0
data.TaskContinueOnError = false
local stoppedCalls = 0
ctx.Reload = {
	perform = function()
		stoppedCalls = stoppedCalls + 1
		error("fatal reload failure")
	end,
}
Sequencer.setQueue({ "Reload", "Wait:0" })
Sequencer.start()
for _ = 1, 4 do
	Sequencer.update(0.25)
end
check(
	"continue on error off stops the queue after the failure",
	Sequencer.state.running == false and Sequencer.state.failed == 1 and Sequencer.state.completed == 0 and stoppedCalls == 1 and tostring(Sequencer.state.lastResult):find("stopped after error", 1, true) ~= nil,
	tostring(Sequencer.state.lastResult)
)

Sequencer.setQueue({ "Nope", "Wait:0" })
local nopeStarted = Sequencer.start()
Sequencer.update(0.25)
check(
	"a queue with an unknown task is refused even with continue on error off",
	nopeStarted == false and Sequencer.state.running == false and Sequencer.state.completed == 0
		and tostring(Sequencer.state.lastError):find("unknown task 'Nope'", 1, true) ~= nil,
	tostring(Sequencer.state.lastError)
)
data.TaskContinueOnError = nil

data.AutoFarm = true
local claimsBefore = claims
Sequencer.setQueue({ "If:AutoFarm", "Claim", "IfNot:AutoFarm", "Wait:0" })
check("conditional queue starts", Sequencer.start() == true)
for _ = 1, 6 do
	Sequencer.update(0.25)
end
check(
	"If runs the next step when the setting is true and IfNot skips it when true",
	Sequencer.state.running == false and Sequencer.state.completed == 1 and Sequencer.state.skipped == 1 and claims == claimsBefore + 1,
	string.format("completed=%s skipped=%s claims=%s", tostring(Sequencer.state.completed), tostring(Sequencer.state.skipped), tostring(claims - claimsBefore))
)

data.AutoFarm = false
claimsBefore = claims
Sequencer.setQueue({ "If:AutoFarm", "Claim", "IfNot:AutoFarm", "Wait:0" })
check("conditional queue with a false first condition starts", Sequencer.start() == true)
for _ = 1, 6 do
	Sequencer.update(0.25)
end
check(
	"failed If skips Claim and passing IfNot runs Wait",
	Sequencer.state.running == false and Sequencer.state.completed == 1 and Sequencer.state.skipped == 1 and claims == claimsBefore,
	string.format("completed=%s skipped=%s claims=%s", tostring(Sequencer.state.completed), tostring(Sequencer.state.skipped), tostring(claims - claimsBefore))
)

data.AutoFarm = true
Sequencer.setQueue({ "If:autofarm", "Wait:0" })
Sequencer.start()
for _ = 1, 3 do
	Sequencer.update(0.25)
end
check("condition setting names are case insensitive", Sequencer.state.completed == 1 and Sequencer.state.failed == 0 and Sequencer.state.skipped == 0, string.format("completed=%s failed=%s skipped=%s", tostring(Sequencer.state.completed), tostring(Sequencer.state.failed), tostring(Sequencer.state.skipped)))

local hasIf, hasIfNot = false, false
for _, def in ipairs(Sequencer.availableTasks) do
	if def.id == "If" then
		hasIf = true
	elseif def.id == "IfNot" then
		hasIfNot = true
	end
end
check("sequencer exposes the condition tasks for the interface", hasIf and hasIfNot)

data.TaskLoop = true
Sequencer.setQueue({ "If:MissingSetting" })
local loopOk, loopStarted = pcall(Sequencer.start)
for _ = 1, 3 do
	Sequencer.update(0.25)
end
check("TaskLoop with only failing conditions ends cleanly without hanging", loopOk == true and Sequencer.state.running == false and loopStarted == false, tostring(loopStarted) .. "/" .. tostring(Sequencer.state.running))
data.TaskLoop = false
data.TaskQueue = {}

-- Factory restore of pending tasks
local ctx2 = { state = {} }
ctx2.Util = ctx.Util
ctx2.Core = ctx.Core
local data2 = { TaskQueue = {}, AutoExec = false }
ctx2.Config = { Get = function() return data2 end, Set = function(k, v) data2[k] = v end, notifyChanged = function() end }
ctx2.Stats = stats
genv.AOTRPendingTasks = { "Claim", "Wait:2" }
local Sequencer2 = loadModule("../../src/Features/TaskSequencer.lua")(ctx2)
check("factory restores pending tasks", #data2.TaskQueue == 2 and genv.AOTRPendingTasks == nil, #data2.TaskQueue)

print(failures == 0 and "agent6 checks passed" or (failures .. " checks failed"))
if failures > 0 then
	error("agent6 checks failed", 0)
end
