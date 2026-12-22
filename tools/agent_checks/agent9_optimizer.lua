-- Temporary check runner for Agent 9 (Optimizer). Not part of the shipped suite.

local failures = 0
local checks = 0
local function check(name, condition, detail)
	checks = checks + 1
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
gethui = function()
	return mock.CoreGui
end
typeof = function(value)
	if type(value) == "table" and rawget(value, "__typename") then
		return rawget(value, "__typename")
	end
	return type(value)
end
warn = function() end

local genv = {}
getgenv = function()
	return genv
end

-- Add a fake quality enum and UserSettings.
Enum.SavedQualitySetting = { QualityLevel1 = 1, QualityLevel10 = 10 }
local fakeQuality = { SavedQualityLevel = 10 }
UserSettings = function()
	return {
		GetService = function(_, name)
			if name == "UserGameSettings" then
				return fakeQuality
			end
			return nil
		end,
	}
end

-- Add 3D rendering switch to the mock RunService.
local renderEnabled = true
local runService = mock.services.RunService
runService.Set3dRenderingEnabled = function(_, enabled)
	renderEnabled = enabled == true
end

local loadedModules = {}
local function loadModule(relativePath)
	local factory = require(relativePath)
	setfenv(factory, getfenv(0))
	return factory
end

local ctx = { state = {} }
ctx.Util = loadModule("../../src/Util")(ctx)
ctx.Core = loadModule("../../src/Core")(ctx)
ctx.Config = loadModule("../../src/Config")(ctx)
ctx.Config.AutoLoad()
ctx.Stats = loadModule("../../src/Stats")(ctx)
ctx.Diagnostics = { error = function(_, message) error("diagnostics error: " .. tostring(message), 0) end }
ctx.Config.Data.PotatoMode = 0
ctx.Config.Data.MemoryCleanup = true
ctx.Config.Data.MultiInstanceSync = false

local Optimizer = loadModule("../../src/Features/Optimizer")(ctx)
ctx.Optimizer = Optimizer

local lighting = mock.services.Lighting
lighting.GlobalShadows = true
lighting.FogEnd = 500

local emitter = Instance.new("ParticleEmitter", "Muzzle")
emitter.Name = "Muzzle"
emitter.Enabled = true
emitter.Parent = workspace

-- Defaults: level 0, nothing touched.
Optimizer.update()
check("default level is 0", Optimizer.state.level == 0)
check("default leaves shadows alone", lighting.GlobalShadows == true)
check("default leaves fog alone", lighting.FogEnd == 500)
check("default leaves effects alone", emitter.Enabled == true)
check("default fps cap unsupported is reported", Optimizer.state.fpsCapSupported == false)

-- Turn on level 1 through the config change notification.
ctx.Config.Data.PotatoMode = 1
ctx.Config.notifyChanged()
check("level 1 applied", Optimizer.state.level == 1 and Optimizer.state.appliedLevel == 1)
check("level 1 disables shadows", lighting.GlobalShadows == false)
check("level 1 sets fog end", lighting.FogEnd == 100000)
check("level 1 disables the particle emitter", emitter.Enabled == false)
check("level 1 counts the disabled effect", Optimizer.state.effectsDisabled >= 1, Optimizer.state.effectsDisabled)
check("level 1 sets the shared state", ctx.state.optimizerLevel == 1)

-- Level 2 lowers the graphics quality and hides decals.
local decal = Instance.new("Decal", "Poster")
decal.Transparency = 0
decal.Parent = workspace
ctx.Config.Data.PotatoMode = 2
ctx.Config.notifyChanged()
Optimizer.update()
check("level 2 applied", Optimizer.state.level == 2)
check("level 2 lowers the quality", fakeQuality.SavedQualityLevel == 1)
check("level 2 hides the decal", decal.Transparency == 1)
check("level 2 counts hidden textures", Optimizer.state.texturesDisabled >= 1, Optimizer.state.texturesDisabled)
check("level 2 keeps shadows off", lighting.GlobalShadows == false)

