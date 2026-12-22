--[[
	AOTR Suite :: main
	Entry point.

	The interface is built first so there is always something on screen,
	every later step runs protected and reports into the diagnostics tab.
]]

return function(MOD)
	local RunService = game:GetService("RunService")
	local Players = game:GetService("Players")

	------------------------------------------------------------------
	-- Context
	------------------------------------------------------------------
	-- The context is filled in step by step. Every module receives the
	-- same table by reference and only reads from it at runtime, so the
	-- order below does not have to be perfect.

	local Ctx = {
		state = { running = true },
	}

	-- The utilities and the shared Core namespace are the base of
	-- everything else, so they are built first. Every module reaches
	-- them through the context, which means the context has to hold the
	-- built table and never the factory.
	Ctx.Util = MOD.Util(Ctx)
	Ctx.Core = MOD.Core(Ctx)
	Ctx.Rayfield = MOD.Rayfield

	local Util = Ctx.Util

	local function build(name)
		Ctx[name] = MOD[name](Ctx)
		return Ctx[name]
	end

	------------------------------------------------------------------
	-- Single instance guard
	------------------------------------------------------------------

	local genv = (getgenv and getgenv()) or _G
	if genv.AOTRSuite and genv.AOTRSuite.Running then
		Util.warn("AOTRSuite is already running.")
		return nil
	end

	-- Core modules
	build("Config")
	build("Remotes")
	build("RemoteSpy")
	build("GameUI")
	build("Targets")
	build("Stats")
	build("Safety")
	build("Webhook")

	-- Classic features
	build("Farm")
	build("Combat")
	build("Reload")
	build("Claim")
	build("Boosts")
	build("AutoStart")
	build("Waves")
	build("ShadowBan")

	-- Extended features
	build("CombatPro")
	build("RaidSolver")
	build("Shifter")
	build("Economy")
	build("AfkLoop")
	build("MacroRecorder")
	build("TaskSequencer")
	build("Stealth")
	build("Panic")
	build("Optimizer")
	build("Admin")
	build("Watchdog")
	build("Visuals")
	build("Telemetry")

	-- Interface and diagnostics
	build("FallbackUI")
	build("Diagnostics")
	build("Hub")

	-- A banner is shown before anything else runs, so it is visible even
	-- when the interface itself cannot be built.
	local banner = nil
	pcall(function()
		banner = Ctx.FallbackUI:Banner("TekkFarm starting...")
	end)

	if type(Ctx.Rayfield) ~= "table" then
		Util.log("the Rayfield interface is not available, the built in interface is used")
	end

	local Config = Ctx.Config
	local GameUI = Ctx.GameUI
	local Stats = Ctx.Stats
	local Safety = Ctx.Safety
	local Webhook = Ctx.Webhook
	local Farm = Ctx.Farm
	local Combat = Ctx.Combat
	local Reload = Ctx.Reload
	local Claim = Ctx.Claim
	local Boosts = Ctx.Boosts
	local AutoStart = Ctx.AutoStart
	local Waves = Ctx.Waves
	local ShadowBan = Ctx.ShadowBan
	local CombatPro = Ctx.CombatPro
	local RaidSolver = Ctx.RaidSolver
	local Shifter = Ctx.Shifter
	local Economy = Ctx.Economy
	local AfkLoop = Ctx.AfkLoop
	local MacroRecorder = Ctx.MacroRecorder
	local RemoteSpy = Ctx.RemoteSpy
	local Admin = Ctx.Admin
	local TaskSequencer = Ctx.TaskSequencer
	local Stealth = Ctx.Stealth
	local Optimizer = Ctx.Optimizer
	local Watchdog = Ctx.Watchdog
	local Visuals = Ctx.Visuals
	local Telemetry = Ctx.Telemetry
	local Hub = Ctx.Hub
	local Diagnostics = Ctx.Diagnostics
	local Core = Ctx.Core

	------------------------------------------------------------------
	-- Collect what we know before anything can fail
	------------------------------------------------------------------

	Diagnostics.set("executor", Diagnostics.detectExecutor())
	Diagnostics.set("gameId", game.GameId)
	Diagnostics.set("placeId", game.PlaceId)
	Diagnostics.set("player", Players.LocalPlayer and Players.LocalPlayer.Name or "?")
	Diagnostics.set("version", Core.VERSION)

	------------------------------------------------------------------
	-- Boot, step by step, every step protected
	------------------------------------------------------------------

	local function step(name, fn)
		local ok, result = pcall(fn)
		if not ok then
			Diagnostics.error(name .. ": " .. tostring(result))
		end
		return ok, result
	end

	step("config", function()
		Config.AutoLoad()
		Diagnostics.set("profile", Config.ActiveProfile)
	end)

	-- The interface comes before the rest, so a window is visible even if
	-- something later goes wrong.
	local interfaceOk = step("interface", function()
		Hub.build()
		Diagnostics.set("interface", Hub.providerName())
	end)
	if not interfaceOk then
		-- Nothing worked, write the reason on the screen.
		pcall(function()
			Ctx.FallbackUI:Emergency("TekkFarm could not open its interface:\n" .. tostring(Diagnostics.state.errors[1]))
		end)
	end

	-- The banner has done its job, the interface takes over.
	if banner then
		pcall(function()
			banner.Destroy()
		end)
	end

	-- The loader window stays until the suite shows its own interface, so
	-- a failure is never silently swallowed.
	local loaderUI = genv.AOTRLoaderUI
	if loaderUI and interfaceOk and loaderUI.close then
		pcall(function()
			loaderUI.setStatus("the suite is running")
			task.delay(2, function()
				loaderUI.close()
			end)
		end)
	end

	step("remotes", function()
		local post, get = Ctx.Remotes.resolve(true)
		Diagnostics.set("postRemote", post ~= nil)
		Diagnostics.set("getRemote", get ~= nil)
	end)

	------------------------------------------------------------------
	-- Anti AFK
	------------------------------------------------------------------

	local mainConnections = Core.connections()
	local antiAfkConnection = nil
	local configUnsubscribe = nil
	local function setupAntiAfK()
		if antiAfkConnection then
			antiAfkConnection:Disconnect()
			antiAfkConnection = nil
		end
		if not Config.Get().AntiAFK then
			return
		end
		local player = Players.LocalPlayer
		if not player then
			return
		end
		antiAfkConnection = mainConnections.add(player.Idled:Connect(function()
			Util.warn("idle detected, nudging the character")
			local character = player.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			if root then
				root.CFrame = root.CFrame + Vector3.new(0, 0, 0.5)
			end
		end))
	end
	step("anti afk", setupAntiAfK)
	local okSubscribe, unsubscribe = pcall(Config.onChanged, setupAntiAfK)
	if okSubscribe and type(unsubscribe) == "function" then
		configUnsubscribe = unsubscribe
	end

	------------------------------------------------------------------
	-- Session bookkeeping
	------------------------------------------------------------------

	local running = true
	local lastRewardsVisible = false
	local lastInMission = false
	local missionsSinceReturn = 0

	local function handleMissionEnd()
		local drops = Webhook.collectDrops()
		if Config.Get().Webhook and Config.Get().SendSafetyUpdate then
			Webhook.reportMission(drops)
		end
		if Config.Get().WebhookAlerts and type(Webhook.alert) == "function" then
			pcall(Webhook.alert, "RaidClear", "Mission complete", {})
		end
		Stats.session.missions = Stats.session.missions + 1
		missionsSinceReturn = missionsSinceReturn + 1
		Webhook.markBaseline()

		local settings = Config.Get()
		if settings.AutoReturn == true and missionsSinceReturn >= Core.number(settings.ReturnAmount, 15, 1, 1000) then
			missionsSinceReturn = 0
			local leave = GameUI.leaveButton()
			if leave then
				Util.click(leave)
			end
		end
	end

	------------------------------------------------------------------
	-- Loops
	------------------------------------------------------------------
	-- Every tick is guarded on its own, so one failing feature never
	-- stops the others. The watchdog supervises the task loops and
	-- restarts a loop that stalls.

	local function safe(name, fn)
		if type(fn) ~= "function" then
			return
		end
		local ok, err = pcall(fn)
		if not ok then
			Diagnostics.error(name .. ": " .. tostring(err))
		end
	end

	-- Fast loop: movement, targeting and the safety timer.
	local heartbeatConnection = mainConnections.add(RunService.Heartbeat:Connect(function(deltaTime)
		if not running then
			return
		end
		safe("safety", function()
			Safety.update()
		end)
		safe("farm", function()
			Farm.update(deltaTime)
		end)
		safe("combat", function()
			Combat.update()
		end)
		safe("combat pro", function()
			CombatPro.update(deltaTime)
		end)
		safe("raid solver", function()
			RaidSolver.update(deltaTime)
		end)
		safe("stealth", function()
			Stealth.update(deltaTime)
		end)
	end))

	local function spawnLoop(name, interval, fn)
		local wrapped = function()
			if not running then
				return
			end
			fn()
		end
		if Watchdog and type(Watchdog.spawn) == "function" then
			Watchdog.spawn(name, interval, wrapped)
		else
			task.spawn(function()
				while running do
					local ok, err = pcall(wrapped)
					if not ok then
						Diagnostics.error(name .. ": " .. tostring(err))
					end
					task.wait(interval)
				end
			end)
		end
	end

	-- Macro recording / replay tick.
	spawnLoop("macro", 0.1, function()
		if MacroRecorder and type(MacroRecorder.update) == "function" then
			MacroRecorder.update(0.1)
		end
	end)

	-- Movement helpers and visuals.
	spawnLoop("afk", 0.25, function()
		if AfkLoop and type(AfkLoop.update) == "function" then
			AfkLoop.update(0.25)
		end
	end)

	spawnLoop("sequencer", 0.25, function()
		if TaskSequencer and type(TaskSequencer.update) == "function" then
			TaskSequencer.update(0.25)
		end
	end)

	spawnLoop("visuals", 0.25, function()
		-- Publish the next macro waypoint so the world beacon can follow it.
		local waypoint = nil
		if MacroRecorder and type(MacroRecorder.currentWaypoint) == "function" then
			local okWaypoint, position = pcall(MacroRecorder.currentWaypoint)
			if okWaypoint then
				waypoint = position
			end
		end
		Ctx.state.waypointBeacon = waypoint
		if Visuals and type(Visuals.update) == "function" then
			Visuals.update(0.25)
		end
	end)

	-- Slow loop: everything that talks to the interface.
	spawnLoop("slow", 1, function()
		safe("reload", Reload.update)
		safe("claim", Claim.update)
		safe("waves", Waves.update)
		safe("shadow ban", ShadowBan.update)
		if Shifter and type(Shifter.update) == "function" then
			safe("shifter", Shifter.update)
		end
		if Economy and type(Economy.update) == "function" then
			safe("economy", Economy.update)
		end
		if Optimizer and type(Optimizer.update) == "function" then
			safe("optimizer", Optimizer.update)
		end
		if Telemetry and type(Telemetry.update) == "function" then
			safe("telemetry", Telemetry.update)
		end
		if Admin and type(Admin.update) == "function" then
			safe("admin", Admin.update)
		end

		-- Mission end detection.
		local rewardsVisible = GameUI.rewardsVisible()
		if rewardsVisible and not lastRewardsVisible then
			handleMissionEnd()
		end
		lastRewardsVisible = rewardsVisible

		-- The drop list is the difference between the currencies at the
		-- start and at the end of the mission, so the baseline is taken
		-- when the mission starts.
		local inMission = Safety.inMission()
		if inMission and not lastInMission then
			Webhook.markBaseline()
		end
		lastInMission = inMission
	end)

	-- Slower loop: the shop and the session automation.
	spawnLoop("session", 3, function()
		safe("boosts", Boosts.update)
		safe("auto start", AutoStart.update)
	end)

	-- The nape extender runs a bit slower than the combat loop.
	spawnLoop("napes", 0.5, function()
		safe("nape extender", Farm.extendNapes)
	end)

	-- Continue a saved sequencer run after a restart when the user enabled it.
	pcall(function()
		local current = Config.Get()
		if current.AutoExec == true and current.TaskPersistProgress == true and TaskSequencer and type(TaskSequencer.resumeCheckpoint) == "function" then
			TaskSequencer.resumeCheckpoint()
		end
	end)

	------------------------------------------------------------------
	-- Public handle
	------------------------------------------------------------------

	local function stop()
		if not running then
			return
		end
		running = false
		Ctx.state.running = false
		pcall(mainConnections.disconnectAll)
		heartbeatConnection = nil
		antiAfkConnection = nil
		if type(configUnsubscribe) == "function" then
			pcall(configUnsubscribe)
			configUnsubscribe = nil
		end
		Ctx.state.waypointBeacon = nil
		if Watchdog and type(Watchdog.stopAll) == "function" then
			pcall(Watchdog.stopAll)
		end
		if TaskSequencer and type(TaskSequencer.stop) == "function" then
			pcall(TaskSequencer.stop)
		end
		if MacroRecorder and type(MacroRecorder.stop) == "function" then
			pcall(MacroRecorder.stop)
		end
		if Optimizer and type(Optimizer.restore) == "function" then
			pcall(Optimizer.restore)
		end
		if Stealth and type(Stealth.destroy) == "function" then
			pcall(Stealth.destroy)
		end
		if Visuals and type(Visuals.destroy) == "function" then
			pcall(Visuals.destroy)
		end
		if Telemetry and type(Telemetry.destroy) == "function" then
			pcall(Telemetry.destroy)
		end
		if RemoteSpy and type(RemoteSpy.destroy) == "function" then
			pcall(RemoteSpy.destroy)
		end
		if Admin and type(Admin.destroy) == "function" then
			pcall(Admin.destroy)
		end
		if Ctx.Panic and type(Ctx.Panic.disarm) == "function" then
			pcall(Ctx.Panic.disarm)
		end
		if Hub and type(Hub.destroy) == "function" then
			pcall(Hub.destroy)
		else
			local window = Hub.window()
			if window then
				pcall(function()
					window:Destroy()
				end)
			end
		end
		if genv.AOTRSuite then
			genv.AOTRSuite.Running = false
		end
	end

	genv.AOTRSuite = {
		Running = true,
		Version = Core.VERSION,
		Config = Config,
		Ctx = Ctx,
		Diagnostics = Diagnostics,
		Stop = stop,
	}

	-- The panic key arms itself against the running suite handle.
	if Ctx.Panic and type(Ctx.Panic.arm) == "function" then
		pcall(Ctx.Panic.arm, genv.AOTRSuite)
	end

	------------------------------------------------------------------
	-- Tell the user what happened, on the screen and in the console
	------------------------------------------------------------------

	local interface = Diagnostics.state.interface or "none"
	local post = Diagnostics.state.postRemote and "found" or "missing"
	local message = string.format(
		"interface: %s | POST remote: %s | profile: %s",
		interface,
		post,
		tostring(Diagnostics.state.profile or "default")
	)
	Diagnostics.publish("TekkFarm loaded", message)

	return genv.AOTRSuite
end
