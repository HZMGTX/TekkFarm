--[[
	AOTR Suite :: Features / MacroRecorder
	In script action and route macro recorder.

	Records waypoints (the character position over time), safe remote
	actions (slash, spear, refill, reload) and key presses while recording
	is active, then saves the macro as JSON (when the executor has file
	access) and replays it on demand.

	Playback options (read from Config on every tick, nil safe):
		MacroSpeed       0.25 .. 4  timeline speed, 1 is the recorded speed
		MacroSmooth      boolean    glide to each waypoint instead of jumping
		MacroSmoothTime  0.05 .. 2  seconds the glide takes in timeline time
		MacroPlaybackMode  "Forward" | "Reverse" | "Ping-Pong" timeline direction
		MacroCheckpoint  boolean    save the playback position for resume

	Recording options (read from Config, nil safe):
		MacroRecordKeys  boolean    record key presses (default true)
		MacroRecordActionsOnly boolean  skip automatic waypoint samples
		MacroWaypointSpacing 0.5 .. 10  minimum move before a waypoint sample

	Library and editing helpers:
		Macro.duplicate / Macro.rename / Macro.exportString / Macro.importString
		Macro.info / Macro.listDetails / Macro.statistics
		Macro.pause / Macro.resume / Macro.resumeCheckpoint / Macro.checkpoint
		Macro.removeLastAction / Macro.removeLastWaypoint / Macro.clearActions
		Macro.insertWaypoint / Macro.trimAfter

	Safety rules:
		* Only server actions that do not carry Instances are recorded.
		  Hitbox registration points at live game parts, so those calls
		  are skipped and never replayed against stale references.
		* Waypoints are capped, recording stops adding entries at the cap
		  instead of growing without bound.
		* Every instance and remote call is guarded, the update function
		  returns quietly when nothing is recording or playing.
]]