-- Level 3 turns 3D rendering off.
ctx.Config.Data.PotatoMode = 3
ctx.Config.notifyChanged()
check("level 3 applied", Optimizer.state.level == 3)
check("level 3 disables 3d rendering", renderEnabled == false and Optimizer.state.renderDisabled == true)

-- Back to zero restores every original value.
ctx.Config.Data.PotatoMode = 0
ctx.Config.notifyChanged()
check("level 0 restores shadows", lighting.GlobalShadows == true)
check("level 0 restores fog", lighting.FogEnd == 500)
check("level 0 restores the emitter", emitter.Enabled == true)
check("level 0 restores the decal", decal.Transparency == 0)
check("level 0 restores the quality", fakeQuality.SavedQualityLevel == 10)
check("level 0 enables rendering again", renderEnabled == true and Optimizer.state.renderDisabled == false)
check("level 0 resets counters", Optimizer.state.effectsDisabled == 0 and Optimizer.state.texturesDisabled == 0)

-- Turning level 1 on again does not overwrite the saved originals.
ctx.Config.Data.PotatoMode = 1
ctx.Config.notifyChanged()
ctx.Config.Data.PotatoMode = 0
ctx.Config.notifyChanged()
check("repeated toggles restore the originals", lighting.GlobalShadows == true and emitter.Enabled == true)

-- FPS cap support.
local fpsCalls = {}
setfpscap = function(value)
	table.insert(fpsCalls, value)
