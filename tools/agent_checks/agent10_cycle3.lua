-- Agent 10 (Evolution Cycle 3) check runner for Optimizer:
-- RAM guard, adaptive quality ladder, LOD and mesh fidelity, terrain and
-- lighting lite options, extra effect classes, weak table restore safety,
-- status export and the existing potato / FPS cap / GC behavior.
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

-- Fake quality enum and UserSettings.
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

-- 3D rendering switch on the mock RunService.
local renderEnabled = true
local runService = mock.services.RunService
runService.Set3dRenderingEnabled = function(_, enabled)
	renderEnabled = enabled == true
end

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

local data = ctx.Config.Data
data.PotatoMode = 0
data.FpsCap = 0
data.MemoryCleanup = true
data.MemoryCleanupInterval = 120
data.MultiInstanceSync = false
data.AutoPotato = false
data.KeepEffects = {}
data.GcAggressive = false
-- New Cycle 3 defaults.
data.RamGuard = false
data.RamLimitMb = 2000
data.AdaptiveQuality = false
data.AdaptiveQualityFps = 45
data.AdaptiveQualityHold = 3
data.LodOptimize = false
data.TerrainOptimize = false
data.LightingOptimize = false
data.ExtraEffectClasses = {}

local lighting = mock.game:GetService("Lighting")
lighting.GlobalShadows = true
lighting.FogEnd = 500
lighting.EnvironmentDiffuseScale = 1
lighting.EnvironmentSpecularScale = 1
lighting.ShadowSoftness = 0.5

local terrain = Instance.new("Terrain", "Terrain")
terrain.Name = "Terrain"
terrain.WaterWaveSize = 1.5
terrain.WaterWaveSpeed = 8
terrain.WaterTransparency = 0.2
terrain.Decoration = true
terrain.Parent = workspace

Enum.ModelLevelOfDetail = { Automatic = "Automatic", Low = "Low" }
Enum.RenderFidelity = { Automatic = "Automatic", Performance = "Performance" }

local particle = Instance.new("ParticleEmitter", "Muzzle")
particle.Name = "Muzzle"
particle.Enabled = true
particle.Parent = workspace
local highlight = Instance.new("Highlight", "Glow")
highlight.Name = "Glow"
highlight.Enabled = true
highlight.Parent = workspace
local light = Instance.new("PointLight", "Lamp")
light.Name = "Lamp"
light.Enabled = true
light.Parent = workspace
local model = Instance.new("Model", "Titan")
model.Name = "Titan"
model.LevelOfDetail = "Automatic"
model.Parent = workspace
local mesh = Instance.new("MeshPart", "Body")
mesh.Name = "Body"
mesh.RenderFidelity = "Automatic"
mesh.Parent = workspace
local character = mock.services.Players.LocalPlayer.Character
local ownMesh = Instance.new("MeshPart", "LocalMesh")
ownMesh.Name = "LocalMesh"
ownMesh.RenderFidelity = "Automatic"
ownMesh.Parent = character

local Optimizer = loadModule("../../src/Features/Optimizer")(ctx)
ctx.Optimizer = Optimizer
local state = Optimizer.state

-- Defaults: nothing changes with every new option off.
Optimizer.apply()
Optimizer.update()
check("new option flags start off", state.ramBoosted == false and state.ramBoostCount == 0 and state.adaptiveLevel == 0 and state.lodActive == false and state.terrainActive == false and state.lightingActive == false)
check("defaults leave terrain alone", terrain.Decoration == true and terrain.WaterWaveSize == 1.5 and terrain.WaterWaveSpeed == 8 and terrain.WaterTransparency == 0.2)
check("defaults leave lighting alone", lighting.EnvironmentDiffuseScale == 1 and lighting.EnvironmentSpecularScale == 1 and lighting.ShadowSoftness == 0.5 and lighting.GlobalShadows == true and lighting.FogEnd == 500)
check("defaults leave meshes and extra effect classes alone", model.LevelOfDetail == "Automatic" and mesh.RenderFidelity == "Automatic" and ownMesh.RenderFidelity == "Automatic" and highlight.Enabled == true and light.Enabled == true and particle.Enabled == true)
check("defaults record no error", state.lastError == nil, state.lastError)

------------------------------------------------------------------
-- RAM guard
------------------------------------------------------------------
local realCollectgarbage = collectgarbage
local realGcinfo = gcinfo
local fakeKb = 100 * 1024
collectgarbage = function(mode)
	if mode == "count" then
		return fakeKb
	end
	return 0
end

