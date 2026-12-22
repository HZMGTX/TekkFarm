--[[
	AOTR Suite :: Roblox mock
	A small but complete enough mock of the Roblox api, so the real bundle
	can be executed outside of the game.

	With this the test harness runs dist\AOTR.mod.lua exactly the way the
	executor runs it, which is the only way to catch the errors that only
	show up inside Roblox.
]]

return function()
	local mock = {}

	------------------------------------------------------------------
	-- Data types
	------------------------------------------------------------------

	local UDim = {}
	UDim.__index = UDim
	function UDim.new(scale, offset)
		return setmetatable({ Scale = scale, Offset = offset }, UDim)
	end

	local UDim2 = {}
	UDim2.__index = UDim2
	function UDim2.new(xScale, xOffset, yScale, yOffset)
		return setmetatable({
			X = UDim.new(xScale, xOffset),
			Y = UDim.new(yScale, yOffset),
		}, UDim2)
	end
	function UDim2.fromOffset(x, y)
		return UDim2.new(0, x, 0, y)
	end
	function UDim2.fromScale(x, y)
		return UDim2.new(x, 0, y, 0)
	end

	local Vector2 = {}
	Vector2.__index = Vector2
	function Vector2.new(x, y)
		return setmetatable({ X = x or 0, Y = y or 0 }, Vector2)
	end

	local Vector3 = {}
	local function v3components(value)
		if type(value) == "number" then
			return value, value, value
		end
		if value == nil then
			return 0, 0, 0
		end
		local x = value.X or value.x or 0
		local y = value.Y or value.y or 0
		local z = value.Z or value.z or 0
		return x, y, z
	end
	local function v3length(value)
		local x, y, z = v3components(value)
		return math.sqrt(x * x + y * y + z * z)
	end
	function Vector3.new(x, y, z)
		return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0 }, Vector3)
	end
	Vector3.zero = Vector3.new(0, 0, 0)
	Vector3.__add = function(a, b)
		local ax, ay, az = v3components(a)
		local bx, by, bz = v3components(b)
		return Vector3.new(ax + bx, ay + by, az + bz)
	end
	Vector3.__sub = function(a, b)
		local ax, ay, az = v3components(a)
		local bx, by, bz = v3components(b)
		return Vector3.new(ax - bx, ay - by, az - bz)
	end
	Vector3.__mul = function(a, b)
		local ax, ay, az = v3components(a)
		local bx, by, bz = v3components(b)
		return Vector3.new(ax * bx, ay * by, az * bz)
	end
	Vector3.__div = function(a, b)
		local ax, ay, az = v3components(a)
		local bx, by, bz = v3components(b)
		return Vector3.new(ax / bx, ay / by, az / bz)
	end
	Vector3.__unm = function(a)
		local ax, ay, az = v3components(a)
		return Vector3.new(-ax, -ay, -az)
	end
	Vector3.__index = function(self, key)
		if key == "Magnitude" then
			return v3length(self)
		elseif key == "Unit" then
			local length = v3length(self)
			if length < 1e-9 then
				return Vector3.new(0, 0, 0)
			end
			local x, y, z = v3components(self)
			return Vector3.new(x / length, y / length, z / length)
		end
		return rawget(self, key)
	end
	function Vector3:Lerp(other, alpha)
		local ax, ay, az = v3components(self)
		local bx, by, bz = v3components(other)
		return Vector3.new(ax + (bx - ax) * alpha, ay + (by - ay) * alpha, az + (bz - az) * alpha)
	end
	function Vector3:Dot(other)
		local ax, ay, az = v3components(self)
		local bx, by, bz = v3components(other)
		return ax * bx + ay * by + az * bz
	end

	local CFrame = {}
	CFrame.__index = CFrame
	CFrame.LookVector = Vector3.new(0, 0, -1)
	CFrame.RightVector = Vector3.new(1, 0, 0)
	CFrame.UpVector = Vector3.new(0, 1, 0)
	function CFrame.new(x, y, z)
		if type(x) == "table" then
			return setmetatable({ Position = x }, CFrame)
		end
		return setmetatable({ Position = Vector3.new(x, y, z) }, CFrame)
	end
	function CFrame.lookAt(fromPos, toPos)
		return CFrame.new(fromPos)
	end
	function CFrame.getPivot()
		return CFrame.new(0, 0, 0)
	end
	function CFrame:Lerp(other, alpha)
		if type(other) ~= "table" or not other.Position or not self.Position then
			return other
		end
		local a = self.Position
		local b = other.Position
		if type(a) == "table" and type(b) == "table" then
			return CFrame.new(Vector3.new(
				(a.X or 0) + ((b.X or 0) - (a.X or 0)) * alpha,
				(a.Y or 0) + ((b.Y or 0) - (a.Y or 0)) * alpha,
				(a.Z or 0) + ((b.Z or 0) - (a.Z or 0)) * alpha
			))
		end
		return other
	end
	function CFrame:PointToWorldSpace(vector)
		return vector
	end
	function CFrame.__mul(a, b)
		if type(b) == "table" and b.Position and type(a) == "table" and a.Position then
			return CFrame.new(a.Position + b.Position)
		end
		return b
	end
	function CFrame.__add(a, b)
		if type(b) == "table" and b.Position and type(a) == "table" and a.Position then
			return CFrame.new(a.Position + b.Position)
		end
		return a
	end

	local Color3 = {}
	Color3.__index = Color3
	function Color3.new(r, g, b)
		return setmetatable({ R = r or 0, G = g or 0, B = b or 0 }, Color3)
	end
	function Color3.fromRGB(r, g, b)
		return Color3.new(r / 255, g / 255, b / 255)
	end

	------------------------------------------------------------------
	-- Enum
	------------------------------------------------------------------

	local Enum = {
		TextXAlignment = { Left = 1, Center = 2, Right = 3 },
		TextYAlignment = { Top = 1, Center = 2, Bottom = 3 },
		TextTruncate = { None = 0, AtEnd = 1, Split = 2 },
		SortOrder = { LayoutOrder = 1, Name = 2 },
		AutomaticSize = { None = 0, X = 1, Y = 2, XY = 3 },
		UserInputType = { MouseButton1 = 1, MouseMovement = 2, Keyboard = 3, MouseButton2 = 4, MouseButton3 = 5 },
		MouseBehavior = { Default = 0, LockCenter = 1, LockCurrentPosition = 2 },
		ZIndexBehavior = { Global = 0, Sibling = 1 },
		FillDirection = { Horizontal = 1, Vertical = 2 },
		HumanoidStateType = {
			Ragdoll = 1, GettingUp = 2, Landed = 3, FallingDown = 4, Freefall = 5,
			Jumping = 6, Running = 7, Swimming = 8, Climbing = 9, Dead = 10,
			Physics = 11, PlatformStanding = 12, Seated = 13,
		},
		SavedQualitySetting = { Automatic = 0, QualityLevel1 = 1, QualityLevel2 = 2, QualityLevel3 = 3 },
		EasingStyle = { Linear = 0, Sine = 1, Quad = 2, Quart = 3, Quint = 4, Exponential = 5 },
		EasingDirection = { In = 0, Out = 1, InOut = 2 },
	}

	local TweenInfo = {}
	TweenInfo.new = function(duration, style, direction)
		return { Time = duration or 0, EasingStyle = style, EasingDirection = direction }
	end

	------------------------------------------------------------------
	-- Instances
	------------------------------------------------------------------

	local HIERARCHY = {
		GuiObject = { "Frame", "TextLabel", "TextButton", "ImageLabel", "ImageButton", "TextBox", "ScrollingFrame", "ViewportFrame" },
		Frame = { "ScrollingFrame" },
		LayerCollector = { "ScreenGui", "SurfaceGui" },
		UIComponent = { "UICorner", "UIStroke", "UIPadding", "UIListLayout", "UIGridLayout", "UIScale", "UIDragDetector" },
	}

	local function classParents(className)
		local parents = {}
		for parent, children in pairs(HIERARCHY) do
			for _, child in ipairs(children) do
				if child == className then
					table.insert(parents, parent)
				end
			end
		end
		return parents
	end

	local Instance = {}
	local instanceMethods = {}

	local function newSignal()
		local signal = { connections = {} }
		function signal:Connect(callback)
			local entry = { callback = callback, connected = true }
			table.insert(self.connections, entry)
			return {
				Disconnect = function()
					if not entry.connected then
						return
					end
					entry.connected = false
					for index = #signal.connections, 1, -1 do
						if signal.connections[index] == entry then
							table.remove(signal.connections, index)
						end
					end
				end,
			}
		end
		function signal:Once(callback)
			local connection
			connection = self:Connect(function(...)
				if connection then
					connection.Disconnect()
				end
				callback(...)
			end)
			return connection
		end
		function signal:Fire(...)
			for _, entry in ipairs(table.clone(signal.connections)) do
				if entry.connected then
					pcall(entry.callback, ...)
				end
			end
		end
		return signal
	end

	local function newInstance(className, name)
		local instance = {
			ClassName = className,
			Name = name or className,
			Parent = nil,
			Attributes = {},
			Visible = true,
			Text = "",
			TextSize = 14,
			Size = UDim2.new(0, 0, 0, 0),
			Position = UDim2.new(0, 0, 0, 0),
			AnchorPoint = Vector2.new(0, 0),
			BackgroundColor3 = Color3.new(0, 0, 0),
			BackgroundTransparency = 0,
			BorderSizePixel = 0,
			TextColor3 = Color3.new(1, 1, 1),
			AbsolutePosition = Vector2.new(0, 0),
			AbsoluteSize = Vector2.new(100, 30),
			LayoutOrder = 0,
			Enabled = true,
			Active = true,
			Selected = false,
			Selectable = true,
			ZIndex = 1,
			LayoutOrder = 0,
			Image = "",
			ImageLabel = nil,
			PlaceholderText = "",
			PlaceholderColor3 = Color3.new(0.5, 0.5, 0.5),
			ClearTextOnFocus = true,
			DisplayOrder = 0,
			ResetOnSpawn = false,
			IgnoreGuiInset = false,
			AutomaticSize = Enum.AutomaticSize.None,
			CanvasSize = UDim2.new(0, 0, 0, 0),
			ScrollBarThickness = 0,
			ScrollBarImageColor3 = Color3.new(1, 1, 1),
			CornerRadius = UDim.new(0, 0),
			Thickness = 1,
			Transparency = 0,
			PaddingTop = UDim.new(0, 0),
			PaddingBottom = UDim.new(0, 0),
			PaddingLeft = UDim.new(0, 0),
			PaddingRight = UDim.new(0, 0),
			SortOrder = Enum.SortOrder.LayoutOrder,
			Health = 100,
			Value = 0,
			Offset = Vector2.new(0, 0),
			Position = Vector2.new(0, 0),
		}
		instance.Children = {}
		instance.InputBegan = newSignal()
		instance.MouseButton1Click = newSignal()
		instance.FocusLost = newSignal()
		instance.Changed = newSignal()
		instance.Destroying = newSignal()
		instance.AncestryChanged = newSignal()
		-- One signal per property, fired when the property is written.
		instance._propertySignals = {}
		instance.GetPropertyChangedSignal = function(self, name)
			local signals = rawget(self, "_propertySignals")
			local signal = signals[name]
			if not signal then
				signal = newSignal()
				signals[name] = signal
			end
			return signal
		end

		local meta = {
			__index = function(self, key)
				local method = instanceMethods[key]
				if method then
					return method
				end
				if key == "Parent" then
					return rawget(self, "_parent")
				end
				local value = rawget(self, key)
				if value ~= nil then
					return value
				end
				-- Like Roblox, a child is reachable as a field of its parent.
				local children = rawget(self, "Children")
				if children then
					for _, child in ipairs(children) do
						if child.Name == key then
							return child
						end
					end
				end
				return nil
			end,
			-- Setting the parent adds the instance to the parent, that is
			-- how Roblox behaves and the code relies on it.
			__newindex = function(self, key, value)
				if key == "Parent" then
					local previous = rawget(self, "_parent")
					if previous == value then
						return
					end
					if previous then
						for index, item in ipairs(previous.Children) do
							if item == self then
								table.remove(previous.Children, index)
								break
							end
						end
					end
					rawset(self, "_parent", value)
					if value then
						table.insert(value.Children, self)
					end
					return
				end
				local previousValue = rawget(self, key)
				rawset(self, key, value)
				if previousValue ~= value then
					local signals = rawget(self, "_propertySignals")
					local signal = signals and signals[key]
					if signal then
						signal:Fire()
					end
					local changed = rawget(self, "Changed")
					if changed then
						changed:Fire(key)
					end
				end
			end,
			__type = function()
				return "Instance"
			end,
		}
		setmetatable(instance, meta)

		instance.__typename = "Instance"

		return instance
	end
	instanceMethods.IsA = function(self, class)
		if class == self.ClassName then
			return true
		end
		for _, parent in ipairs(classParents(self.ClassName)) do
			if parent == class then
				return true
			end
		end
		return false
	end
	instanceMethods.AddChild = function(self, child)
		-- The parent assignment keeps the children list in sync.
		child.Parent = self
		return child
	end
	instanceMethods.RemoveChild = function(self, child)
		child.Parent = nil
		return child
	end
	instanceMethods.GetChildren = function(self)
		return self.Children
	end
	instanceMethods.GetDescendants = function(self)
		local result = {}
		local seen = {}
		local function walk(node, depth)
			if depth > 40 or seen[node] then
				return
			end
			seen[node] = true
			for _, child in ipairs(node.Children) do
				table.insert(result, child)
				walk(child, depth + 1)
			end
		end
		walk(self, 0)
		return result
	end
	instanceMethods.FindFirstChild = function(self, name, recursive)
		for _, child in ipairs(self.Children) do
			if child.Name == name then
				return child
			end
			if recursive then
				local found = child:FindFirstChild(name, true)
				if found then
					return found
				end
			end
		end
		return nil
	end
	instanceMethods.FindFirstChildOfClass = function(self, class)
		for _, child in ipairs(self.Children) do
			if child.ClassName == class then
				return child
			end
		end
		return nil
	end
	instanceMethods.FindFirstChildWhichIsA = function(self, class, recursive)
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
	instanceMethods.FindFirstAncestorOfClass = function(self, class)
		local parent = self.Parent
		while parent do
			if parent:IsA(class) then
				return parent
			end
			parent = parent.Parent
		end
		return nil
	end
	instanceMethods.GetAttribute = function(self, name)
		return self.Attributes[name]
	end
	instanceMethods.SetAttribute = function(self, name, value)
		self.Attributes[name] = value
	end
	instanceMethods.GetAttributes = function(self)
		return self.Attributes
	end
	instanceMethods.Destroy = function(self)
		if self.Parent then
			self.Parent:RemoveChild(self)
		end
	end
	instanceMethods.ClearAllChildren = function(self)
		self.Children = {}
	end
	instanceMethods.Clone = function(self)
		local copy = newInstance(self.ClassName)
		copy.Name = self.Name
		for key, value in pairs(self) do
			if type(value) ~= "table" or key == "Children" or key == "Attributes" then
				copy[key] = value
			end
		end
		copy.Children = {}
		return copy
	end
	instanceMethods.GetPivot = function(self)
		return CFrame.new(self.Position)
	end
	instanceMethods.WaitForChild = function(self, name, timeout)
		return self:FindFirstChild(name, true)
	end
	instanceMethods.PivotTo = function(self, cframe)
		self.Position = cframe
	end
	instanceMethods.IsDescendantOf = function(self, ancestor)
		local current = self.Parent
		while current do
			if current == ancestor then
				return true
			end
			current = current.Parent
		end
		return false
	end
	instanceMethods.ChangeState = function(self, newState)
		self._humanoidState = newState
	end
	instanceMethods.GetState = function(self)
		return self._humanoidState or 0
	end
	instanceMethods.SetStateEnabled = function(self, stateName, enabled)
		return nil
	end
	instanceMethods.TakeDamage = function(self, amount)
		self.Health = (self.Health or 100) - (amount or 0)
	end
	instanceMethods.ApplyImpulse = function(self, impulse)
		return nil
	end
	instanceMethods.GetFullName = function(self)
		local parts = { tostring(self.Name) }
		local current = self.Parent
		while current do
			table.insert(parts, 1, tostring(current.Name))
			current = current.Parent
		end
		return table.concat(parts, ".")
	end

	Instance.new = function(className, parent)
		return newInstance(className, parent)
	end

	------------------------------------------------------------------
	-- Services
	------------------------------------------------------------------

	local services = {}

	local function service(name)
		if services[name] then
			return services[name]
		end
		local instance = newInstance(name)
		services[name] = instance
		return instance
	end

	local players = service("Players")
	local localPlayer = newInstance("Player")
	localPlayer.Name = "Tester"
	localPlayer.DisplayName = "Tester"
	localPlayer.Character = newInstance("Model")
	localPlayer.Character:AddChild(newInstance("BasePart", "HumanoidRootPart"))
	localPlayer.Idled = newSignal()
	localPlayer.CharacterAdded = newSignal()
	players.LocalPlayer = localPlayer
	players.GetPlayerFromCharacter = function(_, character)
		if character == localPlayer.Character then
			return localPlayer
		end
		return nil
	end
	players.GetPlayers = function()
		return { localPlayer }
	end

	local coreGui = service("CoreGui")
	local starterGui = service("StarterGui")
	starterGui.SetCore = function() end

	local httpService = service("HttpService")
	local runService = service("RunService")
	runService.Heartbeat = newSignal()
	runService.RenderStepped = newSignal()
	runService.Stepped = newSignal()

	local tweenService = service("TweenService")
	tweenService.Create = function(_, _, _)
		return { Play = function() end, Cancel = function() end }
	end

	local userInput = service("UserInputService")
	userInput.InputBegan = newSignal()
	userInput.InputChanged = newSignal()
	userInput.InputEnded = newSignal()
	userInput.GetMouseLocation = function()
		return Vector2.new(0, 0)
	end

	local vim = service("VirtualInputManager")
	vim.SendMouseButtonEvent = function() end
	vim.SendKeyEvent = function() end

	------------------------------------------------------------------
	-- Globals
	------------------------------------------------------------------

	mock.game = {
		GameId = 4658598196,
		PlaceId = 14916516914,
		JobId = "mock",
		GetService = function(_, name)
			return service(name)
		end,
		FindFirstChild = function(_, name)
			return coreGui:FindFirstChild(name)
		end,
		-- A lot of executors block this, the interface has to survive it.
		GetObjects = function()
			return {}
		end,
		HttpGet = function()
			return ""
		end,
	}

	local camera = newInstance("Camera", "Camera")
	camera.CFrame = CFrame.new(0, 10, 24)
	camera.FieldOfView = 70
	camera.WorldToViewportPoint = function(_, position)
		return Vector3.new(100, 100, 10), true
	end
	camera.ScreenPointToRay = function(_, x, y, z)
		return { Origin = Vector3.new(x, y, z or 0), Direction = Vector3.new(0, 0, -1) }
	end
	local workspaceService = service("Workspace")
	workspaceService.CurrentCamera = camera

	mock.Instance = Instance
	mock.Enum = Enum
	mock.TweenInfo = TweenInfo
	mock.UDim = UDim
	mock.UDim2 = UDim2
	mock.Vector2 = Vector2
	mock.Vector3 = Vector3
	mock.CFrame = CFrame
	mock.Color3 = Color3
	mock.Workspace = workspaceService
	mock.Camera = camera
	mock.CoreGui = coreGui
	mock.StarterGui = starterGui
	mock.ReplicatedStorage = service("ReplicatedStorage")
	mock.services = services
	mock.newSignal = newSignal

	------------------------------------------------------------------
	-- Task
	------------------------------------------------------------------
	-- The spawned functions are queued instead of being run right away,
	-- so the test can decide when they run. A wait stops the loops after
	-- a while, that is enough to catch an error in the first iterations.

	mock.spawned = {}
	mock.waits = 0

	mock.task = {
		wait = function()
			mock.waits = mock.waits + 1
			if mock.waits > 40 then
				error("__mock_stop__", 0)
			end
		end,
		spawn = function(callback, ...)
			local arguments = { ... }
			table.insert(mock.spawned, function()
				callback(table.unpack(arguments))
			end)
		end,
		delay = function(_, callback, ...)
			local arguments = { ... }
			table.insert(mock.spawned, function()
				callback(table.unpack(arguments))
			end)
		end,
		cancel = function() end,
	}

	-- Runs the queued functions once, the endless loops stop on their own.
	mock.runSpawned = function()
		local problems = {}
		for _, callback in ipairs(mock.spawned) do
			local ok, err = pcall(callback)
			if not ok and tostring(err) ~= "__mock_stop__" then
				table.insert(problems, tostring(err))
			end
		end
		return problems
	end

	return mock
end
