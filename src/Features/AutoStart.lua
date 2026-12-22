--[[
	AOTR Suite :: Features / AutoStart
	Creates missions and raids on its own.

	Difficulties supported (from the in game ladder):
		Easy, Normal, Hard, Severe, Aberrant, Freedom
	plus the top tier "Hardest (w/ Freedom)" which needs Freedom unlocked.

	Lobby presets:
		LobbyPreset selects a named overlay on top of the configured
		AutoStart values. "Custom" uses the configuration as it is.
		"Speed Mission" runs a fast Breach mission on Hard with no
		modifiers, "Hard Raid" opens a top difficulty raid with the
		hard modifiers and "Chill Mission" runs a Trost Clear on Normal.
		The overlay never writes to the configuration, so turning the
		preset back to "Custom" restores the user's own values.

	How a mission starts (verified in the live Gear Up lobby):
		1. Lobby interface: the PLAY tile (Gear_Up.Mission.Main.Interact)
		   opens Missions.Prompt, the MISSIONS entry opens the map screen
		   (Missions.Missions), the map tile selects the map, the arrows
		   of Main.Info.Main.Difficulty pick the difficulty (CREATE is
		   only shown while the difficulty is unlocked), CREATE opens the
		   Info screen (Missions.Info), MODIFIERS toggles the modifier
		   options and START begins the mission.
		2. Server route: when the lobby interface does not respond (a
		   PLAY tile without click handlers, a prompt that does not
		   open, a blocked screen) the same flow runs on the game's own
		   mission API, ReplicatedStorage.Assets.Remotes.GET:
		   "S_Missions" Create / Modify / Start. It needs no buttons.
]]