return function(Ctx)
	local Util = Ctx.Util
	local Core = Ctx.Core

	local Macro = {}

	local MAX_ACTIONS = 2000
	local MACRO_FOLDER = "AOTRSuite/macros"
	local MACRO_VERSION = 2
	local DEFAULT_WAYPOINT_SPACING = 1.5
	local MIN_WAYPOINT_SPACING = 0.5
	local MAX_WAYPOINT_SPACING = 10
	local PLAYBACK_MODES = {
		forward = "Forward",
		reverse = "Reverse",
		["ping-pong"] = "Ping-Pong",
		pingpong = "Ping-Pong",
	}

	-- Categories the server dispatcher accepts as plain data actions.
	-- Instances (hitboxes, stations) are never recorded.
	local SAFE_CATEGORIES = {
		Attacks = true,
		S_Equipment = true,
		Blades = true,
		Equipment = true,
		Character = true,
	}

	local state = {
		recording = false,
		playing = false,
		paused = false,
		direction = 1,
		currentMacro = nil,
		recordingName = nil,
		elapsed = 0,
		actionsCount = 0,
		loopsDone = 0,
		lastError = nil,
		lastSaved = nil,
		lastResult = nil,
		checkpoint = nil,
	}
	Macro.state = state
	Macro.actions = {}

	-- Statistics live in the shared distributed store so they survive a
	-- reload during the same session. Missing fields are repaired here.
	local stats = Core.distributed("macroStats")
	local statsDefaults = {
		recorded = 0,
		actionsRecorded = 0,
		plays = 0,
		completed = 0,
		stopped = 0,
		resumed = 0,
		totalPlayTime = 0,
		lastRecordedAt = 0,
	}
	for key, fallback in pairs(statsDefaults) do
		if type(stats[key]) ~= "number" then
			stats[key] = fallback
		end
	end
	state.stats = stats

	local recordStart = 0
	local lastPos = nil
	local lastWaypointAt = 0
	local playback = nil
	local playClock = 0
	local unsubscribe = nil
	local keyConnection = nil

	local DEFAULT_SPEED = 1
	local MIN_SPEED = 0.25
	local MAX_SPEED = 4
	local DEFAULT_SMOOTH_TIME = 0.25
	local MIN_SMOOTH_TIME = 0.05
	local MAX_SMOOTH_TIME = 2

	local function settings()
		local ok, value = pcall(Ctx.Config.Get)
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
		return Util.clamp(number, minimum, maximum)
	end

	local function playbackSpeed()
		return numberSetting(settings().MacroSpeed, DEFAULT_SPEED, MIN_SPEED, MAX_SPEED)
	end

	local function smoothEnabled()
		return settings().MacroSmooth == true
	end

	local function smoothDuration()
		return numberSetting(settings().MacroSmoothTime, DEFAULT_SMOOTH_TIME, MIN_SMOOTH_TIME, MAX_SMOOTH_TIME)
	end

	local function waypointSpacing()
		return numberSetting(settings().MacroWaypointSpacing, DEFAULT_WAYPOINT_SPACING, MIN_WAYPOINT_SPACING, MAX_WAYPOINT_SPACING)
	end

	local function playbackMode()
		local raw = settings().MacroPlaybackMode
		if type(raw) ~= "string" then
			return "Forward"
		end
		local key = string.lower(raw:match("^%s*(.-)%s*$") or "")
		return PLAYBACK_MODES[key] or "Forward"
	end

	local function checkpointEnabled()
		return settings().MacroCheckpoint == true
	end

	local function recordKeysEnabled()
		return settings().MacroRecordKeys ~= false
	end

	local function actionsOnly()
		return settings().MacroRecordActionsOnly == true
	end

	local function recordStat(field, amount)
		if Ctx.Stats and type(Ctx.Stats.record) == "function" then
			pcall(Ctx.Stats.record, field, amount or 1)
		end
	end

	------------------------------------------------------------------
	-- Storage
	------------------------------------------------------------------

	local function store()
		return Core.distributed("macros")
	end

	local function safeName(name)
		return Util.sanitizeName(name)
	end

	local function ensureFolder()
		if Util.hasMakeFolder and type(makefolder) == "function" then
			pcall(makefolder, "AOTRSuite")
			pcall(makefolder, MACRO_FOLDER)
		end
	end

	local function filePath(name)
		return MACRO_FOLDER .. "/" .. name .. ".json"
	end

	-- A validated non empty macro name, or nil.
	local function validName(name)
		if type(name) ~= "string" then
			return nil
		end
		local trimmed = name:match("^%s*(.-)%s*$")
		if trimmed == "" then
			return nil
		end
		return safeName(trimmed)
	end

	------------------------------------------------------------------
	-- Self contained JSON
	------------------------------------------------------------------
	-- Macro files and export strings use this JSON codec instead of
	-- HttpService, so saving and importing works on executors that block
	-- JSON calls and under the test mock. Only plain data is encoded.

	local function jsonEncode(value, depth)
		depth = depth or 0
		local kind = type(value)
		if value == nil then
			return "null"
		elseif kind == "boolean" then
			return value and "true" or "false"
		elseif kind == "number" then
			if value ~= value or value == math.huge or value == -math.huge then
				return "0"
			end
			if value == math.floor(value) and math.abs(value) < 1e15 then
				return string.format("%d", value)
			end
			return string.format("%.17g", value)
		elseif kind == "string" then
			local escaped = value:gsub('[%c"\\]', function(char)
				if char == '"' then
					return '\\"'
				elseif char == "\\" then
					return "\\\\"
				elseif char == "\n" then
					return "\\n"
				elseif char == "\r" then
					return "\\r"
				elseif char == "\t" then
					return "\\t"
				end
				return string.format("\\u%04x", string.byte(char))
			end)
			return '"' .. escaped .. '"'
		elseif kind == "table" then
			if depth > 12 then
				return "null"
			end
			local count = #value
			local onlyIndexes = true
			for key in pairs(value) do
				if type(key) ~= "number" or key < 1 or key > count or key ~= math.floor(key) then
					onlyIndexes = false
					break
				end
			end
			local parts = {}
			if onlyIndexes then
				for index = 1, count do
					parts[index] = jsonEncode(value[index], depth + 1)
				end
				return "[" .. table.concat(parts, ",") .. "]"
			end
			local keys = {}
			for key in pairs(value) do
				if type(key) == "string" or type(key) == "number" then
					table.insert(keys, key)
				end
			end
			table.sort(keys, function(a, b)
				return tostring(a) < tostring(b)
			end)
			for _, key in ipairs(keys) do
				table.insert(parts, jsonEncode(tostring(key), depth + 1) .. ":" .. jsonEncode(value[key], depth + 1))
			end
			return "{" .. table.concat(parts, ",") .. "}"
		end
		return "null"
	end

	local function jsonDecode(text)
		if type(text) ~= "string" then
			return nil, "text expected"
		end
		local length = #text
		local position = 1

		local function fail(message)
			error({ json = true, message = message .. " at " .. tostring(position) }, 0)
		end

		local function skipSpace()
			while position <= length do
				local byte = string.byte(text, position)
				if byte == 32 or byte == 9 or byte == 10 or byte == 13 then
					position = position + 1
				else
					break
				end
			end
		end

		local parseValue

		local function parseString()
			position = position + 1
			local parts = {}
			while position <= length do
				local char = string.sub(text, position, position)
				if char == '"' then
					position = position + 1
					return table.concat(parts)
				elseif char == "\\" then
					position = position + 1
					local escape = string.sub(text, position, position)
					if escape == '"' or escape == "\\" or escape == "/" then
						table.insert(parts, escape)
						position = position + 1
					elseif escape == "n" then
						table.insert(parts, "\n")
						position = position + 1
					elseif escape == "r" then
						table.insert(parts, "\r")
						position = position + 1
					elseif escape == "t" then
						table.insert(parts, "\t")
						position = position + 1
					elseif escape == "b" then
						table.insert(parts, "\b")
						position = position + 1
					elseif escape == "f" then
						table.insert(parts, "\f")
						position = position + 1
					elseif escape == "u" then
						local hex = string.sub(text, position + 1, position + 4)
						if not hex:match("^%x%x%x%x$") then
							fail("bad unicode escape")
						end
						local code = tonumber(hex, 16) or 0
						if code < 128 then
							table.insert(parts, string.char(code))
						elseif code < 2048 then
							table.insert(parts, string.char(192 + math.floor(code / 64), 128 + (code % 64)))
						else
							table.insert(parts, string.char(224 + math.floor(code / 4096), 128 + (math.floor(code / 64) % 64), 128 + (code % 64)))
						end
						position = position + 5
					else
						fail("bad escape")
					end
				else
					table.insert(parts, char)
					position = position + 1
				end
			end
			fail("unterminated string")
		end

		local function parseNumber()
			local rest = string.sub(text, position)
			local numberText = rest:match("^%-?%d+%.?%d*[eE]?[%+%-]?%d*")
			if not numberText or numberText == "" then
				fail("bad number")
			end
			local value = tonumber(numberText)
			if value == nil then
				fail("bad number")
			end
			position = position + #numberText
			return value
		end

		local function parseArray()
			position = position + 1
			local out = {}
			skipSpace()
			if string.sub(text, position, position) == "]" then
				position = position + 1
				return out
			end
			while true do
				skipSpace()
				local value = parseValue()
				table.insert(out, value)
				skipSpace()
				local char = string.sub(text, position, position)
				if char == "," then
					position = position + 1
				elseif char == "]" then
					position = position + 1
					return out
				else
					fail("bad array")
				end
			end
		end

		local function parseObject()
			position = position + 1
			local out = {}
			skipSpace()
			if string.sub(text, position, position) == "}" then
				position = position + 1
				return out
			end
			while true do
				skipSpace()
				if string.sub(text, position, position) ~= '"' then
					fail("bad object key")
				end
				local key = parseString()
				skipSpace()
				if string.sub(text, position, position) ~= ":" then
					fail("bad object")
				end
				position = position + 1
				skipSpace()
				out[key] = parseValue()
				skipSpace()
				local char = string.sub(text, position, position)
				if char == "," then
					position = position + 1
				elseif char == "}" then
					position = position + 1
					return out
				else
					fail("bad object")
				end
			end
		end

		parseValue = function()
			skipSpace()
			local char = string.sub(text, position, position)
			if char == '"' then
				return parseString()
			elseif char == "{" then
				return parseObject()
			elseif char == "[" then
				return parseArray()
			elseif char == "-" or char:match("%d") then
				return parseNumber()
			elseif string.sub(text, position, position + 3) == "true" then
				position = position + 4
				return true
			elseif string.sub(text, position, position + 4) == "false" then
				position = position + 5
				return false
			elseif string.sub(text, position, position + 3) == "null" then
				position = position + 4
				return nil
			end
			fail("unexpected character")
		end

		local ok, result = pcall(function()
			local value = parseValue()
			skipSpace()
			if position <= length then
				fail("trailing data")
			end
			return value
		end)
		if not ok then
			local message = result
			if type(result) == "table" and result.message then
				message = result.message
			end
			return nil, tostring(message)
		end
		return result
	end

	-- Copy the plain data actions of a macro. Unknown fields and non table
	-- entries are dropped, timestamps are clamped to zero or above and
	-- equal timestamps keep their original order.
	local function sanitizeActions(rawActions)
		local cleaned = {}
		if type(rawActions) ~= "table" then
			return cleaned
		end
		for _, action in ipairs(rawActions) do
			if #cleaned >= MAX_ACTIONS then
				break
			end
			if type(action) == "table" and type(action.kind) == "string" then
				local copy = { t = math.max(0, tonumber(action.t) or 0), kind = action.kind }
				for key, value in pairs(action) do
					local valueKind = type(value)
					if key ~= "t" and key ~= "kind" and type(key) == "string" and (valueKind == "string" or valueKind == "number" or valueKind == "boolean" or valueKind == "table") then
						copy[key] = Util.deepCopy(value)
					end
				end
				table.insert(cleaned, copy)
			end
		end
		local order = {}
		for index, action in ipairs(cleaned) do
			order[action] = index
		end
		table.sort(cleaned, function(a, b)
			local ta, tb = tonumber(a.t) or 0, tonumber(b.t) or 0
			if ta == tb then
				return (order[a] or 0) < (order[b] or 0)
			end
			return ta < tb
		end)
		return cleaned
	end

	local function saveData(name, data)
		if type(name) ~= "string" or name == "" or type(data) ~= "table" then
			return false
		end
		data.name = name
		data.version = tonumber(data.version) or MACRO_VERSION
		data.savedAt = tonumber(data.savedAt) or os.time()
		store()[name] = data
		if Util.hasFileIO and type(writefile) == "function" then
			ensureFolder()
			local ok = pcall(function()
				writefile(filePath(name), jsonEncode(data))
			end)
			if ok then
				state.lastSaved = name
			end
		end
		return true
	end

	local function saveMacro(name)
		return saveData(name, {
			name = name,
			version = MACRO_VERSION,
			savedAt = os.time(),
			actions = Util.deepCopy(Macro.actions),
		})
	end

	local function loadMacro(name)
		if type(name) ~= "string" or name == "" then
			return nil
		end
		name = safeName(name)
		local memory = store()[name]
		if type(memory) == "table" and type(memory.actions) == "table" then
			return memory
		end
		if not Util.hasFileIO or type(readfile) ~= "function" then
			return nil
		end
		if Util.hasIsFile and not Util.safe(isfile, filePath(name)) then
			return nil
		end
		local raw = Util.safe(readfile, filePath(name))
		if type(raw) ~= "string" or raw == "" then
			return nil
		end
		local decoded = jsonDecode(raw)
		if type(decoded) ~= "table" or type(decoded.actions) ~= "table" then
			return nil
		end
		store()[name] = decoded
		return decoded
	end

	------------------------------------------------------------------
	-- Serialisation of remote arguments
	------------------------------------------------------------------

	local function serializeValue(value)
		local kind = type(value)
		if typeof then
			kind = typeof(value)
		end
		if kind == "Vector3" then
			return {
				__vector = true,
				x = value.X or value.x or 0,
				y = value.Y or value.y or 0,
				z = value.Z or value.z or 0,
			}
		end
		if kind == "string" or kind == "number" or kind == "boolean" then
			return value
		end
		-- Outside of Roblox a Vector3 can show up as a plain table with
		-- numeric X, Y and Z fields (for example the test mock).
		if kind == "table" and type(value.X) == "number" and type(value.Y) == "number" and type(value.Z) == "number" then
			return {
				__vector = true,
				x = value.X,
				y = value.Y,
				z = value.Z,
			}
		end
		-- Instances, tables and userdata cannot be replayed safely.
		return nil, false
	end

	local function serializeArgs(args, count)
		local out = {}
		for index = 1, count do
			local serialized, ok = serializeValue(args[index])
			if ok == false then
				return nil, false
			end
			out[index] = serialized
		end
		return out, true
	end

	local function restoreValue(value)
		if type(value) == "table" and value.__vector == true then
			return Vector3.new(value.x or 0, value.y or 0, value.z or 0)
		end
		return value
	end

	------------------------------------------------------------------
	-- Recording
	------------------------------------------------------------------

	local function appendAction(entry)
		if #Macro.actions >= MAX_ACTIONS then
			return false
		end
		table.insert(Macro.actions, entry)
		state.actionsCount = #Macro.actions
		state.elapsed = entry.t or state.elapsed
		return true
	end

	local function recordRemoteAction(...)
		if not state.recording then
			return
		end
		local first, second = select(1, ...), select(2, ...)
		local eventKind = "post"
		local args
		if first == "post" or first == "invoke" then
			if type(second) == "boolean" then
				-- Remotes.onAction signature: (kind, ok, ...args)
				if not second then
					return
				end
				eventKind = first
				args = table.pack(select(3, ...))
			else
				-- Plain signature: (kind, ...args)
				eventKind = first
				args = table.pack(select(2, ...))
			end
		else
			args = table.pack(...)
		end
		if eventKind ~= "post" or args.n < 1 then
			return
		end
		local category = args[1]
		if type(category) ~= "string" or not SAFE_CATEGORIES[category] then
			return
		end
		local serialized, ok = serializeArgs(args, args.n)
		if not ok then
			return
		end
		appendAction({
			t = math.max(0, os.clock() - recordStart),
			kind = "remote",
			args = serialized,
		})
	end

	local function subscribe()
		if unsubscribe then
			return
		end
		local remotes = Ctx.Remotes
		if remotes and type(remotes.onAction) == "function" then
			local ok, handle = pcall(remotes.onAction, recordRemoteAction)
			if ok and type(handle) == "function" then
				unsubscribe = handle
			end
		end
	end

	local function unsubscribeAll()
		if type(unsubscribe) == "function" then
			pcall(unsubscribe)
		end
		unsubscribe = nil
	end

	local function sampleWaypoint(force)
		if not force and actionsOnly() then
			return false
		end
		if #Macro.actions >= MAX_ACTIONS then
			return false
		end
		local _, root = Core.player()
		if not root then
			return false
		end
		local ok, pos = pcall(function()
			return root.Position
		end)
		if not ok or not Core.vec.isFinite(pos) then
			return false
		end
		local elapsed = math.max(0, os.clock() - recordStart)
		local x = pos.X or pos.x or 0
		local y = pos.Y or pos.y or 0
		local z = pos.Z or pos.z or 0
		if lastPos then
			local dx, dy, dz = x - lastPos.x, y - lastPos.y, z - lastPos.z
			local moved = math.sqrt(dx * dx + dy * dy + dz * dz)
			local since = elapsed - lastWaypointAt
			local spacing = waypointSpacing()
			-- Always record a real move, and keep a periodic timing sample
			-- while the character is drifting slowly.
			if moved <= spacing and not (since >= 0.5 and moved > spacing / 3) then
				return false
			end
		end
		lastPos = { x = x, y = y, z = z }
		lastWaypointAt = elapsed
		return appendAction({
			t = elapsed,
			kind = "waypoint",
			pos = { x = x, y = y, z = z },
		})
	end

	Macro.isRecording = function()
		return state.recording
	end

	Macro.isPlaying = function()
		return state.playing
	end

	-- Key presses are recorded while a macro is running, so a route can
	-- mix waypoints, remotes and real key presses.
	local function connectKeys()
		if keyConnection then
			return
		end
		local ok = pcall(function()
			local userInput = game:GetService("UserInputService")
			if not userInput or not userInput.InputBegan then
				return
			end
			keyConnection = userInput.InputBegan:Connect(function(input, processed)
				if processed == true or not state.recording or not input then
					return
				end
				if not recordKeysEnabled() then
					return
				end
				local focused = nil
				pcall(function()
					if type(userInput.GetFocusedTextBox) == "function" then
						focused = userInput:GetFocusedTextBox()
					end
				end)
				if focused then
					return
				end
				local keyName = nil
				pcall(function()
					keyName = input.KeyCode and input.KeyCode.Name or nil
				end)
				if type(keyName) == "string" and keyName ~= "" then
					Macro.addKey(keyName)
				end
			end)
		end)
		if not ok then
			keyConnection = nil
		end
	end

	local function disconnectKeys()
		if keyConnection then
			pcall(function()
				keyConnection:Disconnect()
			end)
			keyConnection = nil
		end
	end

	Macro.startRecording = function(name)
		name = safeName(name)
		if state.playing then
			Macro.stop()
		end
		Macro.actions = {}
		state.recording = true
		state.recordingName = name
		state.currentMacro = name
		state.elapsed = 0
		state.actionsCount = 0
		state.loopsDone = 0
		state.lastError = nil
		state.lastResult = nil
		recordStart = os.clock()
		lastPos = nil
		lastWaypointAt = 0
		state.paused = false
		subscribe()
		connectKeys()
		Util.log("macro recording started:", name)
		return true
	end

	Macro.stopRecording = function()
		if not state.recording then
			return false
		end
		state.recording = false
		disconnectKeys()
		unsubscribeAll()
		local name = state.recordingName
		state.recordingName = nil
		if not name or #Macro.actions == 0 then
			state.lastError = "nothing was recorded"
			if state.currentMacro == name then
				state.currentMacro = nil
			end
			return false
		end
		saveMacro(name)
		state.stats.recorded = (tonumber(state.stats.recorded) or 0) + 1
		state.stats.actionsRecorded = (tonumber(state.stats.actionsRecorded) or 0) + #Macro.actions
		state.stats.lastRecordedAt = os.time()
		Util.log("macro saved:", name, "actions:", tostring(#Macro.actions))
		return true
	end

	-- Manual recording helpers, also used by the macros tab buttons.
	Macro.addAction = function(kind, data)
		if not state.recording then
			return false
		end
		local entry = {
			t = math.max(0, os.clock() - recordStart),
			kind = tostring(kind),
		}
		if type(data) == "table" then
			for key, value in pairs(data) do
				if entry[key] == nil then
					entry[key] = value
				end
			end
		end
		return appendAction(entry)
	end

	Macro.addWaypoint = function()
		if not state.recording then
			return false
		end
		lastPos = nil
		return sampleWaypoint(true)
	end

	Macro.addKey = function(keyName)
		if not state.recording then
			return false
		end
		return appendAction({
			t = math.max(0, os.clock() - recordStart),
			kind = "key",
			key = tostring(keyName or ""),
		})
	end

	------------------------------------------------------------------
	-- Recording buffer editing
	------------------------------------------------------------------

	Macro.removeLastAction = function()
		if #Macro.actions == 0 then
			return false
		end
		table.remove(Macro.actions)
		state.actionsCount = #Macro.actions
		return true
	end

	Macro.removeLastWaypoint = function()
		for index = #Macro.actions, 1, -1 do
			local action = Macro.actions[index]
			if type(action) == "table" and action.kind == "waypoint" then
				table.remove(Macro.actions, index)
				state.actionsCount = #Macro.actions
				lastPos = nil
				return true
			end
		end
		return false
	end

	Macro.clearActions = function()
		if state.playing then
			return false
		end
		Macro.actions = {}
		state.actionsCount = 0
		state.elapsed = 0
		lastPos = nil
		lastWaypointAt = 0
		return true
	end

	-- Insert a checkpoint waypoint at an explicit time while recording (or
	-- at any time when atTime is given). The timeline stays sorted.
	Macro.insertWaypoint = function(position, atTime)
		local x, y, z = nil, nil, nil
		pcall(function()
			x = tonumber(position.x or position.X)
			y = tonumber(position.y or position.Y)
			z = tonumber(position.z or position.Z)
		end)
		if x == nil or y == nil or z == nil then
			return false, "a position with x, y and z is required"
		end
		local t = tonumber(atTime)
		if t == nil then
			if not state.recording then
				return false, "a time is required when not recording"
			end
			t = math.max(0, os.clock() - recordStart)
		end
		if #Macro.actions >= MAX_ACTIONS then
			return false, "the macro is full"
		end
		local entry = { t = math.max(0, t), kind = "waypoint", pos = { x = x, y = y, z = z } }
		table.insert(Macro.actions, entry)
		local index = #Macro.actions
		while index > 1 do
			local previous = Macro.actions[index - 1]
			local previousTime = type(previous) == "table" and tonumber(previous.t) or 0
			if previousTime <= entry.t then
				break
			end
			Macro.actions[index] = previous
			Macro.actions[index - 1] = entry
			index = index - 1
		end
		state.actionsCount = #Macro.actions
		lastPos = nil
		return true
	end

	Macro.trimAfter = function(seconds)
		seconds = tonumber(seconds)
		if seconds == nil or seconds < 0 or state.playing then
			return 0
		end
		local removed = 0
		for index = #Macro.actions, 1, -1 do
			local action = Macro.actions[index]
			local t = type(action) == "table" and tonumber(action.t) or 0
			if t > seconds then
				table.remove(Macro.actions, index)
				removed = removed + 1
			end
		end
		state.actionsCount = #Macro.actions
		lastPos = nil
		return removed
	end

	------------------------------------------------------------------
	-- Library
	------------------------------------------------------------------

	Macro.list = function()
		local names = {}
		local seen = {}
		for name in pairs(store()) do
			if type(name) == "string" and not seen[name] then
				seen[name] = true
				table.insert(names, name)
			end
		end
		if Util.hasFileIO and Util.hasListFiles then
			local ok, files = pcall(listfiles, MACRO_FOLDER)
			if ok and type(files) == "table" then
				for _, file in ipairs(files) do
					if type(file) == "string" and file:match("%.json$") then
						local base = file:match("([^/\\]+)%.json$")
						if base and not seen[base] then
							seen[base] = true
							table.insert(names, base)
						end
					end
				end
			end
		end
		table.sort(names)
		return names
	end

	Macro.delete = function(name)
		name = safeName(name)
		local existed = store()[name] ~= nil
		store()[name] = nil
		if Util.hasFileIO then
			if Util.hasDeleteFile and type(delfile) == "function" then
				local ok = pcall(delfile, filePath(name))
				existed = existed or ok
			end
		end
		if state.currentMacro == name and not state.recording and not state.playing then
			state.currentMacro = nil
		end
		return existed
	end

	Macro.duplicate = function(source, target)
		source = safeName(source)
		local targetName = validName(target)
		if not targetName then
			return false, "a new name is required"
		end
		if source == targetName then
			return false, "the source and target names are the same"
		end
		if loadMacro(targetName) ~= nil then
			return false, "a macro with that name already exists"
		end
		local data = loadMacro(source)
		if not data then
			return false, "macro not found: " .. tostring(source)
		end
		local actions = sanitizeActions(data.actions)
		if #actions == 0 then
			return false, "the macro is empty"
		end
		local copy = {
			name = targetName,
			version = tonumber(data.version) or 1,
			savedAt = os.time(),
			actions = actions,
		}
		if not saveData(targetName, copy) then
			return false, "the macro could not be saved"
		end
		Util.log("macro duplicated:", source, "->", targetName)
		return true, targetName
	end

	Macro.rename = function(oldName, newName)
		oldName = safeName(oldName)
		local target = validName(newName)
		if not target then
			return false, "a new name is required"
		end
		if oldName == target then
			return false, "the names are the same"
		end
		if state.recording then
			return false, "cannot rename while recording"
		end
		local data = loadMacro(oldName)
		if not data then
			return false, "macro not found: " .. tostring(oldName)
		end
		if loadMacro(target) ~= nil then
			return false, "a macro with that name already exists"
		end
		local moved = {
			name = target,
			version = tonumber(data.version) or 1,
			savedAt = tonumber(data.savedAt) or os.time(),
			actions = sanitizeActions(data.actions),
		}
		if not saveData(target, moved) then
			return false, "the macro could not be saved"
		end
		Macro.delete(oldName)
		if type(playback) == "table" and playback.name == oldName then
			playback.name = target
		end
		if state.currentMacro == oldName then
			state.currentMacro = target
		end
		Util.log("macro renamed:", oldName, "->", target)
		return true, target
	end

	-- Export a macro as a JSON string that can be shared or imported on
	-- another account with Macro.importString(text[, name]).
	Macro.exportString = function(name)
		name = safeName(name)
		local data = loadMacro(name)
		if not data then
			return nil, "macro not found: " .. tostring(name)
		end
		local actions = sanitizeActions(data.actions)
		if #actions == 0 then
			return nil, "the macro is empty"
		end
		return jsonEncode({
			name = name,
			version = tonumber(data.version) or 1,
			savedAt = tonumber(data.savedAt) or os.time(),
			actions = actions,
		})
	end

	Macro.importString = function(text, name)
		local decoded, decodeError = jsonDecode(text)
		if type(decoded) ~= "table" then
			return false, "invalid macro data: " .. tostring(decodeError or "not a JSON object")
		end
		local actions = sanitizeActions(decoded.actions)
		if #actions == 0 then
			return false, "the macro has no actions"
		end
		local chosen = validName(name)
		if not chosen then
			chosen = validName(decoded.name) or "imported"
		end
		local data = {
			name = chosen,
			version = tonumber(decoded.version) or 1,
			savedAt = tonumber(decoded.savedAt) or os.time(),
			actions = actions,
		}
		if not saveData(chosen, data) then
			return false, "the macro could not be saved"
		end
		Util.log("macro imported:", chosen, "actions:", tostring(#actions))
		return true, chosen
	end

	Macro.info = function(name)
		name = safeName(name)
		local data = loadMacro(name)
		if not data or type(data.actions) ~= "table" then
			return nil, "macro not found: " .. tostring(name)
		end
		local counts = { waypoint = 0, remote = 0, key = 0 }
		local duration = 0
		for _, action in ipairs(data.actions) do
			if type(action) == "table" then
				local kind = action.kind
				if counts[kind] ~= nil then
					counts[kind] = counts[kind] + 1
				end
				local t = tonumber(action.t) or 0
				if t > duration then
					duration = t
				end
			end
		end
		return {
			name = name,
			version = tonumber(data.version) or 1,
			savedAt = tonumber(data.savedAt) or 0,
			actions = #data.actions,
			waypoints = counts.waypoint,
			remotes = counts.remote,
			keys = counts.key,
			others = #data.actions - counts.waypoint - counts.remote - counts.key,
			duration = duration,
		}
	end

	Macro.listDetails = function()
		local out = {}
		for _, name in ipairs(Macro.list()) do
			local info = Macro.info(name)
			if info then
				table.insert(out, info)
			end
		end
		return out
	end

	Macro.statistics = function()
		local out = {}
		for key, value in pairs(state.stats) do
			out[key] = value
		end
		return out
	end

	------------------------------------------------------------------
	-- Playback timeline helpers
	------------------------------------------------------------------

	local function maxActionTime(actions)
		local total = 0
		for _, action in ipairs(actions) do
			local t = type(action) == "table" and tonumber(action.t) or 0
			if t > total then
				total = t
			end
		end
		return total
	end

	local function reversedActions(actions)
		local total = maxActionTime(actions)
		local out = {}
		for index = #actions, 1, -1 do
			local source = actions[index]
			if type(source) == "table" then
				local copyAction = {}
				for key, value in pairs(source) do
					copyAction[key] = value
				end
				copyAction.t = math.max(0, total - (tonumber(source.t) or 0))
				table.insert(out, copyAction)
			end
		end
		return out
	end

	local function startPlayback(name, actions, loops, startIndex, startElapsed, loopsDone, forcedDirection)
		local mode = playbackMode()
		local direction = 1
		if forcedDirection ~= nil then
			direction = forcedDirection == -1 and -1 or 1
		elseif mode == "Reverse" then
			direction = -1
		end
		local active = direction == -1 and reversedActions(actions) or actions
		local targetLoops = tonumber(loops)
		if targetLoops == nil then
			targetLoops = settings().MacroLoop == true and math.huge or 1
		end
		if targetLoops < 1 then
			targetLoops = 1
		end
		playback = {
			name = name,
			actions = active,
			baseActions = actions,
			baseDuration = maxActionTime(actions),
			index = math.max(1, math.floor(tonumber(startIndex) or 1)),
			loops = targetLoops,
			move = nil,
			pauseUntil = nil,
			mode = mode,
			direction = direction,
		}
		state.playing = true
		state.paused = false
		state.direction = direction
		state.currentMacro = name
		state.elapsed = tonumber(startElapsed) or 0
		state.loopsDone = tonumber(loopsDone) or 0
		state.actionsCount = #active
		state.lastError = nil
		state.lastResult = nil
		playClock = os.clock()
		return true
	end

	------------------------------------------------------------------
	-- Playback checkpoint
	------------------------------------------------------------------

	local function checkpointStore()
		return Core.distributed("macroCheckpoint")
	end

	local function saveCheckpoint()
		if not checkpointEnabled() or not state.playing or type(playback) ~= "table" then
			return false
		end
		local shared = checkpointStore()
		shared.active = true
		shared.name = playback.name
		shared.index = math.max(1, math.floor(tonumber(playback.index) or 1))
		shared.elapsed = math.max(0, tonumber(state.elapsed) or 0)
		shared.loopsDone = tonumber(state.loopsDone) or 0
		shared.direction = tonumber(playback.direction) or 1
		shared.loops = playback.loops or 1
		shared.savedAt = os.time()
		state.checkpoint = {
			name = shared.name,
			index = shared.index,
			elapsed = shared.elapsed,
			loopsDone = shared.loopsDone,
			direction = shared.direction,
			loops = shared.loops,
		}
		return true
	end

	local function clearCheckpoint()
		local shared = checkpointStore()
		shared.active = false
		shared.name = nil
		shared.index = nil
		shared.elapsed = nil
		shared.loopsDone = nil
		shared.direction = nil
		shared.loops = nil
		state.checkpoint = nil
	end

	Macro.checkpoint = function()
		local shared = checkpointStore()
		if shared.active ~= true or type(shared.name) ~= "string" or shared.name == "" then
			return nil
		end
		return {
			name = shared.name,
			index = tonumber(shared.index) or 1,
			elapsed = tonumber(shared.elapsed) or 0,
			loopsDone = tonumber(shared.loopsDone) or 0,
			direction = tonumber(shared.direction) or 1,
			loops = tonumber(shared.loops) or 1,
			savedAt = tonumber(shared.savedAt) or 0,
		}
	end

	Macro.clearCheckpoint = function()
		clearCheckpoint()
		return true
	end

	Macro.resumeCheckpoint = function()
		local shared = checkpointStore()
		if shared.active ~= true or type(shared.name) ~= "string" or shared.name == "" then
			return false, "no checkpoint"
		end
		local name = shared.name
		local data = loadMacro(name)
		if not data or type(data.actions) ~= "table" or #data.actions == 0 then
			clearCheckpoint()
			return false, "the checkpoint macro no longer exists: " .. tostring(name)
		end
		local savedIndex = math.max(1, math.floor(tonumber(shared.index) or 1))
		local savedElapsed = math.max(0, tonumber(shared.elapsed) or 0)
		local savedLoopsDone = math.max(0, tonumber(shared.loopsDone) or 0)
		local savedDirection = tonumber(shared.direction) or 1
		local savedLoops = tonumber(shared.loops)
		local actions = data.actions
		if state.recording then
			Macro.stopRecording()
		end
		if state.playing then
			Macro.stop()
		end
		local mode = playbackMode()
		local direction = 1
		if mode == "Reverse" then
			direction = -1
		elseif mode == "Ping-Pong" and savedDirection == -1 then
			direction = -1
		end
		if not startPlayback(name, actions, savedLoops, savedIndex, savedElapsed, savedLoopsDone, direction) then
			return false, "the checkpoint could not be restored"
		end
		if playback.index > #playback.actions then
			playback.index = #playback.actions
		end
		state.stats.resumed = (tonumber(state.stats.resumed) or 0) + 1
		if settings().ActiveMacro ~= name then
			pcall(Ctx.Config.Set, "ActiveMacro", name)
		end
		Util.log("macro resumed from checkpoint:", name, "action:", tostring(playback.index))
		return true, name
	end

	-- Position of the next waypoint in the active playback, or nil. The
	-- world waypoint beacon follows this value while a macro plays.
	Macro.currentWaypoint = function()
		if not state.playing or type(playback) ~= "table" or type(playback.actions) ~= "table" then
			return nil
		end
		local actions = playback.actions
		local startIndex = math.max(1, math.floor(tonumber(playback.index) or 1))
		for index = startIndex, #actions do
			local action = actions[index]
			if type(action) == "table" and action.kind == "waypoint" and type(action.pos) == "table" then
				local pos = action.pos
				return {
					x = tonumber(pos.x) or 0,
					y = tonumber(pos.y) or 0,
					z = tonumber(pos.z) or 0,
				}
			end
		end
		return nil
	end

	Macro.stop = function()
		if state.recording then
			state.recording = false
			state.recordingName = nil
		end
		disconnectKeys()
		unsubscribeAll()
		if state.playing then
			state.stats.stopped = (tonumber(state.stats.stopped) or 0) + 1
			if checkpointEnabled() and type(playback) == "table" then
				saveCheckpoint()
			end
		end
		state.playing = false
		state.paused = false
		state.direction = 1
		if playback ~= nil then
			playback.move = nil
		end
		playback = nil
		state.elapsed = 0
		state.currentMacro = nil
	end

	Macro.play = function(name, loops)
		if state.recording then
			Macro.stopRecording()
		end
		if state.playing then
			Macro.stop()
		end
		name = safeName(name)
		local data = loadMacro(name)
		if not data then
			state.lastError = "macro not found: " .. tostring(name)
			return false
		end
		local actions = data.actions
		if type(actions) ~= "table" or #actions == 0 then
			state.lastError = "macro is empty: " .. tostring(name)
			return false
		end
		startPlayback(name, actions, loops)
		-- A fresh play invalidates any checkpoint from an earlier session.
		clearCheckpoint()
		if settings().ActiveMacro ~= name then
			pcall(Ctx.Config.Set, "ActiveMacro", name)
		end
		state.stats.plays = (tonumber(state.stats.plays) or 0) + 1
		return true
	end

	Macro.pause = function()
		if not state.playing then
			return false, "not playing"
		end
		if state.paused then
			return false, "already paused"
		end
		state.paused = true
		if checkpointEnabled() then
			saveCheckpoint()
		end
		return true, "paused"
	end

	Macro.resume = function()
		if not state.playing then
			return false, "not playing"
		end
		if not state.paused then
			return false, "not paused"
		end
		state.paused = false
		return true, "resumed"
	end

	------------------------------------------------------------------
	-- Playback
	------------------------------------------------------------------

	------------------------------------------------------------------
	-- Smoothed movement
	------------------------------------------------------------------
	-- With MacroSmooth on, a waypoint starts a short glide from the
	-- current position instead of a teleport. The glide is advanced by the
	-- scaled timeline step, so MacroSpeed speeds up both the actions and
	-- the movement. The character is looked up fresh on every step.

	local function clamp01(value)
		if value < 0 then
			return 0
		end
		if value > 1 then
			return 1
		end
		return value
	end

	local function rootCFrame(root)
		if not root then
			return nil
		end
		local ok, cframe = pcall(function()
			return root.CFrame
		end)
		if ok and cframe ~= nil then
			return cframe
		end
		local okPos, position = pcall(function()
			return root.Position
		end)
		if okPos and position ~= nil then
			local okNew, built = pcall(CFrame.new, position)
			if okNew then
				return built
			end
		end
		return nil
	end

	local function startSmoothMove(playbackState, pos)
		local _, root = Core.player()
		if not root then
			return false
		end
		local okNew, target = pcall(CFrame.new, tonumber(pos.x) or 0, tonumber(pos.y) or 0, tonumber(pos.z) or 0)
		if not okNew or target == nil then
			return false
		end
		local from = nil
		if playbackState.move ~= nil and playbackState.move.current ~= nil then
			from = playbackState.move.current
		else
			from = rootCFrame(root)
		end
		if from == nil then
			from = target
		end
		playbackState.move = {
			from = from,
			target = target,
			current = from,
			elapsed = 0,
			duration = smoothDuration(),
		}
		return true
	end

	local function advanceSmoothMove(playbackState, step)
		local move = playbackState.move
		if not move then
			return
		end
		if not smoothEnabled() then
			-- Smoothing was switched off mid glide: finish the jump.
			local _, root = Core.player()
			if root then
				pcall(function()
					root.CFrame = move.target
				end)
			end
			playbackState.move = nil
			return
		end
		if step < 0 then
			step = 0
		end
		move.elapsed = math.min(move.elapsed + step, move.duration)
		local alpha = move.duration > 0 and clamp01(move.elapsed / move.duration) or 1
		local blended = Core.vec.cframeLerp(move.from, move.target, alpha)
		if blended ~= nil then
			move.current = blended
			local _, root = Core.player()
			if root then
				pcall(function()
					root.CFrame = blended
				end)
			end
		end
		if alpha >= 1 then
			playbackState.move = nil
		end
	end

	local function executeAction(action, playbackState)
		if type(action) ~= "table" then
			return
		end
		local kind = action.kind
		if kind == "waypoint" then
			local pos = action.pos
			if type(pos) ~= "table" then
				return
			end
			if smoothEnabled() and playbackState ~= nil and startSmoothMove(playbackState, pos) then
				return
			end
			if playbackState ~= nil then
				playbackState.move = nil
			end
			local _, root = Core.player()
			if not root then
				return
			end
			pcall(function()
				root.CFrame = CFrame.new(pos.x or 0, pos.y or 0, pos.z or 0)
			end)
		elseif kind == "remote" then
			local args = action.args
			if type(args) ~= "table" or #args == 0 then
				return
			end
			local restored = {}
			for index = 1, #args do
				restored[index] = restoreValue(args[index])
			end
			local remotes = Ctx.Remotes
			if remotes and type(remotes.post) == "function" then
				pcall(remotes.post, table.unpack(restored, 1, #restored))
			end
		elseif kind == "key" then
			local keyName = tostring(action.key or "")
			local keyCode = nil
			if type(Util.parseKey) == "function" then
				keyCode = Util.parseKey(keyName)
			elseif Enum and Enum.KeyCode then
				local ok, resolved = pcall(function()
					return Enum.KeyCode[keyName]
				end)
				if ok then
					keyCode = resolved
				end
			end
			if keyCode then
				pcall(Util.pressKey, keyCode, 0.05)
			end
		end
	end

	local function finishPlayback()
		state.playing = false
		state.paused = false
		state.direction = 1
		state.loopsDone = state.loopsDone + 1
		if playback ~= nil then
			playback.move = nil
		end
		playback = nil
		state.elapsed = 0
		state.lastResult = "completed"
		state.stats.completed = (tonumber(state.stats.completed) or 0) + 1
		local played = os.clock() - (playClock or os.clock())
		if played > 0 then
			state.stats.totalPlayTime = (tonumber(state.stats.totalPlayTime) or 0) + played
		end
		playClock = 0
		clearCheckpoint()
		recordStat("macroRuns", 1)
	end

	------------------------------------------------------------------
	-- Update (0.1s tick from main)
	------------------------------------------------------------------

	Macro.update = function(dt)
		dt = tonumber(dt) or 0.1
		if dt < 0 then
			dt = 0
		end
		if state.recording then
			sampleWaypoint()
		end
		if not state.playing or not playback or state.paused then
			return
		end
		-- MacroLoopDelay is a real time pause between loop passes. The
		-- timeline does not move while the pause runs, so nothing executes
		-- and the checkpoint keeps a non negative elapsed time.
		if playback.pauseUntil ~= nil then
			if os.clock() < playback.pauseUntil then
				return
			end
			playback.pauseUntil = nil
		end
		-- MacroSpeed scales the timeline clock, so actions and smooth
		-- glides stay in sync. Missing or invalid values fall back to 1.
		local step = dt * playbackSpeed()
		state.elapsed = state.elapsed + step
		local actions = playback.actions
		local guard = 0
		while playback and playback.index <= #actions and guard < 500 do
			guard = guard + 1
			local action = actions[playback.index]
			local time = type(action) == "table" and tonumber(action.t) or 0
			if time > state.elapsed then
				break
			end
			playback.index = playback.index + 1
			local ok, err = pcall(executeAction, action, playback)
			if not ok then
				state.lastError = tostring(err)
			end
		end
		if playback then
			local okMove, moveError = pcall(advanceSmoothMove, playback, step)
			if not okMove then
				state.lastError = tostring(moveError)
			end
		end
		if playback and playback.index > #actions then
			local infinite = settings().MacroLoop == true or playback.loops == math.huge
			if not infinite and state.loopsDone + 1 >= playback.loops then
				finishPlayback()
			else
				state.loopsDone = state.loopsDone + 1
				local nextDirection = playback.direction
				if playback.mode == "Ping-Pong" then
					nextDirection = playback.direction == 1 and -1 or 1
				end
				if nextDirection ~= playback.direction then
					playback.direction = nextDirection
					playback.actions = nextDirection == -1 and reversedActions(playback.baseActions) or playback.baseActions
					state.direction = nextDirection
				end
				playback.index = 1
				playback.move = nil
				state.elapsed = 0
				actions = playback.actions
				local loopDelay = numberSetting(settings().MacroLoopDelay, 0, 0, 60)
				if loopDelay > 0 then
					playback.pauseUntil = os.clock() + loopDelay
				end
			end
		end
		if playback and state.playing and checkpointEnabled() then
			saveCheckpoint()
		end
	end

	return Macro
end
