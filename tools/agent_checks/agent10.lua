-- Agent 10 self check: exercises Watchdog, Diagnostics, Util, Remotes,
-- Safety, Stats, Targets, GameUI and Loader against small mocks.
-- Run: ./tools/luau/luau.exe tools/agent_checks/agent10.lua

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
		Visible = true,
		Text = "",
		Enabled = true,
		AbsolutePosition = { X = 10, Y = 10 },
		AbsoluteSize = { X = 100, Y = 30 },
	}
	instance.__typename = "Instance"
	local parents = {
		TextButton = { "GuiObject", "TextLabel" },
		TextLabel = { "GuiObject" },
		Frame = { "GuiObject" },
		ScrollingFrame = { "Frame", "GuiObject" },
		ScreenGui = { "LayerCollector" },
	}
	function instance:IsA(class)
		if class == self.ClassName then
			return true
		end
		for _, parent in ipairs(parents[self.ClassName] or {}) do
			if parent == class then
				return true
			end
		end
		return false
	end
	function instance:AddChild(child)
		child.Parent = self
		table.insert(self.Children, child)
		return child
	end
	function instance:FindFirstChild(childName, recursive)
		for _, child in ipairs(self.Children) do
			if child.Name == childName then
				return child
			end
			if recursive then
				local found = child:FindFirstChild(childName, true)
				if found then
					return found
				end
			end
		end
		return nil
	end
	function instance:FindFirstChildOfClass(class)
		for _, child in ipairs(self.Children) do
			if child.ClassName == class then
				return child
			end
		end
		return nil
	end
	function instance:FindFirstChildWhichIsA(class, recursive)
		for _, child in ipairs(self.Children) do
			if child:IsA(class) then
				return child
			end
			if recursive then
				local found = child:FindFirstChildWhichIsA(class, true)
				if found then
					return found
				end
			end
		end
		return nil
	end
	function instance:FindFirstAncestorOfClass(class)
		local parent = self.Parent
		while parent do
			if parent:IsA(class) then
				return parent
			end
			parent = parent.Parent
		end
		return nil
	end
	function instance:GetChildren()
		return self.Children
	end
	function instance:GetDescendants()
		local out = {}
		local function walk(node)
			for _, child in ipairs(node.Children) do
				table.insert(out, child)
				walk(child)
			end
		end
		walk(self)
		return out
	end
	function instance:GetAttribute(key)
		return self.Attributes[key]
	end
	function instance:GetAttributes()
		return self.Attributes
	end
	function instance:SetAttribute(key, value)
		self.Attributes[key] = value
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
local realPrint = print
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

local httpService = service("HttpService")
httpService.JSONEncode = function(_, value)
	if type(value) == "table" then
		return "{...}"
	end
	return tostring(value)
end
httpService.JSONDecode = function(_, text)
	return { ok = true, source = text }
end

local vim = service("VirtualInputManager")
local clicks = 0
vim.SendMouseButtonEvent = function()
	clicks = clicks + 1
end
vim.SendKeyEvent = function() end
local players = service("Players")
local player = newInstance("Player", "Tester")
player.DisplayName = "Tester"
player.Character = newInstance("Model", "Character")
player.Character:AddChild(newInstance("BasePart", "HumanoidRootPart"))
players.LocalPlayer = player

local Ctx = { state = {} }
Ctx.Util = loadModule("../../src/Util.lua")(Ctx)

-- Util
check("formatNumber", Ctx.Util.formatNumber(1500) == "1.5K")
check("parseKey nil safe", Ctx.Util.parseKey("End") == nil)
check("keyName safe", Ctx.Util.keyName(nil) == "")
check("getGenv", Ctx.Util.getGenv() == genv)
check("shallowCopy", Ctx.Util.shallowCopy({ a = 1 }).a == 1)

-- Remotes with a mock remote
local remotesFolder = newInstance("Folder", "Remotes")
local postRemote = newInstance("RemoteEvent", "POST")
local fired = {}
postRemote.FireServer = function(_, ...)
	table.insert(fired, { ... })