return function(Ctx)
	local Util = Ctx.Util
	local AutoStart = {}

	local state = {
		lastRun = 0,
		running = false,
		started = 0,
		lastError = nil,
		lastPreset = "Custom",
		failStreak = 0,
		failLimitHit = false,
	}

	local RUN_INTERVAL = 4

	-- The mission difficulty ladder in the order the game cycles it
	-- (Modules.Storage.Values.Difficulty_Potential.Missions). The config
	-- name "Hardest (w/ Freedom)" is not on the ladder: its top rung is
	-- plain Freedom.
	local DIFFICULTY_LADDER = { "Easy", "Normal", "Hard", "Severe", "Aberrant", "Freedom" }

	-- Objectives the game offers per mission map (the same table the game
	-- keeps in Modules.Storage.Objectives). Names that are not listed for
	-- the map fall back to Skirmish, the default objective of every map.
	local MISSION_OBJECTIVES = {
		Shiganshina = { "Skirmish", "Breach", "Random" },
		Trost = { "Skirmish", "Protect", "Random" },
		Outskirts = { "Skirmish", "Escort", "Random" },
		Forest = { "Skirmish", "Guard", "Random" },
		Utgard = { "Skirmish", "Defend", "Random" },
		Docks = { "Skirmish", "Stall", "Random" },
		Stohess = { "Skirmish", "Random" },
		Chapel = { "Skirmish", "Random" },
	}

	local LOBBY_PRESETS = {
		["Speed Mission"] = {
			AutoStartType = "Missions",
			AutoStartMap = "Shiganshina",
			AutoStartObjective = "Breach",
			AutoStartDifficulty = "Hard",
			AutoStartModifiers = {},
			PlayBoostedMap = false,
		},
		["Hard Raid"] = {
			AutoStartType = "Raids",
			AutoStartDifficulty = "Hardest (w/ Freedom)",
			AutoStartModifiers = { "Nightmare", "Glass Cannon", "Time Trial" },
			PlayBoostedMap = false,
		},
		["Chill Mission"] = {
			AutoStartType = "Missions",
			AutoStartMap = "Trost",
			AutoStartObjective = "Clear",
			AutoStartDifficulty = "Normal",
			AutoStartModifiers = {},
			PlayBoostedMap = false,
		},
	}

	local PRESET_ORDER = { "Custom", "Speed Mission", "Hard Raid", "Chill Mission" }

	local function config()
		local ok, current = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(current) == "table" then
			return current
		end
		return {}
	end

	-- Waiting must never take the caller down when the task scheduler
	-- throws, for example during shutdown or under a test mock.
	local function pause(seconds)
		pcall(task.wait, seconds)
	end

	local function copyList(list)
		local out = {}
		if type(list) == "table" then
			for index, value in ipairs(list) do
				out[index] = value
			end
		end
		return out
	end

	local function copySettings(source)
		local out = {}
		for key, value in pairs(source) do
			if type(value) == "table" then
				out[key] = copyList(value)
			else
				out[key] = value
			end
		end
		return out
	end

	------------------------------------------------------------------
	-- Lobby presets
	------------------------------------------------------------------

	AutoStart.presetNames = function()
		local out = {}
		for index, name in ipairs(PRESET_ORDER) do
			out[index] = name
		end
		return out
	end

	AutoStart.presetInfo = function(name)
		local preset = LOBBY_PRESETS[name]
		if type(preset) ~= "table" then
			return nil
		end
		return copySettings(preset)
	end

	-- Returns the settings the starter uses: a copy of the config with the
	-- selected lobby preset overlaid. The config itself is not changed.
	AutoStart.effectiveSettings = function(settings)
		local base = settings or config()
		local out = copySettings(base)
		local presetName = base.LobbyPreset or "Custom"
		local preset = LOBBY_PRESETS[presetName]
		if type(preset) == "table" then
			for key, value in pairs(preset) do
				if type(value) == "table" then
					out[key] = copyList(value)
				else
					out[key] = value
				end
			end
			out.LobbyPreset = presetName
		end
		return out
	end

	------------------------------------------------------------------
	-- Guarded interface helpers
	------------------------------------------------------------------

	local function guiFind(path)
		local ok, node = pcall(function()
			return Ctx.GameUI.find(path)
		end)
		if ok then
			return node
		end
		return nil
	end

	local function guiMissions()
		local ok, node = pcall(function()
			return Ctx.GameUI.missions()
		end)
		if ok then
			return node
		end
		return nil
	end

	local function guiOpenMenu(name)
		local ok, opened = pcall(function()
			return Ctx.GameUI.openMenu(name)
		end)
		return ok and opened == true
	end

	local function guiClickFirst(root, keywords, requireVisible)
		local ok, clicked = pcall(function()
			return Ctx.GameUI.clickFirst(root, keywords, requireVisible)
		end)
		return ok and clicked == true
	end

	local function isVisible(node)
		if not node then
			return false
		end
		local ok, visible = pcall(Util.isVisible, node)
		return ok and visible == true
	end

	local function guiVisible(path)
		return isVisible(guiFind(path))
	end

	-- Clicks the clickable part of a panel entry: the entry itself when it
	-- is a button, otherwise the button inside it (map tiles wrap their
	-- ImageButton as <Map>_Missions/Icon, modifier options as <Tag>/Interact).
	local function clickEntry(entry)
		if not entry then
			return false
		end
		local target = entry
		local isButton = false
		pcall(function()
			isButton = entry:IsA("TextButton") or entry:IsA("ImageButton")
		end)
		if not isButton then
			local ok, found = pcall(function()
				return Util.findDeep(entry, function(node)
					return node:IsA("TextButton") or node:IsA("ImageButton")
				end, 3)
			end)
			if ok and found then
				target = found
			end
		end
		local ok, clicked = pcall(Util.click, target)
		return ok and clicked == true
	end

	------------------------------------------------------------------
	-- Difficulty
	------------------------------------------------------------------

	-- Returns the difficulty entry of the given settings (or the config).
	AutoStart.difficulty = function(settings)
		local current = settings or config()
		local wanted = current.AutoStartDifficulty or "Hardest (w/ Freedom)"
		local list = Ctx.Config and Ctx.Config.DIFFICULTIES or {}
		for _, entry in ipairs(list) do
			if entry.name == wanted then
				return entry
			end
		end
		return list[#list] or { name = wanted }
	end

	-- Difficulty tag the game knows for a configured name: the ladder has
	-- no "Hardest (w/ Freedom)" entry, the top rung is plain Freedom.
	local function ladderName(name)
		if name == "Hardest (w/ Freedom)" then
			return "Freedom"
		end
		for _, entry in ipairs(DIFFICULTY_LADDER) do
			if entry == name then
				return entry
			end
		end
		return nil
	end

	-- The difficulty a mission screen shows: the one visible label inside
	-- Main.Info.Main.Difficulty.Difficulties (the game keeps exactly one
	-- label visible).
	local function shownDifficulty(kind)
		local shown = nil
		local labels = guiFind("Missions." .. kind .. ".Main.Info.Main.Difficulty.Difficulties")
		if labels then
			pcall(function()
				for _, label in ipairs(labels:GetChildren()) do
					if label:IsA("TextLabel") and label.Visible == true then
						shown = label.Name
						break
					end
				end
			end)
		end
		return shown
	end

	-- Moves the difficulty arrows of a mission screen (Missions.Missions or
	-- Missions.Raids) to the wanted entry. Forward is tried first, then
	-- Backward. The game only shows the CREATE button while the shown
	-- difficulty is unlocked for this profile (a new profile has Easy
	-- only), so the arrow is then stepped back to the highest unlocked
	-- difficulty. Returns the difficulty the screen ended on.
	local function selectDifficulty(kind, name)
		local forward = guiFind("Missions." .. kind .. ".Main.Info.Main.Difficulty.Forward_" .. kind)
		local backward = guiFind("Missions." .. kind .. ".Main.Info.Main.Difficulty.Backward_" .. kind)
		local creation = guiFind("Missions." .. kind .. ".Main.Info.Main.Buttons.Creation_" .. kind)
		if not (forward or backward) then
			return nil
		end
		local function press(arrow)
			if not isVisible(arrow) then
				return nil
			end
			local before = shownDifficulty(kind)
			pcall(Util.click, arrow)
			pause(0.25)
			local after = shownDifficulty(kind)
			if after == nil or after == before then
				return nil
			end
			return after
		end
		local function ladderPosition(entry)
			for position, value in ipairs(DIFFICULTY_LADDER) do
				if value == entry then
					return position
				end
			end
			return nil
		end
		-- A name that is not on the ladder leaves wanted nil: the shown
		-- difficulty is then only stepped back while it is locked.
		local wanted = ladderName(name)
		local current = shownDifficulty(kind)
		if current ~= nil and wanted ~= nil and current ~= wanted then
			-- Move toward the wanted rung: down the ladder when it is below
			-- the shown one, up otherwise.
			local currentIndex = ladderPosition(current)
			local wantedIndex = ladderPosition(wanted)
			local primary = forward
			local secondary = backward
			if currentIndex ~= nil and wantedIndex ~= nil and wantedIndex < currentIndex then
				primary = backward
				secondary = forward
			end
			for _ = 1, 8 do
				if current == wanted or press(primary) == nil then
					break
				end
				current = shownDifficulty(kind)
			end
			-- The ladder may end before the wanted rung (Freedom needs
			-- Prestige 3+): walk the other way while the shown rung is still
			-- locked, stopping at the first unlocked rung.
			for _ = 1, 8 do
				if current == wanted or isVisible(creation) then
					break
				end
				if press(secondary) == nil then
					break
				end
				current = shownDifficulty(kind)
			end
		end
		-- A locked difficulty keeps CREATE hidden: step back to the highest
		-- unlocked difficulty.
		for _ = 1, 8 do
			if isVisible(creation) then
				break
			end
			if press(backward) == nil then
				break
			end
			current = shownDifficulty(kind)
		end
		return shownDifficulty(kind)
	end

	------------------------------------------------------------------
	-- Lobby screens
	------------------------------------------------------------------

	local PLAY_TILE = "Gear_Up.Mission.Main.Interact"

	-- The lobby tile that opens the picker (Missions / Raids / Waves /
	-- Join). The game wraps it as Gear_Up.Mission.Main.Interact; the click
	-- arrives through its MouseButton1Click connections (firesignal in
	-- Util.click), which the game wires in Gear_Up.Update.
	local function openMissionPrompt()
		if guiVisible("Missions.Prompt") then
			return true
		end
		local play = guiFind(PLAY_TILE)
		if isVisible(play) then
			pcall(Util.click, play)
			pause(0.6)
		end
		return guiVisible("Missions.Prompt")
	end

	local function promptEntry(kind)
		local entry = guiFind("Missions.Prompt.Selection." .. kind .. ".Interact") or guiFind("Missions.Prompt.Selection." .. kind)
		return entry
	end

	-- Opens the mission map (Missions.Missions) from wherever the player
	-- is: the Gear Up lobby PLAY tile opens the prompt, then the MISSIONS
	-- entry of the prompt shows the map list.
	local function openMissionMap()
		if guiVisible("Missions.Missions") then
			return true, nil
		end
		-- A mission created earlier can still be open (Info screen). Leave
		-- that party first: the PLAY tile stays locked while it is open.
		if guiVisible("Missions.Info") then
			local leave = guiFind("Missions.Info.Main.Info.Main.Info_Buttons.Left")
			if isVisible(leave) then
				pcall(Util.click, leave)
				for _ = 1, 8 do
					if not guiVisible("Missions.Info") then
						break
					end
					pause(0.15)
				end
			end
		end
		local entry = promptEntry("Missions")
		if not isVisible(entry) then
			openMissionPrompt()
			entry = promptEntry("Missions")
		end
		if isVisible(entry) then
			pcall(Util.click, entry)
			-- The prompt slides out and the map screen fades in.
			for _ = 1, 8 do
				if guiVisible("Missions.Missions") then
					return true, nil
				end
				pause(0.15)
			end
		end
		if guiOpenMenu("Missions") then
			pause(0.3)
			entry = promptEntry("Missions")
			if isVisible(entry) then
				pcall(Util.click, entry)
				for _ = 1, 8 do
					if guiVisible("Missions.Missions") then
						return true, nil
					end
					pause(0.15)
				end
			end
		end
		if guiVisible("Missions.Prompt") then
			return false, "mission list did not open"
		end
		return false, "mission map did not open"
	end

	local function selectMap(mapName, kind)
		-- Interface.Missions.Missions.Main.Maps.Maps.<Map>_Missions/Icon
		-- Interface.Missions.Raids.Main.Maps.Maps.<Map>_Raids/Icon
		local maps = guiFind("Missions." .. kind .. ".Main.Maps.Maps")
		if maps then
			local entry = nil
			pcall(function()
				entry = maps:FindFirstChild(mapName .. "_" .. kind)
					or maps:FindFirstChild(mapName)
					or maps:FindFirstChild(mapName .. "_Raids")
			end)
			if not entry then
				-- Raid maps with more than one titan carry a suffix
				-- (<Map>_Raids_2): any tile that starts with the map name works.
				pcall(function()
					for _, tile in ipairs(maps:GetChildren()) do
						if string.sub(tile.Name, 1, #mapName) == mapName and tile:FindFirstChild("Icon") then
							entry = tile
							break
						end
					end
				end)
			end
			if entry then
				clickEntry(entry)
				pause(0.25)
				return true
			end
		end
		return guiClickFirst(guiMissions(), { mapName }, true)
	end

	-- Presses CREATE and waits for the game's Info screen, which opens
	-- only when the server accepted the mission.
	local function createMission(kind)
		local button = guiFind("Missions." .. kind .. ".Main.Info.Main.Buttons.Creation_" .. kind)
		if button and isVisible(button) then
			pcall(Util.click, button)
		elseif not guiClickFirst(guiMissions(), { "Creation_" .. kind, "Creation", "Create" }, true) then
			return false
		end
		for _ = 1, 6 do
			if guiVisible("Missions.Info") then
				return true
			end
			pause(0.2)
		end
		return guiVisible("Missions.Info")
	end

	local function applyModifiers(modifiers)
		if type(modifiers) ~= "table" or #modifiers == 0 then
			return
		end
		-- Interface.Missions.Info.Main.Info.Main.Info_Buttons.Modify opens
		-- the modifiers panel; Options/<Tag>/Interact toggles one modifier;
		-- Modifiers_Buttons.Modifiers_Return closes the panel again. The
		-- panel fills after the opening tween settled, so it is polled.
		local options = guiFind("Missions.Info.Main.Info.Modifiers.Options")
		if not guiVisible("Missions.Info.Main.Info.Modifiers") then
			local opener = guiFind("Missions.Info.Main.Info.Main.Info_Buttons.Modify")
			if isVisible(opener) then
				pcall(Util.click, opener)
				for _ = 1, 8 do
					local ready = false
					pcall(function()
						ready = guiVisible("Missions.Info.Main.Info.Modifiers") and options ~= nil and #options:GetChildren() > 0
					end)
					if ready then
						break
					end
					pause(0.15)
				end
			end
		end
		if options then
			for _, modifier in ipairs(modifiers) do
				local option = nil
				pcall(function()
					option = options:FindFirstChild(modifier)
				end)
				if option then
					clickEntry(option)
					pause(0.12)
				end
			end
		end
		local closer = guiFind("Missions.Info.Main.Info.Modifiers.Modifiers_Buttons.Modifiers_Return")
		if isVisible(closer) then
			pcall(Util.click, closer)
		end
	end

	-- The Info screen comes back from the modifiers panel after its closing
	-- tween, so START is polled instead of clicked once.
	local function beginMission()
		-- Interface.Missions.Info.Main.Info.Main.Info_Buttons.Begin
		local begin = guiFind("Missions.Info.Main.Info.Main.Info_Buttons.Begin")
		if begin then
			for _ = 1, 8 do
				if isVisible(begin) then
					pcall(Util.click, begin)
					return true
				end
				pause(0.15)
			end
		end
		return guiClickFirst(guiMissions(), { "Begin", "Start" }, true)
	end

	local function pickBoostedMap(maps)
		if not maps then
			return false
		end
		local okChildren, children = pcall(function()
			return maps:GetChildren()
		end)
		if not okChildren or type(children) ~= "table" then
			return false
		end
		for _, child in ipairs(children) do
			local hasBoost = false
			pcall(function()
				hasBoost = child:FindFirstChild("Boost") ~= nil
			end)
			if hasBoost then
				clickEntry(child)
				pause(0.25)
				return true
			end
		end
		return false
	end

	-- One reading of the settings for both routes: the default map of the
	-- kind (Missions picks Shiganshina, Raids Trost), the objective the map
	-- offers (Skirmish when it does not offer the configured one) and the
	-- wanted rung of the difficulty ladder (nil for an unknown name).
	local function missionObjective(mapName, wanted)
		local list = MISSION_OBJECTIVES[mapName]
		if type(list) == "table" and type(wanted) == "string" then
			for _, entry in ipairs(list) do
				if string.lower(entry) == string.lower(wanted) then
					return entry
				end
			end
		end
		return "Skirmish"
	end

	local function missionSpec(settings, kind)
		local mapName = settings.AutoStartMap
		if mapName == nil or mapName == "" then
			mapName = "Shiganshina"
			if kind == "Raids" then
				mapName = "Trost"
			end
		end
		return {
			map = mapName,
			objective = missionObjective(mapName, settings.AutoStartObjective),
			difficulty = ladderName(AutoStart.difficulty(settings).name),
		}
	end

	-- Walks a mission screen (Missions.Missions or Missions.Raids, same
	-- layout) from the map list to START: map tile, difficulty arrows,
	-- CREATE, modifiers, START on the Info screen.
	local function createFromScreen(kind, settings)
		local screen = guiFind("Missions." .. kind)
		if not isVisible(screen) then
			if kind == "Raids" then
				return false, "raid screen did not open"
			end
			return false, "mission map did not open"
		end
		local spec = missionSpec(settings, kind)
		local maps = guiFind("Missions." .. kind .. ".Main.Maps.Maps")
		if settings.PlayBoostedMap == true then
			-- Prefer a map that carries a boost; when none is visible fall
			-- back to the configured map instead of leaving a stale pick.
			if not pickBoostedMap(maps) then
				selectMap(spec.map, kind)
			end
		else
			selectMap(spec.map, kind)
		end

		-- The difficulty is chosen on the map screen before CREATE: the
		-- game only shows CREATE while the difficulty is unlocked.
		selectDifficulty(kind, spec.difficulty)

		if not createMission(kind) then
			if kind == "Raids" then
				return false, "raid could not be created"
			end
			return false, "mission could not be created"
		end

		applyModifiers(settings.AutoStartModifiers)
		if not beginMission() then
			return false, "begin button was not found"
		end
		return true
	end

	local function startMissionThroughLobby(settings)
		local opened, openError = openMissionMap()
		if not opened then
			return false, openError or "mission map did not open"
		end
		return createFromScreen("Missions", settings)
	end

	------------------------------------------------------------------
	-- Server route
	------------------------------------------------------------------
	-- The lobby buttons only call the server's mission API. The same API
	-- is reachable without any interface through
	-- ReplicatedStorage.Assets.Remotes.GET (a RemoteFunction):
	--   GET:InvokeServer("S_Missions", "Create", mapTable)
	--   GET:InvokeServer("S_Missions", "Modify", modifierTag)
	--   GET:InvokeServer("S_Missions", "Start")
	-- CREATE answers with the party object (nil when the server refuses),
	-- MODIFY toggles a tag on the party and START answers with the job id
	-- and teleports the player. `mapTable` is the table the game builds on
	-- the map screen: { Name, Objective, Type, Difficulty }.
	-- When the PLAY tile has no click handler, or any other lobby screen
	-- blocks the walk above, this route starts the mission anyway.

	-- True when a party in ReplicatedStorage.Missions lists the player:
	-- CREATE is refused while one is there (for example a party the lobby
	-- walk created before a later screen failed).
	local function playerInParty()
		local ok, inParty = pcall(function()
			local folder = game:GetService("ReplicatedStorage"):FindFirstChild("Missions")
			if not folder then
				return false
			end
			local player = Util.LocalPlayer or game:GetService("Players").LocalPlayer
			if not player then
				return false
			end
			for _, party in ipairs(folder:GetChildren()) do
				for _, member in ipairs(party:GetChildren()) do
					if member.Value == player.Name then
						return true
					end
				end
			end
			return false
		end)
		return ok and inParty == true
	end

	local function invokeServer(...)
		local remotes = Ctx.Remotes
		if not remotes or type(remotes.invoke) ~= "function" then
			return false, nil
		end
		local ok, result = pcall(remotes.invoke, ...)
		if not ok then
			return false, nil
		end
		return true, result
	end

	local function startMissionThroughServer(settings)
		local remotes = Ctx.Remotes
		if not remotes or type(remotes.invoke) ~= "function" then
			return false, "mission remote is not available"
		end
		local spec = missionSpec(settings, "Missions")
		local index = #DIFFICULTY_LADDER
		for position, entry in ipairs(DIFFICULTY_LADDER) do
			if entry == spec.difficulty then
				index = position
				break
			end
		end
		-- A party from the lobby walk (or an earlier run) blocks CREATE:
		-- leave it first and wait until the server removed the player.
		if playerInParty() then
			invokeServer("S_Missions", "Leave")
			for _ = 1, 6 do
				if not playerInParty() then
					break
				end
				pause(0.2)
			end
		end
		-- The server refuses a difficulty that is locked for this profile
		-- and answers with nil: step down the ladder until it accepts. An
		-- unknown configured name (difficulty nil) starts at the top rung,
		-- so the server picks the highest unlocked difficulty.
		for _ = 1, #DIFFICULTY_LADDER do
			local map = {
				Name = spec.map,
				Objective = spec.objective,
				Type = "Missions",
				Difficulty = DIFFICULTY_LADDER[index],
			}
			local ok, created = invokeServer("S_Missions", "Create", map)
			if ok and created ~= nil and created ~= false then
				for _, modifier in ipairs(settings.AutoStartModifiers or {}) do
					invokeServer("S_Missions", "Modify", modifier)
				end
				local startedOk, job = invokeServer("S_Missions", "Start")
				if startedOk and job ~= nil and job ~= false then
					return true, nil
				end
				-- Do not leave the party behind for the next run.
				invokeServer("S_Missions", "Leave")
				return false, "the server did not start the mission"
			end
			index = index - 1
			if index < 1 then
				break
			end
		end
		return false, "the server did not create the mission"
	end

	local function startMissionInternal(override)
		local settings = override or AutoStart.effectiveSettings(config())
		local ok, message = startMissionThroughLobby(settings)
		if not ok then
			-- The lobby interface did not respond (the PLAY tile had no
			-- click handler, the prompt did not open, a screen stayed
			-- blocked). Use the game's own mission API on the GET remote.
			local remoteOk, remoteMessage = startMissionThroughServer(settings)
			if remoteOk then
				ok = true
			elseif remoteMessage ~= nil and remoteMessage ~= "mission remote is not available" then
				message = tostring(message or "mission did not start") .. " (server: " .. remoteMessage .. ")"
			end
		end
		if not ok then
			return false, message or "mission did not start"
		end
		state.started = Util.now()
		state.lastError = nil
		state.lastPreset = settings.LobbyPreset or "Custom"
		return true
	end

	AutoStart.startMission = function(override)
		local ok, result, message = pcall(startMissionInternal, override)
		if not ok then
			state.lastError = tostring(result)
			return false
		end
		if result ~= true then
			state.lastError = message
		end
		return result == true
	end

	------------------------------------------------------------------
	-- Raids
	------------------------------------------------------------------

	local function startRaidInternal(override)
		local settings = override or AutoStart.effectiveSettings(config())
		if not guiVisible("Missions.Raids") then
			if not guiVisible("Missions.Prompt") then
				openMissionPrompt()
			end
			local raids = promptEntry("Raids")
			if isVisible(raids) then
				pcall(Util.click, raids)
				pause(0.6)
			elseif not guiOpenMenu("Raids") and not guiOpenMenu("Raid") then
				return false, "raid menu did not open"
			end
			pause(0.3)
		end
		return createFromScreen("Raids", settings)
	end

	AutoStart.startRaid = function(override)
		local ok, result, message = pcall(startRaidInternal, override)
		if not ok then
			state.lastError = tostring(result)
			return false
		end
		if result ~= true then
			state.lastError = message
		end
		return result == true
	end

	------------------------------------------------------------------
	-- Main update
	------------------------------------------------------------------

	-- AutoStartFailLimit: consecutive failed start attempts before Auto Start
	-- stops trying. 0 turns the limit off.
	local function failLimitOf(settings)
		local value = tonumber(settings and settings.AutoStartFailLimit)
		if value == nil or value ~= value then
			value = 0
		end
		value = math.floor(value)
		if value < 0 then
			value = 0
		elseif value > 20 then
			value = 20
		end
		return value
	end

	-- One failed start attempt: counts toward AutoStartFailLimit and stops
	-- the retries when the limit is reached.
	local function noteFailure(failLimit)
		state.failStreak = state.failStreak + 1
		if failLimit > 0 and state.failStreak >= failLimit then
			state.failLimitHit = true
			state.lastError = string.format("auto start stopped after %d failed attempts", state.failStreak)
		end
	end

	AutoStart.update = function()
		local base = config()
		-- Kaitun Loop starts the next session even when Auto Start is off.
		if base.AutoStart ~= true and base.Kaitun ~= true then
			state.running = false
			state.lastRun = 0
			state.failStreak = 0
			state.failLimitHit = false
			return
		end
		-- The fail limit stops the retries until Auto Start and Kaitun are
		-- both switched off; the counter is cleared below in that case.
		local failLimit = failLimitOf(base)
		if failLimit > 0 and state.failStreak >= failLimit then
			state.running = false
			state.failLimitHit = true
			if state.lastError == nil then
				state.lastError = string.format("auto start stopped after %d failed attempts", state.failStreak)
			end
			return
		end

		-- Never start a new mission while one is running.
		local inMission = false
		local okMission, missionResult = pcall(function()
			return Ctx.Safety.inMission()
		end)
		if okMission then
			inMission = missionResult == true
		end
		if inMission then
			state.running = true
			return
		end

		local now = Util.now()
		if now - state.lastRun < RUN_INTERVAL then
			return
		end
		state.lastRun = now

		local settings = AutoStart.effectiveSettings(base)

		-- The title screen: pick an unlocked save slot when the slot list is
		-- shown (the game moves on to the main menu), then press PLAY to
		-- enter the Gear Up lobby. Some builds keep the slot row and the
		-- menu buttons on screen together, so PLAY is also tried when the
		-- slot row is still there after the pick.
		local titleScreen = guiFind("Title_Screen")
		if titleScreen and isVisible(titleScreen) then
			local slots = titleScreen:FindFirstChild("Slots")
			local play = guiFind("Title_Screen.Buttons.Play.Interact")
			local picked = false
			if slots and isVisible(slots) and settings.AutoSelectSlot ~= false then
				pcall(function()
					Ctx.GameUI.selectSlot(settings.Slot or "A")
				end)
				pause(0.4)
				picked = true
			end
			if isVisible(play) and (not picked or isVisible(slots)) then
				pcall(Util.click, play)
				pause(0.3)
			end
			if slots and isVisible(slots) then
				-- The slot pick did not advance the screen: count it as a
				-- failed start attempt like a failed mission start.
				state.lastError = "title screen did not advance"
				noteFailure(failLimit)
			elseif isVisible(play) then
				state.lastError = nil
			end
			return
		end

		local ok
		if settings.AutoStartType == "Raids" then
			ok = AutoStart.startRaid(settings)
		else
			ok = AutoStart.startMission(settings)
		end

		if ok then
			state.running = true
			state.failStreak = 0
			state.failLimitHit = false
			state.lastError = nil
			pcall(function()
				if Ctx.Stats and type(Ctx.Stats.session) == "table" then
					Ctx.Stats.session.missions = (tonumber(Ctx.Stats.session.missions) or 0) + 1
				end
			end)
			Util.log("auto started a", settings.AutoStartType or "Missions", "session")
		else
			state.running = false
			noteFailure(failLimit)
		end
	end

	AutoStart.state = state

	return AutoStart
end
