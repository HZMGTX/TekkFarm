--[[
	AOTR Suite :: Visuals
	ESP for titans, napes, bosses, refill stations, drops, players and	danger zones, plus optional 2D tracers.

	Extra tactical tools (all off by default):
		EspMaxDistance       hide every ESP item beyond this many studs (0 = off)
		EspDistanceLabels    append "[Nm]" to nape, station, drop and marker labels
		EspCurrentTarget     mark the current Ctx.state.target nape
		WaypointBeacon       mark the active macro or sequencer waypoint

	Cycle 3 additions (all off or neutral by default):
		EspChams / EspChamsMode / EspChamFill    highlight chams for titans, napes, drops and stations
		EspHealthBars                            health bars above titans and bosses
		EspThreatArrows / EspArrowRange          edge arrows toward off-screen titans
		EspTracerOrigin / EspTracerColor         tracer origin point and colour
		EspColorTitans / EspColorBosses / EspColorNapes / EspColorDrops   hex colour overrides
		WaypointPath                             world line from the player to the waypoint beacon
		CameraFov / CameraMaxZoom                camera field of view and zoom limit overrides
		CameraOrbit / CameraOrbitRadius / CameraOrbitSpeed / CameraOrbitHeight   cinematic orbit camera

	Everything is drawn with pooled Highlight and BillboardGui instances.
	Objects are reused between frames and removed as soon as the entity	disappears or its toggle is switched off, so long sessions do not
	leak instances. Every risky call is guarded, the module is a quiet
	no-op when there is nothing to draw.
]]