data.MemoryCleanup = true
data.MemoryCleanupInterval = 15
data.RamGuard = true
data.RamLimitMb = 10
data.PotatoMode = 0
state.lastCleanupAt = os.clock()
Optimizer.apply()
Optimizer.update()
check("ram limit is clamped to the minimum", state.ramLimitMb == 250, tostring(state.ramLimitMb))
check("memory is sampled every tick in MB", state.ramMb ~= nil and math.abs(state.ramMb - 100) < 0.01 and state.memoryKb == 100 * 1024, tostring(state.ramMb))
check("memory below the limit does not boost", state.ramBoosted == false and state.appliedLevel == 0 and renderEnabled == true)

data.RamLimitMb = 99999
Optimizer.update()
check("ram limit is clamped to the maximum", state.ramLimitMb == 16000, tostring(state.ramLimitMb))
data.RamLimitMb = 250
state.lastCleanupAt = os.clock()
local cleanupsBeforeRam = state.cleanups
local gcBeforeRam = state.gcRuns
fakeKb = 400 * 1024
Optimizer.update()
check("memory over the limit boosts to level 3", state.ramBoosted == true and state.appliedLevel == 3 and renderEnabled == false and state.ramBoostCount == 1 and state.stats.ramBoosts == 1, tostring(state.appliedLevel))
check("ram boost requests a cleanup", state.cleanups == cleanupsBeforeRam + 1 and state.gcRuns == gcBeforeRam + 1 and state.lastRamBoostAt ~= nil, tostring(state.cleanups - cleanupsBeforeRam))
check("ram boost keeps the user level", state.userLevel == 0 and state.autoBoosted == false)

fakeKb = 240 * 1024
Optimizer.update()
check("ram guard keeps the boost above 85 percent of the limit", state.ramBoosted == true and state.appliedLevel == 3, tostring(state.ramBoosted))
fakeKb = 200 * 1024
Optimizer.update()
check("ram guard releases below 85 percent of the limit", state.ramBoosted == false and state.appliedLevel == 0 and renderEnabled == true and state.ramBoostCount == 1, tostring(state.appliedLevel))

fakeKb = 400 * 1024
Optimizer.update()
check("ram boost triggers again after release", state.ramBoosted == true and state.ramBoostCount == 2 and state.appliedLevel == 3)
data.RamGuard = false
Optimizer.apply()
check("turning the ram guard off drops the boost at once", state.ramBoosted == false and state.appliedLevel == 0 and renderEnabled == true and state.ramLimitMb == nil)

-- gcinfo fallback when collectgarbage is unavailable. Luau keeps its
-- builtin globals when nil is assigned, so a non function value shadows it.
collectgarbage = false
gcinfo = function()
	return 512 * 1024
end
data.RamGuard = true
data.RamLimitMb = 250
Optimizer.update()
check("gcinfo is used when collectgarbage is missing", state.ramMb ~= nil and math.abs(state.ramMb - 512) < 0.01 and state.memoryKb == 512 * 1024 and state.ramBoosted == true and state.appliedLevel == 3, tostring(state.ramMb))
gcinfo = false
local noMemoryOk, noMemoryError = pcall(function()
	Optimizer.update()
end)
check("a missing memory reader does not error", noMemoryOk == true and state.lastError == nil, tostring(noMemoryError) .. " / " .. tostring(state.lastError))
collectgarbage = realCollectgarbage
gcinfo = realGcinfo
data.RamGuard = false
Optimizer.apply()
check("ram guard off after the fallback test", state.ramBoosted == false and state.appliedLevel == 0)
data.MemoryCleanup = false

------------------------------------------------------------------
-- Adaptive quality ladder
------------------------------------------------------------------
local fakeFps = 60
workspace.GetRealPhysicsFPS = function()
	return fakeFps
end

data.PotatoMode = 1
data.AutoPotato = false
data.AdaptiveQuality = true
data.AdaptiveQualityFps = 45
data.AdaptiveQualityHold = 3
state.fps = nil
state.adaptiveLevel = 0
state.adaptiveSince = nil
state.adaptiveSteps = 0
state.stats.adaptiveSteps = 0
state.autoBoosted = false
state.lowFpsSince = nil
Optimizer.apply()
check("adaptive quality starts at the user level", state.appliedLevel == 1 and state.adaptiveLevel == 0 and state.autoBoosted == false)

fakeFps = 30
state.fps = 30
Optimizer.update()
check("adaptive quality waits for the hold window", state.adaptiveLevel == 0 and state.appliedLevel == 1 and state.adaptiveSince ~= nil)
state.adaptiveSince = os.clock() - 10
Optimizer.update()
check("adaptive quality steps up one level after the hold", state.adaptiveLevel == 1 and state.appliedLevel == 2 and state.stats.adaptiveSteps == 1 and state.lastAdaptiveAt ~= nil, tostring(state.appliedLevel))