end
remotesFolder:AddChild(postRemote)
service("ReplicatedStorage"):AddChild(remotesFolder)

Ctx.Remotes = loadModule("../../src/Remotes.lua")(Ctx)
check("resolve finds POST", Ctx.Remotes.resolve(true) == postRemote)
check("post returns true", Ctx.Remotes.post("Attacks", "Slash", true) == true)
check("server got the args", fired[1] and fired[1][1] == "Attacks" and fired[1][2] == "Slash" and fired[1][3] == true)
local seen = {}
local unsubscribe = Ctx.Remotes.onAction(function(kind, ok, ...)
	table.insert(seen, { kind = kind, ok = ok, args = { ... } })
end)
Ctx.Remotes.post("Hitboxes", "Register", postRemote, 500, 100)
check("listener got kind, ok and args", seen[1] and seen[1].kind == "post" and seen[1].ok == true and seen[1].args[1] == "Hitboxes" and seen[1].args[3] == postRemote)
unsubscribe()
local before = #seen
Ctx.Remotes.post("Attacks", "M1")
check("unsubscribe works", #seen == before)
local history = Ctx.Remotes.history(2)
check("history newest first", #history == 2 and history[1].action == "M1" and history[2].action == "Register")
check("history summary", history[2].summary:find("Hitboxes.Register", 1, true) ~= nil, history[2].summary)
check("stats count posts", Ctx.Remotes.stats.posts >= 3)
local learnedOk = Ctx.Remotes.postAny("claim", { { "Achievements", "Claim" }, { "Quests", "Claim" } })
check("postAny works", learnedOk == true and Ctx.Remotes.recall("claim")[1] == "Achievements")
postRemote.Parent = nil
for index, child in ipairs(remotesFolder.Children) do
	if child == postRemote then
		table.remove(remotesFolder.Children, index)
		break
	end
end
check("destroyed remote returns false", Ctx.Remotes.post("Attacks", "M1") == false)
remotesFolder:AddChild(postRemote)
check("remote found again after reattach", Ctx.Remotes.post("Attacks", "M1") == true)

-- Stats
local leaderstats = newInstance("Folder", "leaderstats")
local pumpkins = newInstance("IntValue", "Pumpkins")
pumpkins.Value = 4200
leaderstats:AddChild(pumpkins)
local gems = newInstance("IntValue", "Gems")
gems.Value = 15
leaderstats:AddChild(gems)
player:AddChild(leaderstats)
Ctx.Stats = loadModule("../../src/Stats.lua")(Ctx)
check("reads Pumpkins", Ctx.Stats.readCurrency("Pumpkins") == 4200, tostring(Ctx.Stats.readCurrency("Pumpkins")))
check("reads Gems", Ctx.Stats.readCurrency("Gems") == 15)
check("snapshot carries Pumpkins", Ctx.Stats.snapshot().Pumpkins == 4200)
Ctx.Stats.record("attacks", 3)
check("record increments", Ctx.Stats.session.attacks == 3)
check("snapshot carries counters", Ctx.Stats.snapshot().session.attacks == 3)
Ctx.Stats.reset()
check("reset clears counters", Ctx.Stats.session.attacks == 0 and Ctx.Stats.session.missions == 0)

-- Diagnostics
local CtxDiag = { Util = Ctx.Util, Core = { ring = function(cap) return loadModule("../../src/Core.lua")({ Util = Ctx.Util }).ring(cap) end } }
CtxDiag.Util = Ctx.Util
CtxDiag.Core = loadModule("../../src/Core.lua")(CtxDiag)
CtxDiag.Remotes = Ctx.Remotes
Ctx.Diagnostics = loadModule("../../src/Diagnostics.lua")(CtxDiag)
CtxDiag.Diagnostics = Ctx.Diagnostics
Ctx.Diagnostics.set("executor", "ProjectReal")
Ctx.Diagnostics.set("gameId", 4658598196)
Ctx.Diagnostics.set("postRemote", true)
local clean = Ctx.Diagnostics.report()
check("clean report has no errors section", clean:find("errors:", 1, true) == nil, clean)
check("report names executor", clean:find("ProjectReal", 1, true) ~= nil)
check("report shows POST remote", clean:find("POST remote: found", 1, true) ~= nil)
Ctx.Diagnostics.log("INFO", "boot line")
Ctx.Diagnostics.error("boom")
local dirty = Ctx.Diagnostics.report()
check("errors section appears", dirty:find("errors:", 1, true) ~= nil and dirty:find("boom", 1, true) ~= nil)
check("recentLogs returns lines", #Ctx.Diagnostics.recentLogs(10) >= 1 and Ctx.Diagnostics.recentLogs(10)[1]:find("boot line", 1, true) ~= nil)
check("remoteLog formats entries", #Ctx.Diagnostics.remoteLog(3) >= 1)
check("inspect returns text", type(Ctx.Diagnostics.inspect({ Stats = Ctx.Stats, Safety = { state = { inMission = false } } })) == "string")
Ctx.Diagnostics.clear(true)
check("clear resets errors", #Ctx.Diagnostics.state.errors == 0 and Ctx.Diagnostics.report():find("errors:", 1, true) == nil)
Ctx.DiagHook = Ctx.Diagnostics
check("writeLog works", Ctx.Diagnostics.writeLog() == true and files["AOTR_boot_log.txt"] ~= nil)

-- Cycle 2: report export, configurable log buffer and inspect robustness
Ctx.Diagnostics.error("export marker")
local exportPath = Ctx.Diagnostics.export()
check("export writes a timestamped report file", type(exportPath) == "string" and exportPath:find("AOTRSuite/logs/report-", 1, true) == 1 and files[exportPath] ~= nil, tostring(exportPath))
check("export file carries the report and recent log", files[exportPath] ~= nil and files[exportPath]:find("export marker", 1, true) ~= nil and files[exportPath]:find("recent log:", 1, true) ~= nil)
local secondExport = Ctx.Diagnostics.export()
check("a second export does not overwrite the first", type(secondExport) == "string" and secondExport ~= exportPath and files[secondExport] ~= nil and files[exportPath] ~= nil, tostring(secondExport))
Ctx.Diagnostics.clear(true)
CtxDiag.Config = { Get = function() return { DiagnosticsBuffer = 100 } end }
for index = 1, 150 do
	Ctx.Diagnostics.log("INFO", "buffer line " .. tostring(index))
end
check("DiagnosticsBuffer resizes the log ring", Ctx.Diagnostics.state.bufferCapacity == 100 and Ctx.Diagnostics.logs.count() == 100, tostring(Ctx.Diagnostics.logs.count()))
check("resized ring keeps the newest lines", Ctx.Diagnostics.recentLogs(1)[1]:find("buffer line 150", 1, true) ~= nil)
CtxDiag.Config = { Get = function() return { DiagnosticsBuffer = 5 } end }
Ctx.Diagnostics.log("INFO", "after low clamp")
check("DiagnosticsBuffer clamps to the minimum", Ctx.Diagnostics.state.bufferCapacity == 100, tostring(Ctx.Diagnostics.state.bufferCapacity))
CtxDiag.Config = { Get = function() return { DiagnosticsBuffer = 5000 } end }
Ctx.Diagnostics.log("INFO", "after high clamp")
check("DiagnosticsBuffer clamps to the maximum", Ctx.Diagnostics.state.bufferCapacity == 2000, tostring(Ctx.Diagnostics.state.bufferCapacity))
CtxDiag.Config = nil
local inspectOk, inspectText = pcall(function()
	return Ctx.Diagnostics.inspect({ Stats = { state = { a = 1 } }, Config = { state = 5 }, Farm = 7 })
end)
check("inspect tolerates odd contexts", inspectOk == true and type(inspectText) == "string" and inspectText:find("Stats:", 1, true) ~= nil and inspectText:find("Farm:", 1, true) == nil, tostring(inspectText))
local inspectMineOk = pcall(function()
	return Ctx.Diagnostics.inspect(Ctx)
end)
check("inspect works on the live context", inspectMineOk == true)
Ctx.Diagnostics.clear(true)

-- GameUI with a small interface tree
local gui = newInstance("PlayerGui", "PlayerGui")
local interface = newInstance("Frame", "Interface")
gui:AddChild(interface)
player:AddChild(gui)
local panel = newInstance("Frame", "Panel")
interface:AddChild(panel)
local claim = newInstance("TextButton", "ClaimButton")
claim.Text = "Claim Reward"
panel:AddChild(claim)
local hidden = newInstance("TextButton", "HiddenButton")
hidden.Text = "Missions"
hidden.Visible = false
panel:AddChild(hidden)
local hud = newInstance("Frame", "HUD")
interface:AddChild(hud)
local timer = newInstance("TextLabel", "Timer")
timer.Text = "01:30"
hud:AddChild(timer)
local rewards = newInstance("Frame", "Rewards")
rewards.Visible = false
interface:AddChild(rewards)
Ctx.Targets = { getTitans = function()
	return {}
end }
Ctx.Config = { Get = function()
	return { SafetyTime = 10 }
end }
Ctx.GameUI = loadModule("../../src/GameUI.lua")(Ctx)
check("finds clickables by keyword", #Ctx.GameUI.findClickables(interface, { "claim" }, true) == 1)
check("findVisible skips hidden", Ctx.GameUI.findVisible({ "Missions" }) == nil)
check("hasVisibleText finds text", Ctx.GameUI.hasVisibleText("claim reward") == true)
check("hasVisibleText skips hidden", Ctx.GameUI.hasVisibleText("Missions") == false)
check("visibleTexts lists labels", #Ctx.GameUI.visibleTexts(interface, 10) >= 2)
check("missionTimer reads mm:ss", Ctx.GameUI.missionTimer() == 90)
check("clickKeyword clicks", Ctx.GameUI.clickKeyword({ "claim" }, interface) == true and clicks >= 2)

-- Safety
Ctx.Safety = loadModule("../../src/Safety.lua")(Ctx)
check("timerAmount enforces minimum", Ctx.Safety.timerAmount() == 30)
Ctx.Safety.update()
check("mission detected from HUD timer", Ctx.Safety.inMission() == true)
Ctx.GameUI.rewardsVisible = function()
	return true
end
Ctx.Safety.update()
check("rewards end the mission", Ctx.Safety.inMission() == false)

-- Targets helpers
Ctx.Targets = loadModule("../../src/Targets.lua")(Ctx)
local titanModel = newInstance("Model", "Boss_Titan")
local weak = newInstance("BasePart", "WeakPoint")
titanModel:AddChild(weak)
workspace:AddChild(titanModel)
check("findWeakPoints finds parts", #Ctx.Targets.findWeakPoints(titanModel) == 1)
check("findWeakPoints caches", Ctx.Targets.findWeakPoints(titanModel)[1] == weak)
local smartList = {
	{ model = "a", dist = 5, hp = 50, isBoss = false, isCrawler = false, isAbnormal = false, isImmune = false },
	{ model = "b", dist = 200, hp = 900, isBoss = true, isCrawler = false, isAbnormal = false, isImmune = false },
	{ model = "c", dist = 50, hp = 30, isBoss = false, isCrawler = true, isAbnormal = false, isImmune = false },
	{ model = "d", dist = 1, hp = 10, isBoss = true, isCrawler = false, isAbnormal = false, isImmune = true },
}
Ctx.Targets.sort(smartList, "Smart")
check("Smart: usable boss first", smartList[1].model == "b", smartList[1].model)
check("Smart: special titan second", smartList[2].model == "c", smartList[2].model)
check("Smart: immune boss last", smartList[4].model == "d", smartList[4].model)
check("isBossEntry respects immunity", Ctx.Targets.isBossEntry(smartList[1]) == true and Ctx.Targets.isBossEntry(smartList[4]) == false)

-- Watchdog
taskQueues = {}
taskWaits = 0
waitLimit = 0
Ctx.Watchdog = loadModule("../../src/Watchdog.lua")(Ctx)
local runs, errors = 0, 0
Ctx.Watchdog.spawn("flaky", 1, function()
	runs = runs + 1
	if runs == 1 then
		error("first run fails")
	end
end)
local watchdogProblems = runQueued()
local flaky = Ctx.Watchdog.state.loops.flaky
check("loop ran once before yield", runs == 1 and flaky.runs == 1, tostring(runs))
check("loop error counted", flaky.errors == 1 and type(flaky.lastError) == "string" and flaky.lastError:find("first run fails", 1, true) ~= nil, tostring(flaky.lastError))
check("error reported to diagnostics", #Ctx.Diagnostics.state.errors >= 1)
check("watchdog did not crash runQueued", #watchdogProblems == 0, table.concat(watchdogProblems, " | "))
Ctx.Diagnostics.clear(true)
local statsList = Ctx.Watchdog.stats()
check("stats lists the loop", #statsList == 1 and statsList[1].name == "flaky")
check("loop is alive", Ctx.Watchdog.isAlive("flaky") == true)
Ctx.Watchdog.stop("flaky")
check("stop marks dead", Ctx.Watchdog.isAlive("flaky") == false)
Ctx.Watchdog.spawn("second", 1, function() end)
Ctx.Watchdog.stopAll()
check("stopAll stops everything", Ctx.Watchdog.isAlive("second") == false)

-- Cycle 2: watchdog restart limit, auto-disable and stall webhook alerts
local wdAlerts = {}
local wdErrors = {}
local wdSettings = { Watchdog = true, WatchdogTimeout = 2, WatchdogMaxRestarts = 1, WatchdogStallAlerts = true }
local wdCtx = {
	state = { running = true },
	Util = Ctx.Util,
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
taskQueues = {}
taskWaits = 0
waitLimit = 100
WD.spawn("stallA", 1, function() end)
WD.spawn("stallB", 1, function() end)
-- Queue order after two spawns: loopA thread, supervisor thread, loopB thread.
local supervisorFn = table.remove(taskQueues, 2)
taskQueues = { supervisorFn }
local loopA = WD.state.loops.stallA
local loopB = WD.state.loops.stallB
loopA.lastBeat = os.clock() - 100
loopA.restarts = 1
loopB.lastBeat = os.clock() - 100
taskWaits = 0
waitLimit = 4
local wdProblems = runQueued()
check("watchdog supervisor runs without error", #wdProblems == 0, table.concat(wdProblems, " | "))
check("loop at its restart limit is disabled", loopA.disabled == true and loopA.stopped == true and loopA.restarts == 1 and WD.isAlive("stallA") == false)
check("stalled loop under the limit is restarted", loopB.restarts == 1 and loopB.disabled == false and loopB.stalled == true and WD.isAlive("stallB") == true)
check("watchdog state counts restarts and disabled loops", WD.state.restarts == 1 and WD.state.disabled == 1)
local wdJoined = table.concat(wdErrors, " | ")
check("watchdog reports the restart and the disable", wdJoined:find("disabled loop stallA", 1, true) ~= nil and wdJoined:find("restarted stalled loop stallB", 1, true) ~= nil, wdJoined)
check("watchdog stall alert is sent", #wdAlerts == 1 and wdAlerts[1].kind == "Watchdog" and tostring(wdAlerts[1].lines[1]):find("stallB", 1, true) ~= nil, wdAlerts[1] and tostring(wdAlerts[1].lines[1]) or "none")
local statA, statB = nil, nil
for _, entry in ipairs(WD.stats()) do
	if entry.name == "stallA" then
		statA = entry
	elseif entry.name == "stallB" then
		statB = entry
	end
end
check("watchdog stats expose disabled", statA ~= nil and statA.disabled == true and statB ~= nil and statB.disabled == false and statB.restarts == 1)
taskQueues = {}
WD.spawn("stallA", 1, function() end)
check("respawning a disabled loop re-enables it", WD.state.loops.stallA.disabled == false and WD.state.loops.stallA.restarts == 0 and WD.state.disabled == 0)
WD.stopAll()
taskQueues = {}

print = realPrint
print(("agent10 checks: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
	error("agent10 checks failed", 0)
end