return function(Ctx)
	local Util = Ctx.Util
	local M = {}

	M.state = {
		active = false,
		titans = 0,
		napes = 0,
		stations = 0,
		drops = 0,
		players = 0,
		dangers = 0,
		tracers = 0,
		targetMarker = 0,
		beacon = 0,
		arrows = 0,
		healthBars = 0,
		path = 0,
		camera = 0,
		objects = 0,
	}

	------------------------------------------------------------------
	-- Colours (built lazily so the module loads outside Roblox too)
	------------------------------------------------------------------

	local COLOR_DEFS = {
		normal = { 90, 200, 255 },
		boss = { 255, 80, 80 },
		abnormal = { 255, 160, 60 },
		crawler = { 255, 230, 90 },
		armored = { 180, 110, 255 },
		nape = { 255, 215, 80 },
		station = { 100, 230, 140 },
		drop = { 235, 140, 255 },
		player = { 90, 160, 255 },
		danger = { 255, 60, 60 },
		tracer = { 120, 170, 255 },
		target = { 80, 255, 190 },
		beacon = { 255, 120, 220 },
		hpGood = { 90, 220, 120 },
		hpWarn = { 255, 200, 80 },
		hpLow = { 255, 80, 80 },
	}

	local COLOR_OVERRIDE_KEYS = {
		normal = "EspColorTitans",
		abnormal = "EspColorTitans",
		crawler = "EspColorTitans",
		armored = "EspColorTitans",
		boss = "EspColorBosses",
		nape = "EspColorNapes",
		drop = "EspColorDrops",
		tracer = "EspTracerColor",
	}

	local function rgbColor(red, green, blue)
		if Color3 and Color3.fromRGB then
			return Color3.fromRGB(red, green, blue)
		end
		return { R = red / 255, G = green / 255, B = blue / 255 }
	end

	-- Parses "#RRGGBB" or "RRGGBB" into a Color3. Returns nil for anything
	-- else, so an empty or malformed setting keeps the built in colour.
	local function parseHexColor(text)
		if type(text) ~= "string" then
			return nil
		end
		local trimmed = string.match(text, "^%s*(.-)%s*$")
		local hex = string.match(trimmed or "", "^#?(%x%x%x%x%x%x)$")
		if not hex then
			return nil
		end
		local value = tonumber(hex, 16)
		if value == nil then
			return nil
		end
		local red = math.floor(value / 65536) % 256
		local green = math.floor(value / 256) % 256
		local blue = value % 256
		return rgbColor(red, green, blue)
	end

	local function getColor(name, settings)
		if settings and type(settings) == "table" then
			local key = COLOR_OVERRIDE_KEYS[name]
			if key then
				local override = parseHexColor(settings[key])
				if override ~= nil then
					return override
				end
			end
		end
		local def = COLOR_DEFS[name] or COLOR_DEFS.normal
		return rgbColor(def[1], def[2], def[3])
	end

	------------------------------------------------------------------
	-- Pools
	------------------------------------------------------------------

	local pools = {
		titan = {},
		nape = {},
		station = {},
		drop = {},
		player = {},
		danger = {},
		tracer = {},
		target = {},
		beacon = {},
		arrow = {},
		path = {},
	}

	local tracerGui = nil
	local arrowGui = nil
	local beaconAnchor = nil
	local beaconPosition = nil

	local function safeDestroy(instance)
		if instance then
			pcall(function()
				instance:Destroy()
			end)
		end
	end

	local function destroyRecord(record)
		if type(record) ~= "table" then
			return
		end
		safeDestroy(record.highlight)
		safeDestroy(record.label)
		safeDestroy(record.frame)
		safeDestroy(record.healthBar)
		safeDestroy(record.arrowLabel)
		safeDestroy(record.pathPart)
		record.highlight = nil
		record.highlightAdornee = nil
		record.label = nil
		record.labelText = nil
		record.labelAdornee = nil
		record.frame = nil
		record.text = nil
		record.healthBar = nil
		record.healthBarFill = nil
		record.healthBarText = nil
		record.healthBarAdornee = nil
		record.healthBarKey = nil
		record.arrowLabel = nil
		record.pathPart = nil
	end

	local function cleanupPool(name)
		local pool = pools[name]
		if not pool then
			return
		end
		for key, record in pairs(pool) do
			destroyRecord(record)
			pool[key] = nil
		end
	end

	local function cleanupStale(name, seen)
		local pool = pools[name]
		if not pool then
			return
		end
		for key, record in pairs(pool) do
			if not seen[key] then
				destroyRecord(record)
				pool[key] = nil
			end
		end
	end

	local function destroyTracerGui()
		if tracerGui then
			safeDestroy(tracerGui)
			tracerGui = nil
		end
	end

	local function destroyArrowGui()
		if arrowGui then
			safeDestroy(arrowGui)
			arrowGui = nil
		end
	end

	local function destroyBeaconAnchor()
		if beaconAnchor then
			safeDestroy(beaconAnchor)
			beaconAnchor = nil
		end
	end

	------------------------------------------------------------------
	-- Settings and distance helpers
	------------------------------------------------------------------

	local function settingsTable()
		local ok, value = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(value) == "table" then
			return value
		end
		return {}
	end

	local function numberSetting(value, fallback, minimum, maximum)
		local number = tonumber(value)
		if number == nil or number ~= number then
			number = fallback
		end
		if number < minimum then
			number = minimum
		elseif number > maximum then
			number = maximum
		end
		return number
	end

	-- 0 means unlimited.
	local function maxDistance(settings)
		return numberSetting(settings.EspMaxDistance, 0, 0, 100000)
	end

	local function distanceSuffix(settings, distance)
		if settings.EspDistanceLabels ~= true then
			return ""
		end
		local value = tonumber(distance)
		if value == nil or value ~= value or value < 0 then
			return ""
		end
		return string.format(" [%dm]", math.floor(value))
	end

	local function positionOf(part)
		if not part then
			return nil
		end
		local ok, x, y, z = pcall(function()
			local position = part.Position
			if position == nil then
				local cframe = part.CFrame
				position = cframe and cframe.Position or nil
			end
			if position == nil then
				return nil, nil, nil
			end
			return tonumber(position.X), tonumber(position.Y), tonumber(position.Z)
		end)
		if not ok or x == nil or y == nil or z == nil then
			return nil
		end
		return x, y, z
	end

	local function distanceBetween(root, part)
		if not root or not part then
			return nil
		end
		local rx, ry, rz = positionOf(root)
		local px, py, pz = positionOf(part)
		if rx == nil or px == nil then
			return nil
		end
		local dx, dy, dz = px - rx, py - ry, pz - rz
		return math.sqrt(dx * dx + dy * dy + dz * dz)
	end

	-- Returns whether the item is inside the limit (0 = unlimited) and the
	-- measured distance when it is known, so labels can show the distance
	-- even while the max distance limit is off.
	local function withinRange(root, part, limit)
		local distance = distanceBetween(root, part)
		if limit == nil or limit <= 0 then
			return true, distance
		end
		if distance == nil then
			return true, nil
		end
		return distance <= limit, distance
	end

	-- Accepts a Vector3 (Roblox returns "vector" for it, the mock a table) or
	-- a { x, y, z } table. The kind check is owned by Core.vec.isVector when
	-- Core is loaded; the pcall body rejects other values either way.
	local function toPosition(value)
		if value == nil then
			return nil
		end
		local core = Ctx.Core
		if type(core) == "table" and type(core.vec) == "table" and type(core.vec.isVector) == "function" then
			if not core.vec.isVector(value) then
				return nil
			end
		end
		local ok, x, y, z = pcall(function()
			local vx = value.X
			if vx == nil then
				vx = value.x
			end
			local vy = value.Y
			if vy == nil then
				vy = value.y
			end
			local vz = value.Z
			if vz == nil then
				vz = value.z
			end
			return tonumber(vx), tonumber(vy), tonumber(vz)
		end)
		if not ok then
			return nil
		end
		x, y, z = tonumber(x), tonumber(y), tonumber(z)
		if x == nil or y == nil or z == nil then
			return nil
		end
		if x ~= x or y ~= y or z ~= z then
			return nil
		end
		if math.abs(x) == math.huge or math.abs(y) == math.huge or math.abs(z) == math.huge then
			return nil
		end
		return { x = x, y = y, z = z }
	end

	------------------------------------------------------------------
	-- Pooled object creation
	------------------------------------------------------------------

	local function applyHighlightStyle(highlight, style)
		local fillTransparency = style and style.fillTransparency or 0.7
		local outlineTransparency = style and style.outlineTransparency or 0
		local mode = style and style.depthMode or "AlwaysOnTop"
		pcall(function()
			highlight.FillTransparency = fillTransparency
			highlight.OutlineTransparency = outlineTransparency
			if Enum and Enum.HighlightDepthMode and Enum.HighlightDepthMode[mode] ~= nil then
				highlight.DepthMode = Enum.HighlightDepthMode[mode]
			end
		end)
	end

	local function chamStyle(settings)
		if not settings or settings.EspChams ~= true then
			return nil
		end
		local fillPercent = numberSetting(settings.EspChamFill, 30, 0, 100)
		local mode = tostring(settings.EspChamsMode or "AlwaysOnTop")
		if mode ~= "AlwaysOnTop" and mode ~= "Occluded" then
			mode = "AlwaysOnTop"
		end
		return {
			fillTransparency = 1 - fillPercent / 100,
			outlineTransparency = 0,
			depthMode = mode,
		}
	end

	local function ensureHighlight(record, adornee, fill, outline, style)
		if record.highlight and record.highlightAdornee == adornee and record.highlight.Parent ~= nil then
			pcall(function()
				record.highlight.FillColor = fill
				record.highlight.OutlineColor = outline
			end)
			applyHighlightStyle(record.highlight, style)
			return
		end
		if record.highlight then
			safeDestroy(record.highlight)
			record.highlight = nil
			record.highlightAdornee = nil
		end
		local ok, created = pcall(function()
			local highlight = Instance.new("Highlight")
			highlight.Name = "AOTREsp"
			highlight.Adornee = adornee
			highlight.FillColor = fill
			highlight.OutlineColor = outline
			highlight.Parent = adornee
			return highlight
		end)
		if ok and created then
			record.highlight = created
			record.highlightAdornee = adornee
			applyHighlightStyle(created, style)
		end
	end

	local function removeHighlight(record)
		if type(record) ~= "table" then
			return
		end
		if record.highlight then
			safeDestroy(record.highlight)
		end
		record.highlight = nil
		record.highlightAdornee = nil
	end

	local function removeHealthBar(record)
		if type(record) ~= "table" then
			return
		end
		if record.healthBar then
			safeDestroy(record.healthBar)
		end
		record.healthBar = nil
		record.healthBarFill = nil
		record.healthBarText = nil
		record.healthBarAdornee = nil
		record.healthBarKey = nil
	end

	local HEALTH_BAR_WIDTH = 56
	local HEALTH_BAR_HEIGHT = 6

	local function ensureHealthBar(record, adornee, percent, offsetY)
		if not adornee then
			removeHealthBar(record)
			return false
		end
		if record.healthBar and (record.healthBarAdornee ~= adornee or record.healthBar.Parent == nil) then
			removeHealthBar(record)
		end
		if not record.healthBar then
			local ok, gui, fill, label = pcall(function()
				local billboard = Instance.new("BillboardGui")
				billboard.Name = "AOTREspHealth"
				billboard.Adornee = adornee
				billboard.AlwaysOnTop = true
				billboard.Size = UDim2.fromOffset(HEALTH_BAR_WIDTH + 8, HEALTH_BAR_HEIGHT + 16)
				billboard.StudsOffset = Vector3.new(0, offsetY or 5.5, 0)
				local back = Instance.new("Frame")
				back.Name = "Back"
				back.BorderSizePixel = 0
				back.BackgroundColor3 = rgbColor(20, 20, 24)
				back.BackgroundTransparency = 0.25
				back.Size = UDim2.fromOffset(HEALTH_BAR_WIDTH, HEALTH_BAR_HEIGHT)
				back.Position = UDim2.fromOffset(4, 12)
				back.Parent = billboard
				local bar = Instance.new("Frame")
				bar.Name = "Fill"
				bar.BorderSizePixel = 0
				bar.BackgroundColor3 = rgbColor(90, 220, 120)
				bar.Size = UDim2.fromScale(1, 1)
				bar.Parent = back
				local text = Instance.new("TextLabel")
				text.Name = "Percent"
				text.BackgroundTransparency = 1
				text.Size = UDim2.fromScale(1, 1)
				text.Position = UDim2.fromOffset(0, -12)
				text.TextSize = 11
				text.Text = "100%"
				text.TextColor3 = rgbColor(255, 255, 255)
				text.TextStrokeTransparency = 0.3
				text.Parent = billboard
				billboard.Parent = adornee
				return billboard, bar, text
			end)
			if ok and gui then
				record.healthBar = gui
				record.healthBarFill = fill
				record.healthBarText = label
				record.healthBarAdornee = adornee
			end
		end
		if not record.healthBar then
			return false
		end
		local clamped = numberSetting(percent, 100, 0, 100)
		local hpColour = getColor("hpGood")
		if clamped <= 30 then
			hpColour = getColor("hpLow")
		elseif clamped <= 60 then
			hpColour = getColor("hpWarn")
		end
		local text = string.format("%d%%", math.floor(clamped))
		pcall(function()
			record.healthBar.StudsOffset = Vector3.new(0, offsetY or 5.5, 0)
			if record.healthBarFill then
				record.healthBarFill.Size = UDim2.fromScale(math.clamp(clamped / 100, 0, 1), 1)
				record.healthBarFill.BackgroundColor3 = hpColour
			end
			if record.healthBarText then
				record.healthBarText.Text = text
			end
		end)
		record.healthBarKey = text
		return true
	end

	local function createLabel(record, adornee, text, colour, offsetY)
		local ok, billboard, label = pcall(function()
			local gui = Instance.new("BillboardGui")
			gui.Name = "AOTREspLabel"
			gui.Adornee = adornee
			gui.AlwaysOnTop = true
			gui.Size = UDim2.fromOffset(150, 26)
			gui.StudsOffset = Vector3.new(0, offsetY or 3, 0)
			local textLabel = Instance.new("TextLabel")
			textLabel.Name = "Text"
			textLabel.BackgroundTransparency = 1
			textLabel.Size = UDim2.fromScale(1, 1)
			textLabel.TextSize = 12
			textLabel.Text = text
			textLabel.TextColor3 = colour
			textLabel.TextStrokeTransparency = 0.2
			textLabel.Parent = gui
			gui.Parent = adornee
			return gui, textLabel
		end)
		if ok and billboard then
			record.label = billboard
			record.labelText = label
			record.labelAdornee = adornee
			record.text = text
			return true
		end
		return false
	end

	local function ensureLabel(record, adornee, text, colour, offsetY)
		if record.label and (record.labelAdornee ~= adornee or record.label.Parent == nil) then
			safeDestroy(record.label)
			record.label = nil
			record.labelText = nil
			record.labelAdornee = nil
		end
		if not record.label then
			createLabel(record, adornee, text, colour, offsetY)
			return
		end
		if record.text ~= text and record.labelText then
			record.text = text
			pcall(function()
				record.labelText.Text = text
			end)
		end
		if record.labelText then
			pcall(function()
				record.labelText.TextColor3 = colour
			end)
		end
	end

	------------------------------------------------------------------
	-- Bounded workspace scan
	------------------------------------------------------------------

	local DROP_KEYWORDS = { "drop", "loot", "orb", "reward", "pickup", "chest", "crate", "coin", "gem" }
	local DANGER_KEYWORDS = { "danger", "aoe", "telegraph", "redzone", "warning", "explosion", "boulder", "meteor", "projectile", "rock" }
	local DANGER_ATTRIBUTES = { "Danger", "AoE", "IsDanger", "Hazard", "DangerZone" }

	local function scanWorkspace(keywords, maxDepth, maxNodes, maxMatches, attributeNames)
		local matches = {}
		local ok, space = pcall(function()
			return game:GetService("Workspace")
		end)
		if not ok or not space then
			return matches
		end
		local queue = { { space, 0 } }
		local head = 1
		local visited = 0
		while head <= #queue and visited < maxNodes and #matches < maxMatches do
			local entry = queue[head]
			head = head + 1
			visited = visited + 1
			local node = entry[1]
			local depth = entry[2]
			if node and depth <= maxDepth then
				local matched = false
				local okName, nodeName = pcall(function()
					return string.lower(tostring(node.Name or ""))
				end)
				if okName and type(nodeName) == "string" then
					for _, keyword in ipairs(keywords) do
						if string.find(nodeName, keyword, 1, true) then
							matched = true
							break
						end
					end
				end
				if not matched and attributeNames then
					for _, attribute in ipairs(attributeNames) do
						local okAttr, value = pcall(function()
							return node:GetAttribute(attribute)
						end)
						if okAttr and value == true then
							matched = true
							break
						end
					end
				end
				if matched then
					table.insert(matches, node)
				end
				if depth < maxDepth and #queue < maxNodes * 4 then
					local okChildren, children = pcall(function()
						return node:GetChildren()
					end)
					if okChildren and type(children) == "table" then
						for _, child in ipairs(children) do
							table.insert(queue, { child, depth + 1 })
						end
					end
				end
			end
		end
		return matches
	end

	local function partOf(node)
		if not node then
			return nil
		end
		local okPart, isPart = pcall(function()
			return node:IsA("BasePart")
		end)
		if okPart and isPart then
			return node
		end
		local okModel, isModel = pcall(function()
			return node:IsA("Model")
		end)
		if okModel and isModel then
			local okPrimary, primary = pcall(function()
				return node.PrimaryPart
			end)
			if okPrimary and primary then
				return primary
			end
			local okFind, found = pcall(function()
				return node:FindFirstChildWhichIsA("BasePart", true)
			end)
			if okFind and found then
				return found
			end
		end
		return nil
	end

	------------------------------------------------------------------
	-- Updaters
	------------------------------------------------------------------

	local counted = {}

	local function updateTitans(list, settings, seen, limit)
		local showBoss = settings.EspBosses ~= false
		for index = 1, math.min(#list, 50) do
			local entry = list[index]
			local model = entry and entry.model
			if model and model.Parent then
				local entryDistance = tonumber(entry.dist) or 0
				if limit <= 0 or entryDistance <= limit then
					seen[model] = true
					local record = pools.titan[model]
					if not record then
						record = {}
						pools.titan[model] = record
					end
					local isBoss = entry.isBoss == true and showBoss
					local colourName = "normal"
					if isBoss then
						colourName = "boss"
					elseif entry.isAbnormal == true then
						colourName = "abnormal"
					elseif entry.isCrawler == true then
						colourName = "crawler"
					elseif entry.isArmored == true then
						colourName = "armored"
					end
					local colour = getColor(colourName, settings)
					local style = chamStyle(settings)
					ensureHighlight(record, model, colour, colour, style)

					local hpPercent = 100
					local humanoid = entry.humanoid
					if humanoid then
						local okHealth, health, maxHealth = pcall(function()
							return humanoid.Health, humanoid.MaxHealth
						end)
						if okHealth and type(health) == "number" and type(maxHealth) == "number" and maxHealth > 0 then
							hpPercent = math.floor(math.clamp(health / maxHealth * 100, 0, 100))
						end
					end
					local name = tostring(entry.name or "Titan")
					if #name > 18 then
						name = name:sub(1, 18)
					end
					local text = string.format("%s%s %d%% %dm", isBoss and "BOSS " or "", name, hpPercent, math.floor(entryDistance))
					local adornee = entry.nape
					if not (adornee and adornee.Parent) then
						adornee = model
					end
					ensureLabel(record, adornee, text, colour, 3)
					if settings.EspHealthBars == true then
						if ensureHealthBar(record, adornee, hpPercent, 5.5) then
							counted.healthBars = counted.healthBars + 1
						end
					else
						removeHealthBar(record)
					end
					counted.titans = counted.titans + 1
				end
			end
		end
	end

	local function updateNapes(list, seen, settings, limit)
		for index = 1, math.min(#list, 50) do
			local entry = list[index]
			local nape = entry and entry.nape
			local entryDistance = entry and tonumber(entry.dist) or 0
			if nape and nape.Parent and (limit <= 0 or entryDistance <= limit) then
				seen[nape] = true
				local record = pools.nape[nape]
				if not record then
					record = {}
					pools.nape[nape] = record
				end
				local colour = getColor("nape", settings)
				ensureLabel(record, nape, "NAPE" .. distanceSuffix(settings, entryDistance), colour, 1.5)
				local style = chamStyle(settings)
				if style then
					ensureHighlight(record, nape, colour, colour, style)
				else
					removeHighlight(record)
				end
				counted.napes = counted.napes + 1
			end
		end
	end

	-- Fresh player handles are used on every tick, so a respawn or a
	-- teleport never leaves a stale character in the ESP.
	local function updatePlayers(root, seen, limit)
		local okService, players = pcall(function()
			return Util.Players or game:GetService("Players")
		end)
		if not okService or not players then
			return
		end
		local ok, list = pcall(function()
			return players:GetPlayers()
		end)
		if not ok or type(list) ~= "table" then
			return
		end
		local localPlayer = nil
		if type(Util.refreshLocalPlayer) == "function" then
			local okPlayer, player = pcall(Util.refreshLocalPlayer)
			if okPlayer then
				localPlayer = player
			end
		end
		if localPlayer == nil then
			localPlayer = Util.LocalPlayer
		end
		local shown = 0
		for _, player in ipairs(list) do
			if shown >= 20 then
				break
			end
			if player ~= localPlayer then
				local okChar, character = pcall(function()
					return player.Character
				end)
				local hrp = nil
				if okChar and character then
					local okFind, found = pcall(function()
						return character:FindFirstChild("HumanoidRootPart")
					end)
					if okFind then
						hrp = found
					end
				end
				if hrp and hrp.Parent then
					local inRange, measured = withinRange(root, hrp, limit)
					if inRange then
						seen[player] = true
						local record = pools.player[player]
						if not record then
							record = {}
							pools.player[player] = record
						end
						local colour = getColor("player", settings)
						ensureHighlight(record, character, colour, colour, chamStyle(settings))
						local distance = measured
						if distance == nil then
							distance = distanceBetween(root, hrp) or 0
						end
						ensureLabel(record, hrp, string.format("%s %dm", tostring(player.DisplayName or player.Name or "Player"), math.floor(distance)), colour, 3)
						counted.players = counted.players + 1
						shown = shown + 1
					end
				end
			end
		end
	end

	local lastStationScan = 0
	local stationOrder = {}

	local function updateStations(seen, root, settings, limit)
		local now = os.clock()
		if now - lastStationScan >= 3 then
			lastStationScan = now
			local reload = Ctx.Reload
			if reload and type(reload.stations) == "function" then
				local ok, stations = pcall(reload.stations)
				if ok and type(stations) == "table" then
					stationOrder = stations
				else
					stationOrder = {}
				end
			else
				stationOrder = {}
			end
		end
		for index = 1, math.min(#stationOrder, 10) do
			local station = stationOrder[index]
			local prompt = station and station.prompt
			local parent = prompt and prompt.Parent
			if prompt and parent then
				local okPart, isPart = pcall(function()
					return parent:IsA("BasePart")
				end)
				local inRange, measured = withinRange(root, parent, limit)
				if okPart and isPart and inRange then
					seen[prompt] = true
					local record = pools.station[prompt]
					if not record then
						record = {}
						pools.station[prompt] = record
					end
					ensureLabel(record, parent, "STATION" .. distanceSuffix(settings, measured), getColor("station", settings), 4)
					local style = chamStyle(settings)
					if style then
						ensureHighlight(record, parent, getColor("station", settings), getColor("station", settings), style)
					else
						removeHighlight(record)
					end
					counted.stations = counted.stations + 1
				end
			end
		end
	end

	local lastDropScan = 0
	local dropOrder = {}

	local function updateDrops(root, seen, settings, limit)
		local now = os.clock()
		if now - lastDropScan >= 1 then
			lastDropScan = now
			local found = scanWorkspace(DROP_KEYWORDS, 3, 350, 30, nil)
			local list = {}
			for _, node in ipairs(found) do
				local part = partOf(node)
				if part then
					local keep = true
					local distance = distanceBetween(root, part)
					if distance ~= nil then
						keep = distance <= 300 and (limit <= 0 or distance <= limit)
					end
					if keep then
						table.insert(list, { node = node, part = part })
					end
				end
			end
			dropOrder = list
		end
		for index = 1, math.min(#dropOrder, 30) do
			local item = dropOrder[index]
			local part = item.part
			if part and part.Parent then
				local inRange, measured = withinRange(root, part, limit)
				if inRange then
					seen[part] = true
					local record = pools.drop[part]
					if not record then
						record = {}
						pools.drop[part] = record
					end
					if measured == nil then
						measured = distanceBetween(root, part)
					end
					ensureLabel(record, part, "DROP" .. distanceSuffix(settings, measured), getColor("drop", settings), 2)
					local style = chamStyle(settings)
					if style then
						ensureHighlight(record, part, getColor("drop", settings), getColor("drop", settings), style)
					else
						removeHighlight(record)
					end
					counted.drops = counted.drops + 1
				end
			end
		end
	end

	local lastDangerScan = 0
	local dangerOrder = {}

	local function updateDangers(seen, root, settings, limit)
		local now = os.clock()
		if now - lastDangerScan >= 0.75 then
			lastDangerScan = now
			local found = scanWorkspace(DANGER_KEYWORDS, 3, 350, 30, DANGER_ATTRIBUTES)
			local list = {}
			for _, node in ipairs(found) do
				local part = partOf(node)
				if part then
					table.insert(list, part)
				end
			end
			dangerOrder = list
		end
		local colour = getColor("danger", settings)
		local style = chamStyle(settings)
		for index = 1, math.min(#dangerOrder, 30) do
			local part = dangerOrder[index]
			if part and part.Parent then
				local inRange = withinRange(root, part, limit)
				if inRange then
					seen[part] = true
					local record = pools.danger[part]
					if not record then
						record = {}
						pools.danger[part] = record
					end
					ensureHighlight(record, part, colour, colour, style)
					counted.dangers = counted.dangers + 1
				end
			end
		end
	end

	local function ensureTracerGui()
		if tracerGui then
			return tracerGui
		end
		local ok, screen = pcall(function()
			local host = Util.getGuiHost()
			local gui = Instance.new("ScreenGui")
			gui.Name = "AOTREspTracers"
			gui.ResetOnSpawn = false
			gui.DisplayOrder = 5
			gui.IgnoreGuiInset = true
			gui.Parent = host
			return gui
		end)
		if ok and screen then
			tracerGui = screen
		end
		return tracerGui
	end

	local function updateTracers(list, seen, settings, limit)
		local okCam, camera = pcall(function()
			return game:GetService("Workspace").CurrentCamera
		end)
		if not okCam or not camera or type(camera.WorldToViewportPoint) ~= "function" then
			cleanupPool("tracer")
			destroyTracerGui()
			return
		end
		local gui = ensureTracerGui()
		if not gui then
			return
		end
		local screenW, screenH = 1920, 1080
		local okViewport, viewport = pcall(function()
			return camera.ViewportSize
		end)
		if okViewport and viewport and tonumber(viewport.X) and tonumber(viewport.Y) then
			screenW, screenH = viewport.X, viewport.Y
		end
		local originX, originY = screenW / 2, screenH
		local originName = tostring(settings.EspTracerOrigin or "Bottom")
		if originName == "Center" then
			originY = screenH / 2
		elseif originName == "Top" then
			originY = 0
		elseif originName == "Left" then
			originX, originY = 0, screenH / 2
		elseif originName == "Right" then
			originX, originY = screenW, screenH / 2
		end
		local tracerColor = getColor("tracer", settings)
		local bossColor = getColor("boss", settings)
		local bossesOnly = settings.EspTracerBossesOnly == true
		for index = 1, math.min(#list, 30) do
			local entry = list[index]
			local nape = entry and entry.nape
			local entryModel = entry and entry.model
			local entryDistance = entry and tonumber(entry.dist) or 0
			local napePos = nil
			if nape and nape.Parent then
				local nx, ny, nz = positionOf(nape)
				if nx ~= nil then
					napePos = Vector3.new(nx, ny, nz)
				end
			end
			if napePos ~= nil and entryModel and entryModel.Parent and (limit <= 0 or entryDistance <= limit) and (not bossesOnly or entry.isBoss == true) then
				local okPos, pos = pcall(function()
					return camera:WorldToViewportPoint(napePos)
				end)
				if okPos and pos and tonumber(pos.X) and tonumber(pos.Y) then
					local key = entry.model
					seen[key] = true
					local record = pools.tracer[key]
					if not record then
						record = {}
						pools.tracer[key] = record
					end
					if not record.frame then
						local okFrame, frame = pcall(function()
							local created = Instance.new("Frame")
							created.Name = "AOTRTracer"
							created.AnchorPoint = Vector2.new(0, 0.5)
							created.BorderSizePixel = 0
							created.BackgroundColor3 = tracerColor
							created.BackgroundTransparency = 0.35
							created.ZIndex = 2
							created.Parent = gui
							return created
						end)
						if okFrame then
							record.frame = frame
						end
					end
					if record.frame then
						local dx, dy = pos.X - originX, pos.Y - originY
						local length = math.sqrt(dx * dx + dy * dy)
						local angle = 0
						if math.atan2 then
							angle = math.deg(math.atan2(dy, dx))
						end
						pcall(function()
							record.frame.Position = UDim2.fromOffset(originX, originY)
							record.frame.Size = UDim2.fromOffset(length, 1)
							record.frame.Rotation = angle
							record.frame.BackgroundColor3 = entry.isBoss and bossColor or tracerColor
						end)
					end
					counted.tracers = counted.tracers + 1
				end
			end
		end
	end

	------------------------------------------------------------------
	-- Off-screen threat arrows
	------------------------------------------------------------------

	local function ensureArrowGui()
		if arrowGui then
			return arrowGui
		end
		local ok, screen = pcall(function()
			local host = Util.getGuiHost()
			local gui = Instance.new("ScreenGui")
			gui.Name = "AOTREspArrows"
			gui.ResetOnSpawn = false
			gui.DisplayOrder = 6
			gui.IgnoreGuiInset = true
			gui.Parent = host
			return gui
		end)
		if ok and screen then
			arrowGui = screen
		end
		return arrowGui
	end

	local ARROW_LIMIT = 20

	-- Points an edge arrow at every titan or boss that is outside the
	-- viewport or behind the camera, clamped to the screen edge.
	local function updateThreatArrows(list, settings, seen, limit)
		local okCam, camera = pcall(function()
			return game:GetService("Workspace").CurrentCamera
		end)
		if not okCam or not camera or type(camera.WorldToViewportPoint) ~= "function" then
			cleanupPool("arrow")
			destroyArrowGui()
			return
		end
		local gui = ensureArrowGui()
		if not gui then
			return
		end
		local screenW, screenH = 1920, 1080
		local okViewport, viewport = pcall(function()
			return camera.ViewportSize
		end)
		if okViewport and viewport and tonumber(viewport.X) and tonumber(viewport.Y) then
			screenW, screenH = viewport.X, viewport.Y
		end
		local centreX, centreY = screenW / 2, screenH / 2
		local margin = 28
		local range = numberSetting(settings.EspArrowRange, 400, 0, 100000)
		local bossColor = getColor("boss", settings)
		local normalColor = getColor("tracer", settings)
		for index = 1, math.min(#list, ARROW_LIMIT) do
			local entry = list[index]
			local model = entry and entry.model
			local part = entry and entry.nape
			if not (part and part.Parent) then
				part = nil
				if model and model.Parent then
					part = partOf(model)
				end
			end
			local entryDistance = entry and tonumber(entry.dist) or 0
			if model and model.Parent and part and part.Parent
				and (limit <= 0 or entryDistance <= limit)
				and (range <= 0 or entryDistance <= range) then
				local px, py, pz = positionOf(part)
				if px ~= nil then
					local okView, view, onScreen = pcall(function()
						return camera:WorldToViewportPoint(Vector3.new(px, py, pz))
					end)
					if okView and view and tonumber(view.X) and tonumber(view.Y) then
						local vx, vy = tonumber(view.X), tonumber(view.Y)
						local vz = tonumber(view.Z) or 1
						local inside = onScreen ~= false and vz > 0 and vx >= 0 and vx <= screenW and vy >= 0 and vy <= screenH
						if not inside then
							local dx, dy = vx - centreX, vy - centreY
							if onScreen == false or vz <= 0 then
								dx, dy = -dx, -dy
							end
							local length = math.sqrt(dx * dx + dy * dy)
							if length < 1e-3 then
								dx, dy, length = 0, -1, 1
							end
							dx, dy = dx / length, dy / length
							local halfW, halfH = math.max(1, centreX - margin), math.max(1, centreY - margin)
							local scaleX = math.huge
							local scaleY = math.huge
							if math.abs(dx) > 1e-6 then
								scaleX = halfW / math.abs(dx)
							end
							if math.abs(dy) > 1e-6 then
								scaleY = halfH / math.abs(dy)
							end
							local reach = math.min(scaleX, scaleY)
							if reach == math.huge then
								reach = 0
							end
							local arrowX, arrowY = centreX + dx * reach, centreY + dy * reach
							seen[model] = true
							local record = pools.arrow[model]
							if not record then
								record = {}
								pools.arrow[model] = record
							end
							if not (record.arrowLabel and record.arrowLabel.Parent ~= nil) then
								safeDestroy(record.arrowLabel)
								record.arrowLabel = nil
								local okArrow, label = pcall(function()
									local created = Instance.new("TextLabel")
									created.Name = "AOTRThreatArrow"
									created.BackgroundTransparency = 1
									created.Size = UDim2.fromOffset(26, 26)
									created.AnchorPoint = Vector2.new(0.5, 0.5)
									created.Text = ">"
									created.TextSize = 22
									created.Parent = gui
									return created
								end)
								if okArrow then
									record.arrowLabel = label
								end
							end
							if record.arrowLabel then
								local angle = 0
								if math.atan2 then
									angle = math.deg(math.atan2(dy, dx))
								end
								local colour = entry.isBoss == true and bossColor or normalColor
								pcall(function()
									record.arrowLabel.Position = UDim2.fromOffset(arrowX, arrowY)
									record.arrowLabel.Rotation = angle
									record.arrowLabel.TextColor3 = colour
								end)
							end
							counted.arrows = counted.arrows + 1
						end
					end
				end
			end
		end
	end

	------------------------------------------------------------------
	-- Tactical markers
	------------------------------------------------------------------

	-- Where the waypoint beacon points. A manual position set through
	-- M.setBeacon wins; otherwise the macro recorder, the task sequencer
	-- or Ctx.state can publish one. Every source is optional and guarded.
	local function resolveBeaconPosition()
		if beaconPosition ~= nil then
			return beaconPosition
		end
		local shared = Ctx.state
		if type(shared) == "table" then
			local position = toPosition(shared.waypointBeacon or shared.waypoint or shared.beacon)
			if position then
				return position
			end
		end
		for _, name in ipairs({ "MacroRecorder", "TaskSequencer" }) do
			local module = Ctx[name]
			if type(module) == "table" then
				if type(module.currentWaypoint) == "function" then
					local okCall, value = pcall(module.currentWaypoint)
					if okCall then
						local position = toPosition(value)
						if position then
							return position
						end
					end
				end
				local moduleState = module.state
				if type(moduleState) == "table" then
					local position = toPosition(moduleState.currentWaypoint or moduleState.waypoint or moduleState.beacon)
					if position then
						return position
					end
				end
			end
		end
		return nil
	end

	local function updateTargetMarker(settings, root)
		local shared = Ctx.state
		local target = type(shared) == "table" and shared.target or nil
		local nape = type(target) == "table" and target.nape or nil
		if not (nape and nape.Parent) then
			cleanupPool("target")
			return 0
		end
		local record = pools.target.current
		if not record then
			record = {}
			pools.target.current = record
		end
				local colour = getColor("target", settings)
		ensureHighlight(record, nape, colour, colour, chamStyle(settings))
		local distance = distanceBetween(root, nape)
		if distance == nil then
			distance = tonumber(target.dist)
		end
		ensureLabel(record, nape, "TARGET" .. distanceSuffix(settings, distance), colour, 4.5)
		return 1
	end

	-- The beacon is drawn on a tiny invisible anchored part, because a
	-- Highlight and a BillboardGui need an instance to decorate.
	local function ensureBeaconAnchor(position)
		local okSpace, space = pcall(function()
			return game:GetService("Workspace")
		end)
		if not okSpace or not space then
			return nil
		end
		if Ctx.state and Ctx.state.running == false then
			return nil
		end
		if not (beaconAnchor and beaconAnchor.Parent ~= nil) then
			beaconAnchor = nil
			local okPart, part = pcall(function()
				local created = Instance.new("Part")
				created.Name = "AOTRWaypointBeacon"
				created.Anchored = true
				created.CanCollide = false
				created.CanQuery = false
				created.CanTouch = false
				created.Transparency = 1
				created.Size = Vector3.new(1, 1, 1)
				created.Parent = space
				return created
			end)
			if okPart and part then
				beaconAnchor = part
			end
		end
		if not beaconAnchor then
			return nil
		end
		pcall(function()
			beaconAnchor.Position = Vector3.new(position.x, position.y, position.z)
		end)
		return beaconAnchor
	end

	local function updateBeacon(settings, root)
		local position = resolveBeaconPosition()
		if not position then
			cleanupPool("beacon")
			destroyBeaconAnchor()
			return 0
		end
		local anchor = ensureBeaconAnchor(position)
		if not anchor then
			cleanupPool("beacon")
			return 0
		end
		local record = pools.beacon.anchor
		if not record then
			record = {}
			pools.beacon.anchor = record
		end
		local colour = getColor("beacon", settings)
		ensureHighlight(record, anchor, colour, colour, chamStyle(settings))
		local distance = distanceBetween(root, anchor)
		ensureLabel(record, anchor, "WAYPOINT" .. distanceSuffix(settings, distance), colour, 4)
		return 1
	end

	-- Lets other modules point the visual beacon at a world position.
	-- Accepts a Vector3 or { x, y, z }. Passing nil clears the manual target.
	M.setBeacon = function(position)
		if position == nil then
			beaconPosition = nil
			return true
		end
		local converted = toPosition(position)
		if converted == nil then
			return false
		end
		beaconPosition = converted
		return true
	end

	M.clearBeacon = function()
		beaconPosition = nil
		cleanupPool("beacon")
		destroyBeaconAnchor()
	end

	M.getBeacon = function()
		return resolveBeaconPosition()
	end

	-- Thin world line from the player root to the active waypoint.
	local function updateWaypointPath(settings, root)
		local position = resolveBeaconPosition()
		local rx, ry, rz = positionOf(root)
		if not position or rx == nil then
			cleanupPool("path")
			return 0
		end
		local tx, ty, tz = position.x, position.y, position.z
		local dx, dy, dz = tx - rx, ty - ry, tz - rz
		local length = math.sqrt(dx * dx + dy * dy + dz * dz)
		if length < 0.5 then
			cleanupPool("path")
			return 0
		end
		local record = pools.path.line
		if not record then
			record = {}
			pools.path.line = record
		end
		if not (record.pathPart and record.pathPart.Parent ~= nil) then
			record.pathPart = nil
			local okSpace, space = pcall(function()
				return game:GetService("Workspace")
			end)
			if okSpace and space then
				local okPart, part = pcall(function()
					local created = Instance.new("Part")
					created.Name = "AOTRWaypointPath"
					created.Anchored = true
					created.CanCollide = false
					created.CanQuery = false
					created.CanTouch = false
					created.Transparency = 0.35
					created.Size = Vector3.new(0.18, 0.18, length)
					created.Color = getColor("beacon", settings)
					created.Parent = space
					return created
				end)
				if okPart and part then
					record.pathPart = part
				end
			end
		end
		if not record.pathPart then
			pools.path.line = nil
			return 0
		end
		local mx, my, mz = (rx + tx) / 2, (ry + ty) / 2, (rz + tz) / 2
		pcall(function()
			record.pathPart.Size = Vector3.new(0.18, 0.18, length)
			record.pathPart.CFrame = CFrame.lookAt(Vector3.new(mx, my, mz), Vector3.new(tx, ty, tz))
			record.pathPart.Color = getColor("beacon", settings)
		end)
		return 1
	end

	------------------------------------------------------------------
	-- Camera tools
	------------------------------------------------------------------

	local cameraState = {
		fovCamera = nil,
		fovBase = nil,
		zoomPlayer = nil,
		zoomBase = nil,
		zoomBaseMin = nil,
		orbitCamera = nil,
		orbitBase = nil,
		orbitStartedAt = 0,
		orbitConnection = nil,
		orbitActive = false,
	}

	local function currentCamera()
		local ok, camera = pcall(function()
			return game:GetService("Workspace").CurrentCamera
		end)
		if ok then
			return camera
		end
		return nil
	end

	local function localRoot()
		local core = Ctx.Core
		if core and type(core.player) == "function" then
			local ok, _, root = pcall(core.player)
			if ok then
				return root
			end
		end
		return nil
	end

	local function restoreFov()
		local camera = cameraState.fovCamera
		local base = cameraState.fovBase
		if camera and base ~= nil then
			pcall(function()
				camera.FieldOfView = base
			end)
		end
		cameraState.fovCamera = nil
		cameraState.fovBase = nil
	end

	local function restoreZoom()
		local player = cameraState.zoomPlayer
		local base = cameraState.zoomBase
		if player and base ~= nil then
			pcall(function()
				player.CameraMaxZoomDistance = base
			end)
			if cameraState.zoomBaseMin ~= nil then
				pcall(function()
					player.CameraMinZoomDistance = cameraState.zoomBaseMin
				end)
			end
		end
		cameraState.zoomPlayer = nil
		cameraState.zoomBase = nil
		cameraState.zoomBaseMin = nil
	end

	local function restoreOrbit()
		local camera = cameraState.orbitCamera
		local base = cameraState.orbitBase
		if camera and base ~= nil then
			pcall(function()
				camera.CFrame = base
			end)
		end
		cameraState.orbitActive = false
		cameraState.orbitCamera = nil
		cameraState.orbitBase = nil
		cameraState.orbitStartedAt = 0
		if cameraState.orbitConnection then
			pcall(function()
				cameraState.orbitConnection:Disconnect()
			end)
			cameraState.orbitConnection = nil
		end
	end

	local function restoreCameraTools()
		restoreOrbit()
		restoreFov()
		restoreZoom()
	end

	local function cameraToolsApplied()
		return cameraState.fovBase ~= nil or cameraState.zoomBase ~= nil or cameraState.orbitBase ~= nil
	end

	local function applyOrbit(now)
		local settings = settingsTable()
		if settings.CameraOrbit ~= true then
			return false
		end
		local camera = currentCamera()
		local root = localRoot()
		if not camera or not root then
			return false
		end
		local rx, ry, rz = positionOf(root)
		if rx == nil then
			return false
		end
		if cameraState.orbitCamera ~= camera or cameraState.orbitBase == nil then
			local saved = nil
			pcall(function()
				saved = camera.CFrame
			end)
			cameraState.orbitCamera = camera
			cameraState.orbitBase = saved
			cameraState.orbitStartedAt = now
		end
		local radius = numberSetting(settings.CameraOrbitRadius, 24, 4, 200)
		local height = numberSetting(settings.CameraOrbitHeight, 8, -50, 200)
		local speed = numberSetting(settings.CameraOrbitSpeed, 30, -360, 360)
		local elapsed = math.max(0, now - (cameraState.orbitStartedAt or now))
		local angle = math.rad(speed) * elapsed
		local eyeX = rx + math.cos(angle) * radius
		local eyeZ = rz + math.sin(angle) * radius
		local eye = Vector3.new(eyeX, ry + height, eyeZ)
		local focus = Vector3.new(rx, ry + 1.5, rz)
		local ok = pcall(function()
			camera.CFrame = CFrame.lookAt(eye, focus)
		end)
		return ok
	end

	local function orbitTick()
		if cameraState.orbitActive ~= true then
			return
		end
		if Ctx.state and (Ctx.state.running == false or Ctx.state.panic == true) then
			return
		end
		local settings = settingsTable()
		if settings.CameraOrbit ~= true then
			return
		end
		pcall(applyOrbit, os.clock())
	end

	local function ensureOrbitConnection()
		cameraState.orbitActive = true
		if cameraState.orbitConnection then
			return
		end
		local ok, connection = pcall(function()
			local run = game:GetService("RunService")
			if run and run.RenderStepped then
				return run.RenderStepped:Connect(orbitTick)
			end
			return nil
		end)
		if ok and connection then
			cameraState.orbitConnection = connection
		end
	end

	local function applyCameraTools(settings, now)
		if Ctx.state and (Ctx.state.running == false or Ctx.state.panic == true) then
			restoreCameraTools()
			return 0
		end
		local applied = 0
		local fov = numberSetting(settings.CameraFov, 0, 0, 120)
		local camera = currentCamera()
		if fov > 0 and camera then
			if cameraState.fovCamera ~= camera or cameraState.fovBase == nil then
				local base = tonumber(camera.FieldOfView)
				cameraState.fovCamera = camera
				cameraState.fovBase = base or 70
			end
			pcall(function()
				camera.FieldOfView = fov
			end)
			applied = applied + 1
		elseif cameraState.fovBase ~= nil then
			restoreFov()
		end
		local maxZoom = numberSetting(settings.CameraMaxZoom, 0, 0, 400)
		if maxZoom > 0 then
			local player = nil
			if type(Util.refreshLocalPlayer) == "function" then
				local okPlayer, refreshed = pcall(Util.refreshLocalPlayer)
				if okPlayer then
					player = refreshed
				end
			end
			if player == nil then
				player = Util.LocalPlayer
			end
			if player then
				if cameraState.zoomPlayer ~= player or cameraState.zoomBase == nil then
					restoreZoom()
					cameraState.zoomPlayer = player
					local okRead, base, baseMin = pcall(function()
						return player.CameraMaxZoomDistance, player.CameraMinZoomDistance
					end)
					if okRead then
						cameraState.zoomBase = tonumber(base) or 400
						cameraState.zoomBaseMin = tonumber(baseMin)
					end
				end
				if cameraState.zoomPlayer == player then
					pcall(function()
						player.CameraMaxZoomDistance = maxZoom
					end)
					applied = applied + 1
				end
			end
		elseif cameraState.zoomBase ~= nil then
			restoreZoom()
		end
		if settings.CameraOrbit == true then
			if applyOrbit(now) then
				applied = applied + 1
			end
			ensureOrbitConnection()
		else
			restoreOrbit()
		end
		return applied
	end

	------------------------------------------------------------------
	-- Main update
	------------------------------------------------------------------

	local lastErrorWarn = 0

	local function resetState(active)
		M.state.active = active == true
		M.state.titans = 0
		M.state.napes = 0
		M.state.stations = 0
		M.state.drops = 0
		M.state.players = 0
		M.state.dangers = 0
		M.state.tracers = 0
		M.state.targetMarker = 0
		M.state.beacon = 0
		M.state.arrows = 0
		M.state.healthBars = 0
		M.state.path = 0
		M.state.camera = 0
		M.state.objects = 0
	end

	local function updateInternal()
		local settings = settingsTable()
		if Ctx.state and Ctx.state.running == false then
			M.destroy()
			return
		end

		-- TitanEsp is the master switch for every titan ESP feature. The
		-- target marker and the waypoint beacon have their own toggles so
		-- they also work while the titan ESP is off.
		local master = settings.TitanEsp == true
		local wantNapes = master and settings.EspNapes ~= false
		local wantStations = master and settings.EspStations == true
		local wantDrops = master and settings.EspDrops == true
		local wantPlayers = master and settings.EspPlayers == true
		local wantDangers = master and settings.EspDangerZones ~= false
		local wantTracers = master and settings.EspTracers == true
		local wantArrows = master and settings.EspThreatArrows == true
		local wantTarget = settings.EspCurrentTarget == true
		local wantBeacon = settings.WaypointBeacon == true
		local wantPath = settings.WaypointPath == true
		local wantCamera = numberSetting(settings.CameraFov, 0, 0, 120) > 0
			or numberSetting(settings.CameraMaxZoom, 0, 0, 400) > 0
			or settings.CameraOrbit == true
		local limit = maxDistance(settings)

		if not master and not wantTarget and not wantBeacon and not wantPath and not wantCamera then
			if M.state.active or M.state.objects > 0 or beaconAnchor ~= nil or arrowGui ~= nil or cameraToolsApplied() then
				M.destroy()
			end
			return
		end

		counted = {
			titans = 0,
			napes = 0,
			stations = 0,
			drops = 0,
			players = 0,
			dangers = 0,
			tracers = 0,
			targetMarker = 0,
			beacon = 0,
			arrows = 0,
			healthBars = 0,
			path = 0,
		}

		local root = nil
		local core = Ctx.Core
		if core and type(core.player) == "function" then
			local okPlayer, _, playerRoot = pcall(core.player)
			if okPlayer then
				root = playerRoot
			end
		end

		if master then
			local titanList = {}
			local targets = Ctx.Targets
			if targets and type(targets.getTitans) == "function" then
				local okList, list = pcall(targets.getTitans)
				if okList and type(list) == "table" then
					titanList = list
				end
			end
			local seenTitans = {}
			updateTitans(titanList, settings, seenTitans, limit)
			cleanupStale("titan", seenTitans)

			if wantNapes then
				local seenNapes = {}
				updateNapes(titanList, seenNapes, settings, limit)
				cleanupStale("nape", seenNapes)
			else
				cleanupPool("nape")
			end

			if wantTracers then
				local seenTracers = {}
				updateTracers(titanList, seenTracers, settings, limit)
				cleanupStale("tracer", seenTracers)
			else
				cleanupPool("tracer")
				destroyTracerGui()
			end

			if wantArrows then
				local seenArrows = {}
				updateThreatArrows(titanList, settings, seenArrows, limit)
				cleanupStale("arrow", seenArrows)
			else
				cleanupPool("arrow")
				destroyArrowGui()
			end
		else
			cleanupPool("titan")
			cleanupPool("nape")
			cleanupPool("tracer")
			cleanupPool("arrow")
			destroyTracerGui()
			destroyArrowGui()
		end

		if wantStations then
			local seenStations = {}
			updateStations(seenStations, root, settings, limit)
			cleanupStale("station", seenStations)
		else
			cleanupPool("station")
			stationOrder = {}
		end

		if wantDrops then
			local seenDrops = {}
			updateDrops(root, seenDrops, settings, limit)
			cleanupStale("drop", seenDrops)
		else
			cleanupPool("drop")
			dropOrder = {}
		end

		if wantPlayers then
			local seenPlayers = {}
			updatePlayers(root, seenPlayers, limit)
			cleanupStale("player", seenPlayers)
		else
			cleanupPool("player")
		end

		if wantDangers then
			local seenDangers = {}
			updateDangers(seenDangers, root, settings, limit)
			cleanupStale("danger", seenDangers)
		else
			cleanupPool("danger")
			dangerOrder = {}
		end

		if wantTarget then
			counted.targetMarker = updateTargetMarker(settings, root)
		else
			cleanupPool("target")
		end

		if wantBeacon then
			counted.beacon = updateBeacon(settings, root)
		else
			cleanupPool("beacon")
			destroyBeaconAnchor()
		end

		if wantPath then
			counted.path = updateWaypointPath(settings, root)
		else
			cleanupPool("path")
		end

		local cameraApplied = applyCameraTools(settings, os.clock())

		M.state.active = true
		M.state.titans = counted.titans
		M.state.napes = counted.napes
		M.state.stations = counted.stations
		M.state.drops = counted.drops
		M.state.players = counted.players
		M.state.dangers = counted.dangers
		M.state.tracers = counted.tracers
		M.state.targetMarker = counted.targetMarker
		M.state.beacon = counted.beacon
		M.state.arrows = counted.arrows
		M.state.healthBars = counted.healthBars
		M.state.path = counted.path
		M.state.camera = cameraApplied > 0 and 1 or 0
		M.state.objects = counted.titans + counted.napes + counted.stations + counted.drops + counted.players + counted.dangers + counted.tracers + counted.targetMarker + counted.beacon + counted.arrows + counted.healthBars + counted.path
	end

	M.update = function()
		local ok, err = pcall(updateInternal)
		if not ok then
			local now = os.clock()
			if now - lastErrorWarn > 10 then
				lastErrorWarn = now
				Util.warn("visuals:", tostring(err))
			end
		end
	end

	M.destroy = function()
		cleanupPool("titan")
		cleanupPool("nape")
		cleanupPool("station")
		cleanupPool("drop")
		cleanupPool("player")
		cleanupPool("danger")
		cleanupPool("tracer")
		cleanupPool("target")
		cleanupPool("beacon")
		cleanupPool("arrow")
		cleanupPool("path")
		destroyTracerGui()
		destroyArrowGui()
		destroyBeaconAnchor()
		restoreCameraTools()
		stationOrder = {}
		dropOrder = {}
		dangerOrder = {}
		resetState(false)
	end

	return M
end