fakeFps = 47
state.fps = 47
Optimizer.update()
check("adaptive recovery needs the 5 fps margin", state.adaptiveLevel == 1 and state.appliedLevel == 2 and state.adaptiveSince == nil, tostring(state.adaptiveLevel))
fakeFps = 60
state.fps = 60
Optimizer.update()
check("adaptive recovery waits for the hold window", state.adaptiveLevel == 1 and state.adaptiveSince ~= nil)
state.adaptiveSince = os.clock() - 10
Optimizer.update()
check("adaptive quality steps down after recovery", state.adaptiveLevel == 0 and state.appliedLevel == 1 and state.stats.adaptiveSteps == 2, tostring(state.appliedLevel))

fakeFps = 30
state.fps = 30
Optimizer.update()
state.adaptiveSince = os.clock() - 10
Optimizer.update()
state.adaptiveSince = os.clock() - 10
Optimizer.update()
check("adaptive quality climbs to level 3 one step at a time", state.adaptiveLevel == 2 and state.appliedLevel == 3 and renderEnabled == false and state.stats.adaptiveSteps == 4, tostring(state.adaptiveLevel))
state.adaptiveSince = os.clock() - 10
Optimizer.update()
check("adaptive quality stops at the level 3 cap", state.adaptiveLevel == 2 and state.appliedLevel == 3, tostring(state.adaptiveLevel))

fakeFps = 60
state.fps = 60
Optimizer.update()
state.adaptiveSince = os.clock() - 10
Optimizer.update()
check("adaptive quality recovers one step at a time", state.adaptiveLevel == 1 and state.appliedLevel == 2 and renderEnabled == true, tostring(state.appliedLevel))
state.adaptiveSince = os.clock() - 10
Optimizer.update()
check("adaptive quality returns to the user level", state.adaptiveLevel == 0 and state.appliedLevel == 1 and state.stats.adaptiveSteps == 6, tostring(state.stats.adaptiveSteps))

data.PotatoMode = 3
Optimizer.apply()
check("adaptive quality has no room at user level 3", state.adaptiveLevel == 0 and state.appliedLevel == 3)
data.AdaptiveQuality = false
data.PotatoMode = 0
Optimizer.apply()
check("turning adaptive quality off clears its state", state.adaptiveLevel == 0 and state.adaptiveSince == nil and state.appliedLevel == 0 and renderEnabled == true)
workspace.GetRealPhysicsFPS = nil
state.fps = nil
state.fpsWindowStart = nil

------------------------------------------------------------------
-- LOD and mesh fidelity
------------------------------------------------------------------
data.PotatoMode = 0
data.LodOptimize = true
Optimizer.apply()
check("lod optimizer is active and supported", state.lodActive == true and state.lodSupported == true and state.lastError == nil, tostring(state.lastError))
check("lod optimizer lowers model detail", model.LevelOfDetail == "Low", tostring(model.LevelOfDetail))
check("lod optimizer lowers mesh render fidelity", mesh.RenderFidelity == "Performance", tostring(mesh.RenderFidelity))
check("lod optimizer skips the local character", ownMesh.RenderFidelity == "Automatic", tostring(ownMesh.RenderFidelity))
check("lod optimizer counts what it changed", state.modelsOptimized >= 1 and state.meshesOptimized >= 1, tostring(state.modelsOptimized) .. "/" .. tostring(state.meshesOptimized))

local strayModel = Instance.new("Model", "Stray")
strayModel.LevelOfDetail = "Automatic"
strayModel.Parent = workspace
state.lastLodScan = nil
Optimizer.update()
check("lod optimizer catches new models on the next pass", strayModel.LevelOfDetail == "Low" and state.modelsOptimized >= 2, tostring(strayModel.LevelOfDetail))

data.LodOptimize = false
Optimizer.apply()
check("turning lod optimizer off restores every model and mesh", model.LevelOfDetail == "Automatic" and mesh.RenderFidelity == "Automatic" and strayModel.LevelOfDetail == "Automatic" and state.modelsOptimized == 0 and state.meshesOptimized == 0 and state.lodActive == false)
strayModel:Destroy()

