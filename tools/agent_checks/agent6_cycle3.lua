-- Agent 6 (Evolution Cycle 3) check runner: MacroRecorder + TaskSequencer.
-- Covers the portable JSON codec and file round trip, macro library helpers,
-- recording buffer editing, recording filters, playback modes, pause/resume,
-- playback checkpoints, statistics, Repeat and Parallel steps, per step
-- timeouts and TaskTimeoutScale, retry delay, history, queue templates and
-- validation, and progress persistence across teleports.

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

local ctx = { state = {} }
ctx.Util = loadModule("../../src/Util.lua")(ctx)
ctx.Core = loadModule("../../src/Core.lua")(ctx)

local data = {
	TaskQueue = {},
	AutoFarm = false,
	ClaimAchievements = true,
	ClaimQuests = true,
	ClaimBattlePass = true,
	MacroLoop = false,
	AutoExec = false,
	TaskLoop = false,
	ActiveMacro = "",
	RollMaxSpins = 5,
	MacroSpeed = 1,
	MacroSmooth = false,
	MacroSmoothTime = 0.25,
	MacroPlaybackMode = "Forward",
	MacroCheckpoint = false,
	MacroRecordKeys = true,
	MacroRecordActionsOnly = false,
	MacroWaypointSpacing = 1.5,
	TaskTimeoutScale = 1,
	TaskRetryDelay = 0,
	TaskPersistProgress = false,
	TaskRetryLimit = 0,
	TaskContinueOnError = true,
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
local stats = {
	record = function(field, amount)
		ctx.recordedStats = ctx.recordedStats or {}
		ctx.recordedStats[field] = (ctx.recordedStats[field] or 0) + (amount or 1)
	end,
}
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

local _, root = ctx.Core.player()

print("== MacroRecorder: JSON storage and file round trip ==")
check("recording starts for the library macro", Macro.startRecording("lib one") == true)
root.Position = Vector3.new(1, 2, 3)
Macro.addWaypoint()
if ctx.Remotes.listener then
	ctx.Remotes.listener("post", "Attacks", "Slash", true)
	ctx.Remotes.listener("post", "S_Equipment", "Spears", "Fire", Vector3.new(4, 5, 6))
end
Macro.addKey("E")
Macro.addAction("comment", { note = 'quote " and \n newline' })
local libSaved = Macro.stopRecording()
check("recording saves five mixed actions", libSaved == true and #Macro.actions == 5, #Macro.actions)
local rawFile = files["AOTRSuite/macros/lib one.json"]
check(
	"macro file is written without HttpService JSON",
	type(rawFile) == "string" and rawFile:find('"actions"', 1, true) ~= nil and rawFile:find('"Attacks"', 1, true) ~= nil,
	type(rawFile)
)
genv.AOTRDistributed.macros["lib one"] = nil
local fileInfo = Macro.info("lib one")
check(
	"macro loads from file without HttpService JSON",
	fileInfo ~= nil and fileInfo.actions == 5 and fileInfo.waypoints == 1 and fileInfo.remotes == 2 and fileInfo.keys == 1 and fileInfo.others == 1,
	fileInfo and string.format("a=%s w=%s r=%s k=%s o=%s", tostring(fileInfo.actions), tostring(fileInfo.waypoints), tostring(fileInfo.remotes), tostring(fileInfo.keys), tostring(fileInfo.others))
)

print("== MacroRecorder: export, import, duplicate, rename, info ==")
local exported, exportError = Macro.exportString("lib one")
check("exportString returns JSON text", type(exported) == "string" and exported:find('"name":"lib one"', 1, true) ~= nil, exportError)
local importedOk, importedName = Macro.importString(exported, "lib copy")
check("importString restores a macro under a new name", importedOk == true and importedName == "lib copy", importedName)
local copyInfo = Macro.info("lib copy")
check(
	"imported macro keeps every action",
	copyInfo ~= nil and copyInfo.actions == 5 and copyInfo.remotes == 2 and copyInfo.waypoints == 1 and copyInfo.keys == 1,
	copyInfo and copyInfo.actions
)
local copyActions = genv.AOTRDistributed.macros["lib copy"] and genv.AOTRDistributed.macros["lib copy"].actions or {}
local commentRestored = false
for _, action in ipairs(copyActions) do
	if action.kind == "comment" and action.note == 'quote " and \n newline' then
		commentRestored = true
	end
end
check("JSON round trip keeps quotes and newlines in strings", commentRestored == true)
local badImport, badImportMessage = Macro.importString("{not json")
local emptyImport = Macro.importString('{"name":"x","actions":[]}')
local arrayImport = Macro.importString("[1,2,3]")
check(
	"importString rejects malformed, empty and non macro data",
	badImport == false and emptyImport == false and arrayImport == false and type(badImportMessage) == "string",
	badImportMessage
)
local exportedMissing, missingExportMessage = Macro.exportString("does not exist")
check("exportString reports a missing macro", exportedMissing == nil and type(missingExportMessage) == "string")
recorded = {}
Macro.play("lib copy", 1)
for _ = 1, 30 do
	Macro.update(0.1)
end
check(
	"imported macro replays remotes with restored vectors",
	#recorded == 2 and recorded[2] ~= nil and recorded[2][4] ~= nil and recorded[2][4].X == 4 and recorded[2][4].Y == 5,
	recorded[2] and recorded[2][4] and recorded[2][4].X
)
local dupOk, dupName = Macro.duplicate("lib one", "lib dup")
check("duplicate copies a macro", dupOk == true and dupName == "lib dup" and Macro.info("lib dup") ~= nil and Macro.info("lib dup").actions == 5)
local dupSame = Macro.duplicate("lib one", "lib one")
local dupMissing = Macro.duplicate("no such macro", "lib target")
local dupBlank = Macro.duplicate("lib one", "   ")
check("duplicate validates names and source", dupSame == false and dupMissing == false and dupBlank == false)
local renOk, renName = Macro.rename("lib dup", "lib renamed")
check(
	"rename moves the macro and removes the old name",
	renOk == true and renName == "lib renamed" and Macro.info("lib renamed") ~= nil and Macro.info("lib dup") == nil
)
check(
	"rename refuses existing targets, blank names and the same name",
	Macro.rename("lib renamed", "lib one") == false and Macro.rename("lib renamed", "") == false and Macro.rename("lib renamed", "lib renamed") == false
)
local details = Macro.listDetails()
local foundRenamed, foundOriginal = false, false
for _, detail in ipairs(details) do
	if detail.name == "lib renamed" then
		foundRenamed = true
	elseif detail.name == "lib one" then
		foundOriginal = true
	end
end
check("listDetails lists macro metadata", foundRenamed == true and foundOriginal == true and #details >= 2)
local reportInfo = Macro.info("lib renamed")
check(
	"info reports duration and kind counts",
	reportInfo ~= nil and type(reportInfo.duration) == "number" and reportInfo.duration >= 0 and reportInfo.actions == 5,
	reportInfo and reportInfo.duration
)

print("== MacroRecorder: recording buffer editing ==")
Macro.startRecording("edit one")
root.Position = Vector3.new(0, 0, 0)
Macro.addWaypoint()
Macro.addKey("Q")
root.Position = Vector3.new(5, 0, 0)
Macro.addWaypoint()
local editCount = #Macro.actions
check("edit buffer starts with three entries", editCount == 3, editCount)
check(
	"removeLastWaypoint drops only the last waypoint",
	Macro.removeLastWaypoint() == true and #Macro.actions == 2 and Macro.actions[#Macro.actions].kind == "key",
	#Macro.actions
)
check("removeLastAction drops the last entry", Macro.removeLastAction() == true and #Macro.actions == 1)
local insertOk = Macro.insertWaypoint({ X = 7, Y = 8, Z = 9 }, 5)
check(
	"insertWaypoint adds a sorted checkpoint",
	insertOk == true and #Macro.actions == 2 and Macro.actions[2].kind == "waypoint" and Macro.actions[2].pos.x == 7 and Macro.actions[2].t == 5,
	insertOk
)
check("insertWaypoint rejects missing or invalid positions", Macro.insertWaypoint(nil, 1) == false and Macro.insertWaypoint({ x = 1 }, 1) == false)
local trimmed = Macro.trimAfter(1)
check("trimAfter removes actions after a time", trimmed == 1 and #Macro.actions == 1, trimmed)
check("trimAfter ignores negative times", Macro.trimAfter(-5) == 0 and #Macro.actions == 1)
check("trimAfter requires a numeric time", Macro.trimAfter("later") == 0)
local manualInsert = Macro.insertWaypoint({ x = 1, y = 1, z = 1 }, 0.5)
check("insertWaypoint keeps the timeline sorted", manualInsert == true and #Macro.actions == 2 and Macro.actions[2].pos.x == 1 and Macro.actions[2].t == 0.5)
check("stopRecording saves the first edited macro", Macro.stopRecording() == true and Macro.info("edit one") ~= nil and Macro.info("edit one").actions == 2)
check("clearActions works when not playing", Macro.clearActions() == true and #Macro.actions == 0)
check("insertWaypoint without a time fails when not recording", Macro.insertWaypoint({ x = 1, y = 1, z = 1 }) == false)
Macro.startRecording("edit two")
root.Position = Vector3.new(2, 2, 2)
Macro.addWaypoint()
check("recording continues after editing", #Macro.actions == 1)
check("insertWaypoint without a time uses the recording clock", Macro.insertWaypoint({ x = 3, y = 3, z = 3 }) == true and #Macro.actions == 2)
check("stopRecording saves the edited macro", Macro.stopRecording() == true and Macro.info("edit two") ~= nil and Macro.info("edit two").actions == 2)
Macro.clearActions()

print("== MacroRecorder: recording filters ==")
data.MacroRecordActionsOnly = true
Macro.startRecording("actions only")
root.Position = Vector3.new(10, 0, 0)
Macro.update(0.1)
if ctx.Remotes.listener then
	ctx.Remotes.listener("post", "Attacks", "M1")
end
Macro.update(0.1)
Macro.addKey("R")
check(
	"actions only mode skips automatic waypoints but keeps actions",
	#Macro.actions == 2 and Macro.actions[1].kind == "remote" and Macro.actions[2].kind == "key",
	#Macro.actions
)
check("manual addWaypoint still works in actions only mode", Macro.addWaypoint() == true and #Macro.actions == 3 and Macro.actions[3].kind == "waypoint")
check("actions only recording stops cleanly", Macro.stopRecording() == true)
data.MacroRecordActionsOnly = false

data.MacroWaypointSpacing = 3
Macro.startRecording("spacing")
root.Position = Vector3.new(0, 0, 0)
Macro.update(0.1)
root.Position = Vector3.new(1, 0, 0)
Macro.update(0.1)
local closeMoves = #Macro.actions
root.Position = Vector3.new(5, 0, 0)
Macro.update(0.1)
check(
	"MacroWaypointSpacing filters small moves",
	closeMoves == 1 and #Macro.actions == 2 and Macro.actions[2].pos.x == 5,
	tostring(closeMoves) .. "/" .. tostring(#Macro.actions)
)
Macro.stopRecording()
data.MacroWaypointSpacing = 0.1
Macro.startRecording("dense spacing")
root.Position = Vector3.new(20, 0, 0)
Macro.addWaypoint()
root.Position = Vector3.new(20.4, 0, 0)
Macro.addWaypoint()
check("MacroWaypointSpacing accepts dense waypoints when lowered", #Macro.actions == 2)
Macro.stopRecording()
data.MacroWaypointSpacing = 1.5

-- The Roblox mock signal Disconnect is a no-op, so stale listeners from
-- earlier recordings are dropped here before testing the key listener.
mock.services.UserInputService.InputBegan.connections = {}
data.MacroRecordKeys = false
Macro.startRecording("no keys")
mock.services.UserInputService.InputBegan:Fire({ KeyCode = { Name = "E" } })
local ignoredKeyCount = #Macro.actions
Macro.addKey("E")
check("MacroRecordKeys off ignores device key presses", ignoredKeyCount == 0, ignoredKeyCount)
Macro.stopRecording()
mock.services.UserInputService.InputBegan.connections = {}
data.MacroRecordKeys = true
Macro.startRecording("with keys")
mock.services.UserInputService.InputBegan:Fire({ KeyCode = { Name = "E" } })
check("MacroRecordKeys on records device key presses", #Macro.actions == 1 and Macro.actions[1].key == "E", #Macro.actions)
Macro.stopRecording()

print("== MacroRecorder: playback modes ==")
genv.AOTRDistributed.macros["modes"] = {
	name = "modes",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0, kind = "remote", args = { "Attacks", "First" } },
		{ t = 0, kind = "waypoint", pos = { x = 10, y = 0, z = 0 } },
		{ t = 1, kind = "remote", args = { "Attacks", "Last" } },
		{ t = 1, kind = "waypoint", pos = { x = 20, y = 0, z = 0 } },
	},
}
local function collectNames(calls)
	local names = {}
	for _, call in ipairs(calls) do
		table.insert(names, tostring(call[2]))
	end
	return table.concat(names, ",")
end

data.MacroPlaybackMode = "Forward"
recorded = {}
root.CFrame = CFrame.new(0, 0, 0)
check("forward mode starts", Macro.play("modes", 1) == true and Macro.state.direction == 1)
Macro.update(0.1)
local forwardFirst = collectNames(recorded)
local forwardX = root.CFrame.Position.X
for _ = 1, 12 do
	Macro.update(0.1)
end
check(
	"forward mode plays the timeline in order",
	forwardFirst == "First" and forwardX == 10 and collectNames(recorded) == "First,Last" and Macro.state.playing == false and root.CFrame.Position.X == 20,
	forwardFirst .. " | " .. collectNames(recorded) .. " | " .. tostring(root.CFrame.Position.X)
)

data.MacroPlaybackMode = "Reverse"
recorded = {}
root.CFrame = CFrame.new(0, 0, 0)
check("reverse mode starts", Macro.play("modes", 1) == true and Macro.state.direction == -1)
Macro.update(0.1)
local reverseFirst = collectNames(recorded)
local reverseX = root.CFrame.Position.X
for _ = 1, 12 do
	Macro.update(0.1)
end
check(
	"reverse mode plays the timeline backwards",
	reverseFirst == "Last" and reverseX == 20 and collectNames(recorded) == "Last,First" and Macro.state.playing == false and root.CFrame.Position.X == 10,
	reverseFirst .. " | " .. collectNames(recorded) .. " | " .. tostring(root.CFrame.Position.X)
)

data.MacroPlaybackMode = "Ping-Pong"
recorded = {}
root.CFrame = CFrame.new(0, 0, 0)
check("ping-pong mode starts", Macro.play("modes", 2) == true and Macro.state.direction == 1)
for _ = 1, 25 do
	Macro.update(0.1)
end
check(
	"ping-pong mode alternates direction each loop",
	collectNames(recorded) == "First,Last,Last,First" and Macro.state.playing == false and root.CFrame.Position.X == 10,
	collectNames(recorded) .. " | " .. tostring(Macro.state.loopsDone) .. " | " .. tostring(root.CFrame.Position.X)
)

data.MacroPlaybackMode = "weird value"
recorded = {}
root.CFrame = CFrame.new(0, 0, 0)
Macro.play("modes", 1)
Macro.update(0.1)
check("unknown MacroPlaybackMode falls back to forward", collectNames(recorded) == "First" and Macro.state.direction == 1)
Macro.stop()
data.MacroPlaybackMode = "Forward"

print("== MacroRecorder: pause, resume and checkpoints ==")
genv.AOTRDistributed.macros["timed pause"] = {
	name = "timed pause",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0, kind = "remote", args = { "Attacks", "P1" } },
		{ t = 1, kind = "remote", args = { "Attacks", "P2" } },
	},
}
recorded = {}
Macro.play("timed pause", 1)
Macro.update(0.1)
check("pause needs a playing macro", Macro.pause() == true and Macro.state.paused == true and Macro.state.playing == true)
local frozenElapsed = Macro.state.elapsed
for _ = 1, 20 do
	Macro.update(0.1)
end
check(
	"paused playback does not advance or replay",
	Macro.state.elapsed == frozenElapsed and #recorded == 1 and Macro.state.playing == true,
	tostring(Macro.state.elapsed) .. " vs " .. tostring(frozenElapsed)
)
check("pausing twice is rejected", Macro.pause() == false)
check("resume returns to playback", Macro.resume() == true and Macro.state.paused == false)
for _ = 1, 12 do
	Macro.update(0.1)
end
check("resumed playback finishes the macro", #recorded == 2 and Macro.state.playing == false)
check("pause and resume fail after playback finished", Macro.pause() == false and Macro.resume() == false)

data.MacroCheckpoint = true
Macro.clearCheckpoint()
genv.AOTRDistributed.macros["check route"] = {
	name = "check route",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0, kind = "remote", args = { "Attacks", "C1" } },
		{ t = 5, kind = "remote", args = { "Attacks", "C2" } },
		{ t = 10, kind = "remote", args = { "Attacks", "C3" } },
	},
}
recorded = {}
Macro.play("check route", 1)
Macro.update(0.1)
Macro.pause()
local pausedCheckpoint = Macro.checkpoint()
check(
	"pausing with MacroCheckpoint saves the position",
	pausedCheckpoint ~= nil and pausedCheckpoint.name == "check route" and pausedCheckpoint.index == 2,
	pausedCheckpoint and (tostring(pausedCheckpoint.name) .. " " .. tostring(pausedCheckpoint.index))
)
local resumedFromPause, resumedName = Macro.resumeCheckpoint()
check("resumeCheckpoint restores playback", resumedFromPause == true and resumedName == "check route" and Macro.state.playing == true and Macro.state.paused == false)
for _ = 1, 120 do
	Macro.update(0.1)
end
check(
	"resumed checkpoint does not replay finished steps",
	collectNames(recorded) == "C1,C2,C3" and Macro.state.playing == false and Macro.checkpoint() == nil,
	collectNames(recorded) .. " cp=" .. tostring(Macro.checkpoint() ~= nil)
)

recorded = {}
Macro.play("check route", 1)
Macro.update(0.1)
Macro.stop()
local stoppedCheckpoint = Macro.checkpoint()
check(
	"stopping with MacroCheckpoint saves the position",
	stoppedCheckpoint ~= nil and stoppedCheckpoint.name == "check route" and stoppedCheckpoint.index == 2 and Macro.state.playing == false,
	stoppedCheckpoint and stoppedCheckpoint.index
)
recorded = {}
check("resumeCheckpoint after stop returns true", Macro.resumeCheckpoint() == true and Macro.state.playing == true)
for _ = 1, 120 do
	Macro.update(0.1)
end
check("resumed macro after stop finishes once", collectNames(recorded) == "C2,C3" and Macro.state.playing == false and Macro.checkpoint() == nil, collectNames(recorded))

genv.AOTRDistributed.macros["loops two"] = {
	name = "loops two",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0, kind = "remote", args = { "Attacks", "L1" } },
		{ t = 5, kind = "remote", args = { "Attacks", "L2" } },
	},
}
recorded = {}
Macro.play("loops two", 2)
Macro.update(0.1)
Macro.stop()
local loopedCheckpoint = Macro.checkpoint()
check("checkpoint keeps the loop count", loopedCheckpoint ~= nil and loopedCheckpoint.loops == 2, loopedCheckpoint and loopedCheckpoint.loops)
recorded = {}
check("resumeCheckpoint restores a multi loop run", Macro.resumeCheckpoint() == true)
for _ = 1, 130 do
	Macro.update(0.1)
end
check(
	"resumed multi loop run completes every remaining loop",
	collectNames(recorded) == "L2,L1,L2" and Macro.state.playing == false and Macro.checkpoint() == nil,
	collectNames(recorded) .. " loops=" .. tostring(Macro.state.loopsDone)
)

Macro.play("loops two", 1)
Macro.update(0.1)
Macro.stop()
Macro.play("check route", 1)
check("starting a new macro clears the old checkpoint", Macro.checkpoint() == nil and Macro.state.playing == true)
Macro.stop()
data.MacroCheckpoint = false
Macro.clearCheckpoint()
check("resumeCheckpoint without a checkpoint fails", Macro.resumeCheckpoint() == false)
Macro.play("check route", 1)
Macro.update(0.1)
Macro.stop()
check("stopping with MacroCheckpoint off saves nothing", Macro.checkpoint() == nil)

data.MacroCheckpoint = true
genv.AOTRDistributed.macros["vanish"] = {
	name = "vanish",
	version = 1,
	savedAt = os.time(),
	actions = {
		{ t = 0, kind = "remote", args = { "Attacks", "V1" } },
		{ t = 5, kind = "remote", args = { "Attacks", "V2" } },
	},
}
Macro.play("vanish", 1)
Macro.update(0.1)
Macro.stop()
Macro.delete("vanish")
local goneResume, goneMessage = Macro.resumeCheckpoint()
check("resumeCheckpoint fails cleanly when the macro was deleted", goneResume == false and Macro.checkpoint() == nil and type(goneMessage) == "string", goneMessage)
data.MacroCheckpoint = false
Macro.stop()

print("== MacroRecorder: statistics ==")
local statsSnapshot = Macro.statistics()
check(
	"statistics count recordings, plays, completions and stops",
	statsSnapshot.recorded >= 7 and statsSnapshot.actionsRecorded > 0 and statsSnapshot.plays >= 6
		and statsSnapshot.completed >= 4 and statsSnapshot.stopped >= 4 and statsSnapshot.resumed >= 2
		and statsSnapshot.totalPlayTime >= 0 and statsSnapshot.lastRecordedAt > 0,
	string.format("rec=%s plays=%s done=%s stop=%s resume=%s", tostring(statsSnapshot.recorded), tostring(statsSnapshot.plays), tostring(statsSnapshot.completed), tostring(statsSnapshot.stopped), tostring(statsSnapshot.resumed))
)
statsSnapshot.plays = 9999
check("statistics returns a copy", Macro.statistics().plays ~= 9999)

print("== TaskSequencer: Repeat and Parallel steps ==")
data.AutoExec = false
data.TaskLoop = false
data.TaskRetryLimit = 0
data.TaskContinueOnError = true
data.TaskTimeoutScale = 1
data.TaskRetryDelay = 0
data.TaskPersistProgress = false
Sequencer.clearCheckpoint()
local function runQueue(iterations)
	for _ = 1, iterations or 30 do
		if not Sequencer.state.running then
			break
		end
		Sequencer.update(0.25)
	end
end

local reloadCalls = 0
ctx.Reload = {
	perform = function()
		reloadCalls = reloadCalls + 1
		return true
	end,
}
Sequencer.setQueue({ "Repeat:3:Reload", "Wait:0" })
check("Repeat queue starts", Sequencer.start() == true)
runQueue(30)
check(
	"Repeat runs one task N times",
	Sequencer.state.completed == 2 and Sequencer.state.failed == 0 and reloadCalls == 3 and Sequencer.state.running == false,
	string.format("completed=%s failed=%s calls=%s", tostring(Sequencer.state.completed), tostring(Sequencer.state.failed), tostring(reloadCalls))
)
local repeatDef = nil
for _, def in ipairs(Sequencer.availableTasks) do
	if def.id == "Repeat" then
		repeatDef = def
	end
end
check("Repeat is exposed in availableTasks", repeatDef ~= nil and repeatDef.arg == "<count>:<Task>")

local function refusedWith(fragment)
	local started = Sequencer.start()
	local errorText = tostring(Sequencer.state.lastError)
	return started == false and Sequencer.state.running == false and errorText:find(fragment, 1, true) ~= nil, errorText
end
Sequencer.setQueue({ "Repeat:0:Wait:0", "Wait:0" })
local r1, e1 = refusedWith("Repeat needs <count>:<Task>")
check("a malformed Repeat queue is refused before it starts", r1, e1)
Sequencer.setQueue({ "Repeat:2:Stop", "Wait:0" })
local r2, e2 = refusedWith("Repeat cannot wrap Stop")
check("a Repeat that wraps Stop is refused", r2, e2)
Sequencer.setQueue({ "Repeat:2:Nope", "Wait:0" })
local r3, e3 = refusedWith("Repeat target is not a task: Nope")
check("a Repeat with an unknown target is refused", r3, e3)
Sequencer.setQueue({ "Repeat:3", "Wait:0" })
local r4, e4 = refusedWith("Repeat needs <count>:<Task>")
check("a Repeat without a task token is refused", r4, e4)

claims = 0
local economyCalls = {}
ctx.Economy = {
	state = {},
	runOnce = function(kind)
		economyCalls[kind] = (economyCalls[kind] or 0) + 1
		return true
	end,
}
Sequencer.setQueue({ "Parallel:Claim|Quests|Equip", "Wait:0" })
check("Parallel queue starts", Sequencer.start() == true)
runQueue(10)
check(
	"Parallel runs every part then continues",
	claims == 1 and economyCalls.quests == 1 and economyCalls.equip == 1 and Sequencer.state.completed == 2 and Sequencer.state.failed == 0 and Sequencer.state.running == false,
	string.format("claims=%s q=%s e=%s completed=%s failed=%s", tostring(claims), tostring(economyCalls.quests), tostring(economyCalls.equip), tostring(Sequencer.state.completed), tostring(Sequencer.state.failed))
)
local parallelDef = nil
for _, def in ipairs(Sequencer.availableTasks) do
	if def.id == "Parallel" then
		parallelDef = def
	end
end
check("Parallel is exposed in availableTasks", parallelDef ~= nil)

local parallelFails = 0
ctx.Reload = {
	perform = function()
		parallelFails = parallelFails + 1
		error("parallel boom")
	end,
}
Sequencer.setQueue({ "Parallel:Reload|Wait:0", "Wait:0" })
Sequencer.start()
runQueue(10)
check(
	"a failing Parallel part fails the step and the queue continues",
	Sequencer.state.failed == 1 and Sequencer.state.completed == 1 and parallelFails == 1 and Sequencer.state.running == false,
	string.format("failed=%s completed=%s calls=%s", tostring(Sequencer.state.failed), tostring(Sequencer.state.completed), tostring(parallelFails))
)
Sequencer.setQueue({ "Parallel:Wait:0|Nope", "Wait:0" })
local p1, pe1 = refusedWith("Parallel part is not a task: Nope")
check("a Parallel with an unknown part is refused", p1, pe1)
Sequencer.setQueue({ "Parallel:Stop|Wait:0", "Wait:0" })
local p2, pe2 = refusedWith("Parallel cannot contain Stop")
check("a Parallel that contains Stop is refused", p2, pe2)
Sequencer.setQueue({ "Parallel:", "Wait:0" })
local p3, pe3 = refusedWith("Parallel needs tasks separated by |")
check("a Parallel without parts is refused", p3, pe3)

print("== TaskSequencer: per step timeout and TaskTimeoutScale ==")
data.TaskTimeoutScale = 1
Sequencer.setQueue({ "Wait:5@0.25", "Wait:0" })
Sequencer.start()
Sequencer.update(0.25)
busyWait(0.1)
Sequencer.update(0.25)
local stillWaiting = Sequencer.state.failed == 0 and Sequencer.state.running == true
busyWait(0.22)
Sequencer.update(0.25)
runQueue(5)
check(
	"a per step timeout overrides the task timeout",
	stillWaiting and Sequencer.state.failed == 1 and Sequencer.state.completed == 1 and tostring(Sequencer.state.errors[1]):find("timeout", 1, true) ~= nil,
	string.format("still=%s failed=%s completed=%s err=%s", tostring(stillWaiting), tostring(Sequencer.state.failed), tostring(Sequencer.state.completed), tostring(Sequencer.state.errors[1]))
)

data.TaskTimeoutScale = 0.5
Sequencer.setQueue({ "Wait:5@0.5" })
Sequencer.start()
Sequencer.update(0.25)
busyWait(0.4)
Sequencer.update(0.25)
check(
	"TaskTimeoutScale scales the timeout",
	Sequencer.state.failed == 1 and Sequencer.state.running == false,
	string.format("failed=%s running=%s", tostring(Sequencer.state.failed), tostring(Sequencer.state.running))
)
data.TaskTimeoutScale = 1

print("== TaskSequencer: retry delay, history and summary ==")
data.TaskRetryLimit = 1
data.TaskRetryDelay = 0.4
local flaky = 0
ctx.Reload = {
	perform = function()
		flaky = flaky + 1
		if flaky == 1 then
			error("flaky failure")
		end
		return true
	end,
}
Sequencer.setQueue({ "Reload" })
Sequencer.start()
Sequencer.update(0.25)
check(
	"retry delay holds the retry until the delay passes",
	Sequencer.state.running == true and Sequencer.state.retryAt > 0 and flaky == 1 and Sequencer.state.retries == 1,
	string.format("running=%s retryAt=%s calls=%s retries=%s", tostring(Sequencer.state.running), tostring(Sequencer.state.retryAt), tostring(flaky), tostring(Sequencer.state.retries))
)
Sequencer.update(0.25)
check("a retry before the delay does not run", flaky == 1 and Sequencer.state.running == true)
busyWait(0.5)
Sequencer.update(0.25)
Sequencer.update(0.25)
check(
	"the retry runs after the delay and succeeds",
	flaky == 2 and Sequencer.state.completed == 1 and Sequencer.state.failed == 0 and Sequencer.state.running == false,
	string.format("calls=%s completed=%s failed=%s running=%s", tostring(flaky), tostring(Sequencer.state.completed), tostring(Sequencer.state.failed), tostring(Sequencer.state.running))
)
data.TaskRetryDelay = 0
data.TaskRetryLimit = 0

local history = Sequencer.history(10)
check(
	"task history records recent steps newest first",
	type(history) == "table" and #history >= 4 and history[1].ok == true and type(history[1].task) == "string" and history[1].task == "Reload",
	history[1] and history[1].task
)
local failedEntry = false
for _, entry in ipairs(Sequencer.history(50)) do
	if entry.ok == false then
		failedEntry = true
	end
end
check("task history keeps failed steps", failedEntry == true)
local summary = Sequencer.lastRunSummary()
check(
	"lastRunSummary reports the run counters",
	type(summary) == "table" and summary.completed == 1 and summary.failed == 0 and summary.retries == 1 and type(summary.duration) == "number" and summary.finishedAt >= summary.startedAt,
	string.format("completed=%s failed=%s retries=%s", tostring(summary.completed), tostring(summary.failed), tostring(summary.retries))
)

print("== TaskSequencer: templates and validation ==")
local templates = Sequencer.templates()
check("queue templates are exposed", #templates >= 4 and templates[1].name ~= nil and type(templates[1].queue) == "table")
templates[1].queue[1] = "Tampered"
local freshTemplates = Sequencer.templates()
check("templates return deep copies", freshTemplates[1].queue[1] ~= "Tampered")
local applied, appliedName = Sequencer.applyTemplate("raid grind")
check(
	"applyTemplate loads a template case insensitively",
	applied == true and appliedName == "Raid Grind" and Sequencer.getQueue()[1] == "Raids:3",
	tostring(appliedName)
)
check("applyTemplate rejects unknown names", Sequencer.applyTemplate("nope") == false)
local templateProblem = nil
for _, template in ipairs(freshTemplates) do
	local problems = Sequencer.validate(template.queue)
	if #problems > 0 then
		templateProblem = template.name .. ": " .. table.concat(problems, "; ")
	end
end
check("every built in template validates", templateProblem == nil, templateProblem)
local validProblems = Sequencer.validate({ "Claim", "If:AutoFarm", "Wait:0", "Repeat:2:Reload", "Parallel:Wait:0|Claim", "Wait:1@20" })
check("a valid queue reports no problems", #validProblems == 0, table.concat(validProblems, "; "))
local emptyProblems = Sequencer.validate({})
check("validate flags an empty queue", #emptyProblems == 1 and emptyProblems[1] == "the queue is empty")
local badProblems = Sequencer.validate({
	"Bogus",
	"If:AutoFarm",
	"IfNot:AutoFarm",
	"If:",
	"If:NotARealSetting",
	"Wait:abc",
	"Repeat:0:Wait:1",
	"Repeat:2:Stop",
	"Parallel:Wait:0|Nope",
	"Parallel:Wait:0|Parallel:Wait:0",
	"Macro:",
	"Wait:0@0",
	"If:AutoFarm",
})
local joinedProblems = table.concat(badProblems, "\n")
check(
	"validate catches unknown tasks, bad conditions, bad args and bad timeouts",
	#badProblems >= 10
		and joinedProblems:find("unknown task 'Bogus'", 1, true) ~= nil
		and joinedProblems:find("condition needs a setting name", 1, true) ~= nil
		and joinedProblems:find("unknown condition setting 'NotARealSetting'", 1, true) ~= nil
		and joinedProblems:find("condition without a task", 1, true) ~= nil
		and joinedProblems:find("Wait needs a number", 1, true) ~= nil
		and joinedProblems:find("Repeat needs <count>:<Task>", 1, true) ~= nil
		and joinedProblems:find("Repeat cannot wrap Stop", 1, true) ~= nil
		and joinedProblems:find("Parallel part is not a task", 1, true) ~= nil
		and joinedProblems:find("Parallel cannot contain Parallel", 1, true) ~= nil
		and joinedProblems:find("Macro needs a macro name", 1, true) ~= nil
		and joinedProblems:find("invalid timeout", 1, true) ~= nil,
	joinedProblems
)

print("== TaskSequencer: progress persistence across teleports ==")
Sequencer.clearCheckpoint()
data.TaskPersistProgress = true
data.TaskRetryLimit = 0
data.TaskLoop = false
reloadCalls = 0
ctx.Reload = {
	perform = function()
		reloadCalls = reloadCalls + 1
		return true
	end,
}
Sequencer.setQueue({ "Wait:5", "Reload", "Claim" })
Sequencer.start()
local startCheckpoint = Sequencer.checkpoint()
check(
	"progress checkpoint saved when a task begins",
	startCheckpoint ~= nil and startCheckpoint.index == 1 and #startCheckpoint.queue == 3 and startCheckpoint.queue[1] == "Wait:5",
	startCheckpoint and (tostring(startCheckpoint.index) .. " " .. tostring(#startCheckpoint.queue))
)
Sequencer.stop()
local stoppedProgress = Sequencer.checkpoint()
check(
	"stopping saves the current step",
	stoppedProgress ~= nil and stoppedProgress.index == 1 and stoppedProgress.queue[1] == "Wait:5" and Sequencer.state.running == false,
	stoppedProgress and stoppedProgress.index
)
local sharedCheckpoint = genv.AOTRDistributed.taskCheckpoint
sharedCheckpoint.index = 2
local resumedOk = Sequencer.resumeCheckpoint()
runQueue(10)
check(
	"resumeCheckpoint continues from the saved step",
	resumedOk == true and reloadCalls == 1 and Sequencer.state.completed == 2 and Sequencer.state.running == false and Sequencer.checkpoint() == nil,
	string.format("resumed=%s calls=%s completed=%s cp=%s", tostring(resumedOk), tostring(reloadCalls), tostring(Sequencer.state.completed), tostring(Sequencer.checkpoint() ~= nil))
)

Sequencer.setQueue({ "Wait:0", "Claim" })
Sequencer.start()
local autoCode = Sequencer.buildAutoExecCode()
check(
	"auto exec code embeds the progress checkpoint",
	autoCode:find("AOTRPendingTasks", 1, true) ~= nil and autoCode:find("AOTRTaskCheckpoint", 1, true) ~= nil and autoCode:find("queue=", 1, true) ~= nil and autoCode:find("AOTR-standalone.lua", 1, true) ~= nil,
	autoCode
)
local queuedCode = nil
queue_on_teleport = function(code)
	queuedCode = code
end
data.AutoExec = true
local autoApplied = Sequencer.applyAutoExec()
queue_on_teleport = nil
data.AutoExec = false
check(
	"applyAutoExec queues the checkpoint script",
	autoApplied == true and type(queuedCode) == "string" and queuedCode:find("AOTRTaskCheckpoint", 1, true) ~= nil,
	tostring(queuedCode)
)
Sequencer.stop(true)
Sequencer.clearCheckpoint()
data.TaskPersistProgress = false
local noPersistCode = Sequencer.buildAutoExecCode({ "Claim" })
check("auto exec code skips checkpoints when TaskPersistProgress is off", noPersistCode:find("AOTRTaskCheckpoint", 1, true) == nil)

data.TaskPersistProgress = true
genv.AOTRPendingTasks = { "Wait:0", "Claim" }
genv.AOTRTaskCheckpoint = {
	queue = { "Wait:0", "Claim" },
	index = 2,
	completed = 1,
	failed = 0,
	skipped = 0,
	retries = 0,
	attempt = 1,
	savedAt = os.time(),
}
local ctx2 = { state = {} }
ctx2.Util = ctx.Util
ctx2.Core = ctx.Core
local data2 = { TaskQueue = {}, TaskPersistProgress = true }
ctx2.Config = {
	Get = function()
		return data2
	end,
	Set = function(key, value)
		data2[key] = value
	end,
	notifyChanged = function() end,
}
ctx2.Stats = stats
local Sequencer2 = loadModule("../../src/Features/TaskSequencer.lua")(ctx2)
local restoredCheckpoint = Sequencer2.checkpoint()
check(
	"factory restores the queue and checkpoint after a teleport",
	#data2.TaskQueue == 2 and genv.AOTRPendingTasks == nil and genv.AOTRTaskCheckpoint == nil
		and restoredCheckpoint ~= nil and restoredCheckpoint.index == 2 and restoredCheckpoint.completed == 1,
	string.format("queue=%s pending=%s boot=%s cp=%s", tostring(#data2.TaskQueue), tostring(genv.AOTRPendingTasks), tostring(genv.AOTRTaskCheckpoint), tostring(restoredCheckpoint and restoredCheckpoint.index))
)
ctx2.Reload = {
	perform = function()
		return true
	end,
}
ctx2.Claim = ctx.Claim
claims = 0
local resumed2 = Sequencer2.resumeCheckpoint()
for _ = 1, 5 do
	Sequencer2.update(0.25)
end
check(
	"restored checkpoint resumes from the saved step",
	resumed2 == true and claims == 1 and Sequencer2.state.completed == 2 and Sequencer2.state.failed == 0 and Sequencer2.state.running == false,
	string.format("resumed=%s claims=%s completed=%s running=%s", tostring(resumed2), tostring(claims), tostring(Sequencer2.state.completed), tostring(Sequencer2.state.running))
)
check("resumeCheckpoint without a checkpoint reports false", Sequencer2.resumeCheckpoint() == false and Sequencer2.checkpoint() == nil)

print((failures == 0 and ("all " .. tostring(checks) .. " checks passed") or (tostring(failures) .. " of " .. tostring(checks) .. " checks failed")))
if failures > 0 then
	error("agent6 cycle 3 checks failed", 0)
end
