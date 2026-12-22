--[[
	AOTR Suite :: FallbackUI
	A small built in interface that only uses Instance.new.

	Rayfield loads its window from a Roblox asset through
	game:GetObjects("rbxassetid://..."). A lot of mobile executors block
	that call, which is why the script showed nothing on them. This module
	implements the subset of the Rayfield API that the hub uses, so the
	same code works on every executor.

	Supported:
		Rayfield:CreateWindow(settings)
		Rayfield:Notify({Title, Content, Duration})
		window:CreateTab(name, icon)
		tab:CreateSection(name)
		tab:CreateToggle / CreateDropdown / CreateSlider / CreateInput
		tab:CreateButton / CreateParagraph
		element:Set(value) / dropdown:Refresh(options)

	Extras:
		Eight colour themes with live recolouring (Fallback.SetTheme, Fallback.NextTheme)
		Minimise, close and drag the window around
		Fullscreen button between - and X: fills the screen, press again to restore
		Resize from any edge or corner (up to the screen size), optional geometry restore
		Live search box that filters every tab (sections auto hide, match count)
		Optional hover tooltips (settings.Tooltip on a control, UiTooltips)
		Toast limit, stacked toasts and a bounded notification history
]]

return function(Ctx)
	local Util = Ctx.Util
	local Fallback = {}

	-- The colours are built through a helper so the module can also be
	-- loaded outside of Roblox, for example in the test harness.
	local function rgb(red, green, blue)
		if Color3 and Color3.fromRGB then
			return Color3.fromRGB(red, green, blue)
		end
		return { R = red / 255, G = green / 255, B = blue / 255 }
	end

	------------------------------------------------------------------
	-- Themes
	------------------------------------------------------------------

	local PALETTES = {
		Dark = {
			background = rgb(21, 22, 25),
			surface = rgb(32, 34, 38),
			surfaceAlt = rgb(44, 47, 52),
			accent = rgb(120, 170, 255),
			accentSoft = rgb(44, 62, 98),
			text = rgb(238, 239, 242),
			muted = rgb(142, 146, 154),
			border = rgb(52, 55, 62),
			danger = rgb(250, 93, 86),
			good = rgb(76, 201, 120),
		},
		Midnight = {
			background = rgb(10, 12, 26),
			surface = rgb(17, 20, 40),
			surfaceAlt = rgb(26, 30, 56),
			accent = rgb(130, 160, 255),
			accentSoft = rgb(40, 52, 110),
			text = rgb(228, 232, 248),
			muted = rgb(140, 148, 180),
			border = rgb(44, 52, 88),
			danger = rgb(255, 105, 120),
			good = rgb(110, 214, 150),
		},
		Ocean = {
			background = rgb(8, 24, 30),
			surface = rgb(13, 38, 46),
			surfaceAlt = rgb(20, 52, 62),
			accent = rgb(64, 200, 210),
			accentSoft = rgb(24, 84, 94),
			text = rgb(226, 244, 246),
			muted = rgb(136, 170, 176),
			border = rgb(36, 72, 82),
			danger = rgb(255, 120, 110),
			good = rgb(92, 214, 160),
		},
		Crimson = {
			background = rgb(24, 10, 12),
			surface = rgb(36, 16, 20),
			surfaceAlt = rgb(50, 22, 26),
			accent = rgb(255, 102, 102),
			accentSoft = rgb(104, 40, 44),
			text = rgb(246, 230, 230),
			muted = rgb(180, 140, 142),
			border = rgb(82, 42, 46),
			danger = rgb(255, 80, 80),
			good = rgb(140, 214, 130),
		},
		Forest = {
			background = rgb(10, 20, 14),
			surface = rgb(16, 32, 22),
			surfaceAlt = rgb(24, 46, 32),
			accent = rgb(104, 208, 132),
			accentSoft = rgb(38, 86, 54),
			text = rgb(228, 242, 232),
			muted = rgb(140, 170, 148),
			border = rgb(44, 76, 54),
			danger = rgb(250, 110, 100),
			good = rgb(140, 224, 150),
		},
		Neon = {
			background = rgb(12, 10, 26),
			surface = rgb(20, 16, 42),
			surfaceAlt = rgb(30, 24, 62),
			accent = rgb(255, 64, 220),
			accentSoft = rgb(92, 28, 122),
			text = rgb(240, 236, 255),
			muted = rgb(166, 152, 204),
			border = rgb(70, 46, 120),
			danger = rgb(255, 96, 120),
			good = rgb(84, 240, 196),
		},
		Amoled = {
			background = rgb(0, 0, 0),
			surface = rgb(8, 8, 8),
			surfaceAlt = rgb(20, 20, 20),
			accent = rgb(255, 255, 255),
			accentSoft = rgb(54, 54, 54),
			text = rgb(242, 242, 242),
			muted = rgb(150, 150, 150),
			border = rgb(44, 44, 44),
			danger = rgb(255, 92, 92),
			good = rgb(120, 220, 140),
		},
		Sunset = {
			background = rgb(30, 14, 10),
			surface = rgb(44, 20, 14),
			surfaceAlt = rgb(62, 30, 20),
			accent = rgb(255, 150, 70),
			accentSoft = rgb(122, 62, 30),
			text = rgb(250, 238, 226),
			muted = rgb(196, 156, 130),
			border = rgb(94, 52, 36),
			danger = rgb(255, 90, 80),
			good = rgb(150, 220, 130),
		},
	}

	Fallback.THEMES = { "Dark", "Midnight", "Ocean", "Crimson", "Forest", "Neon", "Amoled", "Sunset" }

	local THEME = {}
	local themeName = "Dark"
	-- The launcher keeps its dragged position when the menu is rebuilt.
	local lastLauncherX, lastLauncherY = 12, 130
	-- Map keyed by instance: [instance] = { [property] = role }. A map keeps
	-- the registry bounded even when a control is repainted many times
	-- (toggles used to append a fresh entry on every click).
	local themeRegistry = setmetatable({}, { __mode = "k" })

	local function resolveThemeName(name)
		if type(name) ~= "string" then
			return nil
		end
		local lowered = string.lower(name)
		for _, candidate in ipairs(Fallback.THEMES) do
			if string.lower(candidate) == lowered then
				return candidate
			end
		end
		return nil
	end

	-- Applies a theme colour to an instance and remembers it, so a later
	-- theme change recolours the live interface as well.
	local function paint(instance, property, role)
		if not instance then
			return instance
		end
		local colour = THEME[role]
		if colour ~= nil then
			pcall(function()
				instance[property] = colour
			end)
		end
		local entry = themeRegistry[instance]
		if not entry then
			entry = {}
			themeRegistry[instance] = entry
		end
		entry[property] = role
		return instance
	end

	Fallback.SetTheme = function(name)
		local resolved = resolveThemeName(name)
		if not resolved then
			return false
		end
		themeName = resolved
		local palette = PALETTES[resolved]
		for key, value in pairs(palette) do
			THEME[key] = value
		end
		for instance, properties in pairs(themeRegistry) do
			for property, role in pairs(properties) do
				local ok = pcall(function()
					instance[property] = THEME[role]
				end)
				if not ok then
					properties[property] = nil
				end
			end
		end
		return true
	end

	Fallback.NextTheme = function()
		local count = #Fallback.THEMES
		local index = 1
		for position, candidate in ipairs(Fallback.THEMES) do
			if candidate == themeName then
				index = position
				break
			end
		end
		local nextName = Fallback.THEMES[(index % count) + 1]
		Fallback.SetTheme(nextName)
		return themeName
	end

	-- Test and diagnostics helper: number of live instances tracked for
	-- live theme recolouring.
	Fallback.ThemeEntries = function()
		local count = 0
		for _ in pairs(themeRegistry) do
			count = count + 1
		end
		return count
	end

	Fallback.GetTheme = function()
		return themeName
	end

	Fallback.SetTheme("Dark")

	-- Settings are read defensively: the interface can be built before a
	-- config table exists, or from the test harness.
	local function readConfig()
		local ok, cfg = pcall(function()
			return Ctx.Config.Get()
		end)
		if ok and type(cfg) == "table" then
			return cfg
		end
		return {}
	end

	------------------------------------------------------------------
	-- Construction helpers
	------------------------------------------------------------------

	local function new(className, properties)
		local instance = Instance.new(className)
		for key, value in pairs(properties or {}) do
			if value ~= nil then
				instance[key] = value
			end
		end
		return instance
	end

	local function connect(signal, callback)
		if signal == nil then
			return nil
		end
		local ok, connection = pcall(function()
			if type(signal.Connect) ~= "function" then
				return nil
			end
			return signal:Connect(callback)
		end)
		if ok then
			return connection
		end
		return nil
	end

	local function corner(parent, radius)
		local c = new("UICorner", { CornerRadius = UDim.new(0, radius or 6) })
		c.Parent = parent
		return c
	end

	local function stroke(parent, role, thickness, transparency)
		local s = new("UIStroke", {
			Thickness = thickness or 1,
			Transparency = transparency or 0.6,
		})
		s.Parent = parent
		paint(s, "Color", role or "border")
		return s
	end

	local function padding(parent, top, bottom, left, right)
		local p = new("UIPadding", {
			PaddingTop = UDim.new(0, top or 6),
			PaddingBottom = UDim.new(0, bottom or 6),
			PaddingLeft = UDim.new(0, left or 8),
			PaddingRight = UDim.new(0, right or 8),
		})
		p.Parent = parent
		return p
	end

	-- Fonts are set through pcall because the test mock has no Enum.Font.
	local function setFont(instance, fontName)
		if not instance then
			return instance
		end
		pcall(function()
			instance.Font = Enum.Font[fontName]
		end)
		return instance
	end

	------------------------------------------------------------------
	-- Notify
	------------------------------------------------------------------

	local notifications = nil

	local function ensureNotifications()
		if notifications and notifications.Parent == nil then
			notifications = nil
		end
		if notifications then
			return notifications
		end
		local gui = Util.getGuiHost()
		notifications = new("ScreenGui", {
			Name = "AOTRNotifications",
			ResetOnSpawn = false,
			DisplayOrder = 1000,
			IgnoreGuiInset = false,
		})
		notifications.Parent = gui
		return notifications
	end

	local function readNumber(key, fallback, minimum, maximum)
		local value = tonumber(readConfig()[key])
		if value == nil then
			value = fallback
		end
		return math.clamp(value, minimum, maximum)
	end

	local notifyState = {
		active = {},
		history = {},
		nextId = 0,
		removed = 0,
	}

	local function layoutToasts()
		for index, entry in ipairs(notifyState.active) do
			local y = 60 + (index - 1) * 62
			pcall(function()
				entry.holder.Position = UDim2.new(0, 0, 0, y)
				entry.slot = index
			end)
		end
	end

	local function removeActive(entry)
		for index = #notifyState.active, 1, -1 do
			if notifyState.active[index] == entry then
				table.remove(notifyState.active, index)
				break
			end
		end
		pcall(function()
			entry.holder:Destroy()
		end)
		notifyState.removed = notifyState.removed + 1
		layoutToasts()
	end

	local function removeToastById(id)
		for index = #notifyState.active, 1, -1 do
			local entry = notifyState.active[index]
			if entry.id == id then
				removeActive(entry)
				return true
			end
		end
		return false
	end

	Fallback.Notify = function(_, data)
		if type(data) ~= "table" then
			data = {}
		end
		local gui = ensureNotifications()
		local duration = tonumber(data.Duration) or 4
		if duration < 0.1 then
			duration = 0.1
		end
		local now = os.clock()
		notifyState.nextId = notifyState.nextId + 1
		local id = notifyState.nextId

		local holder = new("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 60),
			Position = UDim2.new(0, 0, 0, 60),
		})
		holder.Parent = gui

		local card = new("TextLabel", {
			Text = tostring(data.Title or "") .. "\n" .. tostring(data.Content or ""),
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			Size = UDim2.new(0, 304, 0, 54),
			Position = UDim2.new(1, -330, 0, 4),
			TextWrapped = true,
		})
		card.Parent = holder
					paint(card, "BackgroundColor3", "surface")
		paint(card, "TextColor3", "text")
		corner(card, 6)
		stroke(card)

		-- Small dismiss button so a stack of toasts can be cleared by hand.
		local dismiss = new("TextButton", {
			BackgroundTransparency = 1,
			Text = "x",
			TextSize = 12,
			Size = UDim2.fromOffset(20, 20),
			Position = UDim2.new(1, -24, 0, 8),
			AutoButtonColor = false,
		})
		dismiss.Parent = holder
		paint(dismiss, "TextColor3", "muted")
		connect(dismiss.MouseButton1Click, function()
			pcall(removeToastById, id)
		end)

		local record = {
			id = id,
			title = tostring(data.Title or ""),
			content = tostring(data.Content or ""),
			duration = duration,
			at = now,
		}
		local historyLimit = math.floor(readNumber("UiNotifyHistory", 20, 0, 200))
		if historyLimit > 0 then
			table.insert(notifyState.history, 1, record)
			while #notifyState.history > historyLimit do
				table.remove(notifyState.history)
			end
		else
			notifyState.history = {}
		end

		-- Drop toasts that are already past their lifetime before adding the
		-- new one, so the visible limit and the history stay accurate.
		Fallback.PruneNotifications(now)

		local entry = { id = id, holder = holder, card = card, expiresAt = now + duration, record = record }
		table.insert(notifyState.active, entry)
		local toastLimit = math.floor(readNumber("UiToastLimit", 3, 1, 8))
		while #notifyState.active > toastLimit do
			removeActive(notifyState.active[1])
		end
		layoutToasts()

		-- The timer only removes the toast, a manual PruneNotifications call
		-- or clearNotifications works even when task timers are delayed.
		task.delay(duration, function()
			pcall(removeToastById, id)
		end)
		return record
	end

	Fallback.PruneNotifications = function(now)
		if type(now) ~= "number" then
			now = os.clock()
		end
		local removed = 0
		for index = #notifyState.active, 1, -1 do
			local entry = notifyState.active[index]
			if entry.expiresAt <= now then
				removeActive(entry)
				removed = removed + 1
			end
		end
		return removed
	end

	Fallback.notificationHistory = function(limit)
		local out = {}
		local maximum = tonumber(limit) or #notifyState.history
		for index = 1, math.min(#notifyState.history, maximum) do
			local record = notifyState.history[index]
			out[index] = {
				id = record.id,
				title = record.title,
				content = record.content,
				duration = record.duration,
				at = record.at,
			}
		end
		return out
	end

	Fallback.notificationCount = function()
		return #notifyState.active
	end

	Fallback.clearNotifications = function()
		local cleared = #notifyState.active + #notifyState.history
		for index = #notifyState.active, 1, -1 do
			local entry = notifyState.active[index]
			pcall(function()
				entry.holder:Destroy()
			end)
		end
		notifyState.active = {}
		notifyState.history = {}
		return cleared
	end

	------------------------------------------------------------------
	-- Window
	------------------------------------------------------------------

	Fallback.CreateWindow = function(_, settings)
		settings = settings or {}

		local windowConfig = readConfig()
		if windowConfig.ThemeName then
			Fallback.SetTheme(windowConfig.ThemeName)
		end

		local compactMode = windowConfig.UiCompact == true
		local setMinimized = nil
		local lastOpacity = nil
		local lastCompact = nil
		local windowConnections = {}
		local unsubscribeConfig = nil
		local rowFrames = {}
		local paragraphFrames = {}

		local function trackConnect(signal, callback)
			local connection = connect(signal, callback)
			if connection then
				table.insert(windowConnections, connection)
			end
			return connection
		end

		local function untrackConnect(connection)
			if not connection then
				return
			end
			for index = #windowConnections, 1, -1 do
				if windowConnections[index] == connection then
					table.remove(windowConnections, index)
				end
			end
			pcall(function()
				connection:Disconnect()
			end)
		end

		-- True while the left mouse button is held. A drag or resize ends on
		-- the button release; if that release is missed (the pointer left
		-- the game window) the move events must not keep resizing.
		local function leftButtonHeld(userInput)
			local ok, pressed = pcall(function()
				return userInput:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
			end)
			return not ok or pressed ~= false
		end

		local gui = Util.getGuiHost()
		local screen = new("ScreenGui", {
			Name = "AOTRSuiteUI",
			ResetOnSpawn = false,
			DisplayOrder = 999,
			IgnoreGuiInset = false,
		})
		screen.Parent = gui

		local function writeSetting(key, value)
			local ok = pcall(function()
				if Ctx.Config and type(Ctx.Config.Set) == "function" then
					Ctx.Config.Set(key, value)
				end
			end)
			return ok
		end

		local function viewportSize()
			local viewportX, viewportY = 0, 0
			pcall(function()
				local camera = workspace and workspace.CurrentCamera
				local viewport = camera and camera.ViewportSize
				if viewport then
					viewportX = tonumber(viewport.X) or 0
					viewportY = tonumber(viewport.Y) or 0
				end
			end)
			return viewportX, viewportY
		end

		local function guiInset()
			local insetX, insetY = 0, 0
			pcall(function()
				local guiService = game:GetService("GuiService")
				if guiService and type(guiService.GetGuiInset) == "function" then
					local inset = guiService:GetGuiInset()
					insetX = tonumber(inset and inset.X) or 0
					insetY = tonumber(inset and inset.Y) or 0
				end
			end)
			return insetX, insetY
		end

		-- Screen area the menu can use: the ScreenGui starts below the
		-- Roblox top bar, so the bar inset comes off the camera viewport.
		local function usableViewportSize()
			local viewportX, viewportY = viewportSize()
			if viewportX <= 0 or viewportY <= 0 then
				return 0, 0
			end
			local insetX, insetY = guiInset()
			return math.max(0, viewportX - insetX), math.max(0, viewportY - insetY)
		end

		-- The window can be made as small as 420x300 and as large as the
		-- usable screen. Without a known screen size any sane size fits.
		local MIN_WIDTH, MIN_HEIGHT = 420, 300
		local MAX_WIDTH, MAX_HEIGHT = 4000, 4000
		local function sizeLimits()
			local usableX, usableY = usableViewportSize()
			if usableX > 0 and usableY > 0 then
				return math.max(MIN_WIDTH, math.floor(usableX)), math.max(MIN_HEIGHT, math.floor(usableY))
			end
			return MAX_WIDTH, MAX_HEIGHT
		end

		local function clampGeometry(values)
			local maxWidth, maxHeight = sizeLimits()
			return {
				x = math.clamp(math.floor(values.x or 0), -4000, 4000),
				y = math.clamp(math.floor(values.y or 0), -4000, 4000),
				width = math.clamp(math.floor(values.width or 840), MIN_WIDTH, maxWidth),
				height = math.clamp(math.floor(values.height or 560), MIN_HEIGHT, maxHeight),
			}
		end

		local function parseGeometry(text)
			if type(text) ~= "string" then
				return nil
			end
			local ox, oy, width, height = string.match(text, "^%s*(%-?%d+)%s*,%s*(%-?%d+)%s*,%s*(%d+)%s*,%s*(%d+)%s*$")
			if not ox then
				return nil
			end
			return clampGeometry({ x = tonumber(ox), y = tonumber(oy), width = tonumber(width), height = tonumber(height) })
		end

		local savedGeometry = nil
		if windowConfig.UiRememberLayout == true then
			savedGeometry = parseGeometry(windowConfig.UiWindowGeometry)
		end
		local function defaultGeometry()
			local width, height = 840, 560
			-- Keep the window inside small phone screens.
			local usableX, usableY = usableViewportSize()
			if usableX > 0 and usableY > 0 then
				width = math.min(width, math.max(420, usableX - 24))
				height = math.min(height, math.max(300, usableY - 24))
			end
			return width, height
		end
		local defaultWidth, defaultHeight = defaultGeometry()
		local currentWidth = savedGeometry and savedGeometry.width or defaultWidth
		local currentHeight = savedGeometry and savedGeometry.height or defaultHeight
		local windowOffsetX = savedGeometry and savedGeometry.x or 0
		local windowOffsetY = savedGeometry and savedGeometry.y or 0
		local tooltipsEnabled = windowConfig.UiTooltips ~= false
		local headerHeight = 64
		-- The sidebar is narrower on phone-sized windows so the settings
		-- cards keep a usable width.
		local sidebarWidth = currentWidth < 600 and 128 or 176
		local minimized = false
		local fullscreen = false
		-- Windowed size and position kept while the window is fullscreen.
		local windowedGeometry = nil
		local persistGeometry = function()
			if readConfig().UiRememberLayout ~= true then
				return false
			end
			-- While fullscreen, keep the windowed size for the next launch.
			local source = fullscreen and windowedGeometry or nil
			local geometry = clampGeometry({
				x = source and source.x or windowOffsetX,
				y = source and source.y or windowOffsetY,
				width = source and source.width or currentWidth,
				height = source and source.height or currentHeight,
			})
			return writeSetting("UiWindowGeometry", string.format("%d,%d,%d,%d", geometry.x, geometry.y, geometry.width, geometry.height))
		end
		local main = new("Frame", {
			BackgroundColor3 = THEME.background,
			Size = UDim2.fromOffset(currentWidth, currentHeight),
			Position = UDim2.new(0.5, windowOffsetX, 0.5, windowOffsetY),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Active = true,
		})
		main.Parent = screen
		corner(main, 16)
		paint(main, "BackgroundColor3", "background")
		stroke(main, "border", 1, 0.5)

		-- Make sure the cursor is unlocked and visible. Games often hide the
		-- cursor or lock it to the center of the screen while a round runs.
		-- The service is resolved once, this runs on every frame while the
		-- menu is on screen.
		local cursorInput = nil
		local function freeCursor()
			if cursorInput == nil then
				local ok, service = pcall(function()
					return game:GetService("UserInputService")
				end)
				if ok and service ~= nil then
					cursorInput = service
				end
			end
			if cursorInput == nil then
				return
			end
			pcall(function()
				if cursorInput.MouseIconEnabled ~= true then
					cursorInput.MouseIconEnabled = true
				end
				if cursorInput.MouseBehavior ~= Enum.MouseBehavior.Default then
					cursorInput.MouseBehavior = Enum.MouseBehavior.Default
				end
			end)
		end

		-- Put the mouse cursor on top of the menu when it opens.
		local function moveMouseOverMenu()
			freeCursor()
			local originX, originY, sizeX, sizeY = 0, 0, 0, 0
			pcall(function()
				originX = tonumber(main.AbsolutePosition.X) or 0
				originY = tonumber(main.AbsolutePosition.Y) or 0
				sizeX = tonumber(main.AbsoluteSize.X) or 0
				sizeY = tonumber(main.AbsoluteSize.Y) or 0
			end)
			if sizeX <= 0 or sizeY <= 0 then
				return
			end
			-- AbsolutePosition leaves out the topbar inset, while the mouse
			-- API uses real screen pixels, so add the inset back.
			local insetY = 0
			pcall(function()
				local guiService = game:GetService("GuiService")
				if guiService and type(guiService.GetGuiInset) == "function" then
					local inset = guiService:GetGuiInset()
					insetY = tonumber(inset and inset.Y) or 0
				end
			end)
			local targetX = originX + sizeX / 2
			local targetY = originY + insetY + math.min(18, sizeY / 2)
			pcall(function()
				local viewportX, viewportY = viewportSize()
				if viewportX > 0 and viewportY > 0 then
					targetX = math.clamp(targetX, 0, viewportX)
					targetY = math.clamp(targetY, 0, viewportY)
				end
				if type(mousemoveabs) == "function" then
					mousemoveabs(targetX, targetY)
				elseif type(mousemoverel) == "function" then
					local current = game:GetService("UserInputService"):GetMouseLocation()
					local dx = targetX - (tonumber(current and current.X) or targetX)
					local dy = targetY - (tonumber(current and current.Y) or targetY)
					if dx ~= 0 or dy ~= 0 then
						mousemoverel(dx, dy)
					end
				end
			end)
		end

		-- The header is the drag handle. A UIDragDetector on the window itself
		-- disables every button, text box and scroll frame under it, so the drag
		-- uses input events on the title bar only.
		local titleBar = new("Frame", {
			BackgroundColor3 = THEME.background,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, headerHeight),
		})
		titleBar.Parent = main
		paint(titleBar, "BackgroundColor3", "background")

		-- "TekkFarm | Attack on Titan: Revolution" becomes a bold title and
		-- a quiet subtitle, with a small version pill next to the title.
		local windowTitle = tostring(settings.Name or "TekkFarm")
		local titleText, subtitleText = string.match(windowTitle, "^%s*(.-)%s*|%s*(.-)%s*$")
		if not titleText or titleText == "" then
			titleText = "TekkFarm"
			subtitleText = "Attack on Titan: Revolution"
		end

		local title = new("TextLabel", {
			BackgroundTransparency = 1,
			Text = titleText,
			TextSize = 21,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Size = UDim2.fromOffset(104, 28),
			Position = UDim2.fromOffset(20, 8),
		})
		title.Parent = main
		setFont(title, "GothamBold")
		paint(title, "TextColor3", "text")

		local subtitle = new("TextLabel", {
			BackgroundTransparency = 1,
			Text = subtitleText or "",
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Size = UDim2.new(1, -360, 0, 16),
			Position = UDim2.fromOffset(20, 37),
		})
		subtitle.Parent = main
		paint(subtitle, "TextColor3", "muted")

		local version = "2.4.3"
		pcall(function()
			if Ctx.Core and Ctx.Core.VERSION then
				version = tostring(Ctx.Core.VERSION)
			end
		end)
		local versionBadge = new("TextLabel", {
			BackgroundColor3 = THEME.surfaceAlt,
			Text = "v" .. version,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Center,
			Size = UDim2.fromOffset(54, 22),
			Position = UDim2.fromOffset(130, 11),
		})
		versionBadge.Parent = main
		setFont(versionBadge, "GothamMedium")
		paint(versionBadge, "BackgroundColor3", "surfaceAlt")
		paint(versionBadge, "TextColor3", "muted")
		corner(versionBadge, 11)

		local dragActive = false
		local lastTitleTap = 0
		local function dragLimits()
			local viewportX, viewportY = viewportSize()
			if viewportX <= 0 or viewportY <= 0 then
				return -4000, 4000, -4000, 4000
			end
			-- Keep a strip of the window and the title bar on screen.
			local limitX = math.max(80, viewportX / 2 + currentWidth / 2 - 80)
			local minY = currentHeight / 2 - viewportY / 2 - headerHeight + 20
			local maxY = currentHeight / 2 + viewportY / 2 - 44
			return -limitX, limitX, minY, maxY
		end
		local function startDrag(input)
			if fullscreen or dragActive or not input or not input.UserInputType then
				return
			end
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end
			-- Double click the title bar to bring the window back to the center.
			local now = os.clock()
			if now - lastTitleTap < 0.35 then
				lastTitleTap = 0
				windowOffsetX = 0
				windowOffsetY = 0
				main.Position = UDim2.new(0.5, 0, 0.5, 0)
				persistGeometry()
				return
			end
			lastTitleTap = now
			dragActive = true
			local dragging, startInput, startPos = true, input.Position, main.Position
			local userInput = game:GetService("UserInputService")
			local moveConnection, endConnection
			moveConnection = trackConnect(userInput.InputChanged, function(move)
				if dragging and move and move.Position then
					-- Touch drags end with their own release events; only the mouse
					-- can miss its release when the pointer leaves the window.
					if move.UserInputType == Enum.UserInputType.MouseMovement and not leftButtonHeld(userInput) then
						dragging = false
						dragActive = false
						untrackConnect(moveConnection)
						untrackConnect(endConnection)
						persistGeometry()
						return
					end
					local okDelta, dx, dy = pcall(function()
						return move.Position.X - startInput.X, move.Position.Y - startInput.Y
					end)
					if okDelta then
						local minX, maxX, minY, maxY = dragLimits()
						windowOffsetX = math.clamp((startPos.X.Offset or 0) + dx, minX, maxX)
						windowOffsetY = math.clamp((startPos.Y.Offset or 0) + dy, minY, maxY)
						main.Position = UDim2.new(startPos.X.Scale, windowOffsetX, startPos.Y.Scale, windowOffsetY)
					end
				end
			end)
			endConnection = trackConnect(userInput.InputEnded, function(endInput)
				if endInput and endInput.UserInputType == input.UserInputType then
					dragging = false
					dragActive = false
					untrackConnect(moveConnection)
					untrackConnect(endConnection)
					persistGeometry()
				end
			end)
		end
		connect(titleBar.InputBegan, startDrag)
		connect(title.InputBegan, startDrag)

		-- Window controls: minimise, fullscreen (the button between - and
		-- X), and close. Flat icons like a desktop window.
		local minimizeButton = new("TextButton", {
			BackgroundTransparency = 1,
			Text = "-",
			TextSize = 18,
			Size = UDim2.fromOffset(28, 28),
			Position = UDim2.new(1, -102, 0, 18),
			AutoButtonColor = false,
		})
		minimizeButton.Parent = main
		setFont(minimizeButton, "GothamMedium")
		paint(minimizeButton, "TextColor3", "muted")

		local fullscreenButton = new("TextButton", {
			BackgroundTransparency = 1,
			Text = "",
			Size = UDim2.fromOffset(28, 28),
			Position = UDim2.new(1, -70, 0, 18),
			AutoButtonColor = false,
		})
		fullscreenButton.Parent = main
		-- Windowed: one square outline (press to go fullscreen).
		local maximizeIcon = new("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(12, 12),
			Position = UDim2.new(0.5, 0, 0.5, 0),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Active = false,
		})
		maximizeIcon.Parent = fullscreenButton
		stroke(maximizeIcon, "muted", 1.5, 0.2)
		corner(maximizeIcon, 2)
		-- Fullscreen: a square with the corner of a second square behind it
		-- (press to go back to the window size).
		local restoreIcon = new("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 1),
			Visible = false,
			Active = false,
		})
		restoreIcon.Parent = fullscreenButton
		local restoreTop = new("Frame", {
			BackgroundColor3 = THEME.muted,
			BorderSizePixel = 0,
			Size = UDim2.fromOffset(9, 1.5),
			Position = UDim2.fromOffset(7, 7),
			Active = false,
		})
		restoreTop.Parent = restoreIcon
		paint(restoreTop, "BackgroundColor3", "muted")
		local restoreSide = new("Frame", {
			BackgroundColor3 = THEME.muted,
			BorderSizePixel = 0,
			Size = UDim2.fromOffset(1.5, 9),
			Position = UDim2.fromOffset(7, 7),
			Active = false,
		})
		restoreSide.Parent = restoreIcon
		paint(restoreSide, "BackgroundColor3", "muted")
		local restoreFront = new("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromOffset(9, 9),
			Position = UDim2.fromOffset(11, 11),
			Active = false,
		})
		restoreFront.Parent = restoreIcon
		stroke(restoreFront, "muted", 1.5, 0.2)
		corner(restoreFront, 2)

		local close = new("TextButton", {
			BackgroundTransparency = 1,
			Text = "X",
			TextSize = 15,
			Size = UDim2.fromOffset(28, 28),
			Position = UDim2.new(1, -38, 0, 18),
			AutoButtonColor = false,
		})
		close.Parent = main
		setFont(close, "GothamMedium")
		paint(close, "TextColor3", "muted")

		-- Narrow windows (phones) hide the version pill so the title and the
		-- search box never overlap.
		local function updateHeaderLayout()
			versionBadge.Visible = currentWidth >= 560
		end
		pcall(function()
			trackConnect(main:GetPropertyChangedSignal("Size"), updateHeaderLayout)
		end)
		updateHeaderLayout()

		-- Launcher: the X button hides the window but keeps this small
		-- button on screen. Mobile players have no ToggleUI key, so this
		-- is the only way back to the menu.
		local launcherX, launcherY = lastLauncherX, lastLauncherY
		do
			local viewportX, viewportY = viewportSize()
			if viewportX > 0 and viewportY > 0 then
				launcherX = math.clamp(launcherX, 0, math.max(0, viewportX - 120))
				launcherY = math.clamp(launcherY, 0, math.max(0, viewportY - 40))
			end
		end
		local launcher = new("TextButton", {
			BackgroundColor3 = THEME.accentSoft,
			Text = "TekkFarm Menu",
			TextSize = 13,
			Size = UDim2.fromOffset(112, 32),
			Position = UDim2.fromOffset(launcherX, launcherY),
			AutoButtonColor = false,
			Visible = false,
			ZIndex = 20,
		})
		launcher.Parent = screen
		paint(launcher, "BackgroundColor3", "accentSoft")
		paint(launcher, "TextColor3", "text")
		setFont(launcher, "GothamMedium")
		corner(launcher, 16)
		stroke(launcher, "border", 1, 0.3)

		-- The launcher can be dragged out of the way of the game HUD.
		local launcherMoved = false
		connect(launcher.InputBegan, function(input)
			if not input or not input.UserInputType or not input.Position then
				return
			end
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end
			local startX, startY = input.Position.X, input.Position.Y
			local baseX, baseY = launcherX, launcherY
			launcherMoved = false
			local userInput = game:GetService("UserInputService")
			local moveConnection, endConnection
			moveConnection = trackConnect(userInput.InputChanged, function(move)
				if not move or not move.Position then
					return
				end
				if move.UserInputType ~= Enum.UserInputType.MouseMovement and move.UserInputType ~= Enum.UserInputType.Touch then
					return
				end
				if move.UserInputType == Enum.UserInputType.MouseMovement and not leftButtonHeld(userInput) then
					untrackConnect(moveConnection)
					untrackConnect(endConnection)
					return
				end
				local okDelta, dx, dy = pcall(function()
					return move.Position.X - startX, move.Position.Y - startY
				end)
				if not okDelta then
					return
				end
				if not launcherMoved and (math.abs(dx) > 6 or math.abs(dy) > 6) then
					launcherMoved = true
				end
				if launcherMoved then
					local viewportX, viewportY = viewportSize()
					local maxX = viewportX > 0 and math.max(0, viewportX - 120) or 4000
					local maxY = viewportY > 0 and math.max(0, viewportY - 40) or 4000
					launcherX = math.clamp(baseX + dx, 0, maxX)
					launcherY = math.clamp(baseY + dy, 0, maxY)
					lastLauncherX, lastLauncherY = launcherX, launcherY
					launcher.Position = UDim2.fromOffset(launcherX, launcherY)
				end
			end)
			endConnection = trackConnect(userInput.InputEnded, function(endInput)
				if endInput and endInput.UserInputType == input.UserInputType then
					untrackConnect(moveConnection)
					untrackConnect(endConnection)
				end
			end)
		end)

		-- Live search box
		local searchQuery = ""
		local searchBox = new("TextBox", {
			BackgroundColor3 = THEME.surfaceAlt,
			Text = "",
			PlaceholderText = "Search settings...",
			PlaceholderColor3 = THEME.muted,
			TextSize = 13,
			ClearTextOnFocus = false,
			Size = UDim2.fromOffset(150, 28),
			Position = UDim2.new(1, -262, 0, 18),
		})
		searchBox.Parent = main
		paint(searchBox, "BackgroundColor3", "surfaceAlt")
		paint(searchBox, "TextColor3", "text")
		paint(searchBox, "PlaceholderColor3", "muted")
		corner(searchBox, 8)
		stroke(searchBox, "border", 1, 0.7)

		local clearSearchButton = new("TextButton", {
			BackgroundTransparency = 1,
			Text = "x",
			TextSize = 12,
			Size = UDim2.fromOffset(22, 24),
			Position = UDim2.new(1, -136, 0, 20),
			AutoButtonColor = false,
			Visible = false,
		})
		clearSearchButton.Parent = main
		paint(clearSearchButton, "TextColor3", "muted")

		local searchResultLabel = new("TextLabel", {
			BackgroundTransparency = 1,
			Text = "",
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Right,
			Size = UDim2.fromOffset(48, 24),
			Position = UDim2.new(1, -318, 0, 20),
		})
		searchResultLabel.Parent = main
		paint(searchResultLabel, "TextColor3", "muted")

		-- Tooltip shared by every control that asks for one.
		local tooltip = new("TextLabel", {
			BackgroundColor3 = THEME.surfaceAlt,
			Text = "",
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			TextWrapped = true,
			Visible = false,
			Size = UDim2.fromOffset(200, 20),
			ZIndex = 50,
		})
		tooltip.Parent = main
		paint(tooltip, "BackgroundColor3", "surfaceAlt")
		paint(tooltip, "TextColor3", "text")
		corner(tooltip, 8)
		stroke(tooltip, "border", 1, 0.3)

		local tooltipText = ""
		local function showTooltip(text, x, y)
			text = tostring(text or "")
			if text == "" then
				return false
			end
			local ok = pcall(function()
				local lineCount = 1
				for _ in string.gmatch(text, "\n") do
					lineCount = lineCount + 1
				end
				local longest = 0
				for line in string.gmatch(text, "[^\n]+") do
					longest = math.max(longest, #line)
				end
				local width = math.clamp(longest * 6 + 16, 90, 260)
				local height = math.max(20, lineCount * 15 + 6)
				local px = math.clamp((tonumber(x) or 8) + 8, 4, math.max(4, currentWidth - width - 4))
				local py = math.clamp((tonumber(y) or headerHeight) - height - 4, headerHeight, math.max(headerHeight, currentHeight - height - 4))
				tooltip.Size = UDim2.fromOffset(width, height)
				tooltip.Position = UDim2.fromOffset(px, py)
				tooltip.Text = " " .. text
				tooltip.Visible = true
				tooltipText = text
			end)
			return ok
		end

		local function hideTooltip()
			tooltipText = ""
			pcall(function()
				tooltip.Visible = false
			end)
		end

		local function attachTooltip(frame, text)
			if not text or text == "" then
				return
			end
			if frame.MouseEnter then
				trackConnect(frame.MouseEnter, function()
					if not tooltipsEnabled then
						return
					end
					local x, y = 8, headerHeight
					pcall(function()
						x = frame.AbsolutePosition.X - main.AbsolutePosition.X
						y = frame.AbsolutePosition.Y - main.AbsolutePosition.Y
					end)
					showTooltip(text, x, y)
				end)
			end
			if frame.MouseLeave then
				trackConnect(frame.MouseLeave, function()
					hideTooltip()
				end)
			end
		end

		-- Dropdown list popup shared by every dropdown.
		local dropdownPopup = nil
		local dropdownPopupFor = nil
		local dropdownAnchor = nil
		local function closeDropdownPopup()
			if dropdownPopup then
				pcall(function()
					dropdownPopup:Destroy()
				end)
			end
			dropdownPopup = nil
			dropdownPopupFor = nil
			dropdownAnchor = nil
		end
		local function openDropdownPopup(anchor, options, currentOption, onSelect, ownerToken)
			closeDropdownPopup()
			local rowHeight = 30
			local width = 170
			local height = math.min(#options * rowHeight + 10, 280)
			local x, y = 8, headerHeight + 4
			pcall(function()
				if anchor and anchor.AbsolutePosition and main.AbsolutePosition then
					x = anchor.AbsolutePosition.X - main.AbsolutePosition.X
					y = anchor.AbsolutePosition.Y - main.AbsolutePosition.Y + ((anchor.AbsoluteSize and anchor.AbsoluteSize.Y) or 24) + 2
					if anchor.AbsoluteSize and anchor.AbsoluteSize.X and anchor.AbsoluteSize.X > width then
						width = anchor.AbsoluteSize.X
					end
				end
			end)
			width = math.clamp(width, 150, math.max(150, currentWidth - 16))
			x = math.clamp(x, 8, math.max(8, currentWidth - width - 8))
			if y + height > currentHeight - 8 then
				y = math.max(headerHeight + 4, y - height - 30)
			end
			local popup = new("ScrollingFrame", {
				BackgroundColor3 = THEME.surfaceAlt,
				BorderSizePixel = 0,
				Size = UDim2.fromOffset(width, height),
				Position = UDim2.fromOffset(x, y),
				CanvasSize = UDim2.new(0, 0, 0, 0),
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
				ScrollBarThickness = 3,
				ZIndex = 400,
				Visible = true,
			})
			popup.Parent = main
			paint(popup, "BackgroundColor3", "surfaceAlt")
			corner(popup, 10)
			stroke(popup, "border", 1, 0.2)
			local layout = new("UIListLayout", {
				Padding = UDim.new(0, 2),
				SortOrder = Enum.SortOrder.LayoutOrder,
			})
			layout.Parent = popup
			padding(popup, 5, 5, 5, 5)
			for index, option in ipairs(options) do
				local selected = option == currentOption
				local item = new("TextButton", {
					BackgroundColor3 = selected and THEME.accentSoft or THEME.surfaceAlt,
					Text = tostring(option),
					TextSize = 13,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
					Size = UDim2.new(1, -6, 0, rowHeight - 2),
					AutoButtonColor = false,
					LayoutOrder = index,
					ZIndex = 401,
				})
				item.Parent = popup
				paint(item, "BackgroundColor3", selected and "accentSoft" or "surfaceAlt")
				paint(item, "TextColor3", "text")
				corner(item, 6)
				padding(item, 0, 0, 8, 6)
				connect(item.MouseButton1Click, function()
					closeDropdownPopup()
					if type(onSelect) == "function" then
						onSelect(option)
					end
				end)
			end
			dropdownPopup = popup
			dropdownPopupFor = ownerToken
			dropdownAnchor = anchor
		end

		local function pointInside(gui, position)
			if not gui or not position then
				return false
			end
			local ok, hit = pcall(function()
				local gx, gy = gui.AbsolutePosition.X, gui.AbsolutePosition.Y
				local sx = (gui.AbsoluteSize and gui.AbsoluteSize.X) or 0
				local sy = (gui.AbsoluteSize and gui.AbsoluteSize.Y) or 0
				return position.X >= gx and position.X <= gx + sx and position.Y >= gy and position.Y <= gy + sy
			end)
			return ok and hit == true
		end

		-- Any click outside the list closes it. Keyboard presses also close
		-- it, which makes Escape work as expected.
		pcall(function()
			local userInput = game:GetService("UserInputService")
			if userInput and userInput.InputBegan then
				trackConnect(userInput.InputBegan, function(input)
					if dropdownPopup == nil or not input or input.Position == nil then
						return
					end
					if not pointInside(dropdownPopup, input.Position) and not pointInside(dropdownAnchor, input.Position) then
						closeDropdownPopup()
					end
				end)
			end
		end)

		local onSearchChanged = nil
		-- Escape clears the search box while it is focused.
		pcall(function()
			local userInput = game:GetService("UserInputService")
			if not (userInput and userInput.InputBegan) then
				return
			end
			trackConnect(userInput.InputBegan, function(input)
				if not input or input.KeyCode == nil or searchQuery == "" then
					return
				end
				local okKey, keyName = pcall(function()
					return input.KeyCode.Name
				end)
				if not okKey or keyName ~= "Escape" then
					return
				end
				local focused = nil
				if type(userInput.GetFocusedTextBox) == "function" then
					local okFocus, box = pcall(function()
						return userInput:GetFocusedTextBox()
					end)
					if okFocus then
						focused = box
					end
				end
				if focused == searchBox and type(onSearchChanged) == "function" then
					searchBox.Text = ""
					onSearchChanged()
				end
			end)
		end)

		-- Sidebar: grouped tabs on the window colour, scrollable so every
		-- tab stays reachable.
		local sidebar = new("ScrollingFrame", {
			BackgroundColor3 = THEME.background,
			Size = UDim2.new(0, sidebarWidth, 1, -headerHeight),
			Position = UDim2.fromOffset(0, headerHeight),
			BorderSizePixel = 0,
			CanvasSize = UDim2.new(0, 0, 0, 0),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollBarThickness = 2,
			ScrollBarImageTransparency = 0.7,
		})
		sidebar.Parent = main
		paint(sidebar, "BackgroundColor3", "background")
		corner(sidebar, 0)

		local sidebarList = new("UIListLayout", {
			Padding = UDim.new(0, 2),
			SortOrder = Enum.SortOrder.LayoutOrder,
		})
		sidebarList.Parent = sidebar
		padding(sidebar, 12, 14, 8, 8)

		-- Content area, each page is its own scrolling frame.
		local content = new("Frame", {
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Size = UDim2.new(1, -sidebarWidth, 1, -headerHeight),
			Position = UDim2.fromOffset(sidebarWidth, headerHeight),
		})
		content.Parent = main

		-- The sidebar is narrower on phone-sized windows. The window can be
		-- resized at any time, so the split follows the current width.
		local function updateSidebarLayout()
			local wanted = currentWidth < 600 and 128 or 176
			if wanted == sidebarWidth then
				return
			end
			sidebarWidth = wanted
			pcall(function()
				sidebar.Size = UDim2.new(0, sidebarWidth, 1, -headerHeight)
				content.Size = UDim2.new(1, -sidebarWidth, 1, -headerHeight)
				content.Position = UDim2.fromOffset(sidebarWidth, headerHeight)
			end)
		end
		pcall(function()
			trackConnect(main:GetPropertyChangedSignal("Size"), updateSidebarLayout)
		end)
		updateSidebarLayout()

		-- Resize grip in the bottom right corner plus invisible handles on
		-- every edge and the other corners, so the window can be resized
		-- from any side.
		local grip = new("TextButton", {
			BackgroundColor3 = THEME.surfaceAlt,
			Text = "//",
			TextSize = 10,
			-- Covers the whole bottom right corner so the grip is the only
			-- resize target there.
			Size = UDim2.fromOffset(22, 22),
			Position = UDim2.new(1, -22, 1, -22),
			AutoButtonColor = false,
			ZIndex = 5,
		})
		grip.Parent = main
		paint(grip, "BackgroundColor3", "surfaceAlt")
		paint(grip, "TextColor3", "muted")
		corner(grip, 4)

		local resizeHandles = {}
		local function addResizeHandle(name, mode, position, size)
			local handle = new("Frame", {
				Name = name,
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				Position = position,
				Size = size,
				Active = true,
				ZIndex = 6,
			})
			handle.Parent = main
			table.insert(resizeHandles, { handle = handle, mode = mode })
			return handle
		end
		local RESIZE_EDGE = 10
		local RESIZE_CORNER = 16
		local RESIZE_GRIP = 22
		-- The edge strips, the corner handles and the bottom right grip cover
		-- separate parts of the border, so each pointer position maps to
		-- exactly one resize direction.
		addResizeHandle("ResizeEast", "e", UDim2.new(1, -RESIZE_EDGE, 0, RESIZE_CORNER), UDim2.new(0, RESIZE_EDGE, 1, -(RESIZE_CORNER + RESIZE_GRIP)))
		addResizeHandle("ResizeWest", "w", UDim2.new(0, 0, 0, RESIZE_CORNER), UDim2.new(0, RESIZE_EDGE, 1, -(RESIZE_CORNER * 2)))
		addResizeHandle("ResizeSouth", "s", UDim2.new(0, RESIZE_CORNER, 1, -RESIZE_EDGE), UDim2.new(1, -(RESIZE_CORNER + RESIZE_GRIP), 0, RESIZE_EDGE))
		addResizeHandle("ResizeNorth", "n", UDim2.new(0, RESIZE_CORNER, 0, 0), UDim2.new(1, -(RESIZE_CORNER * 2), 0, RESIZE_EDGE))
		addResizeHandle("ResizeNorthWest", "nw", UDim2.new(0, 0, 0, 0), UDim2.fromOffset(RESIZE_CORNER, RESIZE_CORNER))
		addResizeHandle("ResizeNorthEast", "ne", UDim2.new(1, -RESIZE_CORNER, 0, 0), UDim2.fromOffset(RESIZE_CORNER, RESIZE_CORNER))
		addResizeHandle("ResizeSouthWest", "sw", UDim2.new(0, 0, 1, -RESIZE_CORNER), UDim2.fromOffset(RESIZE_CORNER, RESIZE_CORNER))
		-- The visible grip is the south-east handle.
		table.insert(resizeHandles, { handle = grip, mode = "se" })

		local resizing = false
		local resizeMode = nil
		local resizeStart = nil
		local resizeFrom = nil
		local function beginResize(mode, input)
			if not input or not input.UserInputType or not input.Position then
				return
			end
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end
			if fullscreen or minimized then
				return
			end
			resizing = true
			resizeMode = mode
			resizeStart = input.Position
			resizeFrom = { x = windowOffsetX, y = windowOffsetY, width = currentWidth, height = currentHeight }
		end
		for index = 1, #resizeHandles do
			local entry = resizeHandles[index]
			connect(entry.handle.InputBegan, function(input)
				beginResize(entry.mode, input)
			end)
		end
		do
			local userInput = game:GetService("UserInputService")
			trackConnect(userInput.InputChanged, function(input)
				if not (resizing and input and input.Position) then
					return
				end
				if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then
					return
				end
				if input.UserInputType == Enum.UserInputType.MouseMovement and not leftButtonHeld(userInput) then
					resizing = false
					resizeMode = nil
					persistGeometry()
					return
				end
				local okDelta, dx, dy = pcall(function()
					return input.Position.X - resizeStart.X, input.Position.Y - resizeStart.Y
				end)
				if not okDelta then
					return
				end
				local maxWidth, maxHeight = sizeLimits()
				local width, height = resizeFrom.width, resizeFrom.height
				local offsetX, offsetY = resizeFrom.x, resizeFrom.y
				local mode = resizeMode or ""
				-- The opposite edge stays in place: the frame is anchored at
				-- its center, so a left or top resize also moves the center.
				if string.find(mode, "e", 1, true) then
					width = math.clamp(resizeFrom.width + dx, MIN_WIDTH, maxWidth)
					offsetX = resizeFrom.x + (width - resizeFrom.width) / 2
				elseif string.find(mode, "w", 1, true) then
					width = math.clamp(resizeFrom.width - dx, MIN_WIDTH, maxWidth)
					offsetX = resizeFrom.x + (resizeFrom.width - width) / 2
				end
				if string.find(mode, "s", 1, true) then
					height = math.clamp(resizeFrom.height + dy, MIN_HEIGHT, maxHeight)
					offsetY = resizeFrom.y + (height - resizeFrom.height) / 2
				elseif string.find(mode, "n", 1, true) then
					height = math.clamp(resizeFrom.height - dy, MIN_HEIGHT, maxHeight)
					offsetY = resizeFrom.y + (resizeFrom.height - height) / 2
				end
				currentWidth, currentHeight = math.floor(width), math.floor(height)
				windowOffsetX, windowOffsetY = math.floor(offsetX), math.floor(offsetY)
				main.Size = UDim2.fromOffset(currentWidth, currentHeight)
				main.Position = UDim2.new(0.5, windowOffsetX, 0.5, windowOffsetY)
			end)
			trackConnect(userInput.InputEnded, function(input)
				if resizing and input and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
					resizing = false
					resizeMode = nil
					persistGeometry()
				end
			end)
		end

		------------------------------------------------------------------
		-- Tab handling and search
		------------------------------------------------------------------
		local tabs = {}
		local activeTab = nil
		local showTab = nil
		local searchStats = { query = "", matches = 0, total = 0, tabs = {}, activeTab = nil, hint = "" }

		local function ensureEmptyLabel(tab)
			if tab.emptyLabel then
				return tab.emptyLabel
			end
			local label = new("TextLabel", {
				BackgroundTransparency = 1,
				Text = "No controls match your search.",
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				Size = UDim2.new(1, -8, 0, 20),
				Visible = false,
			})
			label.Parent = tab.page
			label.LayoutOrder = 100000
			paint(label, "TextColor3", "muted")
			tab.emptyLabel = label
			-- Second line that points at the tabs that do have hits. It is a
			-- button: one tap jumps to the first tab with matches.
			local hint = new("TextButton", {
				BackgroundTransparency = 1,
				Text = "",
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextWrapped = true,
				AutomaticSize = Enum.AutomaticSize.Y,
				Size = UDim2.new(1, -8, 0, 20),
				Visible = false,
				AutoButtonColor = false,
				LayoutOrder = 100001,
			})
			hint.Parent = tab.page
			-- Padding lifts the touch target to about 24px on phones.
			padding(hint, 4, 4, 0, 0)
			paint(hint, "TextColor3", "accent")
			tab.hintLabel = hint
			connect(hint.MouseButton1Click, function()
				if type(showTab) ~= "function" then
					return
				end
				for index = 1, #tabs do
					local candidate = tabs[index]
					if candidate ~= activeTab and (candidate.matches or 0) > 0 then
						showTab(candidate)
						return
					end
				end
			end)
			return label
		end

		local function applyFilter(tab, tokens, showEmpty)
			if not tab then
				return 0, 0
			end
			local filtering = #tokens > 0
			local matches = 0
			local total = #tab.rows
			local sections = tab.sections or {}
			for index = 1, #sections do
				sections[index].matches = 0
			end
			-- Direct property writes keep typing in the search box smooth on
			-- phones: 380 rows are filtered on every keystroke.
			for index = 1, #tab.rows do
				local row = tab.rows[index]
				local matched = true
				if filtering then
					-- Every word must appear somewhere in the row, in any order.
					for tokenIndex = 1, #tokens do
						if string.find(row.searchText, tokens[tokenIndex], 1, true) == nil then
							matched = false
							break
						end
					end
				end
				local hiddenByCollapse = not filtering and row.section ~= nil and row.section.collapsed == true
				if matched then
					matches = matches + 1
					if row.section then
						row.section.matches = (row.section.matches or 0) + 1
					end
				end
				local frame = row.frame
				if frame then
					frame.Visible = matched and not hiddenByCollapse
				end
			end
			for index = 1, #sections do
				local section = sections[index]
				local sectionVisible = not filtering or (section.matches or 0) > 0
				if section.label then
					section.label.Visible = sectionVisible
				end
				if section.header then
					section.header.Visible = sectionVisible
				end
				if section.toggle then
					section.toggle.Visible = sectionVisible and not filtering
				end
			end
			if filtering and showEmpty then
				local emptyLabel = ensureEmptyLabel(tab)
				emptyLabel.Visible = matches == 0
			elseif tab.emptyLabel then
				tab.emptyLabel.Visible = false
			end
			if tab.hintLabel then
				tab.hintLabel.Visible = false
			end
			return matches, total
		end

		local function applyAllFilters(query)
			local raw = tostring(query or "")
			local lowered = string.lower(raw)
			local tokens = {}
			for token in string.gmatch(lowered, "%S+") do
				table.insert(tokens, token)
			end
			local filtering = #tokens > 0
			local matches, total = 0, 0
			searchStats.tabs = {}
			for index = 1, #tabs do
				local tab = tabs[index]
				local tabMatches, tabTotal = applyFilter(tab, tokens, tab == activeTab)
				tab.matches = tabMatches
				matches = matches + tabMatches
				total = total + tabTotal
				searchStats.tabs[tab.baseName] = tabMatches
				-- Show the hit count on each tab while a search is active,
				-- so settings in other tabs are easy to find.
				local badge = tab.baseName
				if filtering and tabMatches > 0 then
					badge = tab.baseName .. " (" .. tostring(tabMatches) .. ")"
				end
				if tab.button.Text ~= badge then
					tab.button.Text = badge
				end
				if tab == activeTab then
					paint(tab.button, "TextColor3", "text")
				elseif filtering and tabMatches > 0 then
					paint(tab.button, "TextColor3", "accent")
				else
					paint(tab.button, "TextColor3", "muted")
				end
			end
			local hintText = ""
			if filtering and activeTab then
				local others = {}
				for index = 1, #tabs do
					local tab = tabs[index]
					if tab ~= activeTab and (tab.matches or 0) > 0 then
						table.insert(others, tab.baseName .. " (" .. tostring(tab.matches) .. ")")
					end
				end
				if (activeTab.matches or 0) == 0 and #others > 0 then
					hintText = "Other tabs: " .. table.concat(others, ", ")
				end
				if activeTab.hintLabel then
					activeTab.hintLabel.Visible = hintText ~= ""
					activeTab.hintLabel.Text = hintText
				end
			end
			searchStats.query = raw
			searchStats.matches = matches
			searchStats.total = total
			searchStats.activeTab = activeTab and activeTab.baseName or nil
			searchStats.hint = hintText
			searchResultLabel.Text = filtering and (tostring(matches) .. "/" .. tostring(total)) or ""
			paint(searchResultLabel, "TextColor3", (filtering and matches == 0) and "danger" or "muted")
			clearSearchButton.Visible = raw ~= "" and not minimized
			return matches, total
		end

		showTab = function(tab)
			if activeTab then
				activeTab.page.Visible = false
				paint(activeTab.button, "BackgroundColor3", "background")
				paint(activeTab.button, "TextColor3", "muted")
			end
			activeTab = tab
			tab.page.Visible = true
			paint(tab.button, "BackgroundColor3", "accentSoft")
			paint(tab.button, "TextColor3", "text")
			closeDropdownPopup()
			hideTooltip()
			applyAllFilters(searchQuery)
		end

		local window = {}
		local destroyed = false

		local function safeDestroy()
			if destroyed then
				return false
			end
			destroyed = true
			-- The resize and drag listeners sit on the global UserInputService,
			-- so they must be disconnected explicitly; destroying the screen is
			-- not enough to release them.
			for _, connection in ipairs(windowConnections) do
				pcall(function()
					connection:Disconnect()
				end)
			end
			windowConnections = {}
			if type(unsubscribeConfig) == "function" then
				pcall(unsubscribeConfig)
				unsubscribeConfig = nil
			end
			closeDropdownPopup()
			hideTooltip()
			-- Drop theme entries that point into this window so the theme
			-- registry does not grow with every rebuilt interface.
			for instance in pairs(themeRegistry) do
				local inside = false
				pcall(function()
					inside = instance == screen or (type(instance.IsDescendantOf) == "function" and instance:IsDescendantOf(screen))
				end)
				if inside then
					themeRegistry[instance] = nil
				end
			end
			pcall(function()
				screen:Destroy()
			end)
			return true
		end

		window.Destroy = function()
			return safeDestroy()
		end

		window.Root = screen

		-- The move is scheduled on its own thread because the mouse API can
		-- fail when it is called directly inside an input callback.
		local function moveMouseOverMenuSoon(delaySeconds)
			delaySeconds = tonumber(delaySeconds) or 0.05
			if type(task) == "table" and type(task.delay) == "function" then
				task.delay(delaySeconds, function()
					pcall(moveMouseOverMenu)
				end)
			else
				pcall(moveMouseOverMenu)
			end
		end

		local closedToLauncher = false
		-- One place decides the visible state: screen enabled, main visible and
		-- the launcher visibility always move together.
		local function applyWindowState(visible, unminimize)
			visible = visible ~= false
			local wasHidden = screen.Enabled ~= true or main.Visible == false
			if not visible then
				closedToLauncher = false
			end
				local ok = pcall(function()
				screen.Enabled = visible
				main.Visible = true
				launcher.Visible = false
			end)
			if visible and unminimize and type(setMinimized) == "function" then
				setMinimized(false)
			end
			if visible and wasHidden then
				moveMouseOverMenuSoon()
			end
			return ok
		end

		window.SetVisible = function(_, visible)
			local show = visible ~= false
			if not show then
				closeDropdownPopup()
				hideTooltip()
			end
			local unminimize = show and closedToLauncher
			closedToLauncher = false
			return applyWindowState(show, unminimize)
		end

		window.IsVisible = function()
			return screen.Enabled == true and main.Visible ~= false
		end

		window.SetTheme = function(_, name)
			return Fallback.SetTheme(name)
		end

		-- The resize handles and the grip are hidden while the window is
		-- fullscreen or minimised.
		local function updateResizeHandles()
			local show = not minimized and not fullscreen
			pcall(function()
				grip.Visible = show
				for index = 1, #resizeHandles do
					resizeHandles[index].handle.Visible = show
				end
			end)
		end

		-- One place sets the window frame for the current state.
		local function applyWindowFrame()
			pcall(function()
				if fullscreen then
					main.Position = UDim2.new(0.5, 0, 0.5, 0)
					if minimized then
						main.Size = UDim2.new(1, 0, 0, headerHeight)
					else
						main.Size = UDim2.fromScale(1, 1)
					end
				else
					main.Position = UDim2.new(0.5, windowOffsetX, 0.5, windowOffsetY)
					main.Size = UDim2.fromOffset(currentWidth, minimized and headerHeight or currentHeight)
				end
			end)
		end

		-- Fullscreen fills the screen; leaving it puts the window back to
		-- the size and position it had before.
		local function setFullscreen(value)
			value = value == true
			if value == fullscreen then
				return fullscreen
			end
			if value then
				windowedGeometry = { x = windowOffsetX, y = windowOffsetY, width = currentWidth, height = currentHeight }
				fullscreen = true
				local usableX, usableY = usableViewportSize()
				if usableX > 0 and usableY > 0 then
					currentWidth = math.max(MIN_WIDTH, math.floor(usableX))
					currentHeight = math.max(MIN_HEIGHT, math.floor(usableY))
				end
				windowOffsetX, windowOffsetY = 0, 0
			else
				fullscreen = false
				local restored = windowedGeometry or { x = 0, y = 0, width = defaultWidth, height = defaultHeight }
				windowedGeometry = nil
				windowOffsetX, windowOffsetY = restored.x, restored.y
				currentWidth, currentHeight = restored.width, restored.height
			end
			closeDropdownPopup()
			hideTooltip()
			pcall(function()
				maximizeIcon.Visible = not fullscreen
				restoreIcon.Visible = fullscreen
			end)
			updateResizeHandles()
			updateSidebarLayout()
			updateHeaderLayout()
			applyWindowFrame()
			persistGeometry()
			return fullscreen
		end

		-- Minimise / restore
		setMinimized = function(value)
			minimized = value == true
			if minimized then
				closeDropdownPopup()
				hideTooltip()
			end
			sidebar.Visible = not minimized
			content.Visible = not minimized
			searchBox.Visible = not minimized
			searchResultLabel.Visible = not minimized
			clearSearchButton.Visible = not minimized and searchQuery ~= ""
			updateResizeHandles()
			applyWindowFrame()
			minimizeButton.Text = minimized and "+" or "-"
		end

		window.Minimize = function(_, value)
			setMinimized(value)
		end

		window.SetFullscreen = function(_, value)
			return setFullscreen(value)
		end

		window.ToggleFullscreen = function()
			return setFullscreen(not fullscreen)
		end

		window.IsFullscreen = function()
			return fullscreen == true
		end

		-- Closing hides the window and shows the launcher button, so the
		-- menu can always be opened again, with or without a keyboard.
		connect(close.MouseButton1Click, function()
			closeDropdownPopup()
			hideTooltip()
			closedToLauncher = true
			pcall(function()
				main.Visible = false
				launcher.Visible = screen.Enabled == true
			end)
		end)

		connect(launcher.MouseButton1Click, function()
			if launcherMoved then
				launcherMoved = false
				return
			end
			closedToLauncher = false
			applyWindowState(true, true)
			if activeTab then
				showTab(activeTab)
			end
		end)

		connect(minimizeButton.MouseButton1Click, function()
			setMinimized(not minimized)
		end)

		-- The middle button toggles fullscreen: the window fills the screen
		-- and returns to its old size and position on the next press.
		connect(fullscreenButton.MouseButton1Click, function()
			if minimized then
				setMinimized(false)
			end
			setFullscreen(not fullscreen)
		end)

		-- Window hide / show without destroying it.
		window.ToggleVisible = function()
			local visible = screen.Enabled == true and main.Visible ~= false
			if visible then
				closeDropdownPopup()
				hideTooltip()
			end
			local unminimize = not visible and closedToLauncher
			closedToLauncher = false
			applyWindowState(not visible, unminimize)
			return screen.Enabled == true and main.Visible ~= false
		end

		-- The game can hide or lock the cursor again after the menu opens,
		-- and an attack swing can do it on every hit, so keep the cursor
		-- visible and free on every frame while the menu is on screen.
		trackConnect(game:GetService("RunService").Heartbeat, function()
			if destroyed then
				return
			end
			local visible = false
			pcall(function()
				visible = screen.Enabled == true and main.Visible ~= false
			end)
			if visible then
				freeCursor()
			end
		end)

		if not activeTab then
			-- lazily created below
		end

		onSearchChanged = function()
			closeDropdownPopup()
			searchQuery = tostring(searchBox.Text or "")
			applyAllFilters(searchQuery)
		end

		pcall(function()
			trackConnect(searchBox:GetPropertyChangedSignal("Text"), onSearchChanged)
		end)
		trackConnect(searchBox.FocusLost, onSearchChanged)
		connect(clearSearchButton.MouseButton1Click, function()
			searchBox.Text = ""
			onSearchChanged()
		end)

		------------------------------------------------------------------
		-- Tabs
		------------------------------------------------------------------

		-- Sidebar groups: tabs are sorted under small muted headings, the
		-- same way a launcher lists its sections.
		local TAB_GROUPS = {
			Combat = "In-Game",
			Raids = "In-Game",
			Shifter = "In-Game",
			Farming = "In-Game",
			["Gacha/Gear"] = "In-Game",
			Macros = "In-Game",
			Visuals = "Utility",
			Safety = "Utility",
			Config = "Misc",
			Diagnostics = "Misc",
			Admin = "Misc",
		}
		local sidebarOrder = 0
		local createdGroups = {}
		local function nextSidebarOrder()
			sidebarOrder = sidebarOrder + 1
			return sidebarOrder
		end
		local function ensureGroupHeader(groupName)
			if createdGroups[groupName] then
				return
			end
			local firstGroup = next(createdGroups) == nil
			createdGroups[groupName] = true
			local height = firstGroup and 24 or 38
			local holder = new("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, -4, 0, height),
				LayoutOrder = nextSidebarOrder(),
			})
			holder.Parent = sidebar
			local heading = new("TextLabel", {
				BackgroundTransparency = 1,
				Text = groupName,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Size = UDim2.new(1, -14, 0, 16),
				Position = UDim2.fromOffset(12, height - 19),
			})
			heading.Parent = holder
			setFont(heading, "GothamBold")
			paint(heading, "TextColor3", "muted")
			return holder
		end

		local function createTabRaw(name)
			ensureGroupHeader(TAB_GROUPS[name] or "Misc")
			local button = new("TextButton", {
				BackgroundColor3 = THEME.background,
				Text = tostring(name),
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
				Size = UDim2.new(1, -4, 0, 36),
				AutoButtonColor = false,
				LayoutOrder = nextSidebarOrder(),
			})
			button.Parent = sidebar
			setFont(button, "GothamMedium")
			paint(button, "BackgroundColor3", "background")
			paint(button, "TextColor3", "muted")
			corner(button, 8)
			padding(button, 0, 0, 12, 6)

			local page = new("ScrollingFrame", {
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				Size = UDim2.new(1, 0, 1, 0),
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
				CanvasSize = UDim2.new(),
				ScrollBarThickness = 4,
				Visible = false,
			})
			page.Parent = content
			paint(page, "ScrollBarImageColor3", "accent")
			local pageLayout = new("UIListLayout", {
				Padding = UDim.new(0, 10),
				SortOrder = Enum.SortOrder.LayoutOrder,
			})
			pageLayout.Parent = page
			padding(page, 6, 20, 10, 12)

			local tab = {
				name = name,
				baseName = tostring(name),
				page = page,
				button = button,
				rows = {},
				sections = {},
				currentSection = nil,
				emptyLabel = nil,
				matches = 0,
			}

			pcall(function()
				trackConnect(page:GetPropertyChangedSignal("CanvasPosition"), function()
					if dropdownPopup then
						closeDropdownPopup()
					end
				end)
			end)

			trackConnect(button.MouseButton1Click, function()
				showTab(tab)
			end)

			table.insert(tabs, tab)
			if not activeTab then
				showTab(tab)
			end
			return tab
		end

		------------------------------------------------------------------
		-- Controls
		------------------------------------------------------------------

		local buttonFrames = {}

		-- Rows are rounded cards: title and quiet description on the left,
		-- control on the right.
		local function row(parent, height)
			local base = height or 54
			local compactHeight = math.max(30, base - 18)
			local frame = new("Frame", {
				BackgroundColor3 = THEME.surface,
				Size = UDim2.new(1, 0, 0, compactMode and compactHeight or base),
			})
			frame.Parent = parent
			paint(frame, "BackgroundColor3", "surface")
			corner(frame, 12)
			table.insert(rowFrames, {
				frame = frame,
				base = base,
				compact = compactHeight,
				title = nil,
				subtitle = nil,
			})
			return frame
		end

		-- Title and description for the card that row() just made.
		local function rowText(frame, text, description, widthScale, widthOffset)
			local entry = rowFrames[#rowFrames]
			local hasDescription = type(description) == "string" and description ~= ""
			local titleLabel = new("TextLabel", {
				BackgroundTransparency = 1,
				Text = tostring(text or ""),
				TextSize = 15,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Size = UDim2.new(widthScale or 1, widthOffset or -14, 0, 20),
				Position = UDim2.fromOffset(14, compactMode and 8 or (hasDescription and 7 or 17)),
			})
			titleLabel.Parent = frame
			setFont(titleLabel, "GothamMedium")
			paint(titleLabel, "TextColor3", "text")
			local subtitleLabel = nil
			if hasDescription then
				subtitleLabel = new("TextLabel", {
					BackgroundTransparency = 1,
					Text = tostring(description),
					TextSize = 12,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
					Size = UDim2.new(widthScale or 1, widthOffset or -14, 0, 15),
					Position = UDim2.fromOffset(14, 28),
					Visible = not compactMode,
				})
				subtitleLabel.Parent = frame
				paint(subtitleLabel, "TextColor3", "muted")
			end
			if entry and entry.frame == frame then
				entry.title = titleLabel
				entry.subtitle = subtitleLabel
			end
			return titleLabel, subtitleLabel
		end

		local function makeTab(name)
			local tabObject = createTabRaw(name)

			local layoutOrder = 0
			local function nextOrder()
				layoutOrder = layoutOrder + 1
				return layoutOrder
			end

			local function track(frame, controlName, tooltipText, flag)
				local section = tabObject.currentSection
				-- The raw config key stays searchable, because help text and
				-- commands in other tabs use the key names.
				local shortFlag = type(flag) == "string" and string.gsub(flag, "^AOTR_", "") or ""
				local parts = { tostring(controlName or ""), tostring(tooltipText or ""), tostring(shortFlag), section and section.name or "" }
				local entry = {
					frame = frame,
					searchText = string.lower(table.concat(parts, " ")),
					section = section,
				}
				table.insert(tabObject.rows, entry)
				if section then
					table.insert(section.rows, entry)
					if section.collapsed then
						frame.Visible = false
					end
				end
			end

			tabObject.CreateSection = function(_, sectionName, startCollapsed)
				-- The whole header is a button, so the collapse target is large
				-- enough to tap on a phone.
				local header = new("TextButton", {
					BackgroundTransparency = 1,
					Text = "",
					Size = UDim2.new(1, 0, 0, 30),
					AutoButtonColor = false,
				})
				header.Parent = tabObject.page
				header.LayoutOrder = nextOrder()

				local sectionLabel = new("TextLabel", {
					BackgroundTransparency = 1,
					Text = tostring(sectionName),
					TextSize = 13,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
					Size = UDim2.new(1, -76, 1, 0),
					Position = UDim2.fromOffset(14, 0),
				})
				sectionLabel.Parent = header
				setFont(sectionLabel, "GothamBold")
				paint(sectionLabel, "TextColor3", "accent")

				local section = {
					name = tostring(sectionName),
					label = sectionLabel,
					header = header,
					rows = {},
					matches = 0,
					collapsed = startCollapsed == true,
				}

				-- The arrow is only a label; the header button owns the toggle,
				-- so one tap can never toggle twice.
				local arrow = new("TextLabel", {
					BackgroundTransparency = 1,
					Text = section.collapsed and "Show" or "Hide",
					TextSize = 11,
					TextXAlignment = Enum.TextXAlignment.Right,
					Size = UDim2.fromOffset(58, 22),
					Position = UDim2.new(1, -64, 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
				})
				arrow.Parent = header
				paint(arrow, "TextColor3", "muted")
				section.toggle = arrow

				local function toggleCollapsed()
					section.collapsed = not section.collapsed
					arrow.Text = section.collapsed and "Show" or "Hide"
					applyAllFilters(searchQuery)
				end
				connect(header.MouseButton1Click, toggleCollapsed)

				table.insert(tabObject.sections, section)
				tabObject.currentSection = section
				return sectionLabel
			end

			tabObject.CreateToggle = function(_, toggleSettings)
				toggleSettings = toggleSettings or {}
				local frame = row(tabObject.page)
				frame.LayoutOrder = nextOrder()
				track(frame, toggleSettings.Name, toggleSettings.Tooltip, toggleSettings.Flag)
				attachTooltip(frame, toggleSettings.Tooltip)
				rowText(frame, toggleSettings.Name or "", toggleSettings.Tooltip, 1, -84)

				local box = new("TextButton", {
					BackgroundColor3 = THEME.surfaceAlt,
					Text = "",
					Size = UDim2.fromOffset(46, 26),
					Position = UDim2.new(1, -62, 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
					AutoButtonColor = false,
				})
				box.Parent = frame
				corner(box, 13)

				local knob = new("Frame", {
					BackgroundColor3 = THEME.text,
					BorderSizePixel = 0,
					Size = UDim2.fromOffset(20, 20),
					Position = UDim2.fromOffset(3, 3),
					ZIndex = 3,
				})
				knob.Parent = box
				corner(knob, 10)
				paint(knob, "BackgroundColor3", "text")

				local state = { value = toggleSettings.CurrentValue == true }
				local function paintToggle()
					paint(box, "BackgroundColor3", state.value and "good" or "surfaceAlt")
					pcall(function()
						knob.Position = UDim2.fromOffset(state.value and 23 or 3, 3)
					end)
				end
				paintToggle()

				local function setValue(newValue, silent)
					state.value = newValue == true
					paintToggle()
					if not silent and toggleSettings.Callback then
						toggleSettings.Callback(state.value)
					end
				end

				connect(box.MouseButton1Click, function()
					setValue(not state.value)
				end)

				-- The whole row is a click target, the switch stays readable.
				local hit = new("TextButton", {
					BackgroundTransparency = 1,
					Text = "",
					Size = UDim2.new(1, 0, 1, 0),
					AutoButtonColor = false,
					ZIndex = 4,
				})
				hit.Parent = frame
				attachTooltip(hit, toggleSettings.Tooltip)
				connect(hit.MouseButton1Click, function()
					setValue(not state.value)
				end)

				return {
					Set = function(_, newValue)
						setValue(newValue, true)
					end,
				}
			end

			tabObject.CreateDropdown = function(_, dropdownSettings)
				dropdownSettings = dropdownSettings or {}
				local frame = row(tabObject.page)
				frame.LayoutOrder = nextOrder()
				track(frame, dropdownSettings.Name, dropdownSettings.Tooltip, dropdownSettings.Flag)
				attachTooltip(frame, dropdownSettings.Tooltip)
				rowText(frame, dropdownSettings.Name or "", dropdownSettings.Tooltip, 0.53, -10)

				local options = dropdownSettings.Options or {}
				local current = dropdownSettings.CurrentOption
				if type(current) == "table" then
					current = current[1]
				end
				current = current or options[1]

				local value = new("TextButton", {
					BackgroundColor3 = THEME.surfaceAlt,
					Text = tostring(current) .. "  v",
					TextSize = 13,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
					Size = UDim2.new(0.46, -10, 0, 32),
					Position = UDim2.new(0.54, 0, 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
					AutoButtonColor = false,
				})
				value.Parent = frame
				paint(value, "BackgroundColor3", "surfaceAlt")
				paint(value, "TextColor3", "text")
				corner(value, 8)
				padding(value, 0, 0, 12, 10)

				local control = {}
				local function select(option, silent)
					current = option
					value.Text = tostring(option) .. "  v"
					if not silent and dropdownSettings.Callback then
						dropdownSettings.Callback(option)
					end
				end

				connect(value.MouseButton1Click, function()
					if #options == 0 then
						return
					end
					if dropdownPopupFor == control then
						closeDropdownPopup()
						return
					end
					openDropdownPopup(value, options, current, function(option)
						select(option, false)
					end, control)
				end)

				return {
					Set = function(_, newOption)
						local option = newOption
						if type(option) == "table" then
							option = option[1]
						end
						select(option, true)
					end,
					Refresh = function(_, newOptions)
						options = newOptions or options
						if dropdownPopupFor == control then
							closeDropdownPopup()
						end
						if #options > 0 then
							local found = false
							for _, option in ipairs(options) do
								if option == current then
									found = true
									break
								end
							end
							select(found and current or options[1], true)
						end
					end,
				}
			end

			tabObject.CreateSlider = function(_, sliderSettings)
				sliderSettings = sliderSettings or {}
				local range = sliderSettings.Range or { 0, 100 }
				local increment = sliderSettings.Increment or 1
				local suffix = tostring(sliderSettings.Suffix or "")
				local frame = row(tabObject.page)
				frame.LayoutOrder = nextOrder()
				track(frame, sliderSettings.Name, sliderSettings.Tooltip, sliderSettings.Flag)
				attachTooltip(frame, sliderSettings.Tooltip)
				rowText(frame, sliderSettings.Name or "", sliderSettings.Tooltip, 0.40, -18)

				local function formatValue(number)
					if number % 1 == 0 then
						return tostring(math.floor(number))
					end
					local text = string.format("%.2f", number)
					text = string.gsub(text, "0+$", "")
					text = string.gsub(text, "%.$", "")
					return text
				end

				local value = Util.clamp(tonumber(sliderSettings.CurrentValue) or range[1], range[1], range[2])

				local valueLabel = new("TextButton", {
					BackgroundTransparency = 1,
					Text = formatValue(value) .. suffix,
					TextSize = 12,
					TextXAlignment = Enum.TextXAlignment.Right,
					TextTruncate = Enum.TextTruncate.AtEnd,
					Size = UDim2.new(0, 88, 1, 0),
					Position = UDim2.new(1, -148, 0, 0),
					AutoButtonColor = false,
				})
				valueLabel.Parent = frame
				paint(valueLabel, "TextColor3", "accent")

				-- Clicking the value opens this box for direct entry, which is
				-- much faster on sliders with large ranges.
				local valueBox = new("TextBox", {
					BackgroundColor3 = THEME.surfaceAlt,
					Text = "",
					TextSize = 12,
					ClearTextOnFocus = false,
					Visible = false,
					Size = UDim2.new(0, 88, 0, 26),
					Position = UDim2.new(1, -148, 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
					ZIndex = 5,
				})
				valueBox.Parent = frame
				paint(valueBox, "BackgroundColor3", "surfaceAlt")
				paint(valueBox, "TextColor3", "text")
				corner(valueBox, 6)
				stroke(valueBox)

				-- The touch area is taller than the visible bar, so the slider
				-- is easy to grab on a phone.
				local track = new("TextButton", {
					BackgroundTransparency = 1,
					BorderSizePixel = 0,
					Text = "",
					Size = UDim2.new(0.60, -152, 0, 24),
					Position = UDim2.new(0.40, 0, 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
					AutoButtonColor = false,
				})
				track.Parent = frame

				local trackBar = new("Frame", {
					BackgroundColor3 = THEME.surfaceAlt,
					BorderSizePixel = 0,
					Size = UDim2.new(1, 0, 0, 8),
					Position = UDim2.new(0, 0, 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
				})
				trackBar.Parent = track
				paint(trackBar, "BackgroundColor3", "surfaceAlt")
				corner(trackBar, 4)

				local fill = new("Frame", {
					BackgroundColor3 = THEME.accent,
					BorderSizePixel = 0,
					Size = UDim2.new(0, 0, 1, 0),
					Active = false,
					ZIndex = 2,
				})
				fill.Parent = trackBar
				paint(fill, "BackgroundColor3", "accent")
				corner(fill, 4)

				local knob = new("Frame", {
					BackgroundColor3 = THEME.text,
					BorderSizePixel = 0,
					Size = UDim2.fromOffset(12, 12),
					AnchorPoint = Vector2.new(0.5, 0.5),
					Position = UDim2.new(0, 0, 0.5, 0),
					Active = false,
					ZIndex = 3,
				})
				knob.Parent = trackBar
				paint(knob, "BackgroundColor3", "text")
				corner(knob, 6)

				local function makeButton(textValue, xOffset)
					local button = new("TextButton", {
						BackgroundColor3 = THEME.surfaceAlt,
						Text = textValue,
						TextSize = 14,
						Size = UDim2.fromOffset(24, 24),
						Position = UDim2.new(1, xOffset, 0.5, 0),
						AnchorPoint = Vector2.new(0, 0.5),
						AutoButtonColor = false,
					})
					button.Parent = frame
					setFont(button, "GothamMedium")
					paint(button, "BackgroundColor3", "surfaceAlt")
					paint(button, "TextColor3", "text")
					corner(button, 6)
					stroke(button)
					return button
				end

				local minus = makeButton("-", -58)
				local plus = makeButton("+", -30)

				local function paintSlider()
					local alpha = 0
					if range[2] > range[1] then
						alpha = math.clamp((value - range[1]) / (range[2] - range[1]), 0, 1)
					end
					valueLabel.Text = formatValue(value) .. suffix
					fill.Size = UDim2.new(alpha, 0, 1, 0)
					knob.Position = UDim2.new(alpha, 0, 0.5, 0)
				end
				paintSlider()

				local function setValue(newValue, silent)
					local clamped = Util.clamp(tonumber(newValue) or value, range[1], range[2])
					local steps = math.floor((clamped - range[1]) / increment + 0.5)
					clamped = math.clamp(range[1] + steps * increment, range[1], range[2])
					clamped = math.floor(clamped * 10000 + 0.5) / 10000
					if clamped == value then
						return
					end
					value = clamped
					paintSlider()
					if not silent and sliderSettings.Callback then
						sliderSettings.Callback(value)
					end
				end

				connect(minus.MouseButton1Click, function()
					setValue(value - increment)
				end)
				connect(plus.MouseButton1Click, function()
					setValue(value + increment)
				end)
				connect(valueLabel.MouseButton1Click, function()
					valueBox.Text = formatValue(value)
					valueBox.Visible = true
					valueLabel.Visible = false
					pcall(function()
						valueBox:CaptureFocus()
					end)
				end)
				connect(valueBox.FocusLost, function()
					if not valueBox.Visible then
						return
					end
					local raw = string.gsub(tostring(valueBox.Text or ""), "^%s*(.-)%s*$", "%1")
					local parsed = tonumber(raw)
					valueBox.Visible = false
					valueLabel.Visible = true
					if parsed ~= nil then
						setValue(parsed)
					end
				end)

				local function applyFromX(absX)
					if type(absX) ~= "number" then
						return
					end
					local ok, alpha = pcall(function()
						local trackX = trackBar.AbsolutePosition.X
						local trackWidth = trackBar.AbsoluteSize.X
						if trackWidth <= 0 then
							return nil
						end
						return math.clamp((absX - trackX) / trackWidth, 0, 1)
					end)
					if ok and type(alpha) == "number" then
						setValue(range[1] + (range[2] - range[1]) * alpha)
					end
				end

				connect(track.InputBegan, function(input)
					if not input or not input.Position then
						return
					end
					if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
						return
					end
					local dragging = true
					applyFromX(input.Position.X)
					local userInput = game:GetService("UserInputService")
					local moveConnection, endConnection
					moveConnection = trackConnect(userInput.InputChanged, function(move)
						if dragging and move and move.Position then
							if move.UserInputType == Enum.UserInputType.MouseMovement or move.UserInputType == Enum.UserInputType.Touch then
								applyFromX(move.Position.X)
							end
						end
					end)
					endConnection = trackConnect(userInput.InputEnded, function(endInput)
						if endInput and (endInput.UserInputType == Enum.UserInputType.MouseButton1 or endInput.UserInputType == Enum.UserInputType.Touch) then
							dragging = false
							untrackConnect(moveConnection)
							untrackConnect(endConnection)
						end
					end)
				end)

				return {
					Set = function(_, newValue)
						setValue(newValue, true)
					end,
				}
			end

			tabObject.CreateInput = function(_, inputSettings)
				inputSettings = inputSettings or {}
				local frame = row(tabObject.page)
				frame.LayoutOrder = nextOrder()
				track(frame, inputSettings.Name, inputSettings.Tooltip, inputSettings.Flag)
				attachTooltip(frame, inputSettings.Tooltip)
				rowText(frame, inputSettings.Name or "", inputSettings.Tooltip, 0.48, -16)

				local box = new("TextBox", {
					BackgroundColor3 = THEME.surfaceAlt,
					Text = tostring(inputSettings.CurrentValue or ""),
					PlaceholderText = tostring(inputSettings.PlaceholderText or ""),
					PlaceholderColor3 = THEME.muted,
					TextSize = 13,
					ClearTextOnFocus = false,
					Size = UDim2.new(0.50, -18, 0, 32),
					Position = UDim2.new(0.50, 0, 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
				})
				box.Parent = frame
				paint(box, "BackgroundColor3", "surfaceAlt")
				paint(box, "TextColor3", "text")
				paint(box, "PlaceholderColor3", "muted")
				corner(box, 8)
				stroke(box, "border", 1, 0.7)
				padding(box, 0, 0, 10, 10)

				connect(box.FocusLost, function()
					if inputSettings.Callback then
						inputSettings.Callback(box.Text)
					end
				end)

				return {
					Set = function(_, newText)
						box.Text = tostring(newText or "")
					end,
				}
			end

			tabObject.CreateButton = function(_, buttonSettings)
				buttonSettings = buttonSettings or {}
				local frame = new("TextButton", {
					BackgroundColor3 = THEME.accentSoft,
					Text = tostring(buttonSettings.Name or "Button"),
					TextSize = 14,
					Size = UDim2.new(1, 0, 0, compactMode and 34 or 44),
					AutoButtonColor = false,
				})
				frame.Parent = tabObject.page
				frame.LayoutOrder = nextOrder()
				table.insert(buttonFrames, { frame = frame, base = 44, compact = 34 })
				setFont(frame, "GothamMedium")
				paint(frame, "BackgroundColor3", "accentSoft")
				paint(frame, "TextColor3", "text")
				corner(frame, 12)
				track(frame, buttonSettings.Name, buttonSettings.Tooltip, buttonSettings.Flag)
				attachTooltip(frame, buttonSettings.Tooltip)
				connect(frame.MouseButton1Click, function()
					if buttonSettings.Callback then
						buttonSettings.Callback()
					end
				end)
				return frame
			end

			tabObject.CreateParagraph = function(_, paragraphSettings)
				paragraphSettings = paragraphSettings or {}
				local frame = new("Frame", {
					BackgroundColor3 = THEME.surface,
					Size = UDim2.new(1, 0, 0, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
				})
				frame.Parent = tabObject.page
				frame.LayoutOrder = nextOrder()
				paint(frame, "BackgroundColor3", "surface")
				corner(frame, 12)
				padding(frame, 12, 12, 14, 14)
				local layout = new("UIListLayout", {
					Padding = UDim.new(0, 3),
					SortOrder = Enum.SortOrder.LayoutOrder,
				})
				layout.Parent = frame

				local title = new("TextLabel", {
					BackgroundTransparency = 1,
					Text = tostring(paragraphSettings.Name or paragraphSettings.Title or ""),
					TextSize = 15,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextWrapped = true,
					Size = UDim2.new(1, 0, 0, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					LayoutOrder = 1,
				})
				title.Parent = frame
				setFont(title, "GothamMedium")
				paint(title, "TextColor3", "text")

				local body = new("TextLabel", {
					BackgroundTransparency = 1,
					Text = tostring(paragraphSettings.Content or ""),
					TextSize = 12,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextYAlignment = Enum.TextYAlignment.Top,
					TextWrapped = true,
					Size = UDim2.new(1, 0, 0, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					LayoutOrder = 2,
				})
				body.Parent = frame
				paint(body, "TextColor3", "muted")
				body.Visible = not compactMode
				table.insert(paragraphFrames, { frame = frame, body = body })

				return {
					Set = function(_, newSettings)
						newSettings = newSettings or {}
						title.Text = tostring(newSettings.Title or newSettings.Name or title.Text)
						body.Text = tostring(newSettings.Content or body.Text)
					end,
				}
			end

			return tabObject
		end

		------------------------------------------------------------------
		-- Window look (opacity and compact rows)
		------------------------------------------------------------------

		local function applyOpacity(percent)
			local value = tonumber(percent)
			if value == nil then
				value = tonumber(readConfig().UiOpacity)
			end
			if value == nil then
				value = 100
			end
			value = math.clamp(value, 40, 100)
			local transparency = 1 - (value / 100)
			pcall(function()
				main.BackgroundTransparency = transparency
				sidebar.BackgroundTransparency = transparency
				titleBar.BackgroundTransparency = transparency
			end)
			for index = 1, #rowFrames do
				local frame = rowFrames[index].frame
				if frame and frame.Parent then
					frame.BackgroundTransparency = transparency
				end
			end
			for _, entry in ipairs(paragraphFrames) do
				pcall(function()
					entry.frame.BackgroundTransparency = transparency
				end)
			end
			return value
		end

		local function applyCompact(enabled)
			compactMode = enabled == true
			for _, entry in ipairs(buttonFrames) do
				local btn = entry.frame
				if btn and btn.Parent then
					btn.Size = UDim2.new(1, 0, 0, compactMode and entry.compact or entry.base)
				end
			end
			for index = 1, #rowFrames do
				local entry = rowFrames[index]
				local frame = entry.frame
				if frame and frame.Parent then
					local height = compactMode and entry.compact or entry.base
					frame.Size = UDim2.new(1, 0, 0, height)
					if entry.subtitle then
						entry.subtitle.Visible = not compactMode
					end
					if entry.title then
						local titleY = compactMode and 8 or (entry.subtitle and 7 or math.floor((entry.base - 20) / 2))
						entry.title.Position = UDim2.fromOffset(14, titleY)
					end
				end
			end
			for _, entry in ipairs(paragraphFrames) do
				pcall(function()
					if entry.body then
						entry.body.Visible = not compactMode
					end
				end)
			end
			return compactMode
		end

		local function refreshLook()
			local current = readConfig()
			local opacitySetting = tonumber(current.UiOpacity) or 100
			local compactSetting = current.UiCompact == true
			if opacitySetting ~= lastOpacity then
				lastOpacity = applyOpacity(opacitySetting)
			end
			if compactSetting ~= lastCompact then
				lastCompact = applyCompact(compactSetting)
			end
			local tooltipSetting = current.UiTooltips ~= false
			if tooltipSetting ~= tooltipsEnabled then
				tooltipsEnabled = tooltipSetting
				if not tooltipsEnabled then
					hideTooltip()
				end
			end
		end

		window.SetOpacity = function(_, percent)
			lastOpacity = applyOpacity(percent)
			return lastOpacity
		end

		window.SetCompact = function(_, enabled)
			lastCompact = applyCompact(enabled)
			return lastCompact
		end

		window.RefreshLook = function()
			refreshLook()
			return { opacity = lastOpacity or 100, compact = compactMode == true }
		end

		window.GetLook = function()
			return { opacity = lastOpacity, compact = compactMode == true }
		end

		window.SetTooltips = function(_, enabled)
			tooltipsEnabled = enabled ~= false
			if not tooltipsEnabled then
				hideTooltip()
			end
			return tooltipsEnabled
		end

		window.GetTooltips = function()
			return tooltipsEnabled
		end

		window.ShowTooltip = function(_, text, x, y)
			if not tooltipsEnabled then
				return false
			end
			return showTooltip(text, x, y)
		end

		window.HideTooltip = function()
			hideTooltip()
		end

		window.GetTooltip = function()
			return {
				visible = tooltip.Visible == true,
				text = tooltipText,
				width = tooltip.Size.X.Offset,
				height = tooltip.Size.Y.Offset,
				x = tooltip.Position.X.Offset,
				y = tooltip.Position.Y.Offset,
			}
		end

		window.SetSearch = function(_, text)
			searchBox.Text = tostring(text or "")
			onSearchChanged()
			return { query = searchStats.query, matches = searchStats.matches, total = searchStats.total }
		end

		window.ClearSearch = function()
			return window.SetSearch(nil, "")
		end

		window.GetSearch = function()
			return searchStats.query
		end

		window.SearchStats = function()
			local perTab = {}
			for name, count in pairs(searchStats.tabs or {}) do
				perTab[name] = count
			end
			return {
				query = searchStats.query,
				matches = searchStats.matches,
				total = searchStats.total,
				tabs = perTab,
				activeTab = searchStats.activeTab,
				hint = searchStats.hint or "",
			}
		end

		window.GetGeometry = function()
			return {
				x = windowOffsetX,
				y = windowOffsetY,
				width = currentWidth,
				height = currentHeight,
				fullscreen = fullscreen == true,
				saved = readConfig().UiRememberLayout == true,
			}
		end

		window.SetGeometry = function(_, x, y, width, height)
			if fullscreen then
				setFullscreen(false)
			end
			local geometry = clampGeometry({
				x = tonumber(x) or windowOffsetX,
				y = tonumber(y) or windowOffsetY,
				width = tonumber(width) or currentWidth,
				height = tonumber(height) or currentHeight,
			})
			windowOffsetX = geometry.x
			windowOffsetY = geometry.y
			currentWidth = geometry.width
			currentHeight = geometry.height
			updateSidebarLayout()
			updateHeaderLayout()
			applyWindowFrame()
			persistGeometry()
			return { x = windowOffsetX, y = windowOffsetY, width = currentWidth, height = currentHeight }
		end

		window.ResetGeometry = function()
			local width, height = defaultGeometry()
			return window:SetGeometry(0, 0, width, height)
		end

		window.IsDestroyed = function()
			return destroyed
		end

		refreshLook()
		pcall(function()
			if Ctx.Config and type(Ctx.Config.onChanged) == "function" then
				local okSub, handle = pcall(Ctx.Config.onChanged, function()
					pcall(refreshLook)
				end)
				if okSub and type(handle) == "function" then
					unsubscribeConfig = handle
				end
			end
		end)

		window.CreateTab = function(_, name)
			return makeTab(name)
		end

		-- The window starts visible, so put the cursor on it after the
		-- layout has settled.
		moveMouseOverMenuSoon(0.15)

		return window
	end

	------------------------------------------------------------------
	-- Banner
	------------------------------------------------------------------
	-- A small label that is shown the moment the script starts, so it is
	-- visible even when the interface itself cannot be built.

	Fallback.Banner = function(_, text)
		local ok, host = pcall(function()
			return (gethui and gethui()) or game:GetService("CoreGui")
		end)
		if not ok or not host then
			host = game:GetService("CoreGui")
		end
		pcall(function()
			if host:IsA("ScreenGui") then
				host = host.Parent or game:GetService("CoreGui")
			end
		end)

		local banner = nil
		pcall(function()
			banner = new("ScreenGui", {
				Name = "AOTRBanner",
				ResetOnSpawn = false,
				DisplayOrder = 10001,
			})
			banner.Parent = host

			local label = new("TextLabel", {
				Text = tostring(text or "TekkFarm"),
				TextSize = 14,
				Size = UDim2.fromOffset(240, 32),
				Position = UDim2.fromOffset(12, 12),
			})
			label.Parent = banner
			paint(label, "BackgroundColor3", "surface")
			paint(label, "TextColor3", "accent")
			corner(label, 6)
			stroke(label)
		end)

		return {
			Destroy = function()
				pcall(function()
					if banner then
						banner:Destroy()
					end
				end)
			end,
			SetText = function(newText)
				pcall(function()
					if banner then
						local label = banner:GetChildren()[1]
						if label then
							label.Text = tostring(newText)
						end
					end
				end)
			end,
		}
	end

	------------------------------------------------------------------
	-- Last resort
	------------------------------------------------------------------
	-- If even the built in interface cannot be created, at least the
	-- error is written on the screen.

	Fallback.Emergency = function(_, text)
		local ok, host = pcall(function()
			return (gethui and gethui()) or game:GetService("CoreGui")
		end)
		if not ok or not host then
			host = game:GetService("CoreGui")
		end
		pcall(function()
			if host:IsA("ScreenGui") then
				host = host.Parent or game:GetService("CoreGui")
			end
		end)
		pcall(function()
			local gui = new("ScreenGui", {
				Name = "AOTREmergency",
				ResetOnSpawn = false,
				DisplayOrder = 10000,
			})
			gui.Parent = host

			local label = new("TextLabel", {
				BackgroundColor3 = Color3.fromRGB(40, 20, 20),
				Text = tostring(text),
				TextColor3 = Color3.fromRGB(255, 180, 180),
				TextSize = 14,
				TextWrapped = true,
				Size = UDim2.new(0, 460, 0, 150),
				Position = UDim2.fromScale(0.5, 0.5),
				AnchorPoint = Vector2.new(0.5, 0.5),
			})
			label.Parent = gui
			corner(label, 8)
		end)
	end

	return Fallback
end