local savedModelEnum = Enum.ModelLevelOfDetail
local savedFidelityEnum = Enum.RenderFidelity
Enum.ModelLevelOfDetail = nil
Enum.RenderFidelity = nil
data.LodOptimize = true
Optimizer.apply()
check("lod optimizer reports when the enums are missing", state.lodSupported == false and state.lodActive == false and state.lastError == nil, tostring(state.lastError))
Enum.ModelLevelOfDetail = savedModelEnum
Enum.RenderFidelity = savedFidelityEnum
Optimizer.apply()
check("lod optimizer applies again once the enums exist", state.lodSupported == true and state.lodActive == true and model.LevelOfDetail == "Low")
data.LodOptimize = false
Optimizer.apply()

------------------------------------------------------------------
-- Terrain and lighting options
------------------------------------------------------------------
data.TerrainOptimize = true
Optimizer.apply()
check("terrain optimizer flattens water and decoration", terrain.WaterWaveSize == 0 and terrain.WaterWaveSpeed == 0 and terrain.WaterTransparency == 1 and terrain.Decoration == false and state.terrainActive == true)

data.PotatoMode = 3
Optimizer.apply()
check("terrain option survives a potato level change", terrain.Decoration == false and terrain.WaterWaveSize == 0 and state.terrainActive == true and state.appliedLevel == 3)
check("terrain option keeps rendering disabled at level 3", renderEnabled == false)
data.PotatoMode = 0
Optimizer.apply()
check("terrain option returns after the level drops", renderEnabled == true and terrain.Decoration == false and state.terrainActive == true)

data.TerrainOptimize = false
Optimizer.apply()
check("turning terrain optimizer off restores every value", terrain.WaterWaveSize == 1.5 and terrain.WaterWaveSpeed == 8 and terrain.WaterTransparency == 0.2 and terrain.Decoration == true and state.terrainActive == false)

terrain.Parent = nil
data.TerrainOptimize = true
Optimizer.apply()
check("terrain optimizer is safe without a terrain object", state.terrainActive == false and state.lastError == nil, tostring(state.lastError))
terrain.Parent = workspace
Optimizer.apply()
check("terrain optimizer binds again when terrain returns", terrain.Decoration == false and state.terrainActive == true)
data.TerrainOptimize = false
Optimizer.apply()

data.LightingOptimize = true
data.PotatoMode = 1
Optimizer.apply()
check("lighting optimizer turns off reflections and soft shadows", lighting.EnvironmentDiffuseScale == 0 and lighting.EnvironmentSpecularScale == 0 and lighting.ShadowSoftness == 0 and state.lightingActive == true)
check("potato level 1 still disables global shadows", lighting.GlobalShadows == false and lighting.FogEnd == 100000)

data.PotatoMode = 2
Optimizer.apply()
check("lighting option survives a potato level change", lighting.EnvironmentDiffuseScale == 0 and lighting.EnvironmentSpecularScale == 0 and lighting.ShadowSoftness == 0 and state.lightingActive == true and state.appliedLevel == 2)

data.LightingOptimize = false
Optimizer.apply()
check("turning lighting optimizer off restores only its values", lighting.EnvironmentDiffuseScale == 1 and lighting.EnvironmentSpecularScale == 1 and lighting.ShadowSoftness == 0.5 and state.lightingActive == false)
check("potato level 2 keeps shadows off", lighting.GlobalShadows == false and lighting.FogEnd == 100000)
data.PotatoMode = 0
Optimizer.apply()
check("level 0 restores the potato lighting values", lighting.GlobalShadows == true and lighting.FogEnd == 500)

------------------------------------------------------------------
-- Extra effect classes
------------------------------------------------------------------
data.ExtraEffectClasses = {}
data.KeepEffects = {}
data.PotatoMode = 1
Optimizer.apply()
check("extra effect classes are off by default", particle.Enabled == false and highlight.Enabled == true and light.Enabled == true)

data.KeepEffects = { "Lamp" }
data.ExtraEffectClasses = { "Highlight", "bad class!", "PointLight", "Highlight", 123 }
Optimizer.apply()
check("extra effect classes strip matching instances", highlight.Enabled == false and light.Enabled == true and particle.Enabled == false, tostring(highlight.Enabled) .. "/" .. tostring(light.Enabled))
check("keep effects whitelist still protects matching instances", light.Enabled == true)
check("invalid extra effect class names are ignored", state.lastError == nil, state.lastError)

data.ExtraEffectClasses = "Highlight"
Optimizer.apply()
check("a non table extra class setting is ignored", state.lastError == nil, state.lastError)

data.ExtraEffectClasses = { "Highlight", "PointLight" }
data.KeepEffects = {}
Optimizer.apply()
local highlight2 = Instance.new("Highlight", "Glow2")
highlight2.Name = "Glow2"
highlight2.Enabled = true
highlight2.Parent = workspace
state.lastEffectScan = 0
Optimizer.update()
check("new instances of an extra effect class are caught by the periodic scan", highlight2.Enabled == false, tostring(highlight2.Enabled))

