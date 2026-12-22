--[[
	AOTR Suite :: Util
	Low level helpers shared by every module.

	Nothing in here knows about Attack on Titan: Revolution specifically.
	It only knows how to talk to Roblox, the executor, and the filesystem.
	Every executor specific global is feature detected, so the module also
	loads in a plain Luau environment (the test harness).
]]

return function(Ctx)
	local Util = {}

	local function getService(name)
		local ok, service = pcall(function()
			return game:GetService(name)
		end)
		if ok then
			return service
		end
		return nil
	end

	local Players = getService("Players")
	local HttpService = getService("HttpService")
	local RunService = getService("RunService")
	local VirtualInputManager = getService("VirtualInputManager")

	------------------------------------------------------------------
	-- Executor capability detection
	------------------------------------------------------------------

	local function pickRequestFunc()
		local ok, fn = pcall(function()
			return (syn and syn.request)
				or (fluxus and fluxus.request)
				or (http and http.request)
				or (krnl and krnl.request)
				or (delta and delta.request)
				or (codex and codex.request)
				or http_request
				or request
				or httpRequest
		end)
		if ok and type(fn) == "function" then
			return fn
		end
		return nil
	end

	Util.requestFunc = pickRequestFunc()

	Util.hasFileIO = (type(writefile) == "function" and type(readfile) == "function")
	Util.hasMakeFolder = type(makefolder) == "function"
	Util.hasIsFile = type(isfile) == "function"
	Util.hasListFiles = type(listfiles) == "function"
	Util.hasDeleteFile = type(delfile) == "function"

	-- Shared global table of the executor (`getgenv()` when available).
	Util.getGenv = function()
		local ok, env = pcall(function()
			return getgenv and getgenv() or _G
		end)
		if ok and type(env) == "table" then
			return env
		end
		return _G
	end

	-- The host of a ScreenGui. Some executors return a ScreenGui from
	-- gethui, and a ScreenGui cannot parent another ScreenGui, so in that
	-- case the parent of that ScreenGui is used instead.
	Util.getGuiHost = function()
		local ok, host = pcall(function()
			return (gethui and gethui()) or game:GetService("CoreGui")
		end)
		if ok and host and typeof == nil then
			-- typeof is missing, the host is used as it is.
			return host
		end
		if ok and host then
			local isScreen = false
			pcall(function()
				isScreen = host:IsA("ScreenGui")
			end)
			if isScreen then
				return host.Parent or game:GetService("CoreGui")
			end
			return host
		end
		return game:GetService("CoreGui")
	end

	------------------------------------------------------------------
	-- Logging
	------------------------------------------------------------------

	local LOG_PREFIX = "[AOTR] "

	Util.log = function(...)
		local parts = {}
		for i = 1, select("#", ...) do
			parts[#parts + 1] = tostring((select(i, ...)))
		end
		print(LOG_PREFIX .. table.concat(parts, " "))
	end

	Util.warn = function(...)
		local parts = {}
		for i = 1, select("#", ...) do
			parts[#parts + 1] = tostring((select(i, ...)))
		end
		warn(LOG_PREFIX .. table.concat(parts, " "))
	end

	------------------------------------------------------------------
	-- Misc helpers
	------------------------------------------------------------------

	Util.clamp = function(value, low, high)
		if type(value) ~= "number" then
			return low
		end
		if value < low then
			return low
		end
		if value > high then
			return high
		end
		return value
	end

	-- pcall that returns (ok, result...) and never throws
	Util.try = function(fn, ...)
		if type(fn) ~= "function" then
			return false
		end
		local packed = table.pack(pcall(fn, ...))
		return table.unpack(packed, 1, packed.n)
	end

	-- pcall that swallows errors and returns the result (or nil)
	Util.safe = function(fn, ...)
		local ok, result = pcall(fn, ...)
		if ok then
			return result
		end
		return nil
	end

	Util.now = function()
		return os.clock()
	end

	Util.isTable = function(value)
		return type(value) == "table"
	end

	Util.shallowCopy = function(value)
		if type(value) ~= "table" then
			return value
		end
		local copy = {}
		for key, item in pairs(value) do
			copy[key] = item
		end
		return copy
	end

	Util.deepCopy = function(value)
		if type(value) ~= "table" then
			return value
		end
		local copy = {}
		for key, item in pairs(value) do
			copy[key] = Util.deepCopy(item)
		end
		return copy
	end

	-- Recursive merge: `override` wins, tables are merged key by key.
	Util.deepMerge = function(base, override)
		if type(override) ~= "table" then
			if override ~= nil then
				return override
			end
			return base
		end
		if type(base) ~= "table" then
			return Util.deepCopy(override)
		end
		local result = Util.deepCopy(base)
		for key, item in pairs(override) do
			if type(item) == "table" and type(result[key]) == "table" then
				result[key] = Util.deepMerge(result[key], item)
			else
				result[key] = Util.deepCopy(item)
			end
		end
		return result
	end

	Util.formatNumber = function(value)
		if type(value) ~= "number" then
			return tostring(value)
		end
		local absolute = math.abs(value)
		if absolute >= 1e12 then
			return string.format("%.2fT", value / 1e12)
		elseif absolute >= 1e9 then
			return string.format("%.2fB", value / 1e9)
		elseif absolute >= 1e6 then
			return string.format("%.2fM", value / 1e6)
		elseif absolute >= 1e3 then
			return string.format("%.1fK", value / 1e3)
		end
		return string.format("%d", value)
	end

	Util.formatDuration = function(seconds)
		if type(seconds) ~= "number" or seconds < 0 or seconds ~= seconds then
			return "00:00"
		end
		local total = math.floor(seconds)
		local hours = math.floor(total / 3600)
		local minutes = math.floor((total % 3600) / 60)
		local secs = total % 60
		if hours > 0 then
			return string.format("%02d:%02d:%02d", hours, minutes, secs)
		end
		return string.format("%02d:%02d", minutes, secs)
	end

	-- File-system safe profile name.
	Util.sanitizeName = function(name)
		name = tostring(name or "")
		name = name:gsub("[^%w%-_%. ]", "")
		name = name:gsub("^%s+", ""):gsub("%s+$", "")
		if #name == 0 then
			return "default"
		end
		if #name > 48 then
			name = name:sub(1, 48)
		end
		return name
	end

	-- Key code helpers. Enum.KeyCode does not exist in the test mock, so
	-- every access is guarded and nil is returned there.
	Util.keyName = function(keyCode)
		if keyCode == nil then
			return ""
		end
		local ok, name = pcall(function()
			return keyCode.Name
		end)
		if ok and type(name) == "string" and name ~= "" then
			return name
		end
		return tostring(keyCode)
	end

	Util.parseKey = function(name)
		if type(name) ~= "string" or name == "" then
			return nil
		end
		local ok, keyCode = pcall(function()
			local keyCodes = Enum.KeyCode
			if not keyCodes then
				return nil
			end
			return keyCodes[name] or keyCodes[name:sub(1, 1):upper() .. name:sub(2)]
		end)
		if ok then
			return keyCode
		end
		return nil
	end

	-- Accepts a {x, y, z} table or a Vector3 and returns a Vector3, or nil.
	Util.toVector3 = function(value)
		if value == nil then
			return nil
		end
		local valueType = type(value)
		if typeof then
			local okType, reported = pcall(typeof, value)
			if okType and reported then
				valueType = reported
			end
		end
		if valueType == "Vector3" then
			return Vector3.new(value.X or 0, value.Y or 0, value.Z or 0)
		end
		if valueType == "table" or valueType == "Vector3" then
			local x = tonumber(value.x or value.X)
			local y = tonumber(value.y or value.Y)
			local z = tonumber(value.z or value.Z)
			if x and y and z then
				return Vector3.new(x, y, z)
			end
		end
		return nil
	end

	-- TweenInfo.new guarded for environments without TweenInfo.
	Util.tweenInfo = function(duration, style, direction)
		local ok, info = pcall(function()
			if TweenInfo == nil then
				return nil
			end
			return TweenInfo.new(
				duration or 0.2,
				style or Enum.EasingStyle.Sine,
				direction or Enum.EasingDirection.Out
			)
		end)
		if ok then
			return info
		end
		return nil
	end

	------------------------------------------------------------------
	-- Instance traversal
	------------------------------------------------------------------

	Util.waitFor = function(parent, name, timeout)
		if not parent then
			return nil
		end
		local found = parent:FindFirstChild(name)
		if found then
			return found
		end
		if timeout == nil then
			return nil
		end
		local ok, result = pcall(function()
			return parent:WaitForChild(name, timeout)
		end)
		if ok then
			return result
		end
		return nil
	end

	-- Depth limited deep search for the first matching descendant.
	Util.findDeep = function(root, predicate, maxDepth)
		maxDepth = maxDepth or 8
		if not root then
			return nil
		end
		local queue = { { root, 0 } }
		local visited = {}
		while #queue > 0 do
			local entry = table.remove(queue, 1)
			local node, depth = entry[1], entry[2]
			if node and depth <= maxDepth and not visited[node] then
				visited[node] = true
				if predicate(node) then
					return node
				end
				for _, child in ipairs(node:GetChildren()) do
					table.insert(queue, { child, depth + 1 })
				end
			end
		end
		return nil
	end

	Util.findAllDeep = function(root, predicate, maxDepth)
		maxDepth = maxDepth or 8
		local results = {}
		if not root then
			return results
		end
		local queue = { { root, 0 } }
		local visited = {}
		while #queue > 0 do
			local entry = table.remove(queue, 1)
			local node, depth = entry[1], entry[2]
			if node and depth <= maxDepth and not visited[node] then
				visited[node] = true
				if predicate(node) then
					table.insert(results, node)
				end
				for _, child in ipairs(node:GetChildren()) do
					table.insert(queue, { child, depth + 1 })
				end
			end
		end
		return results
	end

	local function isGuiObject(value)
		if value == nil then
			return false
		end
		local ok, result = pcall(function()
			return value:IsA("GuiObject")
		end)
		return ok and result == true
	end

	Util.isGuiObject = isGuiObject

	-- True when the instance and every GuiObject ancestor is visible.
	Util.isVisible = function(object)
		if not isGuiObject(object) then
			return false
		end
		local current = object
		while isGuiObject(current) do
			if current.Visible == false then
				return false
			end
			current = current.Parent
		end
		local screen = nil
		pcall(function()
			screen = object:FindFirstAncestorOfClass("ScreenGui")
		end)
		if screen and screen.Enabled == false then
			return false
		end
		local size = object.AbsoluteSize
		if size == nil then
			return true
		end
		return (size.X or 0) > 0 and (size.Y or 0) > 0
	end

	------------------------------------------------------------------
	-- Input simulation
	------------------------------------------------------------------

	-- VirtualInputManager clicks are offset because Roblox reports the
	-- viewport in a different space than the mouse. 58-65 works for the
	-- standard 16:9 and 16:10 Roblox window chrome.
	Util.CLICK_Y_OFFSET = 58

	-- Some executors do not expose VirtualInputManager as a global, only
	-- through GetService. Resolve it lazily so the module still loads in a
	-- plain Luau environment.
	local function inputService()
		if VirtualInputManager then
			return VirtualInputManager
		end
		return getService("VirtualInputManager")
	end

	-- Fires the click handlers the game connected to a button. This works
	-- where a VirtualInputManager click is ignored (unfocused window, a
	-- button that only answers synthetic clicks, input blocked) and needs
	-- the executor's firesignal and getconnections.
	local function fireClickHandlers(object)
		if type(firesignal) ~= "function" or type(getconnections) ~= "function" then
			return false
		end
		local function hasHandlers(signal)
			if signal == nil then
				return false
			end
			local ok, connections = pcall(getconnections, signal)
			return ok and type(connections) == "table" and #connections > 0
		end
		local ok, fired = pcall(function()
			local click = object.MouseButton1Click
			if hasHandlers(click) then
				firesignal(click)
				return true
			end
			local activated = object.Activated
			if hasHandlers(activated) then
				firesignal(activated)
				return true
			end
			local down, up = object.MouseButton1Down, object.MouseButton1Up
			if hasHandlers(down) or hasHandlers(up) then
				if hasHandlers(down) then
					firesignal(down)
				end
				if hasHandlers(up) then
					firesignal(up)
				end
				return true
			end
			return false
		end)
		return ok and fired == true
	end

	Util.click = function(object, yOffset)
		if not object then
			return false
		end
		if not isGuiObject(object) then
			return false
		end
		local isButton = false
		pcall(function()
			isButton = object:IsA("GuiButton")
		end)
		if isButton and fireClickHandlers(object) then
			return true
		end
		local vim = inputService()
		if not vim then
			return false
		end
		local position = object.AbsolutePosition
		local size = object.AbsoluteSize
		if position == nil or size == nil then
			return false
		end
		local x = (position.X or 0) + ((size.X or 0) / 2)
		local y = (position.Y or 0) + ((size.Y or 0) / 2) + (yOffset or Util.CLICK_Y_OFFSET)
		if x ~= x or y ~= y then
			return false
		end
		pcall(function()
			vim:SendMouseButtonEvent(x, y, 0, true, game, 1)
		end)
		task.wait(0.04)
		pcall(function()
			vim:SendMouseButtonEvent(x, y, 0, false, game, 1)
		end)
		return true
	end

	Util.pressKey = function(keyCode, holdTime)
		local vim = inputService()
		if not vim or keyCode == nil then
			return false
		end
		holdTime = holdTime or 0.05
		pcall(function()
			vim:SendKeyEvent(true, keyCode, false, game)
		end)
		task.wait(holdTime)
		pcall(function()
			vim:SendKeyEvent(false, keyCode, false, game)
		end)
		return true
	end

	-- The hub sets this predicate: true while its menu window is on screen,
	-- whichever interface library built it. The attack click below is
	-- skipped then, so a swing can never cancel a click on a menu button.
	Util.menuVisibleCheck = nil

	Util.isMenuVisible = function()
		local check = Util.menuVisibleCheck
		if type(check) ~= "function" then
			return false
		end
		local ok, visible = pcall(check)
		return ok and visible == true
	end

	-- True while the player holds a mouse button down.
	local function mouseButtonHeld()
		local ok, held = pcall(function()
			local userInput = game:GetService("UserInputService")
			if not userInput or type(userInput.IsMouseButtonPressed) ~= "function" then
				return false
			end
			return userInput:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
				or userInput:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
				or userInput:IsMouseButtonPressed(Enum.UserInputType.MouseButton3)
		end)
		return ok and held == true
	end

	-- Sends a left mouse click at the current mouse position. The game
	-- listens to the mouse for the blade swings, so the attack has to be
	-- simulated as well. The click is skipped while the menu window is
	-- open or a mouse button is held: a synthetic click in the middle of
	-- a real click would cancel the button press on the menu. It does not
	-- wait between the down and the up event, so a swing never stalls the
	-- frame loop.
	Util.pressMouse = function()
		if Util.isMenuVisible() or mouseButtonHeld() then
			return false
		end
		local vim = inputService()
		if not vim then
			return false
		end
		pcall(function()
			vim:SendMouseButtonEvent(0, 0, 0, true, game, 1)
			vim:SendMouseButtonEvent(0, 0, 0, false, game, 1)
		end)
		return true
	end

	------------------------------------------------------------------
	-- HTTP
	------------------------------------------------------------------

	Util.httpRequest = function(options)
		local fn = Util.requestFunc or pickRequestFunc()
		if not fn then
			return nil
		end
		Util.requestFunc = fn
		local ok, response = pcall(fn, options)
		if not ok or type(response) ~= "table" then
			return nil
		end
		return response
	end

	Util.jsonEncode = function(value)
		if not HttpService then
			return nil
		end
		local ok, encoded = pcall(function()
			return HttpService:JSONEncode(value)
		end)
		if ok then
			return encoded
		end
		return nil
	end

	Util.jsonDecode = function(text)
		if not HttpService or type(text) ~= "string" then
			return nil
		end
		local ok, decoded = pcall(function()
			return HttpService:JSONDecode(text)
		end)
		if ok then
			return decoded
		end
		return nil
	end

	------------------------------------------------------------------
	-- Services exposed for convenience
	------------------------------------------------------------------

	Util.Players = Players
	Util.RunService = RunService
	Util.LocalPlayer = Players and Players.LocalPlayer or nil

	-- Re-acquire the local player after a respawn / rejoin.
	Util.refreshLocalPlayer = function()
		if not Players then
			Util.LocalPlayer = nil
			return nil
		end
		local ok, player = pcall(function()
			return Players.LocalPlayer
		end)
		Util.LocalPlayer = (ok and player) or nil
		return Util.LocalPlayer
	end

	-- Small helper: run a function on a cadence and never overlap calls.
	Util.createLooper = function(interval, fn)
		local running = false
		return function()
			if running then
				return
			end
			running = true
			task.spawn(function()
				while true do
					local ok, err = pcall(fn)
					if not ok then
						local message = tostring(err)
						if message ~= "__mock_stop__" then
							Util.warn("loop error:", message)
						end
					end
					task.wait(interval)
				end
			end)
		end
	end

	return Util
end