end
ctx.Config.Data.FpsCap = 45
Optimizer.apply()
check("fps cap is applied", Optimizer.state.fpsCapSupported == true and Optimizer.state.fpsCapApplied == 45)
check("fps cap calls the executor function", fpsCalls[#fpsCalls] == 45, fpsCalls[#fpsCalls])
ctx.Config.Data.FpsCap = 0
Optimizer.apply()
check("fps cap is released", Optimizer.state.fpsCapApplied == 0 and fpsCalls[#fpsCalls] == 60, fpsCalls[#fpsCalls])
setfpscap = nil
Optimizer.apply()
check("missing fps cap function does not error", Optimizer.state.fpsCapSupported == false)

-- Multi instance sync.
ctx.Config.Data.MultiInstanceSync = true
local peer = { player = "Other", jobId = "job2", updatedAt = os.time(), level = 2, kills = 7 }
ctx.Core.distributed("instances")["Other:job2"] = peer
local status = Optimizer.syncStatus()
check("sync reports enabled", status.enabled == true)
check("sync publishes self", status.self.player == "Tester" and status.self.level == 0)
check("sync lists peers", #status.peers == 1 and status.peers[1].player == "Other", #status.peers)
check("sync shares peers in state", ctx.state.peers == Optimizer.state.peers and #ctx.state.peers == 1)
ctx.Optimizer.syncStatus()
local stale = { player = "Old", jobId = "job3", updatedAt = os.time() - 500, level = 1 }
ctx.Core.distributed("instances")["Old:job3"] = stale
status = Optimizer.syncStatus()
check("stale peers are pruned", #status.peers == 1, #status.peers)

-- Restore cleans up and removes the instance from the shared store.
ctx.Config.Data.PotatoMode = 2
ctx.Config.notifyChanged()
Optimizer.restore()
check("restore resets level", Optimizer.state.level == 0 and Optimizer.state.appliedLevel == 0)
check("restore reverts world changes", lighting.GlobalShadows == true and fakeQuality.SavedQualityLevel == 10)
check("restore removes self from the shared store", ctx.Core.distributed("instances")["Tester:" .. tostring(game.JobId or "job")] == nil)

-- Memory cleanup runs on its interval and never throws without collectgarbage.
ctx.Config.Data.MemoryCleanup = true
ctx.Config.Data.MemoryCleanupInterval = 15
Optimizer.state.lastCleanupAt = os.clock() - 100
local before = Optimizer.state.cleanups
Optimizer.update()
check("memory cleanup is counted", Optimizer.state.cleanups == before + 1, Optimizer.state.cleanups)
check("no error was recorded", Optimizer.state.lastError == nil, Optimizer.state.lastError)

-- Cycle 2: auto potato on low FPS, keep effects whitelist, aggressive GC.
ctx.Config.Data.PotatoMode = 1
ctx.Config.Data.FpsCap = 0
ctx.Config.Data.MemoryCleanup = false
ctx.Config.Data.AutoPotato = true
ctx.Config.Data.AutoPotatoFps = 45
ctx.Config.Data.AutoPotatoHold = 5
ctx.Config.Data.KeepEffects = { "Aura" }

local keptEmitter = Instance.new("ParticleEmitter", "AuraRing")
keptEmitter.Name = "AuraRing"
keptEmitter.Enabled = true
keptEmitter.Parent = workspace
local keptFolder = Instance.new("Folder", "AuraFolder")
keptFolder.Name = "AuraFolder"
keptFolder.Parent = workspace
local keptChild = Instance.new("ParticleEmitter", "Extra")
keptChild.Name = "Extra"
keptChild.Enabled = true
keptChild.Parent = keptFolder
local strayEmitter = Instance.new("ParticleEmitter", "StraySpark")
strayEmitter.Name = "StraySpark"
strayEmitter.Enabled = true
strayEmitter.Parent = workspace

local fakeFps = 30
workspace.GetRealPhysicsFPS = function()
	return fakeFps
end

Optimizer.state.fps = nil
Optimizer.state.autoBoosted = false
Optimizer.state.lowFpsSince = nil
Optimizer.apply()
Optimizer.update()
check("auto potato waits for the hold window", Optimizer.state.autoBoosted == false and Optimizer.state.appliedLevel == 1 and Optimizer.state.lowFpsSince ~= nil, tostring(Optimizer.state.appliedLevel))
check("low fps is sampled and exposed", Optimizer.state.fps ~= nil and Optimizer.state.fps < 45 and Optimizer.state.stats.fpsSamples >= 1, tostring(Optimizer.state.fps))
check("keep effects protects matching names", keptEmitter.Enabled == true)
check("keep effects protects matching parent folders", keptChild.Enabled == true)
check("keep effects still strips other effects", strayEmitter.Enabled == false, tostring(strayEmitter.Enabled))

Optimizer.state.lowFpsSince = os.clock() - 10
Optimizer.update()
check("sustained low fps boosts to level 3", Optimizer.state.autoBoosted == true and Optimizer.state.appliedLevel == 3, tostring(Optimizer.state.appliedLevel))
check("auto boost keeps the user level", Optimizer.state.userLevel == 1)
check("auto boost counter is exposed", Optimizer.state.autoPotatoCount >= 1 and Optimizer.state.stats.autoBoosts == Optimizer.state.autoPotatoCount)
check("boosted level disables rendering", renderEnabled == false and Optimizer.state.renderDisabled == true)

fakeFps = 47
Optimizer.state.fps = 47
Optimizer.update()
check("small fps recovery keeps the boost (hysteresis)", Optimizer.state.autoBoosted == true and Optimizer.state.appliedLevel == 3, tostring(Optimizer.state.appliedLevel))

fakeFps = 60
Optimizer.state.fps = 60
Optimizer.update()
check("recovered fps returns to the user level", Optimizer.state.autoBoosted == false and Optimizer.state.appliedLevel == 1, tostring(Optimizer.state.appliedLevel))
check("render comes back after recovery", renderEnabled == true and Optimizer.state.renderDisabled == false)
check("kept effects survive every level change", keptEmitter.Enabled == true and keptChild.Enabled == true)

ctx.Config.Data.PotatoMode = 0
Optimizer.apply()
check("level 0 restores the non-kept effect", strayEmitter.Enabled == true and keptEmitter.Enabled == true)

-- Turning auto potato off while boosted drops the boost at once.
ctx.Config.Data.PotatoMode = 1
ctx.Config.Data.AutoPotatoHold = 0
Optimizer.state.autoBoosted = false
Optimizer.state.lowFpsSince = nil
Optimizer.state.fps = nil
fakeFps = 20
Optimizer.apply()
Optimizer.update()
check("zero hold boosts on the first low sample", Optimizer.state.autoBoosted == true and Optimizer.state.appliedLevel == 3, tostring(Optimizer.state.appliedLevel))
ctx.Config.Data.AutoPotato = false
Optimizer.apply()
check("turning auto potato off drops the boost", Optimizer.state.autoBoosted == false and Optimizer.state.appliedLevel == 1 and renderEnabled == true, tostring(Optimizer.state.appliedLevel))

-- Aggressive GC does a second collect pass.
ctx.Config.Data.PotatoMode = 0
Optimizer.apply()
ctx.Config.Data.MemoryCleanup = true
ctx.Config.Data.MemoryCleanupInterval = 15
ctx.Config.Data.GcAggressive = false
collectgarbage = function(mode)
	if mode == "count" then
		return 2048
	end
	return 0
end
Optimizer.state.lastCleanupAt = os.clock() - 100
local gcRunsBefore = Optimizer.state.gcRuns
Optimizer.update()
check("single gc cleanup runs one collect pass", Optimizer.state.gcRuns == gcRunsBefore + 1 and Optimizer.state.stats.gcRuns == Optimizer.state.gcRuns, tostring(Optimizer.state.gcRuns))
check("gc memory reading is stored", Optimizer.state.memoryKb == 2048, tostring(Optimizer.state.memoryKb))
ctx.Config.Data.GcAggressive = true
Optimizer.state.lastCleanupAt = os.clock() - 100
Optimizer.update()
check("aggressive gc runs two collect passes", Optimizer.state.gcRuns == gcRunsBefore + 3, tostring(Optimizer.state.gcRuns))
collectgarbage = nil
ctx.Config.Data.MemoryCleanup = false
ctx.Config.Data.GcAggressive = false

-- Fallback FPS sampling counts real Heartbeat frames, not update ticks.
workspace.GetRealPhysicsFPS = nil
ctx.Config.Data.AutoPotato = true
ctx.Config.Data.AutoPotatoFps = 45
ctx.Config.Data.AutoPotatoHold = 0
ctx.Config.Data.PotatoMode = 1
Optimizer.state.autoBoosted = false
Optimizer.state.lowFpsSince = nil
Optimizer.state.fps = nil
Optimizer.state.fpsWindowStart = nil
Optimizer.apply()
Optimizer.update()
local heartbeatSignal = mock.services.RunService.Heartbeat
for _ = 1, 60 do
	heartbeatSignal:Fire(1 / 60)
end
Optimizer.state.fpsWindowStart = os.clock() - 1
Optimizer.update()
check("fallback fps uses counted heartbeat frames", Optimizer.state.fps ~= nil and Optimizer.state.fps > 40, tostring(Optimizer.state.fps))
check("fallback sampling keeps the normal level on good fps", Optimizer.state.autoBoosted == false and Optimizer.state.appliedLevel == 1, tostring(Optimizer.state.appliedLevel))

-- Missing or nil config must not break the tick.
local realGet = ctx.Config.Get
ctx.Config.Get = function()
	return nil
end
local nilSettingsOk, nilSettingsError = pcall(function()
	Optimizer.apply()
	Optimizer.update()
end)
ctx.Config.Get = realGet
check("optimizer tolerates a nil config table", nilSettingsOk == true and Optimizer.state.lastError == nil, tostring(nilSettingsError) .. " / " .. tostring(Optimizer.state.lastError))

workspace.GetRealPhysicsFPS = nil
ctx.Config.Data.AutoPotato = false
ctx.Config.Data.KeepEffects = {}
Optimizer.restore()
check("same runner still ends with no error", Optimizer.state.lastError == nil, Optimizer.state.lastError)

print("")
if failures > 0 then
	print(string.format("%d of %d optimizer checks failed.", failures, checks))
	error("optimizer checks failed", 0)
end
print(string.format("all %d optimizer checks passed.", checks))