data.PotatoMode = 0
Optimizer.apply()
check("leaving potato mode restores extra class effects", highlight.Enabled == true and light.Enabled == true and particle.Enabled == true and highlight2.Enabled == true)
data.ExtraEffectClasses = {}
data.KeepEffects = {}
Optimizer.apply()
highlight2:Destroy()

------------------------------------------------------------------
-- Hardening: destroyed instances, weak saved tables, restore and status
------------------------------------------------------------------
data.PotatoMode = 1
Optimizer.apply()
local doomed = Instance.new("ParticleEmitter", "Doomed")
doomed.Name = "Doomed"
doomed.Enabled = true
doomed.Parent = workspace
state.lastEffectScan = 0
Optimizer.update()
check("periodic scan disables a new effect", doomed.Enabled == false, tostring(doomed.Enabled))
doomed:Destroy()
local restoreOk, restoreErr = pcall(function()
	Optimizer.setLevel(0)
end)
check("restoring after an instance was destroyed does not error", restoreOk == true and state.lastError == nil and particle.Enabled == true, tostring(restoreErr) .. " / " .. tostring(state.lastError))

local info = Optimizer.status()
check("optimizer status exposes the detailed snapshot", type(info) == "table" and info.level == 0 and info.appliedLevel == 0 and info.adaptiveLevel == 0 and info.lodActive == false and info.terrainActive == false and info.lightingActive == false and type(info.cleanups) == "number" and type(info.gcRuns) == "number" and type(info.ramBoosted) == "boolean" and info.ramLimitMb == nil)
local text = Optimizer.statusText()
check("optimizer status text formats the summary", type(text) == "string" and text:find("Potato level:", 1, true) ~= nil and text:find("RAM:", 1, true) ~= nil and text:find("Cleanups:", 1, true) ~= nil, text)

-- Restore with every new option enabled at once.
data.PotatoMode = 2
data.LodOptimize = true
data.TerrainOptimize = true
data.LightingOptimize = true
data.RamGuard = false
data.AdaptiveQuality = false
Optimizer.apply()
check("all options apply together", state.appliedLevel == 2 and state.lodActive == true and state.terrainActive == true and state.lightingActive == true and model.LevelOfDetail == "Low" and terrain.Decoration == false and lighting.EnvironmentDiffuseScale == 0)
Optimizer.restore()
check("restore resets every new option flag", state.level == 0 and state.appliedLevel == 0 and state.lodActive == false and state.terrainActive == false and state.lightingActive == false and state.lodSupported == nil and state.ramBoosted == false and state.adaptiveLevel == 0 and state.modelsOptimized == 0 and state.meshesOptimized == 0)
check("restore returns terrain, lighting and LOD values", terrain.Decoration == true and terrain.WaterWaveSize == 1.5 and terrain.WaterWaveSpeed == 8 and terrain.WaterTransparency == 0.2 and lighting.EnvironmentDiffuseScale == 1 and lighting.EnvironmentSpecularScale == 1 and lighting.ShadowSoftness == 0.5 and lighting.GlobalShadows == true and lighting.FogEnd == 500 and model.LevelOfDetail == "Automatic" and mesh.RenderFidelity == "Automatic" and ownMesh.RenderFidelity == "Automatic")
check("restore enables rendering and lowers level to 0", renderEnabled == true and fakeQuality.SavedQualityLevel == 10 and state.renderDisabled == false)

-- FPS cap still works next to the new options.
local capCalls = {}
setfpscap = function(value)
	table.insert(capCalls, value)
end
data.FpsCap = 30
Optimizer.apply()
check("fps cap still applies next to the new options", state.fpsCapApplied == 30 and capCalls[#capCalls] == 30, tostring(capCalls[#capCalls]))
data.PotatoMode = 1
data.LodOptimize = true
Optimizer.apply()
check("fps cap and lod work together", state.fpsCapApplied == 30 and model.LevelOfDetail == "Low")
Optimizer.restore()
check("restore releases the fps cap and lod", state.fpsCapApplied == 0 and capCalls[#capCalls] == 60 and model.LevelOfDetail == "Automatic", tostring(capCalls[#capCalls]))
setfpscap = nil

check("the runner ends with no recorded error", state.lastError == nil, state.lastError)

print("")
if failures > 0 then
	print(string.format("%d of %d optimizer cycle 3 checks failed.", failures, checks))
	error("optimizer cycle 3 checks failed", 0)
end
print(string.format("all %d optimizer cycle 3 checks passed.", checks))
